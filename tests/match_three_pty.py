#!/usr/bin/env python3
"""Read and play Match Three through the real ANSI terminal, not a private Lua hook."""
import argparse
import collections
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time

sys.dont_write_bytecode = True
from chess_pty import board_roi, visible_status
from pty_smoke import DOWN, ENTER, ESC, F5, RIGHT, ROOT, UP, Terminal, screen, select_game
from web_pty import absent_after_exit, selected, terminal, web_from_term

TITLE = "Match Three"
STATUS = r"Score:\s*(\d+)\s*/\s*(\d+)\s*\|\s*Left:\s*(\d+)"
START = r"Score:\s*0\s*/\s*1000\s*\|\s*Left:\s*20"
GEMS = {"<>", "()", "/\\", "{}", "[]", "**"}
SIZE = 8
VIM = {(-1,0): b"h", (1,0): b"l", (0,-1): b"k", (0,1): b"j"}
ARROWS = {(-1,0): b"\x1b[D", (1,0): RIGHT, (0,-1): UP, (0,1): DOWN}


def print_cells(rendered):
    top, bottom, left, right = board_roi(rendered)
    assert (right-left-1, bottom-top-1) == (32, 8), (top, bottom, left, right)
    return tuple(
        tuple(line[left + 1 + 4*x : left + 5 + 4*x] for x in range(SIZE))
        for line in rendered.splitlines()[top + 1 : bottom]
    )


def board(rendered):
    items = tuple(tuple(cell[1:3] for cell in row) for row in print_cells(rendered))
    assert all(gem in GEMS for row in items for gem in row), items
    return items


def coordinate(xy):
    return chr(ord("A") + xy[0]) + str(xy[1] + 1)


def cursor(rendered):
    hits = [(x,y) for y,row in enumerate(print_cells(rendered)) for x,cell in enumerate(row)
            if cell[0] == "[" and cell[-1] == "]"]
    assert len(hits) == 1, hits
    return hits[0]


def counters(rendered):
    match = re.search(STATUS, visible_status(rendered))
    assert match, visible_status(rendered)
    return tuple(map(int, match.groups()))


def changed(a, b):
    return {(x,y) for y in range(SIZE) for x in range(SIZE) if a[y][x] != b[y][x]}


def swaps(board):
    for y in range(SIZE):
        for x in range(SIZE):
            for dx, dy in ((1,0),(0,1)):
                nx, ny = x+dx, y+dy
                if nx < SIZE and ny < SIZE and board[y][x] != board[ny][nx]:
                    copy = [list(row) for row in board]
                    copy[y][x], copy[ny][nx] = copy[ny][nx], copy[y][x]
                    yield (x,y), (nx,ny), copy


def matches(board):
    """Independent oracle: scan contiguous horizontal and vertical runs."""
    result = set()
    for axis in (True, False):
        for across in range(SIZE):
            refs = [(offset,across) if axis else (across,offset) for offset in range(SIZE)]
            start = 0
            while start < SIZE:
                x,y = refs[start]
                tile = board[y][x]
                end = start + 1
                while end < SIZE:
                    xx, yy = refs[end]
                    if board[yy][xx] != tile:
                        break
                    end += 1
                if tile is not None and end-start >= 3:
                    result.update(refs[start:end])
                start = end
    return result


def cascade_possible(swapped, first_match):
    """After removing a match, project existing gems through gravity, no RNG."""
    falling = [[None] * SIZE for _ in range(SIZE)]
    for x in range(SIZE):
        dest = SIZE - 1
        for y in reversed(range(SIZE)):
            if (x,y) not in first_match:
                falling[dest][x] = swapped[y][x]
                dest -= 1
    return bool(matches(falling))


def pairs(initial):
    good, bad, guaranteed_cascade = None, None, None
    assert not matches(initial), "a stable board contains an uncleared match"
    for source, target, swapped in swaps(initial):
        hit = matches(swapped)
        if hit:
            good = good or (source,target)
            if cascade_possible(swapped, hit):
                guaranteed_cascade = guaranteed_cascade or (source,target)
        else:
            bad = bad or (source,target)
    assert good is not None, "stable board has no legal scoring swap"
    assert bad is not None, "fixture found no adjacent pair that should revert"
    return guaranteed_cascade or good, bad, guaranteed_cascade is not None


def path(from_xy, to_xy, keys=VIM):
    dx, dy = to_xy[0] - from_xy[0], to_xy[1] - from_xy[1]
    return [keys[((1 if dx > 0 else -1), 0)]] * abs(dx) + [keys[(0, 1 if dy > 0 else -1)]] * abs(dy)


def clamped_to(term, xy, use=VIM):
    # Going one board width in both directions fixes the position regardless of
    # the cartridge's starting cursor. Operations are real terminal key events.
    keys = [use[-1,0]] * SIZE + [use[0,-1]] * SIZE + path((0,0), xy, use)
    term.send([b"".join(keys)])
    assert cursor(screen(term.data)) == xy


def phase_of(rendered):
    value = visible_status(rendered)
    for name, rule in {
        "swap": r"Swap(?:ping)?",
        "match": r"Match(?:ed|es|ing)?",
        "clear": r"Clear",
        "fall": r"(?:Fall(?:ing)?|Settl(?:e|ing))",
        "shuffle": r"Shuffling",
    }.items():
        if re.search(rf"(?:^|\|)\s*{rule}\b", value, re.IGNORECASE):
            return name
    return None


def animate(term, action, before):
    """Collect real intermediate screens as the cartridge progresses in ticks."""
    start = term.checkpoint()
    os.write(term.master, action)
    snapshots = collections.defaultdict(set)
    order, awards = [], {}
    goal = time.monotonic() + 8
    while time.monotonic() < goal:
        term.collect(0.012)
        if len(term.data) == start:
            continue
        drawn = screen(term.data)
        phase = phase_of(drawn)
        if phase:
            snapshots[phase].add(print_cells(drawn))
            if phase == "match":
                match = re.search(r"Match\s+(\d+)\s*\|\s*x(\d+)", visible_status(drawn))
                if match:
                    count, multiplier = map(int, match.groups())
                    awards[multiplier] = count * 10 * multiplier
            if not order or order[-1] != phase:
                order.append(phase)
        else:
            try:
                progress = counters(drawn)
                whole = board(drawn)
            except AssertionError:
                continue
            if "fall" in snapshots and progress[2] == before[2]-1 and progress[0] > before[0]:
                return whole, progress, order, snapshots, awards
    raise AssertionError(f"swap animation failed to settle; phases={order}, status={visible_status(screen(term.data))}")


def listing(binary, cwd):
    result = subprocess.run([binary,"--list"], cwd=cwd, capture_output=True, text=True, check=True, timeout=5)
    entries = dict(row.split("\t",1) for row in result.stdout.splitlines())
    assert entries["match-three"] == TITLE
    assert {"2048", "chess", "minesweeper", "prism-break", "stackfall"} <= entries.keys()
    assert not result.stderr, result.stderr


def play(binary, cwd):
    listing(binary, cwd)
    with Terminal(binary, cwd, "--game", "match-three") as term:
        term.expect(START)
        for attempt in range(6):
            initial = board(screen(term.data))
            first = counters(screen(term.data))
            good, bad, have_cascade = pairs(initial)
            if have_cascade or attempt == 5:
                break
            term.expect(START, term.send([b"r"]))

        # X must discard the first selection: Enter on its scoring neighbor
        # after cancel may not accidentally trigger a known valid swap.
        source, target = good
        clamped_to(term, source)
        term.expect(rf"Picked {coordinate(source)}", term.send([ENTER]))
        term.send([b"x", *path(source,target)])
        assert cursor(screen(term.data)) == target
        term.expect(rf"Picked {coordinate(target)}", term.send([ENTER]))
        assert phase_of(screen(term.data)) is None
        assert board(screen(term.data)) == initial and counters(screen(term.data)) == first
        term.send([b"x"])

        source, target = bad
        clamped_to(term, source)
        term.expect(rf"Picked {coordinate(source)}", term.send([ENTER]))
        term.send(path(source,target))
        assert cursor(screen(term.data)) == target
        term.expect("No match", term.send([b" "]))
        assert board(screen(term.data)) == initial and counters(screen(term.data)) == first
        term.send([b"x"])

        source, target = good
        clamped_to(term, source, use=ARROWS)
        term.expect(rf"Picked {coordinate(source)}", term.send([b" "]))
        term.send(path(source,target,ARROWS))
        assert cursor(screen(term.data)) == target
        after, progress, order, views, awards = animate(term, ENTER, first)
        assert tuple(sorted(awards)) == tuple(range(1, order.count("match") + 1)), (order, awards)
        assert sum(awards.values()) == progress[0] - first[0], (awards, progress)
        assert after != initial and len(changed(initial, after)) >= 3
        assert not matches(after)
        assert order.index("swap") < order.index("match") < order.index("fall"), order
        assert len(views["fall"]) >= 2, "no visible fall progression"
        if have_cascade:
            assert order.count("match") >= 2, order

        term.expect(r"┌─{32}┐", term.resize(12,35))
        assert board(screen(term.data)) == after
        term.expect(r"Resize|Enlarge", term.resize(11,35))
        term.expect(r"┌─{32}┐", term.resize(45,132))
        assert board(screen(term.data)) == after and counters(screen(term.data)) == progress
        term.expect(r"\?\s+help")
        term.expect(r"Help / Match Three", term.send([b"?"]))
        term.expect(r"HJKL")
        term.send([LEFT, ENTER, b"x"])
        term.expect(STATUS, term.send([ESC]))
        assert board(screen(term.data)) == after and counters(screen(term.data)) == progress
        term.expect(START, term.send([b"r"]))
        assert not matches(board(screen(term.data)))
        term.exit(b"\x03")
    print(f"PASS: real valid and rejected swaps, animated phases {order}, score/turn, 35×12, resize, help and R")


LEFT = ARROWS[-1,0]


def monochrome(binary, cwd):
    old = os.environ.get("NO_COLOR")
    os.environ["NO_COLOR"] = "1"
    try:
        with Terminal(binary, cwd, "--game", "match-three") as term:
            term.expect(START)
            cells = board(screen(term.data))
            assert len({gem for row in cells for gem in row}) >= 5
            assert not re.search(rb"\x1b\[[34]8;5;\d+m", term.data)
            term.exit(b"\x03")
    finally:
        if old is None:
            os.environ.pop("NO_COLOR", None)
        else:
            os.environ["NO_COLOR"] = old
    print("PASS: gem silhouettes are readable in NO_COLOR without palette escapes")


def drop_in(binary, cwd):
    package = cwd / "portable"
    games = package / "games"
    games.mkdir(parents=True)
    launcher = package / binary.name
    shutil.copy2(binary, launcher)
    for name in ("2048.lua","chess.lua","minesweeper.lua","prism-break.lua","stackfall.lua"):
        shutil.copy2(ROOT / "games" / name, games / name)
    with Terminal(launcher,cwd) as term:
        term.expect(r"CARTRIDGE LIBRARY")
        term.expect("Stackfall")
        assert TITLE not in screen(term.data)
        shutil.copy2(ROOT/"games/match-three.lua", games/"match-three.lua")
        term.expect(r"Rescanned:\s*6 ready", term.send([F5]))
        select_game(term,TITLE)
        term.expect(START,term.send([ENTER]))
        assert not matches(board(screen(term.data)))
        term.exit(b"\x03")
    print("PASS: existing copied executable discovers and opens Match Three after F5")


def browser_game(binary, cwd):
    with terminal(binary, cwd, "--web") as term:
        browser = web_from_term(term)
        select_game(term,TITLE)
        with browser.frames() as frames:
            frames.expect(selected(TITLE))
            browser.key("enter")
            first = frames.expect(START)
            initial = board(first)
            term.expect(START)
            assert board(screen(term.data)) == initial
            source, target = pairs(initial)[0]
            clamped_to(term, source)
            browser.key("enter")
            # Physical TTY navigation, then browser makes the swap in the same session.
            term.send(path(source,target))
            browser.key("space")
            finished = frames.expect(
                r"Score:\s*[1-9]\d*/1000\s*\|\s*Left:\s*19",
                where=lambda drawn: visible_status(drawn) if phase_of(drawn) is None else "",
            )
            term.settle(0.12)
            assert board(finished) == board(screen(term.data))
            browser.key("esc")
            frames.expect(r"CARTRIDGE LIBRARY")
            term.exit(b"q")
        absent_after_exit(browser.port)
    print("PASS: browser and physical terminal share a Match Three swap, score and board")


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("binary", nargs="?", type=Path, default=ROOT / "target/release/termcade")
    cli.add_argument("--browser", action="store_true", help="also launch the 127.0.0.1 browser view")
    args = cli.parse_args()
    binary = args.binary.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="termcade-match-three-pty-") as tmp:
        cwd = Path(tmp)
        play(binary,cwd)
        monochrome(binary,cwd)
        drop_in(binary,cwd)
        if args.browser:
            browser_game(binary,cwd)


if __name__ == "__main__":
    main()
