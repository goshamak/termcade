#!/usr/bin/env python3
"""2048 rules and drop-in compatibility through a real Termcade PTY."""
import argparse
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
from chess_pty import board_roi
from pty_smoke import DOWN, ENTER, ESC, F5, RIGHT, ROOT, UP, Terminal, screen, select_game
from web_pty import absent_after_exit, selected, terminal, web_from_term

LEFT = b"\x1b[D"
SCORE = r"Score:\s*(\d+)\s*\|\s*Best:\s*(\d+)\s*\|\s*Moves:\s*(\d+)"
ZERO = r"Score:\s*0\s*\|\s*Best:\s*\d+\s*\|\s*Moves:\s*0"
ARROWS = {"left": LEFT, "right": RIGHT, "up": UP, "down": DOWN}
VIM = {"left": b"h", "right": b"l", "up": b"k", "down": b"j"}
TITLE = "2048"


def score(rendered):
    match = re.search(SCORE, rendered)
    assert match, f"no 2048 scoreboard: {rendered}"
    points, best, moves = (int(part) for part in match.groups())
    return points, best, moves


def board(rendered):
    top, bottom, left, right = board_roi(rendered)
    assert (right-left-1, bottom-top-1) == (30, 7), (top, bottom, left, right)
    grid, dividers = [], 0
    for line in rendered.splitlines()[top + 1 : bottom]:
        interior = line[left + 1 : right].strip()
        if "|" in interior:
            # API v1 hosts lacking tile.face render padding as harmless
            # extra dots. Their numeric cells must still read identically.
            cells = [cell.replace(".", "").strip() for cell in interior.strip("|").split("|")]
            if len(cells) == 4 and all(re.fullmatch(r"\d*", c) for c in cells):
                grid.append(tuple(int(c) if c else 0 for c in cells))
        elif "-" in interior:
            dividers += 1
    assert len(grid) == 4 and dividers == 3, rendered
    assert all(cell == 0 or cell >= 2 and cell & (cell - 1) == 0 for row in grid for cell in row)
    return tuple(grid)


def state(rendered):
    cells, counters = board(rendered), score(rendered)
    assert counters[1] == max(max(row) for row in cells), (cells, counters)
    return cells, counters


def planned(before, direction):
    """Independent deliberately simple oracle: collapse an ordered line once."""
    output = [[0] * 4 for _ in range(4)]
    gained = 0
    for line in range(4):
        steps = list(range(4))
        if direction in ("right", "down"):
            steps.reverse()
        positions = [(line,i) if direction in ("left","right") else (i,line) for i in steps]
        source = [before[y][x] for y,x in positions if before[y][x]]
        collapsed = []
        i = 0
        while i < len(source):
            number = source[i]
            if i + 1 < len(source) and number == source[i+1]:
                number *= 2
                gained += number
                i += 1
            collapsed.append(number)
            i += 1
        for (y,x), value in zip(positions, collapsed):
            output[y][x] = value
    return tuple(tuple(row) for row in output), gained


def movement(before, after, key):
    cells, (old_points, _, old_moves) = before
    new_cells, (new_points, _, new_moves) = after
    merged, earned = planned(cells, key)
    moved = merged != cells
    assert new_moves == old_moves + moved, (key, old_moves, new_moves, cells)
    assert new_points == old_points + earned, (key, old_points, new_points, earned)
    if moved:
        changes = [
            (merged[y][x], new_cells[y][x])
            for y in range(4) for x in range(4)
            if merged[y][x] != new_cells[y][x]
        ]
        assert changes in ([(0,2)], [(0,4)]), (key, "board/one-spawn", changes, merged, new_cells)
    else:
        assert new_cells == cells
    return moved


def initial(rendered):
    cells, counts = state(rendered)
    assert counts[0] == counts[2] == 0, counts
    occupied = [cell for row in cells for cell in row if cell]
    assert len(occupied) == 2 and all(cell in (2,4) for cell in occupied), cells
    return cells, counts


def listing(binary, cwd):
    output = subprocess.run([binary, "--list"], cwd=cwd, capture_output=True, text=True, check=True, timeout=4)
    entries = dict(row.split("\t", 1) for row in output.stdout.splitlines())
    assert entries["2048"] == "2048" and {"chess", "minesweeper", "prism-break", "stackfall"} <= entries.keys()
    assert not output.stderr, output.stderr


def play(binary, cwd, legacy=False):
    listing(binary, cwd)
    with Terminal(binary, cwd, "--game", "2048", browser_prompt=legacy) as term:
        term.expect(ZERO)
        previous = initial(screen(term.data))
        moves, merges = 0, 0
        for binding in (ARROWS, VIM, ARROWS, VIM):
            for direction, key in binding.items():
                term.send([key])
                actual = state(screen(term.data))
                moves += movement(previous, actual, direction)
                merges += actual[1][0] > previous[1][0]
                previous = actual
        assert moves >= 4 and merges >= 1, (moves, merges)

        term.expect(r"┌─{30}┐", term.resize(11, 33))
        assert board(screen(term.data)) == previous[0], "minimum-window board changed"
        term.expect(r"Resize|Enlarge", term.resize(10, 33))
        term.expect(r"┌─{30}┐", term.resize(45, 132))
        assert state(screen(term.data)) == previous, "resize lost score or tiles"

        if not legacy:
            term.expect(r"\?\s+help")
            term.expect(r"Help / 2048", term.send([b"?"]))
            term.expect(r"Game controls")
            term.expect(r"HJKL")
            term.send([LEFT, b"l", b" "])
            term.expect(r"Score:", term.send([ESC]))
            assert state(screen(term.data)) == previous, "help propagated key input"
        term.expect(ZERO, term.send([b"r"]))
        initial(screen(term.data))
        term.exit(b"\x03")
    print(f"PASS: {'legacy' if legacy else 'current'} 2048 arrow/Vim oracle, score/merges/spawn, 33×11, resize, restart")


def drop_in(binary, cwd, legacy=False):
    package = cwd / ("legacy drop" if legacy else "current drop")
    games = package / "games"
    games.mkdir(parents=True)
    launcher = package / binary.name
    shutil.copy2(binary, launcher)
    for file in ("chess.lua", "minesweeper.lua", "prism-break.lua", "stackfall.lua"):
        shutil.copy2(ROOT / "games" / file, games / file)
    with Terminal(launcher, cwd, browser_prompt=legacy) as term:
        term.expect(r"CARTRIDGE LIBRARY")
        term.expect(r"Stackfall")
        assert not re.search(r"(?m)^\s*[> ]+\d+\s+2048\b", screen(term.data)), screen(term.data)
        shutil.copy2(ROOT / "games/2048.lua", games / "2048.lua")
        term.expect(r"Rescanned:\s*5 ready", term.send([F5]))
        select_game(term, TITLE)
        term.expect(ZERO, term.send([ENTER]))
        fresh = initial(screen(term.data))
        direction = next(key for key in VIM if planned(fresh[0], key)[0] != fresh[0])
        term.send([VIM[direction]])
        assert movement(fresh, state(screen(term.data)), direction)
        term.exit(b"\x03")
    print(f"PASS: {'legacy' if legacy else 'current'} copied binary loads and plays 2048.lua via F5 without rebuild")


def browser_game(binary, cwd):
    with terminal(binary, cwd, "--web") as term:
        browser = web_from_term(term)
        select_game(term, TITLE)
        with browser.frames() as frames:
            frames.expect(selected(TITLE))
            browser.key("enter")
            first = initial(frames.expect(ZERO))
            term.expect(ZERO)
            assert initial(screen(term.data)) == first
            direction = next(key for key in ARROWS if planned(first[0], key)[0] != first[0])
            browser.key(direction)
            second = state(frames.expect(r"Moves:\s*1\b"))
            term.expect(r"Moves:\s*1\b")
            assert movement(first, second, direction)
            assert state(screen(term.data)) == second

            local = next(key for key in VIM if planned(second[0], key)[0] != second[0])
            term.send([VIM[local]])
            third = state(frames.expect(r"Moves:\s*2\b"))
            assert movement(second, third, local)
            assert state(screen(term.data)) == third
            browser.key("?")
            frames.expect(r"Help / 2048")
            term.expect(r"Help / 2048")
            term.send([ESC])
            assert state(frames.expect(r"Moves:\s*2\b")) == third
            browser.key("esc")
            frames.expect(r"CARTRIDGE LIBRARY")
            term.exit(b"q")
        absent_after_exit(browser.port)
    print("PASS: browser arrow and terminal Vim move share the exact same 2048 board/score, with synchronized Help")


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("binary", nargs="?", type=Path, default=ROOT / "target/release/termcade")
    cli.add_argument("--legacy", type=Path, help="older executable without --no-web")
    cli.add_argument("--browser", action="store_true", help="also bind and use 127.0.0.1")
    args = cli.parse_args()
    binary = args.binary.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="termcade-2048-pty-") as temp:
        cwd = Path(temp)
        play(binary, cwd)
        drop_in(binary, cwd)
        if args.legacy:
            legacy = args.legacy.resolve(strict=True)
            play(legacy, cwd, legacy=True)
            drop_in(legacy, cwd, legacy=True)
        if args.browser:
            browser_game(binary, cwd)


if __name__ == "__main__":
    main()
