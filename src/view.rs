use crate::{
    app::{App, Page, Session},
    screen::{Screen, clean},
};
use termcade::engine::Ink::*;

fn cols(text: &str) -> usize {
    text.chars().count()
}
fn label(s: &mut Screen, x: usize, y: usize, s1: &str, s2: &str) {
    s.text(x, y, s1, Cyan);
    s.text(x + cols(s1), y, s2, Paper);
}
fn header(s: &mut Screen, title: &str) {
    label(s, 1, 0, "TERMCADE", "  /  TERMINAL ARCADE");
    s.rule(1, 1, s.w.saturating_sub(2), Muted);
    s.text(2, 3, title, Amber);
}
pub fn render(app: &App, size: (u16, u16)) -> Screen {
    let mut s = Screen::new(size.0, size.1);
    if s.w < 16 || s.h < 7 || (matches!(app.page, Page::Library) && s.h < 9) {
        s.text(0, 0, "TERMCADE", Cyan);
        s.text(0, 1, "Enlarge terminal", Amber);
        return s;
    }
    match &app.page {
        Page::Library => library(&mut s, app),
        Page::Play(session) => game(&mut s, session, size),
        Page::Issues(index) => {
            header(&mut s, "CARTRIDGE DIAGNOSTICS");
            if let Some(issue) = app.catalog.issues.get(*index) {
                s.text(
                    2,
                    5,
                    &format!("Skipped {} of {}", index + 1, app.catalog.issues.len()),
                    Red,
                );
                s.wrap(
                    2,
                    7,
                    s.w.saturating_sub(4),
                    s.h.saturating_sub(2),
                    issue,
                    Paper,
                );
            } else {
                s.text(2, 6, "No issues found.", Green);
            }
            s.text(1, s.h - 1, "Up/Down: previous/next  |  Esc: library", Muted);
        }
        Page::Failed(err) => {
            header(&mut s, "CARTRIDGE ERROR");
            s.text(
                2,
                5,
                "The game stopped. Other cartridges are still available.",
                Red,
            );
            s.wrap(
                2,
                7,
                s.w.saturating_sub(4),
                s.h.saturating_sub(2),
                err,
                Paper,
            );
            s.text(1, s.h - 1, "Esc: library  |  R: try again", Amber);
        }
    }
    s
}
fn library(s: &mut Screen, app: &App) {
    header(s, "CARTRIDGE LIBRARY");
    let list = &app.catalog.games;
    let ready = format!("{:02} READY", list.len());
    if s.w > 40 {
        s.text(s.w.saturating_sub(ready.len() + 2), 3, &ready, Green);
    }
    let bottom = s.h.saturating_sub(3);
    if list.is_empty() {
        s.wrap(
            2,
            5,
            s.w.saturating_sub(4),
            bottom,
            "No cartridges found. Add a .lua file to a plugin directory, then press F5.",
            Paper,
        );
    } else if bottom > 5 {
        let split = s.w >= 67;
        let available = bottom - 5;
        let count = if split {
            available
        } else {
            available.saturating_sub(3).max(1)
        };
        let first = app.selected.saturating_sub(count - 1);
        for (row, (_, cart)) in list.iter().enumerate().skip(first).take(count).enumerate() {
            let n = first + row;
            let hot = n == app.selected;
            let y = 5 + row;
            let prefix = if hot { ">" } else { " " };
            s.text(
                2,
                y,
                &format!("{prefix} {:02}", n + 1),
                if hot { Cyan } else { Muted },
            );
            s.text_in(
                8,
                y,
                &cart.info.title,
                if hot { Amber } else { Paper },
                if split { 23 } else { s.w.saturating_sub(9) },
            );
        }
        let info = &list[app.selected].info;
        if split {
            let x = 35;
            let w = s.w.saturating_sub(x + 2);
            for yy in 5..bottom {
                s.text(32, yy, "│", Muted);
            }
            s.text(x, 5, "NOW SELECTED", Cyan);
            s.text_in(x, 7, &info.title, Amber, w);
            let after = s.wrap(x, 9, w, bottom, &info.summary, Paper);
            if after + 1 < bottom {
                s.text(x, after + 1, "CONTROLS", Cyan);
                s.wrap(x, after + 2, w, bottom, &info.controls, Muted);
            }
        } else if available >= 4 {
            s.wrap(
                2,
                5 + count + 1,
                s.w.saturating_sub(4),
                bottom,
                &info.controls,
                Muted,
            );
        }
    }
    if s.h >= 8 {
        s.rule(1, bottom, s.w.saturating_sub(2), Muted);
        let note = if !app.notice.is_empty() {
            app.notice.clone()
        } else if !app.catalog.issues.is_empty() {
            format!(
                "{} skipped  |  I: inspect diagnostics",
                app.catalog.issues.len()
            )
        } else {
            "Runtime-loaded Lua cartridges".into()
        };
        s.text(
            1,
            bottom + 1,
            &note,
            if app.catalog.issues.is_empty() {
                Muted
            } else {
                Amber
            },
        );
    }
    s.text(
        1,
        s.h - 1,
        "↑/↓ choose   Enter play   F5 rescan   I issues   Q quit",
        Paper,
    );
}
fn game(s: &mut Screen, session: &Session, size: (u16, u16)) {
    let info = &session.game.info;
    let frame = &session.frame;
    if !session.fits(size) {
        header(s, &info.title);
        let (w, h) = session.minimum();
        s.wrap(
            1,
            5,
            s.w.saturating_sub(2),
            s.h.saturating_sub(1),
            &format!(
                "Resize to at least {w} x {h} to play. Game held while the terminal is too small."
            ),
            Amber,
        );
        s.text(1, s.h - 1, "Esc: library", Muted);
        return;
    }
    let bw = info.width * 2;
    let bh = info.height;
    let side = s.w >= bw + 29;
    let total = if side { (bw + 2 + 34).min(s.w) } else { bw + 2 };
    let x = (s.w - total) / 2;
    let y = (s.h - (bh + 4)) / 2;
    s.text(x, y, &info.title, Cyan);
    let controls = "P pause  R restart  Esc library";
    if !side && cols(&info.title) + cols(controls) + 2 <= s.w.saturating_sub(x) {
        s.text(x + cols(&info.title) + 2, y, controls, Muted);
    }
    let mode = if frame.finished {
        "FINISHED"
    } else if session.paused {
        "PAUSED"
    } else {
        ""
    };
    s.text(x, y + 1, "┌", Muted);
    s.rule(x + 1, y + 1, bw, Muted);
    s.text(x + bw + 1, y + 1, "┐", Muted);
    for (j, row) in frame.rows.iter().enumerate() {
        let yy = y + 2 + j;
        s.text(x, yy, "│", Muted);
        s.text(x + bw + 1, yy, "│", Muted);
        for (i, c) in row.iter().copied().enumerate() {
            if c == b' ' {
                continue;
            }
            if let Some(tile) = info.tiles.get(&c) {
                s.text(
                    x + 1 + i * 2,
                    yy,
                    std::str::from_utf8(&tile.glyph).unwrap_or("? "),
                    tile.ink,
                );
            } else {
                s.text(x + 1 + i * 2, yy, &char::from(c).to_string(), Paper);
            }
        }
    }
    s.text(x, y + bh + 2, "└", Muted);
    s.rule(x + 1, y + bh + 2, bw, Muted);
    s.text(x + bw + 1, y + bh + 2, "┘", Muted);
    if !mode.is_empty() {
        let overlay = format!(" {mode} ");
        let offset = bw.saturating_sub(cols(&overlay)) / 2;
        s.text_in(x + 1 + offset, y + 2 + bh / 2, &overlay, Amber, bw);
    }
    // Status uses the whole available width when no sidebar fits.
    if side {
        let sx = x + bw + 4;
        let sw = s.w.saturating_sub(sx + 1);
        let mut sy = y + 2;
        for (heading, value, ink) in [
            ("STATUS", frame.status.as_str(), Green),
            ("CONTROLS", info.controls.as_str(), Paper),
            (
                "ARCADE",
                "P: pause / resume   R: restart   Esc: library",
                Muted,
            ),
        ] {
            if sy + 1 >= s.h {
                break;
            }
            s.text(sx, sy, heading, Cyan);
            sy = s.wrap(sx, sy + 1, sw, s.h, value, ink) + 1;
        }
        if !mode.is_empty() {
            s.text(x, y + bh + 3, mode, Amber);
        }
    } else {
        // At default 80x24 this renders the entire score line even for a wide board.
        s.text(0, y + bh + 3, &clean(&frame.status, 220), Green);
    }
}
