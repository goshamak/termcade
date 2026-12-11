//! A validated loopback URL for OSC 8 and an opt-in desktop browser launch.
use std::io;
use std::process::{Child, Command, Stdio};

#[derive(Clone, PartialEq, Eq)]
pub struct LocalLink {
    url: String,
}

impl LocalLink {
    /// Only a loopback address and this session's lowercase hexadecimal token
    /// can become an OSC hyperlink or an argument to the platform opener.
    pub fn new(port: u16, token: &str) -> io::Result<Self> {
        if port == 0
            || token.len() != 48
            || !token
                .bytes()
                .all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
        {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "invalid local browser link",
            ));
        }
        Ok(Self {
            url: format!("http://127.0.0.1:{port}/#{token}"),
        })
    }

    pub fn as_str(&self) -> &str {
        &self.url
    }

    pub fn begin(&self, out: &mut impl io::Write) -> io::Result<()> {
        write!(out, "\x1b]8;;{}\x1b\\", self.url)
    }

    pub fn end(out: &mut impl io::Write) -> io::Result<()> {
        out.write_all(b"\x1b]8;;\x1b\\")
    }
}

const OPEN_FAILED: &str = "Could not open browser automatically. Copy or click the URL.";

#[derive(Default)]
pub struct Launcher {
    child: Option<Child>,
    notice: Option<&'static str>,
}

impl Launcher {
    /// Called only for an explicit user action, never while painting a link.
    pub fn request(&mut self, link: &LocalLink) {
        self.poll();
        if self.child.is_some() {
            return;
        }
        self.notice = None;
        let Some(opener) = opener() else {
            self.notice = Some(OPEN_FAILED);
            return;
        };
        match Command::new(opener)
            .arg(link.as_str())
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn()
        {
            Ok(child) => self.child = Some(child),
            Err(_) => self.notice = Some(OPEN_FAILED),
        }
    }

    pub fn poll(&mut self) {
        let Some(child) = self.child.as_mut() else {
            return;
        };
        match child.try_wait() {
            Ok(Some(result)) => {
                self.child = None;
                if !result.success() {
                    self.notice = Some(OPEN_FAILED);
                }
            }
            Ok(None) => {}
            // If we can't tell whether the opener exited, do not start a second one.
            Err(_) => self.notice = Some(OPEN_FAILED),
        }
    }

    pub fn notice(&self) -> Option<&'static str> {
        self.notice
    }
}

fn opener() -> Option<&'static str> {
    if cfg!(target_os = "macos") {
        Some("/usr/bin/open")
    } else if cfg!(target_os = "linux") {
        Some("xdg-open")
    } else {
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const TOKEN: &str = "0123456789abcdef0123456789abcdef0123456789abcdef";

    #[test]
    fn uri_and_osc_use_exact_parts() -> io::Result<()> {
        for port in [1, 38501, u16::MAX] {
            let link = LocalLink::new(port, TOKEN)?;
            let expected = format!("http://127.0.0.1:{port}/#{TOKEN}");
            assert_eq!(link.as_str(), expected);
            assert!(!link.as_str().chars().any(char::is_control));
            let mut output = Vec::new();
            link.begin(&mut output)?;
            output.extend(b"Copy this text");
            LocalLink::end(&mut output)?;
            assert_eq!(
                output,
                format!("\x1b]8;;{expected}\x1b\\Copy this text\x1b]8;;\x1b\\").as_bytes()
            );
            assert!(link == link.clone());
        }
        Ok(())
    }

    #[test]
    fn rejects_empty_ports_and_unsafe_tokens_without_echoing_input() {
        assert!(LocalLink::new(0, TOKEN).is_err());
        for token in [
            "".to_string(),
            TOKEN[1..].to_string(),
            format!("{TOKEN}a"),
            TOKEN.to_uppercase(),
            format!("{}\x1b]8", &TOKEN[..45]),
            format!("{}\x07", &TOKEN[..47]),
            format!("{}\n", &TOKEN[..47]),
            format!("{}é", &TOKEN[..46]),
            format!("{}%", &TOKEN[..47]),
        ] {
            let error = LocalLink::new(4800, &token).err().expect("must reject");
            assert_eq!(error.kind(), io::ErrorKind::InvalidInput);
            assert_eq!(error.to_string(), "invalid local browser link");
        }
    }
}
