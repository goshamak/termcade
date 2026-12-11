#!/usr/bin/env python3
"""Exercise the actual Termcade Minesweeper UI. Run from the checkout after cargo build."""
import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
from chess_pty import board_profile, status, visible_status
from pty_smoke import ENTER, ESC, F5, RIGHT, ROOT, Terminal, screen, select_game

MENU = r"\[[^\]]*(?:Random|Случайн)[^\]]*\]"
SETUP = r"Random setup"
DEFAULT = r"Random setup.*Width\s*\[12\].*Height\s*10.*Mines\s*18\s*\(auto\)"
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


def sizes(term, w, h, mines):
    return status(term, rf"Random setup.*Width\s*\[?{w}\]?.*Height\s*\[?{h}\]?.*Mines\s*{mines}\s*\(auto\)")


def enter_default(term):
    term.send([ENTER])
    status(term, DEFAULT)
    term.send([ENTER])
    status(term, SAFE)


def extent(term):
    top, bottom, left, right, _ = board_profile(term)
    return (right-left-1)//2, bottom-top-1


def logical_cursor(term):
    reachable = re.search(r"Cursor ([A-R])(\d+)", visible_status(screen(term.data)), re.IGNORECASE)
    assert reachable, screen(term.data)
    return ord(reachable.group(1).upper()) - ord("A") + 1, int(reachable.group(2))


def move_logical(term, x, y):
    old_x, old_y = logical_cursor(term)
    term.send(([b"l"] if x > old_x else [b"h"]) * abs(x - old_x)
              + ([b"j"] if y > old_y else [b"k"]) * abs(y - old_y))
    assert logical_cursor(term) == (x, y)


def configurable_board(binary, cwd, legacy=False):
    with Terminal(binary, cwd, "--game", "minesweeper", browser_prompt=legacy) as term:
        status(term, MENU)
        term.send([ENTER])
        status(term, DEFAULT)
        term.send([b"j"])
        sizes(term, 11, 10, 17)  # 16.5 rounds up, not down.
        term.send([b"b"])
        status(term, MENU)
        term.send([ENTER])
        status(term, DEFAULT)  # Cancel must not commit the speculative size.

        term.send([b"k"] * 7 + [RIGHT] + [b"\x1b[A"] * 5)
        sizes(term, 18, 14, 38)  # The extra increment checks both maxima.
        term.send([ENTER])
        status(term, r"First open is safe.*18x14.*38 mines \(auto\)")
        assert extent(term) == ((12, 10) if legacy else (18, 14))
        move_logical(term, 18, 14)
        assert cursor(term) == ((12, 10) if legacy else (18, 14))
        term.expect(SAFE, term.resize(15, 33))
        view = (12, 10) if legacy else (15, 11)
        assert extent(term) == view, "a narrow term did not select its expected panning window"
        assert cursor(term) == view
        term.expect(SAFE, term.resize(32, 80))
        status(term, r"Cursor R14")
        assert extent(term) == ((12, 10) if legacy else (18, 14))
        clicked = term.send([ENTER])
        status(term, r"(Safe start: R14|You win)", timeout=15)
        assert b"from R14" in term.data[clicked:], "proof did not use the logical corner outside the fallback view"
        term.send([b"n"])
        status(term, r"First open is safe.*18x14.*38 mines \(auto\)")
        term.send([b"b"])
        status(term, MENU)
        term.send([ENTER])
        sizes(term, 18, 14, 38)

        term.send([b"j"] * 13 + [b"l"] + [b"\x1b[B"] * 9)
        sizes(term, 6, 6, 5)  # Additional decrements check both minima.
        if not legacy:
            term.send([b"h"])
            term.expect(r"W\[6\] H6 M5", term.resize(10, 15))
            assert extent(term) == (6, 6), "minimum-size setup preview clipped its grid"
            term.expect(r"First open", term.send([ENTER]))
            term.expect(SAFE, term.resize(32, 80))
        else:
            term.send([ENTER])
        status(term, r"First open is safe.*6x6.*5 mines \(auto\)")
        assert extent(term) == ((12, 10) if legacy else (6, 6))
        resized = term.resize(10, 15)
        if legacy:
            term.expect(r"Resize|Enlarge termin", resized)
        else:
            term.expect(r"┌─{12}┐", resized)
            assert extent(term) == (6, 6), "host did not lower its required terminal size"
        term.expect(SAFE, term.resize(32, 80))
        status(term, r"Cursor C3")
        move_logical(term, 1, 1)
        term.send([ENTER])
        status(term, r"(Safe start: A1|You win)", timeout=15)
        term.exit(b"\x03")
    display = "pan fallback" if legacy else "full optional playfield"
    print(f"PASS: 18×14 and 6×6, 38/5 automatic mines, cancel, N size persistence, resize ({display})")


def random_game(binary, cwd, legacy=False):
    with Terminal(binary, cwd, "--game", "minesweeper", browser_prompt=legacy) as term:
        status(term, MENU)
        enter_default(term)
        move_to(term, 6, 5)
        for key, want in ((b"h", (5, 5)), (b"k", (5, 4)), (b"l", (6, 4)), (b"j", (6, 5))):
            term.send([key])
            assert cursor(term) == want
        first = term.send([ENTER])
        status(term, ACTIVE, timeout=15)
        assert not re.search(r"(?:mine hit|game over|cartridge error)", screen(term.data), re.IGNORECASE)
        term.send([b"r"])
        status(term, MENU)
        enter_default(term)
        move_to(term, 12, 10)
        corner_click = term.send([ENTER])
        status(term, r"(?:Safe start: L10|You win)", timeout=15)
        assert b"from L10" in term.data[corner_click:], "the clicked corner was not used for proof"
        assert b"Generating" in term.data[first:], "sliced generation never produced visible feedback"
        term.expect(r"CARTRIDGE LIBRARY", term.send([ESC]))
        term.exit(b"q")
    print("PASS: random mode, four Vim motions, first safe reveal, R and Esc")


def fixed_game(binary, cwd, legacy=False):
    with Terminal(binary, cwd, "--game", "minesweeper", browser_prompt=legacy) as term:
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
        wave_start = term.send([ENTER])
        wave = status(term, r"Blast wave from E3")
        assert "Game over" not in wave, wave
        assert b"@@" in term.data[wave_start:], "blast origin was not drawn"
        assert board_profile(term)[4] != covered, "blast changed no board cells"
        status(term, r"Mine hit at E3.*Game over")
        loss = "".join(board_profile(term)[4])
        assert loss.count("*") == 9 and "!" in loss, "Garden's nine other mines were not all shown"
        term.send([b"n"])
        status(term, r"Start: F5")
        term.send([b"r"])
        status(term, MENU)
        term.exit(b"\x03")
    print("PASS: fixed level start, safe reveal, flag protection/toggle, mine loss and restart")


def hot_drop(binary, cwd, legacy=False):
    package = cwd / "mines portable"
    plugins = package / "games"
    plugins.mkdir(parents=True)
    launcher = package / binary.name
    shutil.copy2(binary, launcher)
    for name in ("prism-break.lua", "stackfall.lua", "chess.lua"):
        shutil.copy2(ROOT / "games" / name, plugins / name)
    with Terminal(launcher, cwd, browser_prompt=legacy) as term:
        term.expect(r"CARTRIDGE LIBRARY")
        term.expect(r"Stackfall")
        assert "Minesweeper" not in screen(term.data)
        shutil.copy2(ROOT / "games/minesweeper.lua", plugins / "minesweeper.lua")
        term.expect(r"Rescanned:\s*4 ready", term.send([F5]))
        select_game(term, "Minesweeper")
        term.send([ENTER])
        status(term, MENU)
        enter_default(term)
        term.exit(b"\x03")
    print("PASS: copying a Lua cartridge and F5 adds Minesweeper to an already-running portable binary")


def main():
    os.environ.pop("NO_COLOR", None)
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("binary", nargs="?", type=Path, default=ROOT / "target/debug/termcade")
    cli.add_argument("--legacy", action="store_true", help="expect the old fixed 12x10 panning viewport")
    args = cli.parse_args()
    binary = args.binary.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="termcade-mines-smoke-") as tmp:
        cwd = Path(tmp)
        list_games(binary, cwd)
        # An API v1 host predating the browser option expects no extra flag.
        random_game(binary, cwd, args.legacy)
        configurable_board(binary, cwd, args.legacy)
        fixed_game(binary, cwd, args.legacy)
        hot_drop(binary, cwd, args.legacy)


if __name__ == "__main__":
    main()
