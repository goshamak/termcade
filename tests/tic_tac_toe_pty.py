#!/usr/bin/env python3
"""Unix PTY regression for the Tic-Tac-Toe cartridge and portable loading."""
import argparse
import os
from pathlib import Path
import re
import shutil
import sys
import tempfile

sys.dont_write_bytecode = True
from chess_pty import board_roi, visible_status
from pty_smoke import DOWN, ENTER, ESC, F5, RIGHT, ROOT, UP, Terminal, screen, select_game
from web_pty import absent_after_exit, terminal, web_from_term

ID, TITLE = "tic-tac-toe", "Tic-Tac-Toe"
LEFT = b"\x1b[D"
LINES = ((0,1,2),(3,4,5),(6,7,8),(0,3,6),(1,4,7),(2,5,8),(0,4,8),(2,4,6))


def outcome(cells):
    for a,b,c in LINES:
        if cells[a] != "." and cells[a] == cells[b] == cells[c]:
            return cells[a]
    return "draw" if "." not in cells else None


def aim(term, at, arrows=False):
    x,y = at % 3, at // 3
    keys = [LEFT]*3+[UP]*3+[RIGHT]*x+[DOWN]*y if arrows else [b"h"]*3+[b"k"]*3+[b"l"]*x+[b"j"]*y
    term.send([b"".join(keys)])


def hot_drop(binary, cwd):
    games = cwd / "portable" / "games"
    games.mkdir(parents=True)
    launch = games.parent / binary.name
    shutil.copy2(binary, launch)
    copies = [p for p in (ROOT / "games").glob("*.lua") if p.stem != ID]
    for path in copies:
        shutil.copy2(path, games / path.name)
    with Terminal(launch, cwd) as term:
        term.expect("CARTRIDGE LIBRARY")
        assert TITLE not in screen(term.data)
        shutil.copy2(ROOT / "games" / (ID + ".lua"), games / (ID + ".lua"))
        term.expect(rf"Rescanned:\s*{len(copies)+1} ready", term.send([F5]))
        select_game(term,TITLE)
        term.expect(MENU, term.send([ENTER]))
        term.exit(b"\x03")
    print("PASS: existing portable binary opens added cartridge via F5, without rebuild")

MENU = r"Rule:.*\[Loop\]"
CLASSIC = r"Rule:.*\[Classic\]"
CPU = r"Mode:.*\[CPU Normal\]"
EASY = r"Mode:.*\[CPU Easy\]"
TWO = r"Mode:.*\[Two players\]"


def board(text):
    top, bottom, left, right = board_roi(text)
    assert (right-left-1, bottom-top-1) == (22,7)
    lines = text.splitlines()
    return tuple(
        lines[top+2+2*y][left+3+8*x]
        for y in range(3) for x in range(3)
    )


def round_of(term, sequence, result):
    term.expect(CLASSIC, term.send([RIGHT]))
    term.expect(CPU, term.send([ENTER]))
    term.expect(TWO, term.send([RIGHT, RIGHT]))
    term.expect("X to move", term.send([ENTER]))
    played = ["."]*9
    for i, at in enumerate(sequence):
        aim(term, at, arrows=i%2==0)
        played[at] = "XO"[i%2]
        term.send([ENTER if i%2==0 else b" "])
        actual = board(screen(term.data))
        assert actual == tuple(played), (i, actual, played)
        if i == 0:
            term.expect("occupied", term.send([ENTER]))
            assert board(screen(term.data)) == tuple(played)
    assert outcome(played) == result
    term.expect("Draw!" if result=="draw" else f"{result} wins!")
    if result != "draw":
        term.expect(r"\*\*[XO] \*\*")
        term.settle(0.64)
        assert board(screen(term.data)) == tuple(played)
        assert screen(term.data).count("**") >= 6, "winning squares remain visible"
    term.expect(MENU, term.send([b"r"]))


def loop_round(term):
    term.expect(CPU, term.send([ENTER]))
    term.expect(TWO, term.send([RIGHT, RIGHT]))
    term.expect("X to move", term.send([ENTER]))
    history = {"X": [], "O": []}
    played = ["."]*9
    for i, at in enumerate([0,3,1,5,4,7,2,6,0,3,8,1,4]):
        mark = "XO"[i%2]
        queue = history[mark]
        if i==6:
            # Even the expiring oldest mark is still occupied before a move.
            aim(term, queue[0])
            before=board(screen(term.data))
            term.expect("occupied",term.send([ENTER]))
            assert board(screen(term.data))==before
        aim(term,at,arrows=i%2==0)
        if len(queue)==3:
            played[queue.pop(0)]="."
        assert played[at]=="."
        played[at]=mark
        queue.append(at)
        term.send([ENTER])
        actual=board(screen(term.data))
        assert tuple(v.upper() for v in actual)==tuple(played),(i,actual,played)
        won=outcome(played)
        if i<12:
            assert won is None
            expected=played.copy()
            for who, q in history.items():
                if len(q)==3: expected[q[0]]=who.lower()
            assert actual==tuple(expected),(i,actual,expected)
            term.expect(f"{'XO'[(i+1)%2]} to move")
        else:
            assert won=="X"
            term.expect("X wins!")
    term.expect(MENU,term.send([b"r"]))


def normal_winning_round(term):
    # The formerly unbeatable CPU must permit a real win in the default mode.
    term.expect(CPU,term.send([ENTER]))
    term.expect("X to move",term.send([ENTER]))
    history={"X":[],"O":[]}
    played=["."]*9

    def mark(who, at):
        if len(history[who])==3:
            played[history[who].pop(0)]="."
        assert played[at]=="."
        played[at]=who
        history[who].append(at)

    for human, cpu in ((0,4),(8,2),(6,7),(1,3),(0,4),(2,None)):
        aim(term,human)
        term.send([ENTER])
        mark("X",human)
        if cpu is None:
            term.expect("X wins!")
            term.settle(.65)
        else:
            term.settle(.28)
            term.expect("X to move")
            mark("O",cpu)
        assert tuple(v.upper() for v in board(screen(term.data)))==tuple(played)
    assert screen(term.data).count("**")>=6
    term.expect(MENU,term.send([b"r"]))


def local(binary,cwd):
    with Terminal(binary,cwd,"--game",ID) as term:
        term.expect(MENU)
        term.expect(MENU,term.resize(11,25))
        term.expect(CPU,term.send([ENTER]))
        term.expect(EASY,term.send([RIGHT]))
        term.expect(TWO,term.send([RIGHT]))
        term.expect(MENU,term.send([b"b"]))
        term.expect(MENU,term.send([b"r"]))
        term.expect(MENU,term.resize(32,80))
        loop_round(term)
        normal_winning_round(term)
        round_of(term,[0,3,1,4,2],"X")
        round_of(term,[0,3,1,4,8,5],"O")
        round_of(term,[0,1,2,4,3,5,7,6,8],"draw")
        term.expect(CPU,term.send([ENTER]))
        term.expect(EASY,term.send([RIGHT]))
        term.expect(MENU,term.send([b"b"]))
        term.expect(EASY,term.send([ENTER]))
        term.expect(CPU,term.send([LEFT]))
        term.expect("X to move",term.send([ENTER]))
        term.send([ENTER])
        term.expect("CPU .*thinking|X to move")
        term.settle(1.0)
        term.expect("X to move")
        before=board(screen(term.data))
        assert before[4]=="X" and before.count("O")==1
        term.expect(r"┌─{22}┐",term.resize(11,25))
        assert board(screen(term.data))==before
        term.expect("Resize|Enlarge",term.resize(10,25))
        term.expect(r"┌─{22}┐",term.resize(32,80))
        assert board(screen(term.data))==before
        term.expect("Help / Tic-Tac-Toe",term.send([b"?"]))
        term.send([ENTER,LEFT])
        term.expect("X to move",term.send([ESC]))
        assert board(screen(term.data))==before
        term.expect(MENU,term.send([b"r"]))
        term.expect(CPU,term.send([ENTER]))
        term.expect(EASY,term.send([RIGHT]))
        term.expect("X to move",term.send([ENTER]))
        term.expect("X to move",term.send([ENTER]))
        term.settle(.3)
        assert tuple(v.upper() for v in board(screen(term.data))).count("O")==1
        term.exit(b"\x03")
    old=os.environ.get("NO_COLOR")
    os.environ["NO_COLOR"]="1"
    try:
        with Terminal(binary,cwd,"--game",ID) as term:
            term.expect(MENU)
            assert board(screen(term.data))==tuple("."*9)
            term.expect(CPU,term.send([ENTER]))
            term.expect(TWO,term.send([RIGHT,RIGHT]))
            term.expect("X to move",term.send([ENTER]))
            for at in (0,3,1,5,4,7):
                aim(term,at)
                term.send([ENTER])
            assert board(screen(term.data))==tuple("xX.oXO.O."),board(screen(term.data))
            assert not re.search(rb"\x1b\[[34]8;5;",term.data)
            term.exit(b"\x03")
    finally:
        if old is None:
            os.environ.pop("NO_COLOR",None)
        else:
            os.environ["NO_COLOR"]=old
    print("PASS: Loop FIFO and player beats default Normal CPU; Classic X/O win/draw, Easy, resize, NO_COLOR, Help/R")


def browser_test(binary,cwd):
    with terminal(binary,cwd,"--web") as term:
        browser=web_from_term(term)
        select_game(term,TITLE)
        with browser.frames() as frames:
            browser.key("enter")
            frames.expect(MENU)
            browser.key("enter")
            frames.expect(CPU)
            browser.key("right")
            browser.key("right")
            frames.expect(TWO)
            term.expect("X to move",term.send([ENTER]))
            frames.expect("X to move")
            browser.key("enter")
            after=board(frames.expect("O to move"))
            term.expect("O to move")
            assert after==board(screen(term.data)) and after[4]=="X"
            term.send([UP,ENTER])
            after=board(frames.expect("X to move"))
            assert after[1]=="O" and after==board(screen(term.data))
            # Continue from center X / B1 O to a fourth X on a new square.
            for i, at in enumerate((0,3,7,5,2)):
                aim(term, at)
                browser.key("enter")
                frames.expect("O to move" if i%2==0 else "X to move")
            end=board(screen(term.data))
            assert end[4]=="." and end[0].lower()=="x" and end[2]=="X",end
            browser.key("esc")
            frames.expect("CARTRIDGE LIBRARY")
            term.exit(b"q")
        absent_after_exit(browser.port)
    print("PASS: browser and TTY place marks on the same board")


if __name__=="__main__":
    cli=argparse.ArgumentParser(description=__doc__)
    cli.add_argument("binary",type=Path,nargs="?",default=ROOT/"target/release/termcade")
    cli.add_argument("--browser",action="store_true")
    args=cli.parse_args()
    binary=args.binary.resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="termcade-tic-pty-") as work:
        cwd=Path(work)
        local(binary,cwd)
        hot_drop(binary,cwd)
        if args.browser:
            browser_test(binary,cwd)
