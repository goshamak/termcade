use crossterm::event::{KeyCode, KeyEvent, KeyEventKind, KeyModifiers};
use std::path::PathBuf;
use termcade::{
    catalog::{Catalog, directories},
    engine::{Frame, Game},
};

pub enum Page {
    Library,
    Play(Box<Session>),
    Issues(usize),
    Failed(String),
}
pub struct Session {
    pub game: Game,
    pub frame: Frame,
    pub paused: bool,
}
pub struct App {
    pub catalog: Catalog,
    pub selected: usize,
    pub page: Page,
    pub quitting: bool,
    pub notice: String,
    extra: Vec<PathBuf>,
}
impl App {
    pub fn new(catalog: Catalog, extra: Vec<PathBuf>) -> Self {
        Self {
            catalog,
            extra,
            selected: 0,
            page: Page::Library,
            quitting: false,
            notice: String::new(),
        }
    }
    pub fn play(&mut self) {
        let Some(cart) = self.catalog.games.get(self.selected) else {
            return;
        };
        let start = || {
            let game = cart.start()?;
            let frame = game.frame()?;
            Ok::<_, mlua::Error>(Session {
                game,
                frame,
                paused: false,
            })
        };
        self.page = match start() {
            Ok(play) => Page::Play(Box::new(play)),
            Err(e) => Page::Failed(e.to_string()),
        };
    }
    fn reload(&mut self) {
        let old_id = self
            .catalog
            .games
            .get(self.selected)
            .map(|c| c.info.id.clone());
        self.catalog = Catalog::discover(&directories(&self.extra));
        self.selected = old_id
            .and_then(|id| self.catalog.games.iter().position(|g| g.info.id == id))
            .unwrap_or(0);
        self.notice = format!(
            "Rescanned: {} ready, {} skipped",
            self.catalog.games.len(),
            self.catalog.issues.len()
        );
    }
    pub fn key(&mut self, k: KeyEvent, size: (u16, u16)) {
        if k.kind == KeyEventKind::Release {
            return;
        }
        if k.modifiers.contains(KeyModifiers::CONTROL) && k.code == KeyCode::Char('c') {
            self.quitting = true;
            return;
        }
        match &mut self.page {
            Page::Library => {
                let len = self.catalog.games.len();
                match k.code {
                    KeyCode::Esc | KeyCode::Char('q') => self.quitting = true,
                    KeyCode::Up | KeyCode::Char('k') if len > 0 => {
                        self.selected = (self.selected + len - 1) % len
                    }
                    KeyCode::Down | KeyCode::Char('j') if len > 0 => {
                        self.selected = (self.selected + 1) % len
                    }
                    KeyCode::Home if len > 0 => self.selected = 0,
                    KeyCode::End if len > 0 => self.selected = len - 1,
                    KeyCode::Enter => self.play(),
                    KeyCode::F(5) | KeyCode::Char('r') => self.reload(),
                    KeyCode::Char('i') => self.page = Page::Issues(0),
                    _ => {}
                }
            }
            Page::Issues(index) => {
                let max = self.catalog.issues.len().saturating_sub(1);
                match k.code {
                    KeyCode::Esc | KeyCode::Enter | KeyCode::Char('i') => self.page = Page::Library,
                    KeyCode::Down | KeyCode::Char('j') => *index = (*index + 1).min(max),
                    KeyCode::Up | KeyCode::Char('k') => *index = index.saturating_sub(1),
                    _ => {}
                }
            }
            Page::Failed(_) => match k.code {
                KeyCode::Esc | KeyCode::Enter => self.page = Page::Library,
                KeyCode::Char('r') => self.play(),
                _ => {}
            },
            Page::Play(s) => match k.code {
                KeyCode::Esc => self.page = Page::Library,
                KeyCode::Char('r') => self.play(),
                KeyCode::Char('p') if !s.frame.finished && k.kind != KeyEventKind::Repeat => {
                    s.paused = !s.paused
                }
                _ if !s.paused && !s.frame.finished && s.fits(size) => {
                    let name = match k.code {
                        KeyCode::Left => "left".into(),
                        KeyCode::Right => "right".into(),
                        KeyCode::Up => "up".into(),
                        KeyCode::Down => "down".into(),
                        KeyCode::Char(' ') => "space".into(),
                        KeyCode::Enter => "enter".into(),
                        KeyCode::Char(c) if c.is_ascii_graphic() && k.modifiers.is_empty() => {
                            c.to_ascii_lowercase().to_string()
                        }
                        _ => return,
                    };
                    match s.game.key(&name).and_then(|()| s.game.frame()) {
                        Ok(f) => s.frame = f,
                        Err(e) => self.page = Page::Failed(e.to_string()),
                    }
                }
                _ => {}
            },
        }
    }
    pub fn tick(&mut self, dt: f64, size: (u16, u16)) {
        if let Page::Play(s) = &mut self.page
            && !s.paused
            && !s.frame.finished
            && s.fits(size)
        {
            match s.game.tick(dt).and_then(|()| s.game.frame()) {
                Ok(f) => s.frame = f,
                Err(e) => self.page = Page::Failed(e.to_string()),
            }
        }
    }
}
impl Session {
    pub fn minimum(&self) -> (usize, usize) {
        (2 * self.game.info.width + 3, self.game.info.height + 4)
    }
    pub fn fits(&self, size: (u16, u16)) -> bool {
        let (w, h) = self.minimum();
        usize::from(size.0) >= w && usize::from(size.1) >= h
    }
}
