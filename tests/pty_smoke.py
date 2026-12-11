#!/usr/bin/env python3
"""Exercise the actual Termcade entry point in a Linux/macOS pseudoterminal.

Run from the checkout: cargo build --locked && python3 tests/pty_smoke.py
An alternate already-built executable can be supplied as the only argument.
"""
import errno
import fcntl
import os
from pathlib import Path
import pty
import re
import select
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import time


ROOT = Path(__file__).resolve().parent.parent
CSI = re.compile(rb"\x1b\[[0-?]*[ -/]*[@-~]")
OSC = re.compile(rb"\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)")
UP, DOWN, RIGHT = b"\x1b[A", b"\x1b[B", b"\x1b[C"
ESC, ENTER, F5 = b"\x1b", b"\r", b"\x1b[15~"


def screen(data):
    """Reconstruct the current screen from cursor moves and line clears.

    The renderer only paints changed rows, so a prior status line can remain
    visible even if it is missing from the byte stream after an action.
    """
    data = OSC.sub(b"", data)
    cells = {}
    row = col = 0

    def write(chunk):
        nonlocal row, col
        for character in chunk.decode("utf-8", "replace"):
            if character == "\r":
                col = 0
            elif character == "\n":
                row += 1
            elif character.isprintable():
                cells.setdefault(row, {})[col] = character
                col += 1

    start = 0
    for command in CSI.finditer(data):
        write(data[start:command.start()])
        code = command.group()[2:]
        if code.endswith((b"H", b"f")):
            position = (code[:-1] + b";").split(b";")
            row, col = int(position[0] or b"1") - 1, int(position[1] or b"1") - 1
        elif code in (b"2J", b"?1049h", b"?1049l"):
            cells.clear()
        elif code in (b"K", b"0K"):
            cells[row] = {x: char for x, char in cells.get(row, {}).items() if x < col}
        start = command.end()
    write(data[start:])
    lines = []
    for y in range(max(cells, default=-1) + 1):
        line = cells.get(y, {})
        lines.append("".join(line.get(x, " ") for x in range(max(line, default=-1) + 1)))
    return "\n".join(lines)


class Terminal:
    """Own both ends of the PTY so attributes can be checked after the child exits."""

    def __init__(self, binary, directory, *args, browser_prompt=False):
        self.master, self.slave = pty.openpty()
        self.data = bytearray()
        self.child = None
        try:
            self.set_size(32, 80)
            self.original = termios.tcgetattr(self.slave)
            options = args
            if not browser_prompt and not {"--web", "--no-web"}.intersection(args):
                options = ("--no-web", *args)
            self.child = subprocess.Popen(
                [binary, *options],
                stdin=self.slave,
                stdout=self.slave,
                stderr=self.slave,
                cwd=directory,
                env={**os.environ, "TERM": "xterm-256color", "XDG_DATA_HOME": str(directory / "xdg")},
            )
        except BaseException:
            os.close(self.master)
            os.close(self.slave)
            raise

    def set_size(self, rows, cols):
        fcntl.ioctl(self.slave, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))

    def resize(self, rows, cols):
        start = self.checkpoint()
        self.set_size(rows, cols)
        # The child is not in a foreground process group tied to this controlled PTY.
        os.kill(self.child.pid, signal.SIGWINCH)
        return start

    def __enter__(self):
        return self

    def __exit__(self, *_):
        if self.child.poll() is None:
            self.child.kill()
            self.child.wait(timeout=3)
        os.close(self.master)
        os.close(self.slave)

    def collect(self, wait):
        if select.select([self.master], [], [], wait)[0]:
            try:
                self.data.extend(os.read(self.master, 65536))
            except OSError as err:
                if err.errno != errno.EIO:
                    raise

    def settle(self, seconds=0.10):
        deadline = time.monotonic() + seconds
        while (left := deadline - time.monotonic()) > 0:
            self.collect(left)

    def checkpoint(self):
        self.settle()
        return len(self.data)

    def send(self, keys):
        start = self.checkpoint()
        for key in keys:
            os.write(self.master, key)
            self.settle(0.06)
        return start

    def expect(self, needle, start=0, timeout=4):
        pattern = re.compile(needle, re.IGNORECASE)
        deadline = time.monotonic() + timeout
        while True:
            seen = screen(self.data)
            if len(self.data) > start and (match := pattern.search(seen)):
                return match
            if (left := deadline - time.monotonic()) <= 0:
                raise AssertionError(f"missing {needle!r}; terminal tail: {seen[-900:]!r}")
            self.collect(min(left, 0.10))

    def exit(self, key):
        self.send([key])
        self.assert_exit()

    def assert_exit(self, allowed=(0,)):
        deadline = time.monotonic() + 4
        while self.child.poll() is None and time.monotonic() < deadline:
            self.collect(0.10)
        assert self.child.poll() in allowed, f"unexpected exit status {self.child.poll()}"
        self.settle()
        assert b"\x1b[?1049h" in self.data and b"\x1b[?1049l" in self.data, "alternate screen was not restored"
        assert termios.tcgetattr(self.slave) == self.original, "terminal attributes were not restored"


def select_game(term, title):
    """Select by the current menu label, not an assumed position in the library."""
    term.expect(r"CARTRIDGE LIBRARY")
    selected = re.compile(r"^\s*>\s+\d+\s+" + re.escape(title) + r"\s*(?:\||│|$)", re.MULTILINE)
    for _ in range(128):
        if selected.search(screen(term.data)):
            return
        term.send([DOWN])
    raise AssertionError(f"cartridge not found in the library: {title}")


def main():
    binary = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "target/debug/termcade").resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="termcade-smoke-") as tmp:
        cwd = Path(tmp)
        with Terminal(binary, cwd) as term:
            term.expect(r"Prism Break")
            term.expect(r"Stackfall")
            assert not (termios.tcgetattr(term.slave)[3] & termios.ICANON), "terminal never entered raw mode"
            serve = r"Bricks:\s*\d+[^\n]*Space: serve"
            select_game(term, "Prism Break")
            term.expect(serve, term.send([ENTER]))
            term.expect(r"Paused", term.send([b"p"]))
            term.expect(r"Lives", term.send([b"p", b" "]))
            assert not re.search(serve, screen(term.data), re.IGNORECASE), "Space did not serve the ball"
            term.expect(serve, term.send([b"r"]))
            term.expect(r"Stackfall", term.send([ESC]))
            select_game(term, "Stackfall")
            term.expect(r"Lines", term.send([ENTER]))
            term.expect(r"Score\s*[: ]\s*[1-9]\d*", term.send([b" "]))
            term.expect(r"Paused", term.send([b"p"]))
            term.send([b"p"])
            term.expect(r"Score\s*[: ]\s*0\b", term.send([b"r"]))
            term.expect(r"Prism Break", term.send([ESC]))
            term.exit(b"q")
        print("PASS: Prism Break and Stackfall, hard drop, pause, restart, menu and terminal restoration")

        plugins = cwd / "plugin fixtures"
        plugins.mkdir()
        (plugins / "broken.lua").write_text("this is not valid Lua!)", encoding="utf-8")
        with Terminal(binary, cwd, "--plugins", str(plugins)) as term:
            term.expect(r"Prism Break")
            term.expect(r"broken\.lua", term.send([b"i"]))
            term.expect(r"CARTRIDGE LIBRARY", term.send([ESC]))
            assert "Orbit Dot" not in screen(term.data), "example unexpectedly in default catalog"
            source = (ROOT / "examples/orbit-dot.lua").read_text(encoding="utf-8")
            (plugins / "orbit.lua").write_text(source, encoding="utf-8")
            term.expect(r"Orbit Dot", term.send([F5]))
            select_game(term, "Orbit Dot")
            term.expect(r"Moves:\s*0", term.send([ENTER]))
            term.expect(r"Paused", term.send([b"p"]))
            term.send([RIGHT])
            assert not re.search(r"Moves:\s*1", screen(term.data)), "paused game consumed movement"
            term.expect(r"Moves:\s*0", term.send([b"p"]))
            term.expect(r"Moves:\s*1", term.send([RIGHT]))
            term.expect(r"Moves:\s*0", term.send([b"r"]))
            term.expect(r"Orbit Dot", term.send([ESC]))
            term.exit(b"q")
        print("PASS: invalid plugin isolation; F5 finds an external Lua game without rebuild; external game plays")

        broken_at_runtime = source.replace('id = "orbit-dot", title = "Orbit Dot"',
                                           'id = "crash-test", title = "Crash Test"')
        broken_at_runtime = broken_at_runtime.replace("tick = function(dt) end",
                                                       'tick = function(dt) error("test crash") end')
        (plugins / "runtime-failure.lua").write_text(broken_at_runtime, encoding="utf-8")
        with Terminal(binary, cwd, "--plugins", str(plugins)) as term:
            term.expect(r"Crash Test")
            select_game(term, "Crash Test")
            term.expect(r"CARTRIDGE ERROR", term.send([ENTER]))
            term.expect(r"test crash")
            term.expect(r"CARTRIDGE LIBRARY", term.send([ESC]))
            select_game(term, "Orbit Dot")
            term.expect(r"Moves:\s*0", term.send([ENTER]))
            term.expect(r"Resize to at least", term.resize(7, 31))
            term.expect(r"Enlarge terminal", term.resize(6, 31))
            term.expect(r"Moves:\s*0", term.resize(32, 80))
            term.expect(r"Moves:\s*1", term.send([RIGHT]))
            term.exit(b"\x03")
        print("PASS: game runtime error recovery, resize down/up and Ctrl+C terminal restoration")

        listing = subprocess.run(
            [binary, "--plugins", plugins, "--list"], cwd=cwd,
            env={**os.environ, "XDG_DATA_HOME": str(cwd / "xdg")}, text=True, capture_output=True,
            check=True,
        )
        assert all(f"{plugin}\t" in listing.stdout for plugin in ("prism-break", "stackfall", "orbit-dot"))
        assert "broken.lua" in listing.stderr
        assert "\x1b" not in listing.stdout + listing.stderr, "noninteractive list emitted terminal escapes"
        with Terminal(binary, cwd, "--game", "stackfall") as term:
            term.expect(r"Stackfall")
            term.expect(r"Score:\s*0")
            assert "CARTRIDGE LIBRARY" not in screen(term.data), "direct launch stopped in the menu"
            term.exit(b"\x03")
        print("PASS: noninteractive listing with diagnostic output and direct --game launch")
        with Terminal(binary, cwd) as term:
            term.expect(r"CARTRIDGE LIBRARY")
            term.child.send_signal(signal.SIGTERM)
            term.assert_exit((0, 128 + signal.SIGTERM))
        print("PASS: external SIGTERM exits and restores the terminal")


if __name__ == "__main__":
    main()
