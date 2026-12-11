use termcade::engine::Game;

const CHESS: &str = include_str!("../games/chess.lua");

fn from(fen: &str) -> Game {
    // Swap the initial position without changing any production callbacks or the Lua API.
    let original = "return Chess.from_fen(start_fen)";
    assert!(CHESS.contains(original));
    let source = CHESS.replacen(original, &format!("return Chess.from_fen({fen:?})"), 1);
    let game = Game::load("chess fixture", &source).unwrap();
    game.start().unwrap();
    game
}
fn keys(game: &Game, list: &[&str]) {
    for key in list {
        game.key(key).unwrap();
    }
}

fn begin(game: &Game, difficulty_motion: Option<&str>, side_motion: Option<&str>) {
    game.key("enter").unwrap(); // Play.
    if let Some(key) = difficulty_motion {
        game.key(key).unwrap();
    }
    game.key("enter").unwrap(); // Difficulty.
    if let Some(key) = side_motion {
        game.key(key).unwrap();
    }
    game.key("enter").unwrap(); // Side.
}

#[test]
fn white_and_black_take_turns_under_the_real_runtime_limits() {
    let game = Game::load("games/chess.lua", CHESS).unwrap();
    game.start().unwrap();
    begin(&game, None, None);
    keys(&game, &["enter", "up", "up", "enter"]);
    assert!(game.frame().unwrap().status.contains("You played e2-e4"));
    for _ in 0..60 {
        game.tick(0.033).unwrap();
    }
    let status = game.frame().unwrap().status;
    assert!(status.starts_with("White to move"), "{status}");
    assert!(status.contains("Computer played "), "{status}");

    game.start().unwrap();
    begin(&game, None, Some("right"));
    assert!(game.frame().unwrap().status.starts_with("White to move"));
    for _ in 0..60 {
        game.tick(0.033).unwrap();
    }
    let status = game.frame().unwrap().status;
    assert!(status.starts_with("Black to move"), "{status}");
    assert!(status.contains("Computer played "), "{status}");
}

#[test]
fn checkmate_takes_priority_over_the_automatic_75_move_draw() {
    let game = from("7k/5Q2/6K1/8/8/8/8/8 w - - 149 75");
    begin(&game, None, None);
    keys(
        &game,
        &[
            "right", "up", "up", "up", "up", "up", "enter", "right", "enter",
        ],
    );
    let frame = game.frame().unwrap();
    assert!(frame.finished);
    assert!(
        frame.status.contains("Checkmate - White wins"),
        "{}",
        frame.status
    );
}

#[test]
fn automatic_draw_and_prospective_claim_are_distinct() {
    let game = from("4k3/8/8/8/8/8/7R/4K3 w - - 149 75");
    let rook_move = ["right", "right", "right", "enter", "up"];
    begin(&game, None, None);
    keys(&game, &rook_move);
    game.key("enter").unwrap();
    let frame = game.frame().unwrap();
    assert!(frame.finished);
    assert!(frame.status.contains("75-move rule"));
    assert!(frame.status.contains("You played h2-h3"));

    let game = from("4k3/8/8/8/8/8/7R/4K3 w - - 99 50");
    begin(&game, None, None);
    keys(&game, &rook_move);
    game.key("d").unwrap();
    let frame = game.frame().unwrap();
    assert!(frame.finished);
    assert!(frame.status.contains("50-move rule (claimed)"));
    assert!(!frame.status.contains("You played"));
}

#[test]
fn player_can_choose_a_knight_promotion() {
    let game = from("7k/4P3/8/8/8/8/8/4K3 w - - 0 1");
    begin(&game, None, None);
    keys(
        &game,
        &["up", "up", "up", "up", "up", "enter", "up", "enter"],
    );
    let frame = game.frame().unwrap();
    assert!(!frame.finished);
    assert!(frame.status.contains("Choose promotion: [Queen]"));
    game.key("h").unwrap();
    assert!(
        game.frame()
            .unwrap()
            .status
            .contains("Choose promotion: [Knight]")
    );
    game.key("4").unwrap();
    let frame = game.frame().unwrap();
    assert!(frame.finished);
    assert!(frame.status.contains("You played e7-e8=N"));
    assert!(frame.status.contains("insufficient material"));
}

#[test]
fn computer_plans_in_bounded_slices_even_in_a_high_mobility_position() {
    let game = from("R6R/3Q4/1Q4Q1/4Q3/2Q4Q/Q4Q2/pp1Q4/kBNN1KB1 w - - 0 1");
    begin(&game, Some("right"), Some("right"));
    for _ in 0..100 {
        game.tick(0.033).unwrap();
    }
    let frame = game.frame().unwrap();
    assert!(
        frame.status.contains("Computer played "),
        "{}",
        frame.status
    );
}

#[test]
fn threefold_can_be_claimed_but_fivefold_is_automatic() {
    // Use a real position and actual legal moves, but limit the players to a
    // knight shuffle so repeating the positions is deterministic.
    let cycle = r#"
local real_legal = Chess.legal
function Chess.legal(pos)
  local source, target
  if pos.turn == 'w' then
    if pos.board[6] == 'N' then source,target = 6,37 else source,target = 37,6 end
  elseif pos.board[118] == 'n' then source,target = 118,85 else source,target = 85,118 end
  for _, move in ipairs(real_legal(pos)) do
    if move.from == source and move.to == target then return {move} end
  end
  error('the fixture cannot play a legal knight shuffle')
end
-- The cartridge UI and AI
"#;
    let src = CHESS.replacen("/RNBQKBNR w", "/RNB1KBNR w", 1).replacen(
        "-- The cartridge UI and AI depend on the rules above, not on the Rust host.\n",
        cycle,
        1,
    );
    let game = Game::load("repetition fixture", &src).unwrap();
    let start = || {
        game.start().unwrap();
        begin(&game, None, None);
        keys(&game, &["right", "right", "down"]);
    };
    let repeat = || {
        keys(&game, &["enter", "left", "up", "up", "enter"]);
        for _ in 0..5 {
            game.tick(0.033).unwrap();
        }
        keys(&game, &["enter", "right", "down", "down", "enter"]);
        for _ in 0..5 {
            game.tick(0.033).unwrap();
        }
    };
    start();
    for _ in 0..2 {
        repeat();
    }
    let frame = game.frame().unwrap();
    assert!(!frame.finished);
    assert!(frame.status.contains("D: claim draw"), "{}", frame.status);
    game.key("d").unwrap();
    let frame = game.frame().unwrap();
    assert!(frame.finished);
    assert!(frame.status.contains("threefold repetition"));

    start();
    for _ in 0..4 {
        repeat();
    }
    let frame = game.frame().unwrap();
    assert!(frame.finished);
    assert!(
        frame.status.contains("fivefold repetition"),
        "{}",
        frame.status
    );
}

#[test]
fn difficulty_uses_distinct_search_budgets_in_the_same_position() {
    fn first_move(game: &Game, motion: Option<&str>, label: &str) -> usize {
        game.start().unwrap();
        begin(game, motion, Some("right"));
        for ticks in 1..=100 {
            game.tick(0.033).unwrap();
            let frame = game.frame().unwrap();
            if frame.status.contains("Computer played ") {
                assert!(
                    frame.status.starts_with("Black to move"),
                    "{}",
                    frame.status
                );
                assert!(frame.status.contains(label), "{}", frame.status);
                return ticks;
            }
        }
        panic!("the selected level did not finish its search");
    }

    let game = Game::load("games/chess.lua", CHESS).unwrap();
    let easy = first_move(&game, Some("h"), "CPU: Easy");
    let normal = first_move(&game, None, "CPU: Normal");
    let hard = first_move(&game, Some("l"), "CPU: Hard");
    assert!(
        easy < normal && normal < hard,
        "ticks: {easy}, {normal}, {hard}"
    );
}

#[test]
fn hard_completes_a_full_tactical_search_with_the_host_instruction_limit() {
    // Kiwipete exercises castling, checks, captures and a large branching factor.
    let fen = "r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1";
    let game = from(fen);
    begin(&game, Some("l"), Some("l"));
    for _ in 0..100 {
        game.tick(0.033).unwrap();
    }
    let frame = game.frame().unwrap();
    assert!(
        frame.status.contains("Computer played "),
        "{}",
        frame.status
    );
}

#[test]
fn tutorial_accepts_an_alternative_queen_mate_and_remains_interactive() {
    let game = Game::load("games/chess.lua", CHESS).unwrap();
    game.start().unwrap();
    keys(&game, &["l", "enter"]); // Training.
    keys(&game, &["h", "h", "enter"]); // Wrap back to the penultimate lesson, Mate.
    // From f7, play Qh7#, not the suggested Qg7#.
    keys(&game, &["enter", "l", "l", "enter"]);
    let frame = game.frame().unwrap();
    assert!(frame.status.starts_with("Correct!"), "{}", frame.status);
    assert!(!frame.finished, "the host must keep forwarding Enter");
    game.key("enter").unwrap();
    let frame = game.frame().unwrap();
    assert!(frame.status.contains("Castling moves"), "{}", frame.status);
}

#[test]
fn hard_sees_a_forced_mate_threat_that_normal_misses() {
    let fen = "1k6/6q1/8/8/6K1/3R4/8/4r2Q w - - 0 1";
    let choose = |difficulty| {
        let game = from(fen);
        begin(&game, difficulty, Some("l"));
        for _ in 0..100 {
            game.tick(0.033).unwrap();
        }
        game.frame().unwrap().status
    };
    let normal = choose(None);
    let hard = choose(Some("l"));
    // The first move allows ...Re1-h1#. The second leaves no mate in one.
    assert!(normal.contains("Computer played g4-h3"), "{normal}");
    assert!(hard.contains("Computer played g4-f3"), "{hard}");
}

#[test]
fn optional_chess_style_is_typed_and_isolated_from_other_plugins() {
    use termcade::engine::{ChessStyle, ChessStyleFrame};

    fn fixture(id: &str, extra: &str) -> Game {
        let source = format!(
            r#"
  local rows = {{}}
  for i = 1, 10 do rows[i] = string.rep(" ",18) end
  return {{
    api=1,id={id:?},title="Fixture",width=18,height=10,
    init=function() end,key=function() end,tick=function() end,
    draw=function() return {{rows=rows{extra}}} end,
  }}
"#
        );
        let game = Game::load("theme validation fixture", &source).unwrap();
        game.start().unwrap();
        game
    }
    assert_eq!(fixture("chess", "").frame().unwrap().chess_style, None);
    let good = fixture("chess", ",chess_style={applied='D',preview='E'}")
        .frame()
        .unwrap()
        .chess_style
        .unwrap();
    assert_eq!(
        good,
        ChessStyleFrame {
            applied: ChessStyle::D,
            preview: Some(ChessStyle::E)
        }
    );
    assert_eq!(good.visible(), ChessStyle::E);
    let applied_only = fixture("chess", ",chess_style={applied='F'}")
        .frame()
        .unwrap()
        .chess_style
        .unwrap();
    assert_eq!(applied_only.visible(), ChessStyle::F);
    for broken in [
        ",chess_style=4",
        ",chess_style={}",
        ",chess_style={applied='G'}",
        ",chess_style={applied=1}",
        ",chess_style={applied='D',preview=false}",
        ",chess_style={applied='D',preview='😀'}",
        ",chess_style={applied='D',preview=string.char(27)}",
        ",chess_style={applied='D',preview=string.char(255)}",
    ] {
        let error = fixture("chess", broken).frame().unwrap_err();
        assert!(error.to_string().contains("chess_style"), "{error}");
    }
    assert_eq!(
        fixture("other-game", ",chess_style='own custom value'")
            .frame()
            .unwrap()
            .chess_style,
        None
    );
}
