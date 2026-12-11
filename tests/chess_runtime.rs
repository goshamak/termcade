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

#[test]
fn white_and_black_take_turns_under_the_real_runtime_limits() {
    let game = Game::load("games/chess.lua", CHESS).unwrap();
    game.start().unwrap();
    keys(&game, &["enter", "enter", "up", "up", "enter"]);
    assert!(game.frame().unwrap().status.contains("You played e2-e4"));
    for _ in 0..60 {
        game.tick(0.033).unwrap();
    }
    let status = game.frame().unwrap().status;
    assert!(status.starts_with("White to move"), "{status}");
    assert!(status.contains("Computer played "), "{status}");

    game.start().unwrap();
    keys(&game, &["right", "enter"]);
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
    keys(
        &game,
        &[
            "enter", "right", "up", "up", "up", "up", "up", "enter", "right", "enter",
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
    let rook_move = ["enter", "right", "right", "right", "enter", "up"];
    keys(&game, &rook_move);
    game.key("enter").unwrap();
    let frame = game.frame().unwrap();
    assert!(frame.finished);
    assert!(frame.status.contains("75-move rule"));
    assert!(frame.status.contains("You played h2-h3"));

    let game = from("4k3/8/8/8/8/8/7R/4K3 w - - 99 50");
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
    keys(
        &game,
        &[
            "enter", "up", "up", "up", "up", "up", "enter", "up", "enter",
        ],
    );
    let frame = game.frame().unwrap();
    assert!(!frame.finished);
    assert!(frame.status.contains("Choose promotion: [Queen]"));
    game.key("left").unwrap();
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
    keys(&game, &["right", "enter"]);
    for _ in 0..55 {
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
        keys(&game, &["enter", "right", "right", "down"]);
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
