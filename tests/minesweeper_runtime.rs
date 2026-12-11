use termcade::engine::{Frame, Game};

const MINES: &str = include_str!("../games/minesweeper.lua");

fn game(source: &str) -> Game {
    let game = Game::load("games/minesweeper.lua", source).unwrap();
    game.start().unwrap();
    game
}
fn keys(game: &Game, input: &[&str]) {
    for key in input {
        game.key(key).unwrap();
    }
}
fn settled(game: &Game) -> Frame {
    for _ in 0..80 {
        game.tick(0.033).unwrap();
        let frame = game.frame().unwrap();
        assert!(
            !frame.status.starts_with("No certified board"),
            "{}",
            frame.status
        );
        if frame.status.contains("Safe start:") || frame.status.starts_with("You win!") {
            return frame;
        }
    }
    panic!("generation did not finish within 80 real Lua callbacks");
}

#[test]
fn random_opening_uses_bounded_callbacks_for_corners_and_middle() {
    for movement in [
        vec![],
        [vec!["h"; 9], vec!["k"; 9]].concat(),
        [vec!["l"; 9], vec!["j"; 9]].concat(),
    ] {
        let game = game(MINES);
        keys(&game, &["enter"]);
        assert!(game.frame().unwrap().status.contains("First open is safe"));
        keys(&game, &movement);
        keys(&game, &["enter"]);
        let frame = settled(&game);
        assert_eq!(frame.rows.len(), 10);
        assert!(frame.rows.iter().all(|row| row.len() == 12));
        assert!(frame.status.contains("Flags 0/18") || frame.status.starts_with("You win!"));
    }
}

#[test]
fn a_certified_fallback_finishes_inside_the_real_vm_budget() {
    let selector = "new_generator(starter, previous_random)";
    assert!(MINES.contains(selector));
    let source = MINES.replacen(
        selector,
        "new_generator(starter, previous_random, {random_limit=0})",
        1,
    );
    let game = game(&source);
    keys(&game, &["enter", "enter"]);
    let frame = settled(&game);
    assert!(frame.status.contains("Safe start: F5"));
    assert!(!frame.status.contains("Cleared 102/102"));
    keys(&game, &["n"]);
    assert!(game.frame().unwrap().status.contains("First open is safe"));
}

#[test]
fn preset_requires_the_marked_start_and_flags_protect_a_mine() {
    let game = game(MINES);
    keys(&game, &["right", "enter"]);
    assert!(game.frame().unwrap().status.contains("Start: F5 (*)"));
    keys(&game, &["h", "enter"]);
    assert!(
        game.frame()
            .unwrap()
            .status
            .contains("Open the starred square first")
    );
    keys(&game, &["l", "enter"]);
    assert!(settled(&game).status.contains("Safe start: F5"));

    // E3 is a mine on Garden. A flag must not open it or end the game.
    keys(&game, &["h", "k", "k", "f", "enter"]);
    let frame = game.frame().unwrap();
    assert!(frame.status.contains("Remove the flag") && frame.status.contains("Flags 1/10"));
    keys(&game, &["f", "enter"]);
    assert!(game.frame().unwrap().status.contains("Mine hit at E3"));
    keys(&game, &["n"]);
    assert!(game.frame().unwrap().status.contains("Start: F5 (*)"));
}
