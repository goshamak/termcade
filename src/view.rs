use crate::{
    app::{App, Page, Session},
    browser_link::LocalLink,
    screen::{Screen, clean},
};
use crossterm::style::Colored;
use termcade::engine::{Ink::*, TileBackground};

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
const HELP_HINT: &str = "? help";
fn help_hint(s: &mut Screen) {
    if let Some(y) = s.h.checked_sub(1) {
        s.text(s.w.saturating_sub(HELP_HINT.len()), y, HELP_HINT, Muted);
    }
}
fn footer_caption_width(s: &Screen) -> usize {
    s.w.saturating_sub(HELP_HINT.len() + 1)
}
fn game_caption(s: &mut Screen, x: usize, y: usize, caption: &str) {
    let right = if y + 1 == s.h {
        footer_caption_width(s)
    } else {
        s.w
    };
    s.text_in(x, y, caption, Cyan, right.saturating_sub(x));
}
pub fn browser_link(
    size: (u16, u16),
    link: &LocalLink,
    connected: bool,
    notice: Option<&str>,
) -> Screen {
    let mut s = Screen::new(size.0, size.1);
    if s.h == 0 {
        return s;
    }
    let x = usize::from(s.w >= 76) * 2;
    let width = s.w.saturating_sub(2 * x);
    let bottom = s.h.saturating_sub(1);
    let title = if s.h == 2 {
        "O: open browser"
    } else {
        "Browser view"
    };
    if s.h > 1 {
        s.text(x, 0, title, Cyan);
    }
    if s.h >= 5 {
        s.rule(x, 1, width, Muted);
    }
    let first = match s.h {
        1 => 0,
        2..=4 => 1,
        5..=7 => 2,
        _ => 3,
    };
    let visible = if link.as_str().len() <= width {
        link.as_str()
    } else if width >= 15 {
        "Open in browser"
    } else if width >= 9 {
        "Open link"
    } else {
        "Open"
    };
    s.hyperlink(x, first, visible, link);
    let after = first + 1;
    if after < bottom {
        s.wrap(
            x,
            after + usize::from(after + 1 < bottom),
            width,
            bottom,
            notice.unwrap_or(if connected {
                "Browser connected. Game stays live."
            } else {
                "Click the private link on this computer. Use O if your terminal doesn't open links."
            }),
            Paper,
        );
    }
    if s.h > 2 {
        let full = "O: open browser   Enter / Esc: return   F2: show link";
        let footer = if width >= full.len() {
            full
        } else if width >= 29 {
            "O: open browser   Esc: return"
        } else {
            "O: open   Esc: back"
        };
        s.text(x, bottom, footer, Amber);
    }
    s
}

pub fn render(app: &App, size: (u16, u16), browser_playing: bool) -> Screen {
    let mut s = Screen::new(size.0, size.1);
    if let Page::Play(session) = &app.page
        && let Some(scroll) = session.help_scroll
    {
        let info = &session.game.info;
        crate::help::render(&mut s, &info.title, &info.controls, scroll);
        return s;
    }
    let fits_playfield = matches!(&app.page, Page::Play(session)
        if session.frame.playfield.is_some() && session.fits(size));
    if (s.w < 16 && !fits_playfield) || s.h < 7 || (matches!(app.page, Page::Library) && s.h < 9) {
        s.text(0, 0, "TERMCADE", Cyan);
        s.text(0, 1, "Enlarge terminal", Amber);
        if matches!(app.page, Page::Play(_)) {
            help_hint(&mut s);
        }
        return s;
    }
    match &app.page {
        Page::Library => library(&mut s, app),
        Page::Play(session) => {
            game(&mut s, session, size, browser_playing);
            help_hint(&mut s);
        }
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
fn game(s: &mut Screen, session: &Session, size: (u16, u16), browser_playing: bool) {
    let info = &session.game.info;
    let frame = &session.frame;
    let Some(board) = session.board_view(size) else {
        header(s, &info.title);
        let (w, h) = session.minimum();
        let detail = if browser_playing {
            "The shared game stays active in the browser."
        } else {
            "Game held while the terminal is too small."
        };
        s.wrap(
            1,
            5,
            s.w.saturating_sub(2),
            s.h.saturating_sub(1),
            &format!("Resize to at least {w} x {h} to play here. {detail}"),
            Amber,
        );
        return;
    };
    // Eight ranks, five lines of border/header and a two-line footer need
    // at least 15 rows. At 14 the general compact board still fits.
    if info.uses_chess_board() && s.h >= 15 {
        chess(s, session);
        return;
    }
    let bw = board.width * 2;
    let bh = board.height;
    let side = s.w >= bw + 29;
    let total = if side { (bw + 2 + 34).min(s.w) } else { bw + 2 };
    let x = (s.w - total) / 2;
    let y = (s.h - (bh + 4)) / 2;
    // At the minimum height move the caption into the help line rather than
    // using that line for status. All board rows and status still fit.
    let tight = s.h == bh + 4;
    let top = if tight { 0 } else { y + 1 };
    let coordinates =
        |column: usize, row: usize| format!("{}{}", char::from(b'A' + column as u8), row + 1);
    let caption = if board.cropped {
        let range = format!(
            "{}-{}",
            coordinates(board.first_column, board.first_row),
            coordinates(
                board.first_column + board.width - 1,
                board.first_row + board.height - 1
            )
        );
        let full = format!("{}  {range}", info.title);
        if tight && cols(&full) > footer_caption_width(s) {
            range
        } else {
            full
        }
    } else {
        info.title.clone()
    };
    let (cx, cy) = if tight { (0, s.h - 1) } else { (x, y) };
    game_caption(s, cx, cy, &caption);
    let mode = if frame.finished {
        "FINISHED"
    } else if session.paused {
        "PAUSED"
    } else {
        ""
    };
    s.text(x, top, "┌", Muted);
    s.rule(x + 1, top, bw, Muted);
    s.text(x + bw + 1, top, "┐", Muted);
    for (j, row) in board
        .rows
        .iter()
        .skip(board.first_row)
        .take(board.height)
        .enumerate()
    {
        let yy = top + 1 + j;
        s.text(x, yy, "│", Muted);
        s.text(x + bw + 1, yy, "│", Muted);
        for (i, c) in row
            .iter()
            .copied()
            .skip(board.first_column)
            .take(board.width)
            .enumerate()
        {
            if c == b' ' {
                continue;
            }
            if let Some(tile) = info.tiles.get(&c) {
                let glyph = tile.face.map_or(tile.glyph.map(char::from), |ch| [ch, ' ']);
                s.tile(x + 1 + i * 2, yy, glyph, tile.ink, tile.background);
            } else {
                s.text(x + 1 + i * 2, yy, &char::from(c).to_string(), Paper);
            }
        }
    }
    let bottom = top + bh + 1;
    s.text(x, bottom, "└", Muted);
    s.rule(x + 1, bottom, bw, Muted);
    s.text(x + bw + 1, bottom, "┘", Muted);
    if !mode.is_empty() {
        let overlay = format!(" {mode} ");
        let offset = bw.saturating_sub(cols(&overlay)) / 2;
        s.text_in(x + 1 + offset, top + 1 + bh / 2, &overlay, Amber, bw);
    }
    // Status uses the whole available width when no sidebar fits.
    if side {
        let sx = x + bw + 4;
        let sw = s.w.saturating_sub(sx + 1);
        s.text(sx, top + 1, "STATUS", Cyan);
        s.wrap(sx, top + 2, sw, s.h - 1, &frame.status, Green);
        if !mode.is_empty() {
            s.text(x, bottom + 1, mode, Amber);
        }
    } else {
        // The 14-row fallback has only one line for status. Keep both picker
        // actions visible in that line even with the longest style name.
        let compact_picker = frame
            .chess_style
            .and_then(|choice| choice.preview)
            .map(|style| format!("Style {} | Enter apply / B cancel", style.code()));
        let compact_setup = frame
            .playfield
            .as_ref()
            .filter(|_| s.w < 40)
            .and_then(|field| field.compact_status.as_deref());
        let status = compact_picker
            .as_deref()
            .or(compact_setup)
            .unwrap_or(&frame.status);
        s.text(0, bottom + 1, &clean(status, 220), Green);
    }
}

// Chess is logical 8×8 regardless of the viewport. Terminal character
// cells are usually about twice as tall as they are wide.
fn chess(s: &mut Screen, session: &Session) {
    let frame = &session.frame;
    let tiles = &session.game.info.tiles;
    // The six palettes distinguish armies by color. Keep the older, textured
    // silhouettes in monochrome so white and black are still recognizable.
    let monochrome = Colored::ansi_color_disabled_memoized();
    let style = frame
        .chess_style
        .filter(|_| !monochrome)
        .map(|choice| choice.visible());
    let bottom_lines = if s.h >= 19 { 3 } else { 2 };
    let measure = |sidebar: usize, footer: usize| {
        let limit = (s.w - 6 - sidebar) / 8;
        let rows = ((s.h - 5 - footer) / 8).min((limit / 2).max(1));
        ((2 * rows).max(4).min(limit), rows)
    };
    let wide = measure(0, bottom_lines);
    let sidebar = (s.w >= 70 && s.h >= 17).then(|| measure(30, 0));
    // Keep the side panel only when it does not shrink the board.
    let side = sidebar.is_some_and(|candidate| candidate.1 >= wide.1);
    let (cols, rows) = if side { sidebar.unwrap_or(wide) } else { wide };
    let footer = if side { 0 } else { bottom_lines };
    let board_w = 8 * cols + 6;
    let board_h = 8 * rows + 5;
    let total_w = board_w + if side { 30 } else { 0 };
    let x = (s.w - total_w) / 2;
    let y = (s.h - board_h - footer) / 2;
    let tight = s.h == board_h + footer;
    let top_border = if tight { 0 } else { y + 1 };
    let bottom = top_border + board_h - 2;
    let left = x + 3;
    let top = top_border + 2;

    let caption = if frame.finished {
        "Chess  /  FINISHED"
    } else if session.paused {
        "Chess  /  PAUSED"
    } else if monochrome
        && frame
            .chess_style
            .is_some_and(|choice| choice.preview.is_some())
    {
        "Chess  /  NO_COLOR"
    } else {
        "Chess"
    };
    let (cx, cy) = if tight { (0, s.h - 1) } else { (x, y) };
    game_caption(s, cx, cy, caption);

    for (yy, l, rr) in [(top_border, "┌", "┐"), (bottom, "└", "┘")] {
        s.text(x, yy, l, Muted);
        s.rule(x + 1, yy, board_w - 2, Muted);
        s.text(x + board_w - 1, yy, rr, Muted);
    }
    for yy in top_border + 1..bottom {
        s.text(x, yy, "│", Muted);
        s.text(x + board_w - 1, yy, "│", Muted);
    }

    let mid_x = (cols - 1) / 2;
    let mid_y = (rows - 1) / 2;
    for file in 0..8 {
        for (row, yy) in [(0, top_border + 1), (9, top + 8 * rows)] {
            if let Some(tile) = tiles.get(&frame.rows[row][2 + 2 * file]) {
                let ch = char::from(tile.glyph[0]);
                s.panel(left + file * cols, yy, cols, Some((mid_x, ch)), Muted, None);
            }
        }
    }
    for rank in 0..8 {
        let rank_row = &frame.rows[rank + 1];
        let yy = top + rank * rows;
        let rank_label = char::from(rank_row[0]).to_string();
        s.text(x + 1, yy + mid_y, &rank_label, Muted);
        s.text(left + 8 * cols + 1, yy + mid_y, &rank_label, Muted);
        for file in 0..8 {
            let xx = left + file * cols;
            let mark = rank_row[1 + 2 * file];
            let tile = tiles.get(&rank_row[2 + 2 * file]);
            let (mut symbol, mut ink, mut bg) = tile.map_or((' ', Paper, None), |tile| {
                (
                    tile.face.unwrap_or(char::from(tile.glyph[0])),
                    tile.ink,
                    tile.background,
                )
            });
            if let Some(accent) = tiles.get(&mark)
                && matches!(
                    accent.background,
                    Some(
                        TileBackground::Cursor
                            | TileBackground::Selected
                            | TileBackground::Target
                            | TileBackground::Last
                            | TileBackground::Check
                    )
                )
            {
                bg = accent.background;
                if symbol == ' ' && matches!(mark, b'+' | b'>' | b'=') {
                    symbol = if mark == b'+' { '·' } else { '›' };
                    ink = accent.ink;
                }
            }
            let art = crate::chess_art::sprite(symbol, cols, rows, style);
            for dy in 0..rows {
                s.panel(
                    xx,
                    yy + dy,
                    cols,
                    (art.is_none() && dy == mid_y).then_some((mid_x, symbol)),
                    ink,
                    bg,
                );
                if let Some(lines) = &art {
                    s.panel_art(xx, yy + dy, &lines[dy]);
                }
            }
        }
    }

    if side {
        let sx = x + board_w + 2;
        let sw = s.w.saturating_sub(sx + 1);
        s.text(sx, top_border + 1, "STATUS", Cyan);
        s.wrap(sx, top_border + 2, sw, s.h - 1, &frame.status, Green);
    } else {
        s.wrap(
            x,
            bottom + 1,
            s.w.saturating_sub(x),
            bottom + 1 + footer,
            &frame.status,
            Green,
        );
    }
}
