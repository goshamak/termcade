mod app;
mod browser_link;
mod chess_art;
mod help;
mod screen;
mod shutdown;
mod view;
mod web;
use app::App;
use browser_link::{Launcher, LocalLink};
use crossterm::{
    cursor::{Hide, Show},
    event::{self, Event, KeyCode, KeyEvent, KeyEventKind, KeyModifiers},
    execute,
    style::ResetColor,
    terminal::{self, EnterAlternateScreen, LeaveAlternateScreen},
};
use std::{
    env,
    ffi::OsString,
    io::{self, BufWriter, IsTerminal, Write},
    path::PathBuf,
    process::ExitCode,
    time::{Duration, Instant},
};
use termcade::catalog::{Catalog, directories};

const HELP: &str = "Termcade • terminal arcade with Lua cartridges

  termcade                       Open the cartridge library
  termcade --game ID             Play a cartridge directly
  termcade --plugins PATH        Also scan PATH (repeatable)
  termcade --web                 Enable local browser play without prompting
  termcade --no-web              Use only the terminal without prompting
  termcade --list                List games and report rejected cartridges
  termcade --help                Show this help

Library: Up/Down, Enter, F5 rescan, I issues, Q quit
In game: ? controls, P pause, R restart, Esc library, Ctrl+C quit
When browser play is enabled: F2 displays the clickable local link, O opens it there";

#[derive(Default, Clone, Copy, PartialEq, Eq)]
enum BrowserMode {
    #[default]
    Ask,
    Enabled,
    Disabled,
}

#[derive(Default)]
struct Options {
    help: bool,
    list: bool,
    game: Option<String>,
    extra: Vec<PathBuf>,
    browser: BrowserMode,
}
fn options(args: impl IntoIterator<Item = OsString>) -> Result<Options, String> {
    let mut opt = Options::default();
    let mut args = args.into_iter();
    while let Some(arg) = args.next() {
        match arg.to_str() {
            Some("-h" | "--help") => opt.help = true,
            Some("-l" | "--list") => opt.list = true,
            Some("--web" | "--no-web") => {
                let mode = if arg == "--web" {
                    BrowserMode::Enabled
                } else {
                    BrowserMode::Disabled
                };
                if opt.browser != BrowserMode::Ask && opt.browser != mode {
                    return Err("choose either --web or --no-web, not both".into());
                }
                opt.browser = mode;
            }
            Some("--game") => {
                opt.game = Some(
                    args.next()
                        .and_then(|v| v.into_string().ok())
                        .filter(|v| !v.is_empty() && !v.starts_with('-'))
                        .ok_or("--game needs a cartridge ID")?,
                );
            }
            Some("-p" | "--plugins") => opt.extra.push(PathBuf::from(
                args.next()
                    .filter(|v| !v.is_empty())
                    .ok_or("--plugins needs a directory")?,
            )),
            _ => {
                return Err(format!(
                    "unknown option '{}'; use --help",
                    arg.to_string_lossy()
                ));
            }
        }
    }
    Ok(opt)
}
struct Terminal;
impl Terminal {
    fn enter() -> io::Result<Self> {
        terminal::enable_raw_mode()?;
        let guard = Self;
        execute!(io::stdout(), EnterAlternateScreen, Hide)?;
        Ok(guard)
    }
}
impl Drop for Terminal {
    fn drop(&mut self) {
        let _ = execute!(io::stdout(), ResetColor, Show, LeaveAlternateScreen);
        let _ = terminal::disable_raw_mode();
    }
}
fn browser_consent(signals: &shutdown::Shutdown) -> io::Result<Option<bool>> {
    struct Prompt;
    impl Drop for Prompt {
        fn drop(&mut self) {
            let _ = terminal::disable_raw_mode();
        }
    }
    terminal::enable_raw_mode()?;
    let _prompt = Prompt;
    let mut out = io::stdout().lock();
    write!(out, "Start browser view? [y/N] ")?;
    out.flush()?;
    let decision = loop {
        if signals.requested() {
            break None;
        }
        if !event::poll(Duration::from_millis(100))? {
            continue;
        }
        if let Event::Key(key) = event::read()?
            && key.kind == KeyEventKind::Press
        {
            if quit_key(key) {
                break None;
            }
            if !(key.modifiers - KeyModifiers::SHIFT).is_empty() {
                continue;
            }
            match key.code {
                KeyCode::Enter | KeyCode::Esc | KeyCode::Char('n' | 'N') => break Some(false),
                KeyCode::Char('y' | 'Y') => break Some(true),
                _ => {}
            }
        }
    };
    write!(out, "\r\n")?;
    out.flush()?;
    Ok(decision)
}

fn quit_key(key: KeyEvent) -> bool {
    key.code == KeyCode::Char('c') && key.modifiers.contains(KeyModifiers::CONTROL)
}

const BROWSER_SIZE: (u16, u16) = (128, 40);

fn browser_key(input: &str) -> Option<KeyEvent> {
    let code = match input {
        "left" => KeyCode::Left,
        "right" => KeyCode::Right,
        "up" => KeyCode::Up,
        "down" => KeyCode::Down,
        "enter" => KeyCode::Enter,
        "esc" => KeyCode::Esc,
        "space" => KeyCode::Char(' '),
        "home" => KeyCode::Home,
        "end" => KeyCode::End,
        "pageup" => KeyCode::PageUp,
        "pagedown" => KeyCode::PageDown,
        "f5" => KeyCode::F(5),
        _ => match input.as_bytes() {
            [k @ b'!'..=b'~'] => KeyCode::Char(char::from(k.to_ascii_lowercase())),
            _ => return None,
        },
    };
    Some(KeyEvent::new(code, KeyModifiers::NONE))
}

fn show_startup_link(link: &LocalLink) -> io::Result<()> {
    let mut out = io::stdout().lock();
    write!(out, "Browser view: ")?;
    screen::write_terminal_link(&mut out, link, link.as_str())?;
    writeln!(out)?;
    writeln!(
        out,
        "Click the local link, or press O on the link screen. F2 shows it again."
    )?;
    out.flush()
}

fn tui(mut app: App, mode: BrowserMode) -> io::Result<()> {
    if !io::stdin().is_terminal() || !io::stdout().is_terminal() {
        return Err(io::Error::other(
            "interactive mode needs a terminal; try --list or --help",
        ));
    }
    let signals = shutdown::Shutdown::arm()?;
    let enabled = match mode {
        BrowserMode::Enabled => true,
        BrowserMode::Disabled => false,
        BrowserMode::Ask => match browser_consent(&signals)? {
            Some(enabled) => enabled,
            None => return Ok(()),
        },
    };
    let browser = if enabled {
        match web::Web::start() {
            Ok(service) => {
                show_startup_link(service.link())?;
                Some(service)
            }
            Err(err) => {
                eprintln!("Browser view unavailable: {err}. Continuing in the terminal.");
                None
            }
        }
    } else {
        None
    };
    let mut link_open = browser.is_some();
    let mut launcher = Launcher::default();
    let _guard = Terminal::enter()?;
    let mut output = BufWriter::new(io::stdout());
    let mut old = None;
    let mut old_browser = None;
    let mut last_browser = None;
    let period = Duration::from_millis(33);
    let mut last = Instant::now();
    while !signals.requested() {
        launcher.poll();
        if let Some(service) = &browser {
            // A remote client cannot monopolize this loop or delay terminal keys.
            for key in (0..16).map_while(|_| service.try_key()) {
                if let Some(key) = browser_key(&key) {
                    app.key(key, BROWSER_SIZE);
                }
                if app.quitting {
                    break;
                }
            }
        }
        if app.quitting {
            break;
        }
        let connected = browser.as_ref().is_some_and(web::Web::has_watchers);
        if let Some(service) = &browser
            && connected
            && last_browser.is_none_or(|t: Instant| t.elapsed() >= Duration::from_millis(16))
        {
            last_browser = Some(Instant::now());
            let screen = view::render(&app, BROWSER_SIZE, false);
            if old_browser.as_ref() != Some(&screen) {
                service.publish(screen.web_json());
                old_browser = Some(screen);
            }
        }
        let size = terminal::size()?;
        let screen = if let Some(service) = &browser
            && link_open
        {
            view::browser_link(size, service.link(), connected, launcher.notice())
        } else {
            view::render(&app, size, connected)
        };
        screen.paint(&mut output, old.as_ref())?;
        old = Some(screen);
        if event::poll(period.saturating_sub(last.elapsed()))? {
            for _ in 0..32 {
                if let Event::Key(k) = event::read()?
                    && k.kind != KeyEventKind::Release
                {
                    if browser.is_some() && k.code == KeyCode::F(2) && k.modifiers.is_empty() {
                        if k.kind == KeyEventKind::Press {
                            link_open = !link_open;
                        }
                    } else if !link_open || quit_key(k) {
                        app.key(k, terminal::size()?);
                    } else if matches!(k.code, KeyCode::Esc | KeyCode::Enter) {
                        link_open = false;
                    } else if k.kind == KeyEventKind::Press
                        && matches!(k.code, KeyCode::Char('o' | 'O'))
                        && (k.modifiers - KeyModifiers::SHIFT).is_empty()
                        && let Some(service) = &browser
                    {
                        launcher.request(service.link());
                    }
                }
                if app.quitting || !event::poll(Duration::ZERO)? {
                    break;
                }
            }
        }
        if app.quitting {
            break;
        }
        if last.elapsed() >= period {
            let now = Instant::now();
            let dt = (now - last).as_secs_f64().min(0.1);
            last = now;
            if connected {
                app.tick(dt, BROWSER_SIZE);
            } else if !link_open {
                app.tick(dt, terminal::size()?);
            }
        }
    }
    output.flush()
}
fn run() -> Result<(), String> {
    let opt = options(env::args_os().skip(1))?;
    if opt.help {
        println!("{HELP}");
        return Ok(());
    }
    let catalog = Catalog::discover(&directories(&opt.extra));
    if opt.list {
        for c in &catalog.games {
            println!("{}\t{}", c.info.id, screen::clean(&c.info.title, 80));
        }
        for issue in &catalog.issues {
            eprintln!("Skipped: {}", screen::clean(issue, 512));
        }
        return Ok(());
    }
    let mut app = App::new(catalog, opt.extra);
    if let Some(id) = opt.game {
        app.selected = app
            .catalog
            .games
            .iter()
            .position(|c| c.info.id == id)
            .ok_or_else(|| format!("no cartridge '{id}'; see --list"))?;
        app.play();
    }
    tui(app, opt.browser).map_err(|e| e.to_string())
}
fn main() -> ExitCode {
    match run() {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("termcade: {}", screen::clean(&e, 512));
            ExitCode::FAILURE
        }
    }
}
