#!/usr/bin/env python3
"""Real xterm-256color PTY regression for local browser hyperlinks and opt-in opening."""
import argparse
import contextlib
import os
from pathlib import Path
import re
import sys
import tempfile
import time

sys.dont_write_bytecode = True
from pty_smoke import CSI, DOWN, ENTER, ESC, ROOT
from web_pty import Browser, F2, LIBRARY, LINK, PROMPT, absent_after_exit, no_listener, selected, terminal

ALT = b"\x1b[?1049h"
OSC8 = re.compile(rb"\x1b\]8;[^;\x1b\x07]*;([^\x1b\x07]*)(\x1b\\|\x07)")
ST = b"\x1b\\"
CAPTION = re.compile(r"Open (?:in browser|link)", re.IGNORECASE)
# The macOS opener is an absolute path; don't launch a user's real browser
# during a test. On Linux PATH can direct xdg-open to the private stub.
TEST_OPENER = sys.platform.startswith("linux")


def wait_for(term, predicate, what, timeout=4):
    deadline = time.monotonic() + timeout
    while True:
        result = predicate()
        if result:
            return result
        left = deadline - time.monotonic()
        if left <= 0:
            raise AssertionError(f"timed out waiting for {what}")
        term.collect(min(0.075, left))


def pairs(raw):
    """Return complete raw OSC 8 pairs, preserving full target and visible label."""
    opened = None
    links = []
    events = tuple(OSC8.finditer(raw))
    for event in events:
        target, terminator = event.groups()
        assert terminator == ST, "OSC 8 must use ST, not BEL"
        if target:
            assert opened is None, "nested hyperlink without closing OSC"
            opened = target, event.end()
        else:
            assert opened is not None, "closing OSC without matching opening OSC"
            target, start = opened
            caption = CSI.sub(b"", raw[start:event.start()]).decode("utf-8", "replace").strip()
            assert caption, "empty hyperlink caption"
            links.append((target.decode("ascii"), caption))
            opened = None
    return links, opened is None and raw.count(b"\x1b]8;") == len(events)


def complete_links(raw):
    links, balanced = pairs(raw)
    return links if links and balanced else None


def assert_no_link(raw):
    assert not OSC8.search(raw), "unexpected OSC 8 output"
    assert not re.search(LINK, raw.decode("utf-8", "replace")), "unexpected browser URL"


@contextlib.contextmanager
def opener(cwd, *, installed=True, fail=False):
    """Send xdg-open to a short-lived private argv logger rather than a real GUI."""
    directory = Path(tempfile.mkdtemp(prefix="xdg-", dir=cwd))
    log = directory / "argv"
    if installed:
        stub = directory / "xdg-open"
        stub.write_text(
            '#!/bin/sh\nprintf "%s\\n" "$#" "$@" >> "$TERMC_QA_OPEN_LOG"\n'
            f'exit {42 if fail else 0}\n',
            encoding="utf-8",
        )
        stub.chmod(0o700)
    overrides = {"PATH": str(directory), "TERMC_QA_OPEN_LOG": str(log)}
    old = {key: os.environ.get(key) for key in overrides}
    os.environ.update(overrides)
    try:
        yield log
    finally:
        for key, value in old.items():
            if value is None:
                os.environ.pop(key, None)
            else:
                os.environ[key] = value


def no_launch(term, log):
    term.settle(0.2)
    assert not log.exists(), "external browser started without an open request"


def launched_url(term, log, target):
    def argv():
        return log.read_text().splitlines() if log.exists() else None

    seen = wait_for(term, argv, "one xdg-open invocation")
    assert seen == ["1", target], "xdg-open must receive the full URL as exactly one argument"


def initial_link(term, consent=True):
    if consent:
        term.expect(PROMPT)
        no_listener(term)
        term.send([b"y"])
    wait_for(term, lambda: ALT in term.data, "alternate screen")
    pre, post = bytes(term.data).split(ALT, 1)
    outside, balanced = pairs(pre)
    assert outside and balanced, "pre-alternate launch output lacks a complete OSC 8 hyperlink"
    inside = wait_for(term, lambda: complete_links(bytes(term.data).split(ALT, 1)[1]), "complete TUI link")
    target = outside[0][0]
    match = re.fullmatch(LINK, target)
    assert match and len(match[2]) >= 16, "malformed or truncated browser target"
    assert all(url == target for url, _ in outside + inside), "initial link targets disagree"
    assert target.encode("ascii") in OSC8.sub(b"", pre), "plain pre-alternate output did not display the full copyable URL"
    return target, Browser(int(match[1]), match[2], term)


def declines(binary, cwd):
    for flag in ("decline", "--no-web"):
        with opener(cwd) as log, terminal(binary, cwd, *(() if flag == "decline" else (flag,))) as term:
            if flag == "decline":
                term.expect(PROMPT)
                no_listener(term)
                term.send([b"n"])
            term.expect(LIBRARY)
            term.send([F2] + ([b"o"] if TEST_OPENER else []))
            no_listener(term)
            no_launch(term, log)
            assert_no_link(bytes(term.data))
            term.exit(b"q")
    print("PASS: decline and --no-web never emit OSC 8 or launch a browser despite F2/O")


def enabled(binary, cwd):
    with opener(cwd) as log, terminal(binary, cwd) as term:
        target, browser = initial_link(term)
        no_launch(term, log)

        # The credential stays exclusively in the host terminal, even with
        # its full link screen showing while a browser subscriber watches.
        with browser.frames() as frames:
            view = frames.expect(LIBRARY)
            assert not re.search(LINK, view) and CAPTION.search(view) is None
        term.expect(LIBRARY, term.send([ESC]))
        if TEST_OPENER:
            term.send([b"o", b"O"])
            no_launch(term, log)

        term.resize(9, 24)
        mark = term.send([F2])
        narrow = wait_for(term, lambda: complete_links(bytes(term.data[mark:])), "24×9 OSC 8 on F2")
        assert all(url == target for url, _ in narrow), "F2 truncated or regenerated the URL"
        assert any(CAPTION.search(caption) for _, caption in narrow), narrow
        no_launch(term, log)
        if TEST_OPENER:
            term.send([b"O"])
            launched_url(term, log, target)

        term.resize(32, 80)
        term.expect(LIBRARY, term.send([ESC]))
        term.expect(selected("Minesweeper"), term.send([DOWN]))
        term.exit(b"q")
        absent_after_exit(browser.port)
    opener_result = ", O scope/argv" if TEST_OPENER else ""
    print(f"PASS: complete ST-terminated OSC 8 before and after alternate, F2 narrow label{opener_result}, no token/OSC in SSE")


def graceful_open_failure(binary, cwd):
    for installed in (True, False):
        with opener(cwd, installed=installed, fail=True) as log, terminal(binary, cwd, "--web") as term:
            target, browser = initial_link(term, consent=False)
            no_launch(term, log)
            term.send([b"o"])
            if installed:
                launched_url(term, log, target)
            else:
                no_launch(term, log)
            term.expect(r"Could not open browser automatically")
            term.expect(LIBRARY, term.send([ENTER]))
            term.expect(selected("Minesweeper"), term.send([DOWN]))
            term.exit(b"q")
            absent_after_exit(browser.port)
    print("PASS: failing or missing xdg-open leaves the terminal game and listener healthy")


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("binary", nargs="?", type=Path, default=ROOT / "target/release/termcade")
    binary = cli.parse_args().binary.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="termcade-link-pty-") as scratch:
        cwd = Path(scratch)
        declines(binary, cwd)
        enabled(binary, cwd)
        if TEST_OPENER:
            graceful_open_failure(binary, cwd)
        else:
            print("SKIP: mocked desktop opener is available only on Linux; no browser is launched")


if __name__ == "__main__":
    main()
