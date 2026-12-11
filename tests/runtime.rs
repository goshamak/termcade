use std::{
    fs,
    path::PathBuf,
    sync::atomic::{AtomicUsize, Ordering},
};
use termcade::{catalog::Catalog, engine::Game};

const EXAMPLE: &str = include_str!("../examples/orbit-dot.lua");
struct Temp(PathBuf);
impl Temp {
    fn new() -> Self {
        static N: AtomicUsize = AtomicUsize::new(0);
        let p = std::env::temp_dir().join(format!(
            "termcade-{}-{}",
            std::process::id(),
            N.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir(&p).unwrap();
        Self(p)
    }
}
impl Drop for Temp {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}
#[test]
fn example_responds_and_reset_is_fresh() {
    let g = Game::load("example", EXAMPLE).unwrap();
    g.start().unwrap();
    let f = g.frame().unwrap();
    g.key("right").unwrap();
    assert_ne!(f.rows, g.frame().unwrap().rows);
    assert_eq!(g.frame().unwrap().status, "Moves: 1");
    let other = Game::load("example", EXAMPLE).unwrap();
    other.start().unwrap();
    assert_eq!(other.frame().unwrap(), f);
}
#[test]
fn capability_boundary_and_budgets() {
    let safe = format!(
        "assert(os==nil and io==nil and require==nil and debug==nil and load==nil and dofile==nil and pcall==nil and coroutine==nil and string.dump==nil); {EXAMPLE}"
    );
    assert!(Game::load("example", &safe).is_ok());
    assert!(Game::load("busy", "while true do end").is_err());
    let allocation = format!("local t=string.rep('a', 16*1024*1024); {EXAMPLE}");
    assert!(Game::load("big", &allocation).is_err());
    let busy_callback = EXAMPLE.replace(
        "tick = function(dt) end",
        "tick = function(dt) while true do end end",
    );
    let game = Game::load("loop", &busy_callback).unwrap();
    assert!(game.tick(0.03).is_err());
}
#[test]
fn bad_metadata_and_frame_are_rejected() {
    assert!(Game::load("future", &EXAMPLE.replace("api = 1", "api = 17")).is_err());
    let g = Game::load("bad", &EXAMPLE.replace("rows = rows,", "rows = {},")).unwrap();
    g.start().unwrap();
    assert!(g.frame().is_err());
}
#[test]
fn catalog_ignores_broken_and_duplicate_and_can_rescan() {
    let temp = Temp::new();
    let dirs = std::slice::from_ref(&temp.0);
    fs::write(temp.0.join("z.lua"), "not a Lua game").unwrap();
    assert!(Catalog::discover(dirs).games.is_empty());
    fs::write(temp.0.join("a.lua"), EXAMPLE).unwrap();
    fs::write(temp.0.join("b.lua"), EXAMPLE).unwrap();
    let c = Catalog::discover(dirs);
    assert_eq!(c.games.len(), 1);
    assert_eq!(c.issues.len(), 2);
    assert_eq!(c.games[0].start().unwrap().frame().unwrap().rows.len(), 7);
}
