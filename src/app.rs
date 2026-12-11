use crossterm::event::{KeyCode, KeyEvent, KeyEventKind, KeyModifiers};
use std::path::PathBuf;
use termcade::{
    catalog::{Catalog, directories},
    engine::{ChessStyle, Frame, Game},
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
    pub help_scroll: Option<usize>,
}
pub struct App {
    pub catalog: Catalog,
    pub selected: usize,
    pub page: Page,
    pub quitting: bool,
    pub notice: String,
    extra: Vec<PathBuf>,
    // Process-local only. The board may preview a different theme in its picker.
    chess_style: Option<ChessStyle>,
}

fn remember_applied(remembered: &mut Option<ChessStyle>, frame: &Frame) {
    if let Some(style) = frame.chess_style {
        *remembered = Some(style.applied);
    }
}

impl App {
    pub fn new(catalog: Catalog, extra: Vec<PathBuf>) -> Self {
        Self {
            catalog,
            extra,
            chess_style: None,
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
            let game = cart.start_with_chess_style(self.chess_style)?;
            let frame = game.frame()?;
            Ok::<_, mlua::Error>(Session {
                game,
                frame,
                paused: false,
                help_scroll: None,
            })
        };
        self.page = match start() {
            Ok(play) => {
                remember_applied(&mut self.chess_style, &play.frame);
                Page::Play(Box::new(play))
            }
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
            Page::Play(s) => {
                if s.handle_help(k, size) {
                    return;
                }
                match k.code {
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
                            Ok(f) => {
                                remember_applied(&mut self.chess_style, &f);
                                s.frame = f;
                            }
                            Err(e) => self.page = Page::Failed(e.to_string()),
                        }
                    }
                    _ => {}
                }
            }
        }
    }
    pub fn tick(&mut self, dt: f64, size: (u16, u16)) {
        if let Page::Play(s) = &mut self.page
            && !s.paused
            && !s.frame.finished
            && s.help_scroll.is_none()
            && s.fits(size)
        {
            match s.game.tick(dt).and_then(|()| s.game.frame()) {
                Ok(f) => {
                    remember_applied(&mut self.chess_style, &f);
                    s.frame = f;
                }
                Err(e) => self.page = Page::Failed(e.to_string()),
            }
        }
    }
}
pub struct BoardView<'a> {
    pub width: usize,
    pub height: usize,
    pub rows: &'a [Vec<u8>],
    pub first_column: usize,
    pub first_row: usize,
    pub cropped: bool,
}

impl Session {
    fn handle_help(&mut self, key: KeyEvent, size: (u16, u16)) -> bool {
        if key.code == KeyCode::Char('?') && (key.modifiers - KeyModifiers::SHIFT).is_empty() {
            if key.kind == KeyEventKind::Press {
                self.help_scroll = self.help_scroll.is_none().then_some(0);
            }
            return true;
        }
        let Some(scroll) = &mut self.help_scroll else {
            return false;
        };
        if key.code == KeyCode::Esc {
            self.help_scroll = None;
            return true;
        }
        let limit = crate::help::max_scroll(size, &self.game.info.controls);
        let current = (*scroll).min(limit);
        let page = usize::from(size.1).saturating_sub(4).max(1);
        match key.code {
            KeyCode::Up | KeyCode::Char('k') => *scroll = current.saturating_sub(1),
            KeyCode::Down | KeyCode::Char('j') => *scroll = (current + 1).min(limit),
            KeyCode::PageUp => *scroll = current.saturating_sub(page),
            KeyCode::PageDown => *scroll = (current + page).min(limit),
            KeyCode::Home => *scroll = 0,
            KeyCode::End => *scroll = limit,
            _ => {}
        }
        true
    }

    pub fn minimum(&self) -> (usize, usize) {
        if self.frame.playfield.is_some() {
            // The logical minefield pans when needed; even the largest one
            // can be played in the same 6×6 viewport as the smallest one.
            (2 * 6 + 3, 6 + 4)
        } else {
            (2 * self.game.info.width + 3, self.game.info.height + 4)
        }
    }

    pub fn board_view(&self, size: (u16, u16)) -> Option<BoardView<'_>> {
        if !self.fits(size) {
            return None;
        }
        if let Some(field) = &self.frame.playfield {
            let width = field.width.min((usize::from(size.0) - 3) / 2);
            let height = field.height.min(usize::from(size.1) - 4);
            let first_column = field
                .focus_x
                .saturating_sub(width / 2)
                .min(field.width - width);
            let first_row = field
                .focus_y
                .saturating_sub(height / 2)
                .min(field.height - height);
            Some(BoardView {
                width,
                height,
                rows: &field.rows,
                first_column,
                first_row,
                cropped: width != field.width || height != field.height,
            })
        } else {
            Some(BoardView {
                width: self.game.info.width,
                height: self.game.info.height,
                rows: &self.frame.rows,
                first_column: 0,
                first_row: 0,
                cropped: false,
            })
        }
    }
    pub fn fits(&self, size: (u16, u16)) -> bool {
        let (w, h) = self.minimum();
        usize::from(size.0) >= w && usize::from(size.1) >= h
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use termcade::engine::ChessStyleFrame;

    fn new_game(id: &str) -> App {
        let dir = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("games");
        let catalog = Catalog::discover(&[dir]);
        let mut app = App::new(catalog, vec![]);
        app.selected = app
            .catalog
            .games
            .iter()
            .position(|cart| cart.info.id == id)
            .unwrap();
        app.play();
        app
    }
    fn new_chess() -> App {
        new_game("chess")
    }
    fn session(app: &App) -> &Session {
        match &app.page {
            Page::Play(session) => session,
            _ => panic!("expected to be inside a game"),
        }
    }

    fn action(app: &mut App, code: KeyCode) {
        app.key(KeyEvent::new(code, KeyModifiers::NONE), (80, 24));
    }

    fn style(app: &App) -> ChessStyleFrame {
        session(app).frame.chess_style.unwrap()
    }

    fn pick(app: &mut App) {
        action(app, KeyCode::Left);
        action(app, KeyCode::Enter);
    }

    #[test]
    fn help_blocks_ticks_and_keys_without_restarting_the_game() {
        let mut app = new_game("prism-break");
        action(&mut app, KeyCode::Char(' '));
        let flight = &session(&app).frame;
        assert!(!flight.status.contains("Space: serve"));
        let (rows, status) = (flight.rows.clone(), flight.status.clone());
        app.key(
            KeyEvent::new(KeyCode::Char('?'), KeyModifiers::SHIFT),
            (80, 24),
        );
        assert_eq!(session(&app).help_scroll, Some(0));
        for key in [KeyCode::Left, KeyCode::Char('r'), KeyCode::Char('p')] {
            action(&mut app, key);
        }
        app.key(
            KeyEvent::new_with_kind(
                KeyCode::Char('?'),
                KeyModifiers::SHIFT,
                KeyEventKind::Repeat,
            ),
            (80, 24),
        );
        for _ in 0..20 {
            app.tick(0.1, (80, 24));
        }
        assert_eq!(session(&app).help_scroll, Some(0));
        assert_eq!(session(&app).frame.rows, rows);
        assert_eq!(session(&app).frame.status, status);
        assert!(!session(&app).paused);
        action(&mut app, KeyCode::Esc);
        assert!(session(&app).help_scroll.is_none());
        app.tick(0.1, (80, 24));
        app.tick(0.1, (80, 24));
        assert_ne!(session(&app).frame.rows, rows);
    }

    #[test]
    fn help_preserves_manual_pause_and_is_scrollable_while_board_is_held() {
        let mut app = new_chess();
        action(&mut app, KeyCode::Char('p'));
        action(&mut app, KeyCode::Char('?'));
        let size = (15, 10);
        app.key(KeyEvent::new(KeyCode::End, KeyModifiers::NONE), size);
        assert!(session(&app).help_scroll.is_some_and(|scroll| scroll > 0));
        app.key(KeyEvent::new(KeyCode::Home, KeyModifiers::NONE), size);
        assert_eq!(session(&app).help_scroll, Some(0));
        action(&mut app, KeyCode::Char('p'));
        action(&mut app, KeyCode::Char('?'));
        assert!(session(&app).help_scroll.is_none());
        assert!(session(&app).paused);
        action(&mut app, KeyCode::Esc);
        assert!(matches!(&app.page, Page::Library));
    }

    #[test]
    fn chess_remembers_only_applied_style_until_program_exit() {
        let mut app = new_chess();
        assert_eq!(style(&app).visible(), ChessStyle::D);
        pick(&mut app);
        action(&mut app, KeyCode::Right);
        assert_eq!(style(&app).visible(), ChessStyle::E);
        assert_eq!(style(&app).applied, ChessStyle::D);
        // R at a temporary preview restores the prior choice.
        action(&mut app, KeyCode::Char('r'));
        assert_eq!(style(&app).visible(), ChessStyle::D);
        assert_eq!(style(&app).preview, None);
        pick(&mut app);
        action(&mut app, KeyCode::Char('l'));
        action(&mut app, KeyCode::Char('l'));
        action(&mut app, KeyCode::Enter);
        assert_eq!(style(&app).applied, ChessStyle::F);
        action(&mut app, KeyCode::Esc);
        assert!(matches!(app.page, Page::Library));
        action(&mut app, KeyCode::Enter);
        assert_eq!(style(&app).visible(), ChessStyle::F);
        pick(&mut app);
        action(&mut app, KeyCode::Char('l'));
        assert_eq!(style(&app).visible(), ChessStyle::A);
        action(&mut app, KeyCode::Char('b'));
        assert_eq!(style(&app).visible(), ChessStyle::F);
        assert_eq!(style(&new_chess()).visible(), ChessStyle::D);
    }
}
