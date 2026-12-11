mod app;
mod chess_art;
mod help;
mod screen;
mod shutdown;
mod view;
use app::App;
use crossterm::{
    cursor::{Hide, Show},
    event::{self, Event},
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
  termcade --list                List games and report rejected cartridges
  termcade --help                Show this help

Library: Up/Down, Enter, F5 rescan, I issues, Q quit
In game: ? controls, P pause, R restart, Esc library, Ctrl+C quit";

#[derive(Default)]
struct Options {
    help: bool,
    list: bool,
    game: Option<String>,
    extra: Vec<PathBuf>,
}
fn options(args: impl IntoIterator<Item = OsString>) -> Result<Options, String> {
    let mut opt = Options::default();
    let mut args = args.into_iter();
    while let Some(arg) = args.next() {
        match arg.to_str() {
            Some("-h" | "--help") => opt.help = true,
            Some("-l" | "--list") => opt.list = true,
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
fn tui(mut app: App) -> io::Result<()> {
    if !io::stdin().is_terminal() || !io::stdout().is_terminal() {
        return Err(io::Error::other(
            "interactive mode needs a terminal; try --list or --help",
        ));
    }
    let signals = shutdown::Shutdown::arm()?;
    let _guard = Terminal::enter()?;
    let mut output = BufWriter::new(io::stdout());
    let mut old = None;
    let period = Duration::from_millis(33);
    let mut last = Instant::now();
    while !signals.requested() {
        let size = terminal::size()?;
        let screen = view::render(&app, size);
        screen.paint(&mut output, old.as_ref())?;
        old = Some(screen);
        if event::poll(period.saturating_sub(last.elapsed()))? {
            for _ in 0..32 {
                if let Event::Key(k) = event::read()? {
                    app.key(k, terminal::size()?);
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
            app.tick(dt, terminal::size()?);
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
    tui(app).map_err(|e| e.to_string())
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
