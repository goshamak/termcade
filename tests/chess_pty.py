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
from pty_smoke import CSI, ENTER, ESC, F5, RIGHT, ROOT, UP, Terminal, screen, select_game

MODE = r"Mode:\s*\[Play\]\s*/\s*Training\s*/\s*Piece Style"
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


def visible_status(rendered):
    side = sidebar(rendered)
    if side:
        return side
    try:
        _, bottom, _, _ = board_roi(rendered)
    except StopIteration:
        return ""
    return " ".join(line.strip() for line in rendered.splitlines()[bottom + 1 :])


def board_roi(rendered):
    """Coordinates exclude the border, side panel, and footer."""
    lines = rendered.splitlines()
    top = next(i for i, line in enumerate(lines) if re.search(r"┌─{8,}┐", line))
    border = re.search(r"┌─{8,}┐", lines[top])
    left, right = border.start(), border.end() - 1
    expected_bottom = "└" + "─" * (right - left - 1) + "┘"
    bottom = next(i for i in range(top + 1, len(lines)) if lines[i][left : right + 1] == expected_bottom)
    return top, bottom, left, right


def board_profile(term):
    rendered = screen(term.data)
    top, bottom, left, right = board_roi(rendered)
    lines = rendered.splitlines()
    pixels = tuple(line[left + 1 : right] for line in lines[top + 1 : bottom])
    return top, bottom, left, right, pixels


def paint_cells(data):
    """Track per-character foreground/background on the final PTY screen."""
    cells = {}
    row = col = 0
    foreground = background = None

    def write(chunk):
        nonlocal row, col
        for ch in chunk.decode("utf-8", "replace"):
            if ch == "\r":
                col = 0
            elif ch == "\n":
                row += 1
            elif ch.isprintable():
                cells.setdefault(row, {})[col] = (ch, foreground, background)
                col += 1

    start = 0
    for command in CSI.finditer(data):
        write(data[start : command.start()])
        code = command.group()[2:]
        if code.endswith((b"H", b"f")):
            coords = (code[:-1] + b";").split(b";")
            row, col = int(coords[0] or b"1") - 1, int(coords[1] or b"1") - 1
        elif code in (b"2J", b"?1049h", b"?1049l"):
            cells.clear()
        elif code in (b"K", b"0K"):
            cells[row] = {x: attrs for x, attrs in cells.get(row, {}).items() if x < col}
        elif code in (b"m", b"0m"):
            foreground = background = None
        elif code == b"39m":
            foreground = None
        elif code == b"49m":
            background = None
        elif code.startswith(b"38;5;") and code.endswith(b"m"):
            foreground = int(code[5:-1])
        elif code.startswith(b"48;5;") and code.endswith(b"m"):
            background = int(code[5:-1])
        start = command.end()
    write(data[start:])
    return cells


def board_colors(term, accept_highlight=False):
    data = paint_cells(term.data)
    top, bottom, left, right, _ = board_profile(term)
    field = []
    for y in range(top + 1, bottom):
        field.extend(attrs for x, attrs in data.get(y, {}).items() if left < x < right)
    backgrounds = {bg for _, _, bg in field}
    piece_colors = {fg for ch, fg, bg in field if ch.strip() and bg in (235, 239)}
    assert {239, 235} <= backgrounds, backgrounds
    assert {81, 252} <= piece_colors, piece_colors
    if accept_highlight:
        assert 24 in backgrounds, "missing cursor highlight"


def sprite_edge_ink(ch):
    """Decode the ink occupying the left/right/top/bottom of a terminal glyph."""
    blocks = " ▘▝▀▖▌▞▛▗▚▐▜▄▙▟█"
    if "\u2801" <= ch <= "\u28ff":
        bits = ord(ch) - 0x2800
        return tuple(bool(bits & edge) for edge in (0x47, 0xB8, 0x09, 0xC0))
    if ch in blocks:
        bits = blocks.index(ch)
        return tuple(bool(bits & edge) for edge in (0b0101, 0b1010, 0b0011, 0b1100))
    return (
        True,
        True,
        ch not in "─═╴╶╷┌┐┬╭╮",
        ch not in "─═╴╶┴└┘╰╯╚╝",
    )


def assert_opening_piece_gutters(term, style, width, height):
    cells = paint_cells(term.data)
    top, bottom, left, right, _ = board_profile(term)
    cols = (right - left + 1 - 6) // 8
    rows = (bottom - top - 3) // 8
    expected = {(80, 24): (4, 2), (132, 48): (10, 5)}
    assert (cols, rows) == expected[width, height], (style, cols, rows)
    edges = {}
    for rank in (0, 1, 6, 7):
        for file in range(8):
            y = top + 2 + rank * rows
            x = left + 3 + file * cols
            tile = [
                [cells[yy][xx] for xx in range(x, x + cols)]
                for yy in range(y, y + rows)
            ]
            ink = [[sprite_edge_ink(ch) for ch, _, _ in row] for row in tile]
            expected_bg = 235 if (rank + file) % 2 else 239
            expected_fg = 81 if rank < 2 else 252
            assert all(bg == expected_bg for row in tile for _, _, bg in row), (style, rank, file)
            marks = [(ch, fg) for row in tile for ch, fg, _ in row if ch != " "]
            assert marks and all(fg == expected_fg for _, fg in marks), (style, rank, file, marks)
            sides = (
                any(row[0][0] for row in ink),
                any(row[-1][1] for row in ink),
                any(pixel[2] for pixel in ink[0]),
                any(pixel[3] for pixel in ink[-1]),
            )
            assert not any(sides[:2]), (
                "piece touches a file boundary", style, width, height, rank, file, sides
            )
            if rows >= 5:
                assert not any(sides[2:]), (
                    "large piece touches a rank boundary", style, width, height, rank, file, sides
                )
            edges[rank, file] = sides

    # All adjacent pieces on both sides of the opening position, including
    # pawns the same color as the row of pieces immediately beside them.
    horizontal, vertical = 0, 0
    for (rank, file), piece in edges.items():
        beside = edges.get((rank, file + 1))
        below = edges.get((rank + 1, file))
        if beside is not None:
            horizontal += 1
            assert not (piece[1] and beside[0]), (
                "touching opening files", style, width, height, rank, file
            )
        if below is not None:
            vertical += 1
            assert not (piece[3] and below[2]), (
                "touching opening ranks", style, width, height, rank, file
            )
    assert (horizontal, vertical) == (28, 16)


def art_pixels(art):
    return sum(("\u2500" <= ch <= "\u259f") or ("\u2801" <= ch <= "\u28ff") for ch in art)


def status(term, needle, timeout=10):
    pattern = re.compile(needle, re.IGNORECASE)
    deadline = time.monotonic() + timeout
    while True:
        rendered = screen(term.data)
        assert "CARTRIDGE ERROR" not in rendered, rendered
        current = visible_status(rendered)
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
        assert sum("\u2580" <= ch <= "\u259f" for ch in rendered) > 32, rendered
        board_colors(term, accept_highlight=True)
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

def style_menu(term, code):
    term.send([b"h"])
    status(term, r"Mode:\s*Play\s*/\s*Training\s*/\s*\[Piece Style\]")
    term.send([ENTER])
    status(term, rf"Style:\s*\[{code}\b")


def style_workflow(binary, cwd):
    with Terminal(binary, cwd, "--game", "chess") as term:
        term.resize(24, 80)
        status(term, MODE)
        style_menu(term, "D")
        term.resize(14, 39)
        status(term, r"Style D\s*\|\s*Enter apply / B cancel")
        assert sum("♔" <= ch <= "♟" for line in board_profile(term)[4] for ch in line) == 32
        term.resize(24, 80)
        status(term, r"Style:\s*\[D\b")
        # All six previews must change the actual shapes, not just the footer.
        by_size = {}
        for rows, columns in ((24, 80), (48, 132)):
            term.resize(rows, columns)
            samples = {}
            for n, code in enumerate("DEFABC"):
                if n:
                    # Right arrow, Vim down/right, and cursor wrapping.
                    term.send([RIGHT if n % 2 else b"j"])
                status(term, rf"Style:\s*\[{code}\b")
                term.settle()
                _, _, _, _, pixels = board_profile(term)
                samples[code] = pixels
                art = "".join(pixels)
                assert art_pixels(art) > 32, (code, rows, columns, art)
                board_colors(term)
                assert_opening_piece_gutters(term, code, columns, rows)
                if code in "ABC":
                    assert any("\u2801" <= ch <= "\u28ff" for ch in art), (code, art)
                if code == "D":
                    assert any("\u2580" <= ch <= "\u259f" for ch in art), (code, art)
                if code == "E":
                    assert any("\u2500" <= ch <= "\u257f" for ch in art), (code, art)
                if code == "F":
                    assert any("\u2580" <= ch <= "\u259f" for ch in art), (code, art)
                    assert any("\u25a0" <= ch <= "\u25ff" for ch in art), (code, art)
            assert len(set(samples.values())) == 6, f"not all shapes differed at {columns}×{rows}"
            by_size[rows, columns] = samples
            term.send([b"l"])
            status(term, r"Style:\s*\[D\b")

        reference = by_size[48, 132]
        term.send([b"l"])
        status(term, r"Style:\s*\[E\b")
        assert board_profile(term)[4] == reference["E"]
        term.send([b"b"])
        status(term, r"Kept:\s*D\b")
        assert board_profile(term)[4] == reference["D"], "cancel did not restore D visibly"
        term.send([ENTER, b"l", b"l"])
        status(term, r"Style:\s*\[F\b")
        term.send([ENTER])
        status(term, r"Applied:\s*F\b")
        assert board_profile(term)[4] == reference["F"], "applied F does not match its preview"

        # Preview styling is visible in real games and lessons, not only setup.
        term.send([RIGHT])
        play_menu(term)
        term.send([ENTER])
        status(term, r"White to move")
        assert board_profile(term)[4] == reference["F"], "Play ignored the applied artwork"
        board_colors(term, accept_highlight=True)
        term.send([b"r"])
        status(term, MODE)
        style_menu(term, "F")
        term.send([b"b", RIGHT, RIGHT, ENTER, ENTER])
        status(term, r"I hint")
        assert board_profile(term)[4] == reference["F"], "Training ignored the applied artwork"
        board_colors(term, accept_highlight=True)
        term.expect(r"CARTRIDGE LIBRARY", term.send([ESC]))
        term.expect(r"Rescanned", term.send([F5]))
        term.send([ENTER])
        status(term, MODE)
        style_menu(term, "F")
        term.send([RIGHT])
        status(term, r"Style:\s*\[A\b")
        term.expect(r"CARTRIDGE LIBRARY", term.send([ESC]))
        term.send([ENTER])
        status(term, MODE)
        style_menu(term, "F")  # Leaving mid-preview may not replace confirmed F.
        term.exit(b"\x03")

    with Terminal(binary, cwd, "--game", "chess") as term:
        term.resize(24, 80)
        status(term, MODE)
        style_menu(term, "D")
        assert board_profile(term)[4] == by_size[24, 80]["D"], "a fresh process did not restore D"
        term.exit(b"\x03")
    print("PASS: A–F previews, 28 horizontal/16 vertical opening gaps at both sizes, colors, cancel/apply, Play/Training, R/Esc/F5 and fresh D")


def no_color(binary, cwd):
    os.environ["NO_COLOR"] = "1"
    try:
        with Terminal(binary, cwd, "--game", "chess") as term:
            term.resize(48, 132)
            status(term, MODE)
            style_menu(term, "D")
            term.expect(r"Chess\s*/\s*NO_COLOR")
            rendered = screen(term.data)
            top, bottom, left, right = board_roi(rendered)
            rows = (bottom - top - 3) // 8
            cols = (right - left + 1 - 6) // 8
            lines = rendered.splitlines()

            def rook(rank):
                start = top + 2 + rank * rows
                return tuple(line[left + 3 : left + 3 + cols] for line in lines[start : start + rows])

            dark, light = rook(0), rook(7)
            assert dark != light and all(art_pixels("".join(piece)) > 0 for piece in (dark, light))
            assert not re.search(rb"\x1b\[[34]8;5;\d+m", term.data), "NO_COLOR emitted palette escapes"
            term.exit(b"\x03")
    finally:
        os.environ.pop("NO_COLOR", None)
    print("PASS: NO_COLOR disables palette and distinguishes both sides with monochrome piece textures")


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
        dots = art_pixels("".join(board_profile(term)[4]))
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
        style_workflow(binary, cwd)
        no_color(binary, cwd)
        hot_drop(binary, cwd)


if __name__ == "__main__":
    main()
