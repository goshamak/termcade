#!/usr/bin/env python3
"""The in-game Help is modal on the actual terminal entry point, not a mock UI."""
import argparse
from pathlib import Path
import re
import sys
import tempfile

sys.dont_write_bytecode = True
from chess_pty import board_profile, play_menu, status
from pty_smoke import DOWN, ENTER, ESC, RIGHT, ROOT, UP, Terminal, screen

HELP = b"?"
HELP_HINT = r"\?\s*(?::\s*|\s+)?(?:help|controls)"
LEFT = b"\x1b[D"
HOME, END = b"\x1b[H", b"\x1b[F"


def match(term, pattern):
    drawn = screen(term.data)
    assert re.search(pattern, drawn, re.IGNORECASE | re.MULTILINE), drawn
    return drawn


def clean_play(term, forbidden):
    term.expect(HELP_HINT)
    drawn = screen(term.data)
    assert not re.search(r"(?mi)^\s*(?:GAME\s+CONTROLS|CONTROLS|ARCADE)\s*$", drawn), drawn
    assert not re.search(forbidden, drawn, re.IGNORECASE), drawn
    assert "CARTRIDGE LIBRARY" not in drawn, drawn


def help_visible(term, game, body, general=True):
    term.expect(r"Game Controls")
    rendered = match(term, rf"\bHelp\s*/\s*{re.escape(game)}")
    assert re.search(body, " ".join(rendered.split()), re.IGNORECASE), rendered
    # The gameplay frame isn't concurrently visible in this full-screen page.
    assert not re.search(r"┌─{8,}┐", rendered), rendered
    assert re.search(r"\bEsc\b", rendered, re.IGNORECASE), rendered
    if general:
        assert re.search(r"General controls", rendered, re.IGNORECASE), rendered
        assert re.search(r"Ctrl\+C:\s*quit", rendered, re.IGNORECASE), rendered
    return rendered


def prism(binary, cwd):
    with Terminal(binary, cwd, "--game", "prism-break") as term:
        term.expect(r"Bricks:.*Space: serve")
        clean_play(term, r"A/D:\s*move")
        term.send([b"d"])
        before = board_profile(term)[4]
        term.send([HELP])
        help_visible(term, "Prism Break", r"A/D:\s*move")
        term.send([b"a", LEFT, b" ", b"r", b"p"])
        help_visible(term, "Prism Break", r"Space:\s*serve")
        term.expect(r"Bricks:.*Space: serve", term.send([ESC]))
        assert board_profile(term)[4] == before, "Help changed Prism's platform or launched the ball"
        clean_play(term, r"A/D:\s*move")
        term.send([HELP])
        help_visible(term, "Prism Break", r"Space:\s*serve")
        term.expect(r"Bricks:.*Space: serve", term.send([HELP]))
        assert board_profile(term)[4] == before, "closing via ? did not restore Prism's board"
        term.exit(b"\x03")
    print("PASS: Prism Help takes ? and Esc, blocks serve and movement, preserves board")


def stackfall(binary, cwd):
    with Terminal(binary, cwd, "--game", "stackfall") as term:
        term.expect(r"Score:\s*0")
        clean_play(term, r"hard drop")
        term.expect(r"\bPAUSED\b", term.send([b"p"]))
        before = board_profile(term)[4]
        term.send([HELP])
        help_visible(term, "Stackfall", r"(?:hard drop|soft drop)")
        term.send([b"p", b" ", RIGHT])
        term.settle(0.8)
        term.expect(r"\bPAUSED\b", term.send([ESC]))
        match(term, r"Score:\s*0")
        assert board_profile(term)[4] == before, "manual pause or falling piece was changed behind Help"
        clean_play(term, r"hard drop")
        term.send([b"p", b" "])
        term.expect(r"Score:\s*[1-9]\d*")
        term.exit(b"\x03")
    print("PASS: Stackfall keeps manual pause and score while Help blocks resume and hard drop")


def chess(binary, cwd):
    with Terminal(binary, cwd, "--game", "chess") as term:
        term.resize(32, 110)
        play_menu(term)
        term.send([ENTER])
        status(term, r"White to move.*Cursor e2")
        clean_play(term, r"Promotion:\s*arrows")
        term.send([ENTER + UP + UP + ENTER + HELP])
        help_visible(term, "Chess", r"Arrows/HJKL")
        # Normal CPU generally replies in <1 second; it must not do it during Help.
        term.settle(1.45)
        help_visible(term, "Chess", r"Arrows/HJKL")

        term.expect(r"Help / Chess", term.resize(14, 39))
        top = help_visible(term, "Chess", r"Arrows/HJKL", general=False)
        term.send([DOWN] * 6)
        bottom = match(term, r"\bHELP\b")
        assert bottom != top, "small Help page did not scroll"
        assert re.search(r"\bEsc\b", bottom, re.IGNORECASE), bottom
        term.send([UP] * 6)
        help_visible(term, "Chess", r"Arrows/HJKL", general=False)
        term.expect(r"Help / Chess", term.resize(32, 110))
        help_visible(term, "Chess", r"Arrows/HJKL")
        term.send([ESC])
        status(term, r"Black to move.*Computer thinking", timeout=2)
        status(term, r"White to move.*You played e2-e4.*Computer played [a-h][1-8]-[a-h][1-8]")
        clean_play(term, r"Promotion:\s*arrows")
        term.exit(b"\x03")
    print("PASS: Chess pauses CPU ticks in Help; 39×14 Help scrolls and survives live resize")


def minesweeper(binary, cwd):
    with Terminal(binary, cwd, "--game", "minesweeper") as term:
        term.expect(r"Choose a board:\s*\[Random\]")
        term.send([ENTER, ENTER, b"h"])
        status(term, r"First open is safe.*Cursor E5")
        clean_play(term, r"F:\s*flag")
        before = board_profile(term)[4]
        term.expect(HELP_HINT, term.resize(10, 15))
        term.expect(r"Help / Mine", term.send([HELP]))
        match(term, r"Game controls")
        term.send([END])
        match(term, r"Ctrl\+C:\s*quit")
        term.send([HOME])
        match(term, r"Game controls")
        term.expect(r"Help / Minesweeper", term.resize(32, 80))
        help_visible(term, "Minesweeper", r"F:\s*flag")
        term.send([b"l", RIGHT, b"f", ENTER])
        help_visible(term, "Minesweeper", r"Enter:\s*open")
        term.send([HELP])
        status(term, r"First open is safe.*Cursor E5")
        assert board_profile(term)[4] == before, "game received movement or Enter behind Help"
        clean_play(term, r"F:\s*flag")
        term.send([ENTER])
        status(term, r"(?:Safe start: E5|You win)", timeout=15)
        term.exit(b"\x03")
    print("PASS: Minesweeper min 15×10 Help scrolls, and blocks arrows, flags and Enter")


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("binary", nargs="?", type=Path, default=ROOT / "target/release/termcade")
    args = cli.parse_args()
    binary = args.binary.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="termcade-help-pty-") as d:
        cwd = Path(d)
        prism(binary, cwd)
        stackfall(binary, cwd)
        chess(binary, cwd)
        minesweeper(binary, cwd)


if __name__ == "__main__":
    main()
