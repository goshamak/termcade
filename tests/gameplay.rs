use std::{fs, path::Path};
use termcade::engine::{Frame, Game};

fn start(id: &str) -> Game {
    start_with(id, "")
}

fn start_with(id: &str, preamble: &str) -> Game {
    let path = Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("games")
        .join(format!("{id}.lua"));
    let source = fs::read_to_string(path).expect("read bundled cartridge");
    let game = Game::load(id, &format!("{preamble}\n{source}")).expect("valid bundled cartridge");
    assert_eq!(game.info.id, id);
    game.start().expect("start a new game");
    game
}

fn checked_frame(game: &Game) -> Frame {
    let frame = game.frame().expect("draw a valid board");
    assert_eq!(frame.rows.len(), game.info.height);
    for row in &frame.rows {
        assert_eq!(row.len(), game.info.width);
        for cell in row {
            assert!(
                *cell == b' ' || game.info.tiles.contains_key(cell),
                "{} has an unmapped cell {:?}",
                game.info.id,
                char::from(*cell)
            );
        }
    }
    assert!(!frame.status.is_empty());
    frame
}

fn metric(status: &str, label: &str) -> u32 {
    let lower = status.to_ascii_lowercase();
    let (_, suffix) = lower
        .split_once(label)
        .unwrap_or_else(|| panic!("no {label} metric in {status:?}"));
    suffix
        .trim_start_matches([':', ' '])
        .split(|c: char| !c.is_ascii_digit())
        .next()
        .unwrap()
        .parse()
        .unwrap_or_else(|_| panic!("no digits for {label} in {status:?}"))
}

#[test]
fn prism_platform_moves_clamps_and_ball_launches() {
    let game = start("prism-break");
    let initial = checked_frame(&game);
    assert!(!initial.finished);
    assert!(metric(&initial.status, "lives") > 0);
    game.key("left").unwrap();
    assert_ne!(checked_frame(&game).rows, initial.rows);

    for _ in 0..50 {
        game.key("left").unwrap();
    }
    let edge = checked_frame(&game);
    game.key("left").unwrap();
    assert_eq!(checked_frame(&game).rows, edge.rows);

    game.key("space").unwrap();
    for _ in 0..8 {
        game.tick(1.0 / 30.0).unwrap();
    }
    assert_ne!(checked_frame(&game).rows, edge.rows);

    let restarted = checked_frame(&start("prism-break"));
    assert_eq!(restarted.rows, initial.rows);
    assert_eq!(
        metric(&restarted.status, "lives"),
        metric(&initial.status, "lives")
    );
}

#[test]
fn stackfall_hard_drop_scores_reaches_game_over_and_restarts() {
    let game = start("stackfall");
    let initial = checked_frame(&game);
    assert_eq!(metric(&initial.status, "score"), 0);
    assert_eq!(metric(&initial.status, "lines"), 0);
    assert!(!initial.finished);

    game.key("left").unwrap();
    assert_ne!(checked_frame(&game).rows, initial.rows);
    game.key("space").unwrap();
    let dropped = checked_frame(&game);
    assert!(metric(&dropped.status, "score") > 0);
    assert_ne!(dropped.rows, initial.rows);

    for _ in 0..100 {
        game.key("space").unwrap();
        if checked_frame(&game).finished {
            break;
        }
    }
    assert!(
        checked_frame(&game).finished,
        "dropping every piece in the center should top out"
    );
    let restarted = checked_frame(&start("stackfall"));
    assert!(!restarted.finished);
    assert_eq!(metric(&restarted.status, "score"), 0);
    assert_eq!(metric(&restarted.status, "lines"), 0);
}

#[test]
fn prism_breaks_bricks_and_spends_lives_until_game_over() {
    let game = start("prism-break");
    let initial = checked_frame(&game);
    let initial_lives = metric(&initial.status, "lives");
    let initial_bricks = metric(&initial.status, "bricks");
    for i in 0..initial_lives {
        game.key("space").unwrap();
        for _ in 0..240 {
            game.tick(1.0 / 30.0).unwrap();
        }
        let frame = checked_frame(&game);
        assert_eq!(metric(&frame.status, "lives"), initial_lives - i - 1);
        assert!(metric(&frame.status, "bricks") < initial_bricks);
        assert!(metric(&frame.status, "score") > 0);
    }
    assert!(checked_frame(&game).finished);
}

#[test]
fn stackfall_completes_and_clears_a_line_with_normal_controls() {
    // The fixed Lua 5.4 seed gives T, J, S, L as the first four pieces. This
    // placement fills the bottom row; only the random seed, not game state, is injected.
    let game = start_with("stackfall", "math.randomseed(1)");
    for (rotations, horizontal) in [(0, -8_i32), (0, 0), (1, 1), (0, 8)] {
        for _ in 0..rotations {
            game.key("up").unwrap();
        }
        for _ in 0..horizontal.abs() {
            game.key(if horizontal < 0 { "left" } else { "right" })
                .unwrap();
        }
        game.key("space").unwrap();
    }
    let frame = checked_frame(&game);
    assert_eq!(metric(&frame.status, "lines"), 1);
    assert!(metric(&frame.status, "score") > 100);
    assert!(!frame.finished);
    assert!(frame.rows.last().unwrap().contains(&b' '));
}

#[test]
fn vim_keys_match_arrows_in_both_arcades() {
    for (id, motions) in [
        ("prism-break", &[("h", "left"), ("l", "right")][..]),
        (
            "stackfall",
            &[("h", "left"), ("j", "down"), ("k", "up"), ("l", "right")][..],
        ),
    ] {
        for &(vim, arrow) in motions {
            let from_vim = start_with(id, "math.randomseed(1)");
            let from_arrow = start_with(id, "math.randomseed(1)");
            let initial = checked_frame(&from_vim);
            from_vim.key(vim).unwrap();
            from_arrow.key(arrow).unwrap();
            let moved = checked_frame(&from_vim);
            assert_ne!(moved.rows, initial.rows, "{id}: {vim} did nothing");
            assert_eq!(moved, checked_frame(&from_arrow), "{id}: {vim} vs {arrow}");
        }
    }
}
