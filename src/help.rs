use crate::screen::{Screen, clean};
use termcade::engine::Ink::{self, *};

fn wrap(text: &str, width: usize) -> Vec<String> {
    if width == 0 {
        return Vec::new();
    }
    let mut lines = vec![];
    let mut line = String::new();
    let mut len = 0;
    let text = clean(text, text.chars().count());
    for word in text.split_whitespace() {
        let n = word.chars().count();
        if len != 0 && len + 1 + n > width {
            lines.push(std::mem::take(&mut line));
            len = 0;
        }
        if len != 0 {
            line.push(' ');
            len += 1;
        }
        for ch in word.chars() {
            if len == width {
                lines.push(std::mem::take(&mut line));
                len = 0;
            }
            line.push(ch);
            len += 1;
        }
    }
    if len != 0 {
        lines.push(line);
    }
    lines
}

struct Layout {
    margin: usize,
    width: usize,
    header: usize,
    footer: Vec<String>,
    height: usize,
}
impl Layout {
    fn new(w: usize, h: usize) -> Self {
        let margin = usize::from(w >= 20) * 2;
        let width = w.saturating_sub(2 * margin);
        let header = if h >= 5 { 2 } else { usize::from(h >= 2) };
        let mut footer = wrap("? / Esc close help   ↑↓ scroll", width);
        if footer.len() + header >= h {
            footer.clear();
        }
        let height = h.saturating_sub(header + footer.len());
        Self {
            margin,
            width,
            header,
            footer,
            height,
        }
    }

    fn content(&self, controls: &str) -> Vec<(String, Ink)> {
        let mut lines = Vec::new();
        let mut add = |line, ink| {
            lines.extend(wrap(line, self.width).into_iter().map(|text| (text, ink)));
        };
        add("Game controls", Cyan);
        if controls.trim().is_empty() {
            add("No game-specific controls listed.", Muted);
        } else {
            for item in controls.split('|') {
                add(item, Paper);
            }
        }
        add("General controls", Cyan);
        for item in [
            "P: pause / resume",
            "R: restart",
            "Esc: library (outside help)",
            "Ctrl+C: quit",
            "? / Esc: close help",
            "↑↓: scroll",
        ] {
            add(item, Paper);
        }
        lines
    }
}

pub fn render(screen: &mut Screen, title: &str, controls: &str, scroll: usize) {
    let layout = Layout::new(screen.w, screen.h);
    if layout.header > 0 {
        screen.text_in(
            layout.margin,
            0,
            &format!("Help / {title}"),
            Amber,
            layout.width,
        );
    }
    if layout.header == 2 {
        screen.rule(layout.margin, 1, layout.width, Muted);
    }
    let content = layout.content(controls);
    let start = scroll.min(content.len().saturating_sub(layout.height));
    for (i, (text, ink)) in content
        .into_iter()
        .skip(start)
        .take(layout.height)
        .enumerate()
    {
        screen.text(layout.margin, layout.header + i, &text, ink);
    }
    let footer_top = screen.h - layout.footer.len();
    for (i, line) in layout.footer.iter().enumerate() {
        screen.text(layout.margin, footer_top + i, line, Muted);
    }
}

pub fn max_scroll(size: (u16, u16), controls: &str) -> usize {
    let layout = Layout::new(
        usize::from(size.0.saturating_sub(1)).min(200),
        usize::from(size.1).min(80),
    );
    layout.content(controls).len().saturating_sub(layout.height)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn wraps_words_without_losing_long_tokens() {
        assert_eq!(
            wrap("go  extraordinarily far", 6),
            ["go", "extrao", "rdinar", "ily", "far"]
        );
    }

    #[test]
    fn small_help_scrolls_to_last_key() {
        let l = Layout::new(14, 10);
        let lines = l.content("H/J/K/L: navigate | Enter: play");
        let start = max_scroll((15, 10), "H/J/K/L: navigate | Enter: play");
        assert_eq!(start + l.height, lines.len());
        assert!(start > 0);
        assert_eq!(lines.last().unwrap().0, "↑↓: scroll");
        assert_eq!(max_scroll((120, 40), ""), 0);
    }
}
