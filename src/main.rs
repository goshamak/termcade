use std::path::PathBuf;
use termcade::catalog::{Catalog, directories};
fn main() {
    let extra: Vec<PathBuf> = std::env::args_os().skip(1).map(PathBuf::from).collect();
    let c = Catalog::discover(&directories(&extra));
    for game in &c.games {
        println!("{}\t{}", game.info.id, game.info.title);
    }
    for issue in &c.issues {
        eprintln!("{issue}");
    }
}
