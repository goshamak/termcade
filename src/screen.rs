use crate::browser_link::LocalLink;
use crossterm::{
    cursor::MoveTo,
    queue,
    style::{
        Attribute, Color, Colored, Print, ResetColor, SetAttribute, SetBackgroundColor,
        SetForegroundColor,
    },
    terminal::{Clear, ClearType},
};
use std::{
    fmt::Write as _,
    io::{self, Write},
};
use termcade::engine::{Ink, TileBackground};
use unicode_width::UnicodeWidthChar;

/// Untrusted text must never contribute terminal controls or unstable cell widths.
pub fn clean(s: &str, limit: usize) -> String {
    s.chars()
        .take(limit)
        .map(|ch| {
            if !ch.is_control() && ch.width() == Some(1) {
                ch
            } else {
                ' '
            }
        })
        .collect()
}
fn color_index(ink: Ink) -> u8 {
    match ink {
        Ink::Paper => 252,
        Ink::Muted => 245,
        Ink::Red => 203,
        Ink::Amber => 221,
        Ink::Green => 119,
        Ink::Cyan => 81,
        Ink::Blue => 75,
        Ink::Violet => 141,
        Ink::Pink => 212,
    }
}
fn background_index(value: Option<TileBackground>) -> Option<u8> {
    use TileBackground::*;
    value.map(|value| match value {
        Light => 239,
        Dark => 235,
        Cursor => 24,
        Selected => 54,
        Target => 22,
        Last => 23,
        Check => 88,
    })
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Pixel {
    ch: char,
    ink: Ink,
    background: Option<TileBackground>,
}
// Local browser credentials and their visible text are intentionally stored
// outside the shared render pixels; web_json cannot include either.
#[derive(Clone, PartialEq, Eq)]
struct TerminalLink {
    x: usize,
    y: usize,
    label: String,
    target: LocalLink,
}
#[derive(Clone, PartialEq, Eq)]
pub struct Screen {
    pub w: usize,
    pub h: usize,
    rows: Vec<Vec<Pixel>>,
    terminal_link: Option<TerminalLink>,
}
impl Screen {
    pub fn new(w: u16, h: u16) -> Self {
        // Preserve the physical last column to avoid autowrap in terminals with delayed wrap.
        let w = usize::from(w.saturating_sub(1)).min(200);
        let h = usize::from(h).min(80);
        Self {
            w,
            h,
            rows: vec![
                vec![
                    Pixel {
                        ch: ' ',
                        ink: Ink::Paper,
                        background: None,
                    };
                    w
                ];
                h
            ],
            terminal_link: None,
        }
    }
    pub fn hyperlink(&mut self, x: usize, y: usize, label: &str, target: &LocalLink) {
        let label = clean(label, self.w.saturating_sub(x));
        self.terminal_link = (y < self.h && !label.is_empty()).then(|| TerminalLink {
            x,
            y,
            label,
            target: target.clone(),
        });
    }
    pub fn text(&mut self, x: usize, y: usize, s: &str, ink: Ink) {
        self.text_in(x, y, s, ink, self.w.saturating_sub(x));
    }
    pub fn text_in(&mut self, x: usize, y: usize, s: &str, ink: Ink, width: usize) {
        let Some(row) = self.rows.get_mut(y) else {
            return;
        };
        for (p, ch) in row.iter_mut().skip(x).take(width).zip(s.chars()) {
            p.ch = if ch.is_control() || ch.width() != Some(1) {
                ' '
            } else {
                ch
            };
            p.ink = ink;
            p.background = None;
        }
    }
    pub fn tile(
        &mut self,
        x: usize,
        y: usize,
        glyph: [char; 2],
        ink: Ink,
        background: Option<TileBackground>,
    ) {
        if let Some(row) = self.rows.get_mut(y) {
            for (p, ch) in row.iter_mut().skip(x).zip(glyph) {
                *p = Pixel {
                    ch: if ch.width() == Some(1) { ch } else { ' ' },
                    ink,
                    background,
                };
            }
        }
    }
    pub fn panel(
        &mut self,
        x: usize,
        y: usize,
        width: usize,
        face: Option<(usize, char)>,
        ink: Ink,
        background: Option<TileBackground>,
    ) {
        if let Some(row) = self.rows.get_mut(y) {
            for (i, p) in row.iter_mut().skip(x).take(width).enumerate() {
                let ch = face
                    .filter(|(at, ch)| i == *at && ch.width() == Some(1))
                    .map_or(' ', |(_, ch)| ch);
                *p = Pixel {
                    ch,
                    ink,
                    background,
                };
            }
        }
    }
    pub fn panel_art(&mut self, x: usize, y: usize, art: &str) {
        if let Some(row) = self.rows.get_mut(y) {
            for (p, ch) in row.iter_mut().skip(x).zip(art.chars()) {
                if ch.width() == Some(1)
                    && (matches!(ch, '\u{2801}'..='\u{28ff}')
                        || crate::chess_art::approved_glyph(ch))
                {
                    p.ch = ch;
                }
            }
        }
    }
    pub fn rule(&mut self, x: usize, y: usize, width: usize, ink: Ink) {
        self.text(x, y, &"─".repeat(width.min(self.w)), ink);
    }
    pub fn wrap(
        &mut self,
        x: usize,
        mut y: usize,
        w: usize,
        limit: usize,
        s: &str,
        ink: Ink,
    ) -> usize {
        if w == 0 {
            return y;
        }
        let s = clean(s, 512);
        let mut line = String::new();
        let mut len = 0;
        for word in s.split_whitespace() {
            let n = word.chars().count();
            if len > 0 && len + 1 + n > w {
                if y >= limit {
                    return y;
                }
                self.text_in(x, y, &line, ink, w);
                y += 1;
                line.clear();
                len = 0;
            }
            if len > 0 {
                line.push(' ');
                len += 1;
            }
            for ch in word.chars() {
                if len == w {
                    if y >= limit {
                        return y;
                    }
                    self.text_in(x, y, &line, ink, w);
                    y += 1;
                    line.clear();
                    len = 0;
                }
                line.push(ch);
                len += 1;
            }
        }
        if len > 0 && y < limit {
            self.text_in(x, y, &line, ink, w);
            y += 1;
        }
        y
    }
    pub fn paint(&self, out: &mut impl Write, old: Option<&Screen>) -> io::Result<()> {
        let old = old.filter(|s| s.w == self.w && s.h == self.h);
        if old.is_none() {
            queue!(out, ResetColor, Clear(ClearType::All))?;
        }
        for (y, row) in self.rows.iter().enumerate() {
            let link = self.terminal_link.as_ref().filter(|link| link.y == y);
            if old.is_some_and(|s| {
                s.rows[y] == *row && s.terminal_link.as_ref().filter(|link| link.y == y) == link
            }) {
                continue;
            }
            let end = row_end(row);
            queue!(
                out,
                MoveTo(0, y as u16),
                ResetColor,
                Clear(ClearType::UntilNewLine)
            )?;
            let mut i = 0;
            while i < end {
                let ink = row[i].ink;
                let bg = row[i].background;
                let mut run = String::new();
                while i < end && row[i].ink == ink && row[i].background == bg {
                    run.push(row[i].ch);
                    i += 1;
                }
                queue!(
                    out,
                    SetForegroundColor(Color::AnsiValue(color_index(ink))),
                    SetBackgroundColor(background_index(bg).map_or(Color::Reset, Color::AnsiValue)),
                    Print(run)
                )?;
            }
            if let Some(link) = link {
                queue!(
                    out,
                    MoveTo(link.x as u16, y as u16),
                    SetForegroundColor(Color::AnsiValue(color_index(Ink::Green))),
                    SetAttribute(Attribute::Underlined)
                )?;
                write_terminal_link(out, &link.target, &link.label)?;
                queue!(out, SetAttribute(Attribute::NoUnderline))?;
            }
        }
        queue!(out, ResetColor)?;
        out.flush()
    }

    /// A single-line SSE payload built from the same cells as the TUI.
    pub fn web_json(&self) -> String {
        let monochrome = Colored::ansi_color_disabled_memoized();
        let mut data = format!("{{\"width\":{},\"height\":{},\"rows\":[", self.w, self.h);
        for (y, row) in self.rows.iter().enumerate() {
            if y != 0 {
                data.push(',');
            }
            data.push('[');
            for (i, cells) in row[..row_end(row)]
                .chunk_by(|a, b| monochrome || (a.ink == b.ink && a.background == b.background))
                .enumerate()
            {
                if i != 0 {
                    data.push(',');
                }
                data.push_str("[\"");
                for p in cells {
                    match p.ch {
                        '\\' => data.push_str("\\\\"),
                        '"' => data.push_str("\\\""),
                        c if c <= '\u{1f}' => write!(data, "\\u{:04x}", u32::from(c)).unwrap(),
                        c => data.push(c),
                    }
                }
                let first = cells[0];
                let fg = color_index(if monochrome { Ink::Paper } else { first.ink });
                write!(data, "\",{fg},").unwrap();
                let bg = if monochrome {
                    None
                } else {
                    background_index(first.background)
                };
                match bg {
                    Some(bg) => write!(data, "{bg}").unwrap(),
                    None => data.push_str("null"),
                }
                data.push(']');
            }
            data.push(']');
        }
        data.push_str("]}");
        data
    }
}

pub fn write_terminal_link(
    out: &mut impl Write,
    target: &LocalLink,
    label: &str,
) -> io::Result<()> {
    let text = clean(label, 256);
    let result = target
        .begin(out)
        .and_then(|()| out.write_all(text.as_bytes()));
    // Attempt the closing sequence even when the preceding write failed.
    result.and(LocalLink::end(out))
}

fn row_end(row: &[Pixel]) -> usize {
    row.iter()
        .rposition(|p| p.ch != ' ' || p.background.is_some())
        .map_or(0, |i| i + 1)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn panel_art_overlays_only_approved_single_column_glyphs() {
        let mut screen = Screen::new(16, 1);
        screen.panel(0, 0, 15, None, Ink::Amber, Some(TileBackground::Dark));
        screen.panel_art(1, 0, "⠁▚╲◆🙂\u{0301}\u{fe0f}\n\u{2800}▄┿A ");
        assert_eq!(
            screen.rows[0].iter().map(|p| p.ch).collect::<String>(),
            " ⠁▚╲◆     ▄    "
        );
        assert!(
            screen.rows[0]
                .iter()
                .all(|p| { p.ink == Ink::Amber && p.background == Some(TileBackground::Dark) })
        );
    }

    #[test]
    fn browser_frame_keeps_unicode_color_and_json_boundaries() {
        let mut screen = Screen::new(12, 2);
        screen.text(0, 0, "<\"\\", Ink::Amber);
        screen.panel(
            3,
            0,
            2,
            Some((0, '♞')),
            Ink::Green,
            Some(TileBackground::Dark),
        );
        let snapshot = screen.web_json();
        assert!(snapshot.starts_with("{\"width\":11,\"height\":2,\"rows\":["));
        assert!(!snapshot.contains(['\r', '\n']));
        if Colored::ansi_color_disabled_memoized() {
            assert!(snapshot.contains(r#"["<\"\\♞ ",252,null]"#));
        } else {
            assert!(snapshot.contains(r#"["<\"\\",221,null],["♞ ",119,235]"#));
        }
        assert!(snapshot.ends_with(",[]]}"));
    }

    #[test]
    fn terminal_hyperlink_is_paired_and_is_not_a_shared_pixel() -> io::Result<()> {
        let mut screen = Screen::new(80, 2);
        let original = screen.clone();
        let target = LocalLink::new(49201, &"a".repeat(48))?;
        screen.hyperlink(0, 0, target.as_str(), &target);
        assert_eq!(screen.web_json(), original.web_json());
        let mut rendered = Vec::new();
        screen.paint(&mut rendered, Some(&original))?;
        let sequence = format!("\x1b]8;;{0}\x1b\\{0}\x1b]8;;\x1b\\", target.as_str());
        assert!(String::from_utf8_lossy(&rendered).contains(&sequence));
        rendered.clear();
        original.paint(&mut rendered, Some(&screen))?;
        assert!(String::from_utf8_lossy(&rendered).contains("\x1b[K"));
        assert!(!String::from_utf8_lossy(&rendered).contains(target.as_str()));
        Ok(())
    }
}
