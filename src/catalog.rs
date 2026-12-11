use crate::engine::{ChessStyle, Game, Info, MAX_SOURCE};
use std::{
    collections::{BTreeSet, HashSet},
    env,
    fs::{self, File},
    io::Read,
    path::{Path, PathBuf},
};

#[derive(Clone)]
pub struct Cartridge {
    pub info: Info,
    source: String,
    pub path: PathBuf,
}
impl Cartridge {
    pub fn start(&self) -> mlua::Result<Game> {
        self.start_with_chess_style(None)
    }

    pub fn start_with_chess_style(&self, style: Option<ChessStyle>) -> mlua::Result<Game> {
        let game = Game::load(&self.path.to_string_lossy(), &self.source)?;
        if game.info != self.info {
            return Err(mlua::Error::runtime(
                "cartridge metadata changed between discovery and launch; keep the descriptor constant",
            ));
        }
        game.start_with_chess_style(style)?;
        Ok(game)
    }
}
#[derive(Default)]
pub struct Catalog {
    pub games: Vec<Cartridge>,
    pub issues: Vec<String>,
}
/// First existing bundle (beside the executable or in the source checkout), then user data and explicit directories.
pub fn directories(extra: &[PathBuf]) -> Vec<PathBuf> {
    let sibling = env::current_exe()
        .ok()
        .and_then(|p| p.parent().map(|v| v.join("games")));
    let bundle = sibling
        .filter(|p| p.is_dir())
        .unwrap_or_else(|| PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("games"));
    let mut dirs = vec![bundle];
    let data = env::var_os("XDG_DATA_HOME")
        .map(PathBuf::from)
        .filter(|p| p.is_absolute())
        .or_else(|| env::var_os("HOME").map(|p| PathBuf::from(p).join(".local/share")));
    if let Some(data) = data {
        let p = data.join("termcade/games");
        if p.exists() {
            dirs.push(p);
        }
    }
    dirs.extend_from_slice(extra);
    dirs
}
impl Catalog {
    pub fn discover(dirs: &[PathBuf]) -> Self {
        let mut result = Self::default();
        let mut ids = HashSet::new();
        let mut visited = BTreeSet::new();
        // Keep startup (and retained source text) bounded even in a large directory.
        const FILE_CAP: usize = 128;
        let mut tried = 0;
        for dir in dirs {
            if !visited.insert(dir.canonicalize().unwrap_or_else(|_| dir.to_owned())) {
                continue;
            }
            let entries = match fs::read_dir(dir) {
                Ok(e) => e,
                Err(e) => {
                    result.issues.push(format!("{}: {e}", dir.display()));
                    continue;
                }
            };
            let mut candidates = vec![];
            for (index, entry) in entries.enumerate() {
                if index >= 2048 {
                    result.issues.push(format!(
                        "{}: stopped after 2048 directory entries",
                        dir.display()
                    ));
                    break;
                }
                match entry {
                    Err(e) => result.issues.push(e.to_string()),
                    Ok(e) => {
                        let p = e.path();
                        if p.extension().is_some_and(|ext| ext == "lua")
                            && e.file_type().is_ok_and(|ft| ft.is_file())
                        {
                            candidates.push(p);
                        }
                    }
                }
            }
            candidates.sort();
            for path in candidates {
                if tried >= FILE_CAP {
                    result
                        .issues
                        .push("plugin limit reached (128 files)".into());
                    return result.sorted();
                }
                tried += 1;
                match cartridge(&path) {
                    Ok(cart) if ids.insert(cart.info.id.clone()) => result.games.push(cart),
                    Ok(cart) => result.issues.push(format!(
                        "{}: duplicate id '{}'",
                        path.display(),
                        cart.info.id
                    )),
                    Err(e) => result.issues.push(format!(
                        "{}: {}",
                        path.display(),
                        e.chars().take(1024).collect::<String>()
                    )),
                }
            }
        }
        result.sorted()
    }
    fn sorted(mut self) -> Self {
        self.games.sort_by(|a, b| {
            a.info
                .title
                .to_lowercase()
                .cmp(&b.info.title.to_lowercase())
                .then_with(|| a.info.id.cmp(&b.info.id))
        });
        self
    }
}
fn cartridge(path: &Path) -> Result<Cartridge, String> {
    let f = File::open(path).map_err(|e| e.to_string())?;
    let mut bytes = Vec::new();
    f.take((MAX_SOURCE + 1) as u64)
        .read_to_end(&mut bytes)
        .map_err(|e| e.to_string())?;
    if bytes.len() > MAX_SOURCE {
        return Err("plugin exceeds 128 KiB".into());
    }
    let source = String::from_utf8(bytes).map_err(|_| "plugin must be UTF-8 text".to_string())?;
    let game = Game::load(&path.to_string_lossy(), &source).map_err(|e| e.to_string())?;
    Ok(Cartridge {
        info: game.info,
        source,
        path: path.to_owned(),
    })
}
