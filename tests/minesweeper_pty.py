#!/usr/bin/env python3
"""Exercise the actual Termcade Minesweeper UI. Run from the checkout after cargo build."""
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
from chess_pty import board_profile, status
from pty_smoke import ENTER, ESC, F5, RIGHT, ROOT, Terminal, screen, select_game

MENU = r"\[[^\]]*(?:Random|Случайн)[^\]]*\]"
SAFE = r"First open is safe"
ACTIVE = r"(?:Safe start:|Opened\b|Ready\b|You win)"


def list_games(binary, cwd):
    result = subprocess.run(
        [binary, "--list"], cwd=cwd,
        env={**os.environ, "XDG_DATA_HOME": str(cwd / "xdg")},
        text=True, capture_output=True, check=True,
    )
    assert not result.stderr, result.stderr
    games = dict(line.split("\t", 1) for line in result.stdout.splitlines())
    assert games["minesweeper"] == "Minesweeper"
    assert {"chess", "prism-break", "stackfall"} <= games.keys()
    print("PASS: Minesweeper and all preceding cartridges in --list")


def cursor(term):
    """Read the visible cursor marker inside the board, not the status copy."""
    _, _, _, _, board = board_profile(term)
    hits = {
        (x // 2 + 1, y + 1)
        for y, row in enumerate(board)
        for x, mark in enumerate(row)
        if mark == ">"
    }
    assert len(hits) == 1, f"expected one highlighted square, got {hits}: {screen(term.data)}"
    return next(iter(hits))


def move_to(term, x, y):
    old_x, old_y = cursor(term)
    term.send(([b"l"] if x > old_x else [b"h"]) * abs(x - old_x)
              + ([b"j"] if y > old_y else [b"k"]) * abs(y - old_y))
    assert cursor(term) == (x, y)


def random_game(binary, cwd):
    with Terminal(binary, cwd, "--game", "minesweeper") as term:
        status(term, MENU)
        term.send([ENTER])
        status(term, SAFE)
        move_to(term, 6, 5)
        for key, want in ((b"h", (5, 5)), (b"k", (5, 4)), (b"l", (6, 4)), (b"j", (6, 5))):
            term.send([key])
            assert cursor(term) == want
        first = term.send([ENTER])
        status(term, ACTIVE, timeout=15)
        assert not re.search(r"(?:mine hit|game over|cartridge error)", screen(term.data), re.IGNORECASE)
        term.send([b"r"])
        status(term, MENU)
        term.send([ENTER])
        status(term, SAFE)
        move_to(term, 12, 10)
        corner_click = term.send([ENTER])
        status(term, r"(?:Safe start: L10|You win)", timeout=15)
        assert b"from L10" in term.data[corner_click:], "the clicked corner was not used for proof"
        assert b"Generating" in term.data[first:], "sliced generation never produced visible feedback"
        term.expect(r"CARTRIDGE LIBRARY", term.send([ESC]))
        term.exit(b"q")
    print("PASS: random mode, four Vim motions, first safe reveal, R and Esc")


def fixed_game(binary, cwd):
    with Terminal(binary, cwd, "--game", "minesweeper") as term:
        status(term, MENU)
        term.send([RIGHT, ENTER])
        status(term, r"Start:")
        before = screen(term.data)
        assert any(star in "".join(board_profile(term)[4]) for star in ("*", "★", "✦")), before
        assert cursor(term) == (6, 5), "Garden should start at the designated square"
        term.send([b"h", ENTER])
        status(term, r"Open the starred square first")
        assert cursor(term) == (5, 5)
        term.send([b"l", ENTER])
        status(term, ACTIVE, timeout=15)
        assert "CARTRIDGE ERROR" not in screen(term.data)

        # This is a known Garden mine. A flag must prevent opening it,
        # not merely alter a counter, and a second F must remove the flag.
        move_to(term, 5, 3)
        covered = board_profile(term)[4]
        term.send([b"f"])
        status(term, r"Flag set at E3")
        flagged = board_profile(term)[4]
        assert flagged != covered, "F did not render a flag on a covered square"
        term.send([ENTER])
        status(term, r"Remove the flag with F")
        assert board_profile(term)[4] == flagged, "Enter opened a flagged mine"
        term.send([b"f"])
        status(term, r"Flag removed at E3")
        assert board_profile(term)[4] == covered, "F did not remove the flag"
        term.send([ENTER])
        status(term, r"Mine hit at E3")
        term.send([b"n"])
        status(term, r"Start: F5")
        term.send([b"r"])
        status(term, MENU)
        term.exit(b"\x03")
    print("PASS: fixed level start, safe reveal, flag protection/toggle, mine loss and restart")


def hot_drop(binary, cwd):
    package = cwd / "mines portable"
    plugins = package / "games"
    plugins.mkdir(parents=True)
    launcher = package / binary.name
    shutil.copy2(binary, launcher)
    for name in ("prism-break.lua", "stackfall.lua", "chess.lua"):
        shutil.copy2(ROOT / "games" / name, plugins / name)
    with Terminal(launcher, cwd) as term:
        term.expect(r"CARTRIDGE LIBRARY")
        term.expect(r"Stackfall")
        assert "Minesweeper" not in screen(term.data)
        shutil.copy2(ROOT / "games/minesweeper.lua", plugins / "minesweeper.lua")
        term.expect(r"Rescanned:\s*4 ready", term.send([F5]))
        select_game(term, "Minesweeper")
        term.send([ENTER])
        status(term, MENU)
        term.send([ENTER])
        status(term, SAFE)
        term.exit(b"\x03")
    print("PASS: copying a Lua cartridge and F5 adds Minesweeper to an already-running portable binary")


def main():
    os.environ.pop("NO_COLOR", None)
    binary = Path(sys.argv[1] if len(sys.argv) > 1 else ROOT / "target/debug/termcade").resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="termcade-mines-smoke-") as tmp:
        cwd = Path(tmp)
        list_games(binary, cwd)
        random_game(binary, cwd)
        fixed_game(binary, cwd)
        hot_drop(binary, cwd)


if __name__ == "__main__":
    main()
