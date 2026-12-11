//! Opt-in loopback viewer. One trusted host owns the game and latest frame.
use crate::browser_link::LocalLink;
use std::collections::{HashMap, VecDeque};
use std::fmt::Write as _;
use std::io::{self, Read, Write};
use std::net::{Shutdown, TcpListener, TcpStream};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

const INDEX: &str = include_str!("../web/index.html");
const SCRIPT: &str = include_str!("../web/app.js");
const STYLE: &str = include_str!("../web/app.css");

const MAX_CONNECTIONS: usize = 20;
const MAX_SSE: usize = 6;
const MAX_KEYS: usize = 64;
const MAX_HEADERS: usize = 8192;
const MAX_BODY: usize = 16;
const MAX_FRAME: usize = 1_000_000;
const POLL: Duration = Duration::from_millis(5);
const WATCH_POLL: Duration = Duration::from_millis(500);
const REQUEST_TIME: Duration = Duration::from_secs(3);
const RESPONSE_TIME: Duration = Duration::from_secs(2);
const HEARTBEAT: Duration = Duration::from_secs(8);
const SECURITY: &str = "Cache-Control: no-store\r\n\
    Content-Security-Policy: default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src 'self' data:; base-uri 'none'; frame-ancestors 'none'; form-action 'none'\r\n\
    Cross-Origin-Resource-Policy: same-origin\r\n\
    Cross-Origin-Opener-Policy: same-origin\r\n\
    Referrer-Policy: no-referrer\r\n\
    X-Content-Type-Options: nosniff\r\n\
    X-Frame-Options: DENY\r\n";

pub struct Web {
    link: LocalLink,
    state: Arc<Shared>,
    acceptor: Option<JoinHandle<()>>,
}

struct Shared {
    live: AtomicBool,
    watchers: AtomicUsize,
    sse_slots: AtomicUsize,
    clients: Mutex<HashMap<usize, TcpStream>>,
    frame: Mutex<Latest>,
    changed: Condvar,
    keys: Mutex<VecDeque<String>>,
    token: String,
    host: String,
    origin: String,
}

#[derive(Default)]
struct Latest {
    revision: u64,
    json: Option<Arc<str>>,
}

impl Web {
    pub fn start() -> io::Result<Self> {
        let mut random = [0u8; 24];
        random_bytes(&mut random)?;
        let mut token = String::with_capacity(random.len() * 2);
        for b in random {
            write!(&mut token, "{b:02x}").expect("formatting into a String cannot fail");
        }
        let listener = TcpListener::bind(("127.0.0.1", 0))?;
        listener.set_nonblocking(true)?;
        let address = listener.local_addr()?;
        let host = address.to_string();
        let origin = format!("http://{host}");
        let link = LocalLink::new(address.port(), &token)?;
        let state = Arc::new(Shared {
            live: AtomicBool::new(true),
            watchers: AtomicUsize::new(0),
            sse_slots: AtomicUsize::new(0),
            clients: Mutex::new(HashMap::new()),
            frame: Mutex::new(Latest::default()),
            changed: Condvar::new(),
            keys: Mutex::new(VecDeque::with_capacity(MAX_KEYS)),
            token,
            host,
            origin,
        });
        let worker = Arc::clone(&state);
        let acceptor = thread::Builder::new()
            .name("termcade-web-listener".into())
            .spawn(move || accept(listener, worker))?;
        Ok(Self {
            link,
            state,
            acceptor: Some(acceptor),
        })
    }

    /// A local URL whose fragment must be kept private. It is never served by HTTP.
    pub fn link(&self) -> &LocalLink {
        &self.link
    }

    pub fn has_watchers(&self) -> bool {
        self.state.watchers.load(Ordering::Acquire) != 0
    }

    pub fn try_key(&self) -> Option<String> {
        self.state.keys.lock().unwrap().pop_front()
    }

    /// Replaces, rather than queues, the most recent single-line JSON payload.
    pub fn publish(&self, json: String) {
        if !frame_ok(&json) {
            return;
        }
        let mut latest = self.state.frame.lock().unwrap();
        if latest.json.as_deref() == Some(json.as_str()) {
            return;
        }
        latest.revision = latest.revision.wrapping_add(1);
        latest.json = Some(Arc::from(json));
        self.state.changed.notify_all();
    }
}

impl Drop for Web {
    fn drop(&mut self) {
        self.state.live.store(false, Ordering::Release);
        self.state.changed.notify_all();
        if let Some(worker) = self.acceptor.take() {
            // Interrupt the nonblocking acceptor's idle wait and release the port.
            worker.thread().unpark();
            let _ = worker.join();
        }
        // Closing all read/write sides also interrupts any worker waiting in the OS.
        for stream in self.state.clients.lock().unwrap().values() {
            let _ = stream.shutdown(Shutdown::Both);
        }
    }
}

#[cfg(unix)]
fn random_bytes(bytes: &mut [u8]) -> io::Result<()> {
    std::fs::File::open("/dev/urandom")?
        .read_exact(bytes)
        .map_err(|_| io::Error::other("system random source unavailable"))
}

#[cfg(not(unix))]
fn random_bytes(_bytes: &mut [u8]) -> io::Result<()> {
    Err(io::Error::new(
        io::ErrorKind::Unsupported,
        "web companion is supported on Unix",
    ))
}

fn frame_ok(json: &str) -> bool {
    !json.is_empty()
        && json.len() <= MAX_FRAME
        && !json.as_bytes().iter().any(|b| matches!(b, b'\r' | b'\n'))
}

fn accept(listener: TcpListener, state: Arc<Shared>) {
    let mut serial = 0usize;
    while state.live.load(Ordering::Acquire) {
        match listener.accept() {
            Ok((stream, peer)) if peer.ip().is_loopback() => {
                if let Ok(clone) = stream.try_clone() {
                    let mut clients = state.clients.lock().unwrap();
                    if clients.len() >= MAX_CONNECTIONS {
                        continue;
                    }
                    serial = serial.wrapping_add(1);
                    let id = serial;
                    clients.insert(id, clone);
                    drop(clients);
                    let worker = Arc::clone(&state);
                    if thread::Builder::new()
                        .name("termcade-web-client".into())
                        .spawn(move || {
                            let _guard = Client {
                                state: Arc::clone(&worker),
                                id,
                            };
                            let _ = serve(stream, &worker);
                        })
                        .is_err()
                    {
                        state.clients.lock().unwrap().remove(&id);
                    }
                }
            }
            Ok(_) => {}
            Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
            Err(e) if e.kind() == io::ErrorKind::WouldBlock => thread::park_timeout(POLL),
            Err(_) => break,
        }
    }
}

struct Client {
    state: Arc<Shared>,
    id: usize,
}
impl Drop for Client {
    fn drop(&mut self) {
        self.state.clients.lock().unwrap().remove(&self.id);
    }
}

struct Slot<'a>(&'a AtomicUsize);
impl<'a> Slot<'a> {
    fn acquire(count: &'a AtomicUsize, max: usize) -> Option<Self> {
        let mut used = count.load(Ordering::Acquire);
        loop {
            if used >= max {
                return None;
            }
            match count.compare_exchange_weak(used, used + 1, Ordering::AcqRel, Ordering::Acquire) {
                Ok(_) => return Some(Self(count)),
                Err(current) => used = current,
            }
        }
    }
}
impl Drop for Slot<'_> {
    fn drop(&mut self) {
        self.0.fetch_sub(1, Ordering::AcqRel);
    }
}

#[derive(Debug)]
struct Request {
    method: String,
    path: String,
    headers: HashMap<String, String>,
    body_length: usize,
}
impl Request {
    fn get(&self, name: &str) -> Option<&str> {
        self.headers.get(name).map(String::as_str)
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum BadRequest {
    Invalid,
    TooLarge,
    UnsupportedVersion,
}

fn field_byte(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b"!#$%&'*+-.^`_|~".contains(&b)
}

fn request_head(block: &[u8]) -> Result<Request, BadRequest> {
    if block.len() > MAX_HEADERS {
        return Err(BadRequest::TooLarge);
    }
    if !block.is_ascii() {
        return Err(BadRequest::Invalid);
    }
    let ascii = std::str::from_utf8(block).map_err(|_| BadRequest::Invalid)?;
    let mut lines = ascii.split("\r\n");
    let mut first = lines.next().ok_or(BadRequest::Invalid)?.split(' ');
    let (method, path, version) = (
        first.next().ok_or(BadRequest::Invalid)?,
        first.next().ok_or(BadRequest::Invalid)?,
        first.next().ok_or(BadRequest::Invalid)?,
    );
    if first.next().is_some()
        || method.is_empty()
        || !method.bytes().all(field_byte)
        || !path.starts_with('/')
        || path.bytes().any(|b| !b.is_ascii_graphic())
        || path.starts_with("//")
        || path.contains(['#', '?', '\\'])
    {
        return Err(BadRequest::Invalid);
    }
    if version != "HTTP/1.1" {
        return Err(BadRequest::UnsupportedVersion);
    }
    let mut headers = HashMap::new();
    for line in lines {
        let (name, value) = line.split_once(':').ok_or(BadRequest::Invalid)?;
        if name.is_empty()
            || !name.bytes().all(field_byte)
            || value.bytes().any(|b| !matches!(b, b'\t' | b' '..=b'~'))
        {
            return Err(BadRequest::Invalid);
        }
        if headers
            .insert(
                name.to_ascii_lowercase(),
                value.trim_matches([' ', '\t']).to_owned(),
            )
            .is_some()
        {
            return Err(BadRequest::Invalid);
        }
    }
    if headers.contains_key("transfer-encoding")
        || headers.contains_key("expect")
        || headers.contains_key("upgrade")
        || !headers.contains_key("host")
    {
        return Err(BadRequest::Invalid);
    }
    let body_length = match headers.get("content-length") {
        None => 0,
        Some(n) if !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit()) => {
            let value: usize = n.parse().map_err(|_| BadRequest::TooLarge)?;
            if value > MAX_BODY {
                return Err(BadRequest::TooLarge);
            }
            value
        }
        _ => return Err(BadRequest::Invalid),
    };
    if method == "GET" && body_length != 0 {
        return Err(BadRequest::Invalid);
    }
    Ok(Request {
        method: method.to_owned(),
        path: path.to_owned(),
        headers,
        body_length,
    })
}

enum ReadProblem {
    Request(BadRequest),
    Io(io::Error),
}
impl From<io::Error> for ReadProblem {
    fn from(error: io::Error) -> Self {
        Self::Io(error)
    }
}

fn until(deadline: Instant) -> io::Result<Duration> {
    let left = deadline.saturating_duration_since(Instant::now());
    if left.is_zero() {
        Err(io::ErrorKind::TimedOut.into())
    } else {
        Ok(left)
    }
}

fn request_read(stream: &mut TcpStream) -> Result<(Request, Vec<u8>), ReadProblem> {
    let deadline = Instant::now() + REQUEST_TIME;
    let mut buf = Vec::with_capacity(1024);
    let mut part = [0u8; 1024];
    let mut scan = 0;
    let (end, header) = loop {
        if let Some(pos) = buf[scan..].windows(4).position(|w| w == b"\r\n\r\n") {
            let end = scan + pos;
            let req = request_head(&buf[..end]).map_err(ReadProblem::Request)?;
            break (end + 4, req);
        }
        if buf.len() >= MAX_HEADERS + 4 {
            return Err(ReadProblem::Request(BadRequest::TooLarge));
        }
        scan = buf.len().saturating_sub(3);
        stream.set_read_timeout(Some(until(deadline)?))?;
        let room = (MAX_HEADERS + 4 + MAX_BODY - buf.len()).min(part.len());
        match stream.read(&mut part[..room]) {
            Ok(0) => return Err(io::Error::from(io::ErrorKind::UnexpectedEof).into()),
            Ok(n) => buf.extend_from_slice(&part[..n]),
            Err(ref e) if e.kind() == io::ErrorKind::Interrupted => continue,
            Err(e) => return Err(e.into()),
        }
    };
    let total = end + header.body_length;
    if buf.len() > total {
        return Err(ReadProblem::Request(BadRequest::Invalid));
    }
    while buf.len() < total {
        stream.set_read_timeout(Some(until(deadline)?))?;
        let remaining = total - buf.len();
        match stream.read(&mut part[..remaining]) {
            Ok(0) => return Err(io::Error::from(io::ErrorKind::UnexpectedEof).into()),
            Ok(n) => buf.extend_from_slice(&part[..n]),
            Err(ref e) if e.kind() == io::ErrorKind::Interrupted => continue,
            Err(e) => return Err(e.into()),
        }
    }
    let body = buf.split_off(end);
    Ok((header, body))
}

fn bearer(header: Option<&str>, token: &str) -> bool {
    let Some(credential) = header.and_then(|value| value.strip_prefix("Bearer ")) else {
        return false;
    };
    if credential.len() != token.len() {
        return false;
    }
    credential
        .as_bytes()
        .iter()
        .zip(token.bytes())
        .fold(0u8, |m, (&a, b)| m | (a ^ b))
        == 0
}

fn authorized(req: &Request, host: &str, origin: &str, token: &str, post: bool) -> bool {
    req.get("host") == Some(host)
        && bearer(req.get("authorization"), token)
        && req
            .get("sec-fetch-site")
            .is_none_or(|site| site == "same-origin")
        && match req.get("origin") {
            Some(value) => value == origin,
            None => !post,
        }
}

fn plain_text(value: Option<&str>) -> bool {
    let Some(value) = value else {
        return false;
    };
    let mut params = value.split(';').map(str::trim);
    if params
        .next()
        .is_none_or(|mime| !mime.eq_ignore_ascii_case("text/plain"))
    {
        return false;
    }
    let Some(param) = params.next() else {
        return true;
    };
    let Some((k, v)) = param.split_once('=') else {
        return false;
    };
    k.trim().eq_ignore_ascii_case("charset")
        && (v.trim().eq_ignore_ascii_case("utf-8") || v.trim().eq_ignore_ascii_case("\"utf-8\""))
        && params.next().is_none()
}

fn input_key(body: &[u8]) -> Option<&str> {
    let input = std::str::from_utf8(body).ok()?;
    if matches!(
        input,
        "left"
            | "right"
            | "up"
            | "down"
            | "enter"
            | "esc"
            | "space"
            | "home"
            | "end"
            | "pageup"
            | "pagedown"
            | "f5"
    ) || matches!(body, [b'!'..=b'~'])
    {
        Some(input)
    } else {
        None
    }
}

fn enqueue(keys: &Mutex<VecDeque<String>>, key: &str) -> bool {
    let mut queue = keys.lock().unwrap();
    if queue.len() >= MAX_KEYS {
        return false;
    }
    queue.push_back(key.to_owned());
    true
}

fn bounded_write(stream: &mut TcpStream, parts: &[&[u8]]) -> io::Result<()> {
    let deadline = Instant::now() + RESPONSE_TIME;
    for part in parts {
        let mut tail = *part;
        while !tail.is_empty() {
            stream.set_write_timeout(Some(until(deadline)?))?;
            match stream.write(tail) {
                Ok(0) => return Err(io::ErrorKind::WriteZero.into()),
                Ok(n) => tail = &tail[n..],
                Err(ref e) if e.kind() == io::ErrorKind::Interrupted => continue,
                Err(e) => return Err(e),
            }
        }
    }
    Ok(())
}

fn http(stream: &mut TcpStream, status: &str, media: Option<&str>, body: &str) -> io::Result<()> {
    let headers = if let Some(media) = media {
        format!(
            "HTTP/1.1 {status}\r\n{SECURITY}Content-Type: {media}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
            body.len()
        )
    } else {
        format!("HTTP/1.1 {status}\r\n{SECURITY}Connection: close\r\n\r\n")
    };
    bounded_write(stream, &[headers.as_bytes(), body.as_bytes()])
}

fn status(stream: &mut TcpStream, status: &str) -> io::Result<()> {
    if status == "204 No Content" {
        http(stream, status, None, "")
    } else {
        http(stream, status, Some("text/plain; charset=utf-8"), status)
    }
}

fn method_not_allowed(stream: &mut TcpStream, allow: &str) -> io::Result<()> {
    let headers = format!(
        "HTTP/1.1 405 Method Not Allowed\r\n{SECURITY}Allow: {allow}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
    );
    bounded_write(stream, &[headers.as_bytes()])
}

fn serve(mut stream: TcpStream, state: &Shared) -> io::Result<()> {
    // Accepted sockets need not inherit the same blocking mode on every Unix.
    stream.set_nonblocking(false)?;
    stream.set_nodelay(true)?;
    let (req, body) = match request_read(&mut stream) {
        Ok(req) => req,
        Err(ReadProblem::Request(e)) => {
            return status(
                &mut stream,
                match e {
                    BadRequest::Invalid => "400 Bad Request",
                    BadRequest::TooLarge => "413 Content Too Large",
                    BadRequest::UnsupportedVersion => "505 HTTP Version Not Supported",
                },
            );
        }
        Err(ReadProblem::Io(e)) => return Err(e),
    };
    if req.get("host") != Some(&state.host) {
        return status(&mut stream, "403 Forbidden");
    }
    match (req.method.as_str(), req.path.as_str()) {
        ("GET", "/") => http(
            &mut stream,
            "200 OK",
            Some("text/html; charset=utf-8"),
            INDEX,
        ),
        ("GET", "/app.js") => http(
            &mut stream,
            "200 OK",
            Some("application/javascript; charset=utf-8"),
            SCRIPT,
        ),
        ("GET", "/app.css") => http(
            &mut stream,
            "200 OK",
            Some("text/css; charset=utf-8"),
            STYLE,
        ),
        ("GET", "/api/frames") => {
            if !authorized(&req, &state.host, &state.origin, &state.token, false) {
                return status(&mut stream, "403 Forbidden");
            }
            sse(&mut stream, state)
        }
        ("POST", "/api/input") => {
            if !authorized(&req, &state.host, &state.origin, &state.token, true) {
                return status(&mut stream, "403 Forbidden");
            }
            if !plain_text(req.get("content-type")) {
                return status(&mut stream, "415 Unsupported Media Type");
            }
            let Some(key) = input_key(&body) else {
                return status(&mut stream, "400 Bad Request");
            };
            if !enqueue(&state.keys, key) {
                return status(&mut stream, "429 Too Many Requests");
            }
            status(&mut stream, "204 No Content")
        }
        (_, "/" | "/app.js" | "/app.css" | "/api/frames") => method_not_allowed(&mut stream, "GET"),
        (_, "/api/input") => method_not_allowed(&mut stream, "POST"),
        _ => status(&mut stream, "404 Not Found"),
    }
}

fn sse(stream: &mut TcpStream, state: &Shared) -> io::Result<()> {
    let Some(_slot) = Slot::acquire(&state.sse_slots, MAX_SSE) else {
        return status(stream, "429 Too Many Requests");
    };
    let headers = format!(
        "HTTP/1.1 200 OK\r\n{SECURITY}Content-Type: text/event-stream; charset=utf-8\r\nConnection: close\r\n\r\n"
    );
    bounded_write(stream, &[headers.as_bytes(), b": ready\n\n"])?;
    let _watching = Slot::acquire(&state.watchers, MAX_SSE).expect("reserved a stream slot");
    stream.set_read_timeout(Some(Duration::from_millis(1)))?;
    let mut revision = None;
    let mut heartbeat = Instant::now();
    let mut next_check = Instant::now();
    while state.live.load(Ordering::Acquire) {
        if Instant::now() >= next_check {
            let mut buffer = [0u8; 1];
            match stream.peek(&mut buffer) {
                // EOF, or forbidden pipelining after the streaming request.
                Ok(_) => break,
                Err(ref e)
                    if matches!(
                        e.kind(),
                        io::ErrorKind::TimedOut
                            | io::ErrorKind::WouldBlock
                            | io::ErrorKind::Interrupted
                    ) => {}
                Err(e) => return Err(e),
            }
            next_check = Instant::now() + WATCH_POLL;
        }
        let latest = state.frame.lock().unwrap();
        if revision != Some(latest.revision) {
            revision = Some(latest.revision);
            let json = latest.json.clone();
            drop(latest);
            if let Some(json) = json {
                bounded_write(stream, &[b"event: frame\ndata: ", json.as_bytes(), b"\n\n"])?;
                heartbeat = Instant::now();
            }
        } else if heartbeat.elapsed() >= HEARTBEAT {
            drop(latest);
            bounded_write(stream, &[b": heartbeat\n\n"])?;
            heartbeat = Instant::now();
        } else {
            let _idle = state.changed.wait_timeout(latest, WATCH_POLL).unwrap();
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parser_checks_boundaries_and_ambiguous_framing() {
        let get = b"GET / HTTP/1.1\r\nHost: 127.0.0.1:123";
        let req = request_head(get).unwrap();
        assert_eq!(req.get("host"), Some("127.0.0.1:123"));
        for invalid in [
            "GET / HTTP/1.1\r\nHost: x\r\nhost: y",
            "GET / HTTP/1.1\r\nHost : x",
            "GET / HTTP/1.1\r\nHost: x\r\n Content-Length: 0",
            "GET / HTTP/1.1\r\nHost: x\r\nTransfer-Encoding: chunked",
            "GET / HTTP/1.1\r\nHost: x\r\nContent-Length: 1",
            "POST /api/input HTTP/1.1\r\nHost: x\r\nContent-Length: +1",
            "GET / HTTP/1.1\nHost: x",
            "GET //offsite HTTP/1.1\r\nHost: x",
        ] {
            assert_eq!(
                request_head(invalid.as_bytes()).unwrap_err(),
                BadRequest::Invalid,
                "{invalid:?}"
            );
        }
        let large = format!(
            "GET / HTTP/1.1\r\nHost: x\r\nLong: {}",
            "a".repeat(MAX_HEADERS)
        );
        assert_eq!(
            request_head(large.as_bytes()).unwrap_err(),
            BadRequest::TooLarge
        );
        assert_eq!(
            request_head(b"POST /api/input HTTP/1.1\r\nHost: x\r\nContent-Length: 155")
                .unwrap_err(),
            BadRequest::TooLarge
        );
    }

    #[test]
    fn access_needs_local_host_bearer_and_matching_context() {
        let token = "abcdef";
        let host = "127.0.0.1:123";
        let origin = "http://127.0.0.1:123";
        let test = |auth: &str, host_head: &str, extra: &str, post| {
            let req = request_head(
                format!(
                    "GET /api/frames HTTP/1.1\r\nHost: {host_head}\r\nAuthorization: {auth}{extra}"
                )
                .as_bytes(),
            )
            .unwrap();
            authorized(&req, host, origin, token, post)
        };
        let exact = "\r\nOrigin: http://127.0.0.1:123\r\nSec-Fetch-Site: same-origin";
        assert!(test("Bearer abcdef", host, exact, true));
        assert!(test("Bearer abcdef", host, "", false));
        assert!(!test("Bearer abcdef", host, "", true));
        assert!(!test("Bearer abcdeg", host, exact, true));
        assert!(!test("Bearer abcdef", "localhost:123", exact, true));
        assert!(!test("Bearer abcdef", host, "\r\nOrigin: null", false));
        assert!(!test(
            "Bearer abcdef",
            host,
            "\r\nOrigin: http://127.0.0.1:124",
            false
        ));
        assert!(!test(
            "Bearer abcdef",
            host,
            "\r\nSec-Fetch-Site: cross-site",
            false
        ));
    }

    #[test]
    fn validates_exact_keys_and_bounds_queue_and_frame() {
        assert_eq!(input_key(b"space"), Some("space"));
        assert_eq!(input_key(b"?"), Some("?"));
        assert_eq!(input_key(b"Z"), Some("Z"));
        assert_eq!(input_key(b"@"), Some("@"));
        assert_eq!(input_key(b"f5"), Some("f5"));
        for bad in [
            b"f2".as_slice(),
            b"ctrl+c",
            b"Left",
            b"enter\n",
            b"aa",
            b" ",
            b"\x03",
            b"\xff",
        ] {
            assert_eq!(input_key(bad), None);
        }
        assert!(plain_text(Some("Text/Plain; charset=\"UTF-8\"")));
        assert!(!plain_text(Some("text/plain; charset=GBK")));
        assert!(!plain_text(Some("application/json")));
        assert!(frame_ok("{\"board\":1}"));
        assert!(!frame_ok("{\n\"board\":1}"));
        assert!(!frame_ok(&"a".repeat(MAX_FRAME + 1)));
        let queue = Mutex::new(VecDeque::new());
        for _ in 0..MAX_KEYS - 1 {
            assert!(enqueue(&queue, "left"));
        }
        assert!(enqueue(&queue, "right"));
        assert!(!enqueue(&queue, "x"));
        let mut queue = queue.into_inner().unwrap();
        assert_eq!(queue.pop_front().as_deref(), Some("left"));
        assert_eq!(queue.pop_back().as_deref(), Some("right"));
    }

    #[cfg(unix)]
    #[test]
    #[ignore = "requires permission to bind and connect on loopback"]
    fn real_loopback_stream_queue_and_shutdown() -> io::Result<()> {
        use std::io::{BufRead, BufReader};

        fn connect(host: &str) -> io::Result<TcpStream> {
            let stream = TcpStream::connect(host)?;
            stream.set_read_timeout(Some(Duration::from_secs(4)))?;
            Ok(stream)
        }

        fn turn(host: &str, req: String) -> io::Result<String> {
            let mut stream = connect(host)?;
            stream.write_all(req.as_bytes())?;
            let mut text = String::new();
            stream.read_to_string(&mut text)?;
            Ok(text)
        }

        fn await_condition(condition: impl Fn() -> bool) {
            let deadline = Instant::now() + Duration::from_secs(3);
            while !condition() {
                assert!(Instant::now() < deadline, "condition missed its deadline");
                thread::sleep(Duration::from_millis(10));
            }
        }

        let web = Web::start()?;
        let (base, token) = web.link().as_str().split_once("/#").unwrap();
        let host = base.strip_prefix("http://").unwrap();
        assert!(host.starts_with("127.0.0.1:"));
        assert_eq!(token.len(), 48);
        assert!(token.bytes().all(|b| b.is_ascii_hexdigit()));
        let auth = format!("Authorization: Bearer {token}");
        let get = |path, headers| format!("GET {path} HTTP/1.1\r\nHost: {host}{headers}\r\n\r\n");
        let post = |origin: &str, key: &str| {
            format!(
                "POST /api/input HTTP/1.1\r\nHost: {host}\r\n{auth}\r\nOrigin: {origin}\r\nContent-Type: text/plain;charset=UTF-8\r\nContent-Length: {}\r\n\r\n{key}",
                key.len(),
            )
        };
        let response = turn(host, get("/", ""))?;
        assert!(
            response.starts_with("HTTP/1.1 200") && response.contains("Cache-Control: no-store")
        );
        assert!(!response.contains(token) && !response.contains("Access-Control-Allow-"));
        assert!(turn(host, get("/api/frames", ""))?.starts_with("HTTP/1.1 403"));
        assert!(!web.has_watchers() && web.try_key().is_none());
        assert!(turn(host, post("http://example.invalid", "left"))?.starts_with("HTTP/1.1 403"));
        assert!(turn(host, post(base, "f2"))?.starts_with("HTTP/1.1 400"));
        assert!(turn(host, post(base, "left"))?.starts_with("HTTP/1.1 204"));
        assert_eq!(web.try_key().as_deref(), Some("left"));
        assert!(web.try_key().is_none());

        web.publish(r#"{"old":1}"#.into());
        web.publish(r#"{"new":2}"#.into());
        let frame_auth = format!("\r\n{auth}");
        let mut stream = connect(host)?;
        stream.write_all(get("/api/frames", &frame_auth).as_bytes())?;
        let mut reader = BufReader::new(stream);
        let mut text = String::new();
        while !text.ends_with("event: frame\ndata: {\"new\":2}\n\n") {
            assert!(
                reader.read_line(&mut text)? > 0,
                "stream closed before publishing"
            );
            assert!(text.len() < 4096);
        }
        assert!(text.starts_with("HTTP/1.1 200"));
        assert!(!text.contains("old"));
        await_condition(|| web.has_watchers());
        drop(reader);
        await_condition(|| !web.has_watchers());

        let mut held = connect(host)?;
        held.write_all(get("/api/frames", &frame_auth).as_bytes())?;
        await_condition(|| web.has_watchers());
        let address = host.to_owned();
        drop(web);
        let mut tail = String::new();
        held.read_to_string(&mut tail)?;
        assert!(TcpStream::connect(address).is_err());
        Ok(())
    }
}
