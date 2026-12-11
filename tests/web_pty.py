#!/usr/bin/env python3
"""End-to-end PTY + loopback HTTP regression for opt-in Termcade browser view."""
import argparse
import contextlib
import http.client
import json
import os
from pathlib import Path
import re
import socket
import subprocess
import sys
import tempfile
import time

sys.dont_write_bytecode = True
from chess_pty import sidebar
from pty_smoke import DOWN, ENTER, ESC, ROOT, Terminal, screen, select_game

PROMPT = r"Start browser view\?\s*\[y/N\]"
LIBRARY = r"CARTRIDGE LIBRARY"
LINK = r"http://127\.0\.0\.1:(\d+)/#([A-Za-z0-9_-]+)"
CANONICAL_SIZE = (127, 40)
F2 = b"\x1bOQ"


def listening(pid):
    """Only listener sockets belonging to this process, not a global port guess."""
    proc = Path("/proc") / str(pid)
    if not (proc / "net/tcp").is_file():
        return None
    own = set()
    for fd in (proc / "fd").iterdir():
        with contextlib.suppress(FileNotFoundError):
            match = re.fullmatch(r"socket:\[(\d+)\]", os.readlink(fd))
            if match:
                own.add(match.group(1))
    found = set()
    for protocol in ("tcp", "tcp6"):
        source = proc / "net" / protocol
        if not source.exists():
            continue
        for line in source.read_text().splitlines()[1:]:
            fields = line.split()
            if fields[3] != "0A" or fields[9] not in own:
                continue
            host, port = fields[1].split(":")
            raw = bytes.fromhex(host)
            if protocol == "tcp":
                address = socket.inet_ntop(socket.AF_INET, raw[::-1])
            else:
                packed = b"".join(raw[i : i + 4][::-1] for i in range(0, len(raw), 4))
                address = socket.inet_ntop(socket.AF_INET6, packed)
            found.add((address, int(port, 16)))
    return found


def no_listener(term):
    listeners = listening(term.child.pid)
    assert listeners in (None, set()), f"browser consent was not obtained: {listeners}"


def terminal(binary, cwd, *args):
    return Terminal(binary, cwd, *args, browser_prompt=True)


def selected(title):
    return rf"(?m)^\s*>\s+\d+\s+{re.escape(title)}\s*(?:\||│|$)"


def selected_name(drawn):
    match = re.search(r"(?m)^[ \t]*>[ \t]+\d+[ \t]+([^│|\r\n]+)", drawn)
    return match[1].strip() if match else ""


def catalog_move(browser, frames, from_browser):
    term = browser.term
    before = selected_name(screen(term.data))
    assert before, "no selection in the catalog"
    if from_browser:
        browser.key("down")
    else:
        term.send([DOWN])

    def changed(view):
        title = selected_name(view)
        return title if title != before else ""

    drawn = frames.expect(r".+", where=changed)
    term.expect(selected(selected_name(drawn)))


def choose_game(browser, frames, title):
    if selected_name(screen(browser.term.data)) != title:
        select_game(browser.term, title)
        frames.expect(selected(title))


def noninteractive(binary, cwd):
    for args, expect_zero in [
        (["--list"], True), (["--help"], True), ([], False),
        (["--web", "--list"], True), (["--web", "--help"], True), (["--web"], False),
    ]:
        run = subprocess.run(
            [binary, *args], cwd=cwd, stdin=subprocess.DEVNULL,
            capture_output=True, text=True, timeout=4,
        )
        assert (run.returncode == 0) == expect_zero, (args, run.returncode, run.stderr)
        assert not re.search(PROMPT, run.stdout + run.stderr)
        assert not re.search(LINK, run.stdout + run.stderr)
    print("PASS: --list, --help and non-TTY skip browser consent")


def declined(binary, cwd):
    for answer in (ENTER, b"n", ESC):
        with terminal(binary, cwd) as term:
            term.expect(PROMPT)
            no_listener(term)
            term.expect(LIBRARY, term.send([answer]))
            no_listener(term)
            assert not re.search(LINK, screen(term.data))
            term.exit(b"q")
    with terminal(binary, cwd, "--no-web") as term:
        term.expect(LIBRARY)
        assert not re.search(PROMPT, term.data.decode("utf-8", "replace"))
        no_listener(term)
        term.send([F2])
        no_listener(term)
        assert not re.search(LINK, screen(term.data))
        term.exit(b"q")
    print("PASS: Enter, n, Esc and --no-web do not open a listener")


def absent_after_exit(port):
    with contextlib.suppress(ConnectionRefusedError):
        with socket.create_connection(("127.0.0.1", port), timeout=1):
            raise AssertionError(f"loopback listener remained open after exit on {port}")


class Browser:
    def __init__(self, port, token, term):
        self.port = port
        self.token = token
        self.term = term
        self.origin = f"http://127.0.0.1:{port}"

    def headers(self):
        return {"Authorization": f"Bearer {self.token}"}

    def http(self, method, path, body=None, headers=None):
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=3)
        try:
            conn.request(method, path, body=body, headers=headers or {})
            response = conn.getresponse()
            return response.status, dict(response.getheaders()), response.read()
        finally:
            conn.close()

    def post(self, key, *, origin=True, auth=True):
        heads = {"Content-Type": "text/plain"}
        if origin:
            heads["Origin"] = self.origin if origin is True else origin
        if auth:
            heads.update(self.headers())
        return self.http("POST", "/api/input", body=key.encode("ascii"), headers=heads)[0]

    def key(self, key):
        assert self.post(key) == 204, f"web input was not queued: {key}"
        # A real terminal continuously consumes its output. Don't let an
        # unread, artificial PTY fill while exercising only the browser.
        self.term.settle(0.045)

    @contextlib.contextmanager
    def frames(self):
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        try:
            heads = self.headers()
            heads["Accept"] = "text/event-stream"
            conn.request("GET", "/api/frames", headers=heads)
            response = conn.getresponse()
            assert response.status == 200
            assert response.getheader("Content-Type").startswith("text/event-stream")
            yield Frames(response, self.token, self.term)
        finally:
            conn.close()


class Frames:
    def __init__(self, response, token, term):
        self.response = response
        self.token = token.encode("ascii")
        self.term = term

    def next(self):
        event, data = None, []
        while True:
            chunk = self.response.readline()
            assert chunk, "SSE response ended"
            line = chunk.rstrip(b"\r\n")
            if not line:
                if event == b"frame" and data:
                    break
                event, data = None, []
            elif line.startswith(b"event:"):
                event = line[6:].lstrip()
            elif line.startswith(b"data:"):
                data.append(line[5:].lstrip())
        raw = b"\n".join(data)
        assert self.token not in raw, "SSE exposed the terminal-only credential"
        frame = json.loads(raw)
        assert (frame["width"], frame["height"]) == CANONICAL_SIZE, frame.keys()
        assert len(frame["rows"]) == frame["height"]
        lines = []
        for row in frame["rows"]:
            line = []
            for text, fg, bg in row:
                assert isinstance(text, str)
                assert all(ord(ch) >= 32 and ord(ch) != 127 for ch in text), "control code escaped to browser"
                for color in (fg, bg):
                    assert color is None or type(color) is int and 0 <= color <= 255
                line.append(text)
            rendered = "".join(line)
            assert len(rendered) <= frame["width"], "frame rendered outside its width"
            lines.append(rendered)
        return "\n".join(lines)

    def expect(self, pattern, timeout=6, where=str):
        pattern = re.compile(pattern, re.MULTILINE | re.IGNORECASE)
        deadline, drawn = time.monotonic() + timeout, ""
        while True:
            try:
                self.term.settle(0.02)
                drawn = self.next()
            except (TimeoutError, OSError) as error:
                tail = "\n".join(line.rstrip() for line in drawn.splitlines() if line.strip())
                raise AssertionError(f"no SSE update for {pattern.pattern!r}; last frame: {tail[-1800:]}") from error
            if pattern.search(where(drawn)):
                return drawn
            if time.monotonic() >= deadline:
                raise AssertionError(f"no {pattern.pattern!r} in last frame: {where(drawn).rstrip()[-1800:]!r}")


def web_from_term(term):
    link = term.expect(LINK)
    term.settle()
    port, token = int(link[1]), link[2]
    assert len(token) >= 16, "browser credential is too short"
    server = Browser(port, token, term)
    listeners = listening(term.child.pid)
    assert listeners is None or listeners == {("127.0.0.1", port)}, listeners
    # The link may already be superimposed on the library; dismiss if it isn't.
    if not re.search(LIBRARY, screen(term.data), re.IGNORECASE):
        term.expect(LIBRARY, term.send([ENTER]))
    return server


def endpoints(browser):
    resources = (("/", r"text/html"), ("/app.js", r"javascript"), ("/app.css", r"text/css"))
    for path, content_type in resources:
        status, headers, body = browser.http("GET", path)
        assert status == 200 and body, f"static resource missing: {path}"
        content = next((value for name, value in headers.items() if name.lower() == "content-type"), "")
        assert re.search(content_type, content, re.IGNORECASE), f"{path}: {content}"
        assert browser.token.encode("ascii") not in body, f"{path} exposed the credential"
        normalized = {k.lower(): v.casefold() for k, v in headers.items()}
        assert normalized.get("cache-control") == "no-store", path
        assert normalized.get("referrer-policy") == "no-referrer", path
        assert "frame-ancestors 'none'" in normalized.get("content-security-policy", ""), path

    heads = {"Accept": "text/event-stream"}
    for auth in ({}, {"Authorization": "Bearer not-the-current-token"}):
        status, _, _ = browser.http("GET", "/api/frames", headers={**heads, **auth})
        assert 400 <= status < 500, "frame endpoint did not reject a missing/invalid credential"
    for origin, auth in ((None, True), ("https://example.invalid", True), (True, False)):
        assert 400 <= browser.post("down", origin=origin, auth=auth) < 500, "input requires token and matching Origin"
    assert 400 <= browser.http("GET", "/", headers={"Host": "other.invalid"})[0] < 500
    assert 400 <= browser.http("POST", "/api/input", body="down", headers={
        **browser.headers(), "Origin": browser.origin, "Content-Type": "application/json"
    })[0] < 500


def browser_session(binary, cwd):
    with terminal(binary, cwd) as term:
        term.expect(PROMPT)
        no_listener(term)
        term.send([b"y"])
        browser = web_from_term(term)
        select_game(term, "Chess")
        endpoints(browser)
        term.expect(selected("Chess"))
        # Unauthorized keyboard actions made above must not change selection.
        with browser.frames() as frames:
            frames.expect(selected("Chess"))
            again = term.expect(LINK, term.send([F2]))
            assert (int(again[1]), again[2]) == (browser.port, browser.token)
            with browser.frames() as while_link:
                while_link.expect(selected("Chess"))
            term.expect(LIBRARY, term.send([ESC]))
            browser.key("f5")
            frames.expect(r"Rescanned")
            catalog_move(browser, frames, from_browser=True)
            catalog_move(browser, frames, from_browser=False)
            choose_game(browser, frames, "Prism Break")
            browser.key("enter")
            term.expect(r"Space: serve")
            frames.expect(r"Space: serve")
            browser.key("?")
            term.expect(r"Help / Prism Break")
            frames.expect(r"Help / Prism Break")
            term.send([ESC])
            frames.expect(r"Space: serve")
            browser.key("esc")
            frames.expect(LIBRARY)

            choose_game(browser, frames, "Stackfall")
            browser.key("enter")
            frames.expect(r"Score:\s*0")
            term.expect(r"Resize|Enlarge", term.resize(10, 20))
            # New viewers see a complete independent viewport even while local
            # rendering is too small, and can still play from it.
            with browser.frames() as resized_frames:
                resized_frames.expect(r"Score:\s*0")
            browser.key("space")
            frames.expect(r"Score:\s*[1-9]\d*")
            term.resize(32, 80)
            term.expect(r"Score:\s*[1-9]\d*")
            term.send([ESC])
            frames.expect(LIBRARY)

            choose_game(browser, frames, "Chess")
            browser.key("enter")
            frames.expect(r"Mode:\s*\[Play\]")
            browser.key("enter")
            frames.expect(r"Difficulty")
            browser.key("enter")
            frames.expect(r"Choose a side")
            browser.key("enter")
            frames.expect(r"White to move.*Cursor e2")
            for key in ("enter", "up", "up", "enter"):
                browser.key(key)
            reply = r"Computer played [a-h][1-8]-[a-h][1-8]"
            played = frames.expect(r"You played e2-e4", where=sidebar)
            if not re.search(reply, sidebar(played)):
                try:
                    frames.expect(reply, where=sidebar)
                except AssertionError as failure:
                    raise AssertionError(f"Chess status after e2-e4: {sidebar(played)!r}; {failure}") from failure
            browser.key("esc")
            frames.expect(LIBRARY)

            choose_game(browser, frames, "Minesweeper")
            browser.key("enter")
            frames.expect(r"Choose a board")
            browser.key("enter")
            frames.expect(r"Random setup")
            browser.key("enter")
            frames.expect(r"First open is safe")
            browser.key("enter")
            frames.expect(r"Safe start:|You win", timeout=15)
            browser.key("esc")
            frames.expect(LIBRARY)

            term.exit(b"q")
        absent_after_exit(browser.port)
    print("PASS: y enables loopback, protected HTTP and authenticated SSE, browser/TTY sync in four games, Help, and resize isolation")


def explicit(binary, cwd):
    with terminal(binary, cwd, "--web") as term:
        browser = web_from_term(term)
        assert not re.search(PROMPT, term.data.decode("utf-8", "replace"))
        with browser.frames() as frames:
            frames.expect(LIBRARY)
        term.exit(b"q")
        absent_after_exit(browser.port)
    print("PASS: --web skips consent, starts a browser endpoint and closes it on exit")


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("binary", nargs="?", type=Path, default=ROOT / "target/release/termcade")
    binary = cli.parse_args().binary.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="termcade-web-pty-") as d:
        cwd = Path(d)
        noninteractive(binary, cwd)
        declined(binary, cwd)
        browser_session(binary, cwd)
        explicit(binary, cwd)


if __name__ == "__main__":
    main()
