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
        keys(&game, &["enter", "enter"]);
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
    let selector = "new_generator(starter, previous_random, {grid = grid})";
    assert!(MINES.contains(selector));
    let source = MINES.replacen(
        selector,
        "new_generator(starter, previous_random, {grid=grid, random_limit=0})",
        1,
    );
    let game = game(&source);
    keys(&game, &["enter", "enter", "enter"]);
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
    let blast = game.frame().unwrap();
    assert!(blast.status.contains("Blast wave from E3"));
    assert!(!blast.finished);
    let field = blast.playfield.unwrap();
    assert_eq!((field.focus_x, field.focus_y), (4, 2));
    assert_eq!(field.rows[2][4], b'U');
    keys(&game, &["n"]); // Can't reset the round while the wave is playing.
    for _ in 0..14 {
        game.tick(0.033).unwrap();
    }
    let middle = game.frame().unwrap();
    assert!(middle.status.contains("Blast wave"));
    assert!(!middle.finished);
    assert!(middle.playfield.unwrap().rows.concat().contains(&b'V'));
    for _ in 0..16 {
        game.tick(0.033).unwrap();
    }
    let loss = game.frame().unwrap();
    assert!(loss.status.contains("Mine hit at E3") && loss.status.contains("Game over"));
    assert!(loss.playfield.unwrap().rows.concat().contains(&b'M'));
    keys(&game, &["n"]);
    assert!(game.frame().unwrap().status.contains("Start: F5 (*)"));
}

#[test]
fn validate_sized_playfields_and_preserve_legacy_frames() {
    fn fixture(id: &str, field: &str) -> Game {
        let source = format!(
            r#"
            local base, full = {{}}, {{}}
            for i=1,10 do base[i]=(" "):rep(12) end
            for i=1,6 do full[i]=(" "):rep(6) end
            return {{api=1,id={id:?},title="Fixture",width=12,height=10,
              init=function() end,key=function() end,tick=function() end,
              draw=function() return {{rows=base,playfield={field}}} end}}
        "#
        );
        game(&source)
    }
    let frame = fixture(
        "minesweeper",
        r#"{width=6,height=6,rows=full,focus_x=6,focus_y=2,compact_status="W6 H6 M5"}"#,
    )
    .frame()
    .unwrap();
    assert_eq!(frame.rows.len(), 10);
    assert!(frame.rows.iter().all(|row| row.len() == 12));
    let field = frame.playfield.unwrap();
    assert_eq!((field.width, field.height), (6, 6));
    assert_eq!((field.focus_x, field.focus_y), (5, 1));
    assert_eq!(field.compact_status.as_deref(), Some("W6 H6 M5"));
    assert!(
        fixture("minesweeper", "nil")
            .frame()
            .unwrap()
            .playfield
            .is_none()
    );
    assert!(
        fixture("other-game", "false")
            .frame()
            .unwrap()
            .playfield
            .is_none()
    );

    for invalid in [
        "true",
        "{width=19,height=6,rows=full}",
        "{width='6',height=6,rows=full}",
        "{width=6,height=6.5,rows=full}",
        "{width=6,height=7,rows=full}",
        "{width=7,height=6,rows=full}",
        "{width=6,height=6,rows=full,focus_x=7}",
        "{width=6,height=6,rows=full,focus_y=0}",
        "{width=6,height=6,rows={string.char(27), '      ', '      ', '      ', '      ', '      '}}",
    ] {
        let error = fixture("minesweeper", invalid)
            .frame()
            .unwrap_err()
            .to_string();
        assert!(error.contains("playfield"), "{error}");
    }
}

#[test]
fn settings_keep_separate_dimensions_and_auto_mines_after_n() {
    let game = game(MINES);
    keys(&game, &["enter"]);
    assert!(
        game.frame()
            .unwrap()
            .status
            .contains("Width [12] | Height 10 | Mines 18 (auto)")
    );
    keys(&game, &["k"; 10]);
    keys(&game, &["l"]);
    keys(&game, &["k"; 10]);
    assert!(
        game.frame()
            .unwrap()
            .status
            .contains("Width 18 | Height [14] | Mines 38 (auto)")
    );
    keys(&game, &["enter"]);
    let field = game.frame().unwrap().playfield.unwrap();
    assert_eq!((field.width, field.height), (18, 14));
    keys(&game, &["l"; 18]);
    keys(&game, &["j"; 14]);
    keys(&game, &["enter"]);
    let frame = settled(&game);
    assert!(frame.status.contains("18x14 | 38 mines (auto)"));
    let field = frame.playfield.unwrap();
    assert_eq!((field.focus_x, field.focus_y), (17, 13));
    keys(&game, &["n"]);
    assert!(
        game.frame()
            .unwrap()
            .status
            .contains("18x14 | 38 mines (auto)")
    );
    keys(&game, &["b", "enter", "h"]);
    keys(&game, &["j"; 20]);
    keys(&game, &["l"]);
    keys(&game, &["j"; 20]);
    let frame = game.frame().unwrap();
    assert!(
        frame
            .status
            .contains("Width 6 | Height [6] | Mines 5 (auto)")
    );
    keys(&game, &["b", "enter"]);
    assert!(
        game.frame()
            .unwrap()
            .status
            .contains("Width [18] | Height 14 | Mines 38 (auto)")
    );
}
