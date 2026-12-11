#!/usr/bin/env python3
"""Play both colours against the bundled Chess CPU through the actual TUI."""

import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time

sys.dont_write_bytecode = True
from pty_smoke import ENTER, ESC, F5, RIGHT, ROOT, UP, Terminal, screen, select_game

MODE = r"Mode:\s*\[Play\]\s*/\s*Training"
DIFFICULTY = r"Difficulty:\s*Easy\s*/\s*\[Normal\]\s*/\s*Hard"
CHOOSE = r"Choose a side"
WHITE = r"Choose a side:\s*\[White\]\s*/\s*Black\s*/\s*Random"
BLACK = r"Choose a side:\s*White\s*/\s*\[Black\]\s*/\s*Random"
CPU_PLAYED = r"Computer played [a-h][1-8]-[a-h][1-8]"


def listing(binary, cwd):
    result = subprocess.run(
        [binary, "--list"],
        cwd=cwd,
        env={**os.environ, "XDG_DATA_HOME": str(cwd / "xdg")},
        text=True,
        capture_output=True,
        check=True,
    )
    games = dict(line.split("\t", 1) for line in result.stdout.splitlines())
    assert games["chess"] == "Chess"
    assert {"prism-break", "stackfall"} <= games.keys()
    assert not result.stderr, result.stderr
    print("PASS: Chess and both previous Lua cartridges discovered by --list")


def sidebar(rendered):
    lines = rendered.splitlines()
    for index, line in enumerate(lines):
        match = re.search(r"\bSTATUS\s*$", line)
        if not match:
            continue
        parts = []
        for entry in lines[index + 1 :]:
            content = entry[match.start() :].strip()
            if content == "CONTROLS":
                break
            if content:
                parts.append(content)
        return " ".join(parts)
    return ""


def status(term, needle, timeout=10):
    pattern = re.compile(needle, re.IGNORECASE)
    deadline = time.monotonic() + timeout
    while True:
        rendered = screen(term.data)
        assert "CARTRIDGE ERROR" not in rendered, rendered
        current = sidebar(rendered)
        if pattern.search(current):
            return current
        left = deadline - time.monotonic()
        if left <= 0:
            raise AssertionError(f"missing status {needle!r}; got {current!r}\n{rendered}")
        term.collect(min(left, 0.10))


def orientation(term, files):
    separated = r"\s+".join(files)
    term.expect(rf"\b{separated}\b")


def play_menu(term, difficulty="Normal"):
    status(term, MODE)
    term.send([ENTER])
    status(term, DIFFICULTY)
    if difficulty != "Normal":
        move = b"h" if difficulty == "Easy" else RIGHT
        term.send([move])
        status(term, rf"Difficulty:.*\[{difficulty}\]")
    term.send([ENTER])
    status(term, WHITE)


def game(binary, cwd):
    with Terminal(binary, cwd, "--game", "chess") as term:
        term.resize(32, 110)
        play_menu(term)
        term.send([ENTER])
        status(term, r"White to move.*You:\s*White.*CPU: Normal")
        orientation(term, "abcdefgh")
        rendered = screen(term.data)
        assert sum("\u2801" <= ch <= "\u28ff" for ch in rendered) > 64, rendered
        assert b"38;5;81m" in term.data, "missing contrasting dark-piece ink"
        assert b"48;5;239m" in term.data and b"48;5;235m" in term.data, "missing checkerboard colors"
        assert b"48;5;24m" in term.data, "missing cursor highlight"
        for key, square in [(b"h", "d2"), (b"l", "e2"), (b"k", "e3"), (b"j", "e2")]:
            term.send([key])
            status(term, rf"Cursor {square}")
        term.send([ENTER, b"k", b"k", ENTER])
        status(term, r"White to move.*You played e2-e4.*Computer played [a-h][1-8]-[a-h][1-8]")
        term.send([b"r"])
        play_menu(term, "Easy")
        term.send([b"b"])
        status(term, r"Difficulty:.*\[Easy\]")
        term.send([b"b"])
        status(term, MODE)
        term.send([ENTER])
        status(term, r"Difficulty:.*\[Easy\]")
        term.send([RIGHT, RIGHT])
        status(term, r"Difficulty:.*\[Hard\]")
        term.send([ENTER])
        status(term, WHITE)
        term.send([b"l"])
        status(term, BLACK)
        term.send([ENTER])
        status(term, rf"Black to move.*You:\s*Black.*CPU: Hard.*{CPU_PLAYED}")
        orientation(term, "hgfedcba")
        term.send([b"h"])
        status(term, r"Cursor f7")
        term.send([b"l"])
        status(term, r"Cursor e7")
        term.send([ENTER, UP, UP, ENTER])
        status(term, r"Black to move.*You played e7-e5.*Computer played [a-h][1-8]-[a-h][1-8]")
        term.expect(r"CARTRIDGE LIBRARY", term.send([ESC]))
        term.expect(r"Rescanned", term.send([F5]))
        term.send([ENTER])
        play_menu(term, "Easy")
        term.send([RIGHT, RIGHT])
        status(term, r"Choose a side:\s*White\s*/\s*Black\s*/\s*\[Random\]")
        term.send([ENTER])
        status(term, rf"(White to move.*You:\s*White.*CPU: Easy|Black to move.*You:\s*Black.*CPU: Easy.*{CPU_PLAYED})")
        term.exit(b"\x03")
    print("PASS: White e2-e4 plus CPU reply, Black e7-e5 after CPU opener, orientation, all difficulty choices, menu back, Random, restart, library/rescan")


def training(binary, cwd):
    with Terminal(binary, cwd, "--game", "chess") as term:
        term.resize(32, 110)
        status(term, MODE)
        term.send([b"l"])
        status(term, r"Mode:\s*Play\s*/\s*\[Training\]")
        term.send([ENTER])
        status(term, r"Lesson\s+1/\d+:.*Pawn")
        term.send([ENTER])
        status(term, r"I hint\b.*T retry\s*/\s*B lessons")
        term.expect(r"I hint", term.resize(15, 39))
        term.expect(r"Hint:", term.send([b"i"]))
        term.resize(32, 110)
        status(term, r"Hint:")
        term.send([ENTER, b"k", b"h", ENTER])  # e2-d3 has no capture.
        status(term, r"Try again|Illegal|Not legal|Not that move")
        term.send([b"t"])
        status(term, r"I hint\b.*T retry\s*/\s*B lessons")
        term.send([ENTER, b"k", b"k", ENTER])
        status(term, r"Correct|Success|Solved|Lesson complete")
        term.send([ENTER])
        status(term, r"I hint\b.*T retry\s*/\s*B lessons")
        term.send([b"b"])
        status(term, r"Lesson\s+2/\d+:.*Pawn")
        term.exit(b"\x03")
    print("PASS: Training discovery, hint, invalid move, retry, e2-e4 with Vim, and next lesson")

def hot_drop(binary, cwd):
    package = cwd / "portable copy"
    games = package / "games"
    games.mkdir(parents=True)
    launcher = package / binary.name
    shutil.copy2(binary, launcher)
    for filename in ("prism-break.lua", "stackfall.lua"):
        shutil.copy2(ROOT / "games" / filename, games / filename)

    # The copied launcher must use its own sibling folder, not the source tree.
    with Terminal(launcher, cwd) as term:
        term.expect(r"Prism Break")
        term.expect(r"Stackfall")
        assert not re.search(r"\bChess\b", screen(term.data)), screen(term.data)
        shutil.copy2(ROOT / "games/chess.lua", games / "chess.lua")
        term.expect(r"Rescanned:\s*3 ready", term.send([F5]))
        term.expect(r"\bChess\b")
        select_game(term, "Chess")
        term.resize(32, 110)
        term.send([ENTER])
        play_menu(term)
        term.send([ENTER])
        status(term, r"White to move.*You:\s*White")
        term.exit(b"\x03")
    print("PASS: portable copied binary loads newly copied chess.lua from sibling games/ after F5")


def responsive(binary, cwd):
    def board(term):
        term.settle()
        lines = screen(term.data).splitlines()
        border = next(line for line in lines if "┌" in line and "┐" in line)
        bottom = next(line for line in lines if "└" in line and "┘" in line)
        chars = "".join(lines)
        dots = sum("\u2801" <= ch <= "\u28ff" for ch in chars)
        icons = sum("♔" <= ch <= "♟" for ch in chars)
        return border.count("─"), lines.index(bottom) - lines.index(border), dots, icons

    with Terminal(binary, cwd, "--game", "chess") as term:
        term.resize(32, 110)
        play_menu(term)
        term.send([ENTER])
        term.expect("White to move")
        term.resize(15, 39)
        small = board(term)
        term.resize(45, 122)
        wide = board(term)
        assert small == (36, 11, 0, 32), small
        assert wide[0] > small[0] and wide[1] > small[1], (small, wide)
        term.resize(27, 62)
        middle = board(term)
        assert small[0] <= middle[0] < wide[0] and small[1] < middle[1] < wide[1], (small, middle, wide)
        assert 32 < middle[2] < wide[2] and middle[3] == wide[3] == 0, (middle, wide)
        term.resize(15, 39)
        assert board(term) == small
        term.resize(32, 110)
        status(term, r"White to move.*You:\s*White.*Cursor e2")
        term.send([b"h"])
        status(term, r"Cursor d2")
        term.resize(14, 80)
        assert board(term) == small, "exactly 14 rows did not use the compact board"
        assert term.child.poll() is None, "process died rendering the 14-row window"
        term.resize(32, 110)
        status(term, r"White to move.*You:\s*White.*Cursor d2")
        term.exit(b"\x03")
    print("PASS: live Chess resize including 80x14 preserves the game and cursor")


def main():
    os.environ.pop("NO_COLOR", None)  # Exercise the color mode even on CI.
    binary = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "target/debug/termcade").resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="termcade-chess-smoke-") as tmp:
        cwd = Path(tmp)
        listing(binary, cwd)
        game(binary, cwd)
        training(binary, cwd)
        responsive(binary, cwd)
        hot_drop(binary, cwd)


if __name__ == "__main__":
    main()
