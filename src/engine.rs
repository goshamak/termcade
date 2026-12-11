use mlua::{
    ChunkMode, Error, Function, HookTriggers, Lua, LuaOptions, Result, StdLib, Table, Value,
    VmState,
};
use std::{cell::Cell, collections::BTreeMap, rc::Rc};

pub const API: i64 = 1;
pub const MAX_SOURCE: usize = 128 * 1024;
const MEMORY: usize = 8 * 1024 * 1024;
const SLICE: u32 = 1000;
const FUEL: u32 = 250;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Ink {
    #[default]
    Paper,
    Muted,
    Red,
    Amber,
    Green,
    Cyan,
    Blue,
    Violet,
    Pink,
}
impl Ink {
    fn parse(name: &str) -> Result<Self> {
        Ok(match name {
            "paper" => Self::Paper,
            "muted" => Self::Muted,
            "red" => Self::Red,
            "amber" => Self::Amber,
            "green" => Self::Green,
            "cyan" => Self::Cyan,
            "blue" => Self::Blue,
            "violet" => Self::Violet,
            "pink" => Self::Pink,
            _ => return Err(Error::runtime(format!("unknown ink: {name}"))),
        })
    }
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TileBackground {
    Light,
    Dark,
    Cursor,
    Selected,
    Target,
    Last,
    Check,
}

impl TileBackground {
    fn parse(name: &str) -> Result<Self> {
        Ok(match name {
            "light" => Self::Light,
            "dark" => Self::Dark,
            "cursor" => Self::Cursor,
            "selected" => Self::Selected,
            "target" => Self::Target,
            "last" => Self::Last,
            "check" => Self::Check,
            _ => return Err(Error::runtime(format!("unknown tile background: {name}"))),
        })
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Tile {
    pub glyph: [u8; 2],
    pub ink: Ink,
    pub face: Option<char>,
    pub background: Option<TileBackground>,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Info {
    pub id: String,
    pub title: String,
    pub summary: String,
    pub controls: String,
    pub width: usize,
    pub height: usize,
    pub tiles: BTreeMap<u8, Tile>,
}
impl Info {
    /// The built-in chess layout owns theme rendering, not arbitrary cartridges.
    pub fn uses_chess_board(&self) -> bool {
        self.id == "chess" && self.width == 18 && self.height == 10
    }

    fn uses_minesweeper_playfield(&self) -> bool {
        self.id == "minesweeper" && self.width == 12 && self.height == 10
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ChessStyle {
    A,
    B,
    C,
    D,
    E,
    F,
}

impl ChessStyle {
    fn parse(value: Value, field: &str) -> Result<Self> {
        if let Value::String(name) = value {
            match &*name.as_bytes() {
                b"A" => return Ok(Self::A),
                b"B" => return Ok(Self::B),
                b"C" => return Ok(Self::C),
                b"D" => return Ok(Self::D),
                b"E" => return Ok(Self::E),
                b"F" => return Ok(Self::F),
                _ => {}
            }
        }
        Err(Error::runtime(format!(
            "chess_style.{field} must be A, B, C, D, E, or F"
        )))
    }

    pub fn code(self) -> &'static str {
        match self {
            Self::A => "A",
            Self::B => "B",
            Self::C => "C",
            Self::D => "D",
            Self::E => "E",
            Self::F => "F",
        }
    }
}

/// Chess may present a temporary preview without changing its applied theme.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct ChessStyleFrame {
    pub applied: ChessStyle,
    pub preview: Option<ChessStyle>,
}

impl ChessStyleFrame {
    fn read(frame: &Table) -> Result<Option<Self>> {
        let table = match frame.raw_get::<Value>("chess_style")? {
            Value::Nil => return Ok(None),
            Value::Table(table) => table,
            _ => return Err(Error::runtime("chess_style must be a table")),
        };
        let applied = ChessStyle::parse(table.raw_get("applied")?, "applied")?;
        let preview = match table.raw_get::<Value>("preview")? {
            Value::Nil => None,
            value => Some(ChessStyle::parse(value, "preview")?),
        };
        Ok(Some(Self { applied, preview }))
    }

    pub fn visible(self) -> ChessStyle {
        self.preview.unwrap_or(self.applied)
    }
}

/// An optional logical minefield, alongside the original v1 12×10 view.
/// Focus uses zero-based cell coordinates once the Lua frame is validated.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Playfield {
    pub width: usize,
    pub height: usize,
    pub rows: Vec<Vec<u8>>,
    pub focus_x: usize,
    pub focus_y: usize,
    pub compact_status: Option<String>,
}

impl Playfield {
    fn read(frame: &Table) -> Result<Option<Self>> {
        let field = match frame.raw_get::<Value>("playfield")? {
            Value::Nil => return Ok(None),
            Value::Table(field) => field,
            _ => return Err(Error::runtime("playfield must be a table")),
        };
        let ranged_integer = |key: &str, min: i64, max: i64, default: Option<i64>| {
            let raw = match field.raw_get::<Value>(key)? {
                Value::Integer(n) => Some(n),
                Value::Nil => default,
                _ => None,
            };
            raw.filter(|n| (min..=max).contains(n))
                .map(|n| n as usize)
                .ok_or_else(|| {
                    Error::runtime(format!("playfield.{key} must be an integer {min}..={max}"))
                })
        };
        let width = ranged_integer("width", 6, 18, None)?;
        let height = ranged_integer("height", 6, 14, None)?;
        let focus_x = ranged_integer("focus_x", 1, width as i64, Some(1))? - 1;
        let focus_y = ranged_integer("focus_y", 1, height as i64, Some(1))? - 1;
        let rows = read_rows(&field, width, height, "playfield")?;
        let compact = plain(&field, "compact_status", 80, false)?;
        Ok(Some(Self {
            width,
            height,
            rows,
            focus_x,
            focus_y,
            compact_status: (!compact.is_empty()).then_some(compact),
        }))
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Frame {
    pub rows: Vec<Vec<u8>>,
    pub status: String,
    pub finished: bool,
    pub chess_style: Option<ChessStyleFrame>,
    pub playfield: Option<Playfield>,
}

fn read_rows(table: &Table, width: usize, height: usize, label: &str) -> Result<Vec<Vec<u8>>> {
    let rows: Table = table.raw_get("rows")?;
    if rows.raw_len() != height {
        return Err(Error::runtime(format!("wrong number of {label} rows")));
    }
    let mut out = Vec::with_capacity(height);
    for index in 1..=height {
        let row: mlua::String = rows.raw_get(index)?;
        let row = row.as_bytes();
        if row.len() != width || !row.iter().all(|b| b.is_ascii_graphic() || *b == b' ') {
            return Err(Error::runtime(format!(
                "{label} row {index}: expected {width} printable ASCII cells"
            )));
        }
        out.push(row.to_vec());
    }
    Ok(out)
}

fn plain(t: &Table, key: &str, max: usize, required: bool) -> Result<String> {
    let value: Option<mlua::String> = t.raw_get(key)?;
    let Some(value) = value else {
        if required {
            return Err(Error::runtime(format!("missing '{key}'")));
        }
        return Ok(String::new());
    };
    if value.as_bytes().len() > max || value.to_str()?.chars().any(char::is_control) {
        return Err(Error::runtime(format!(
            "'{key}' must be one line, at most {max} UTF-8 bytes"
        )));
    }
    let s = value.to_str()?.to_string();
    if required && s.trim().is_empty() {
        return Err(Error::runtime(format!("empty '{key}'")));
    }
    Ok(s)
}
fn dimension(t: &Table, key: &str, max: usize) -> Result<usize> {
    let n: usize = t.raw_get(key)?;
    if !(4..=max).contains(&n) {
        return Err(Error::runtime(format!("'{key}' must be 4..={max}")));
    }
    Ok(n)
}
impl Info {
    fn read(t: &Table) -> Result<Self> {
        let version: Option<i64> = t.raw_get("api")?;
        if version != Some(API) {
            return Err(Error::runtime("unsupported plugin API (expected api = 1)"));
        }
        let id = plain(t, "id", 48, true)?;
        if !id
            .bytes()
            .all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-')
            || !id.as_bytes()[0].is_ascii_alphanumeric()
        {
            return Err(Error::runtime(
                "invalid id (use lowercase letters, digits and hyphens)",
            ));
        }
        let mut tiles = BTreeMap::new();
        if let Some(palette) = t.raw_get::<Option<Table>>("tiles")? {
            for pair in palette.pairs::<mlua::String, Table>() {
                let (symbol, tile) = pair?;
                let bytes = symbol.as_bytes();
                if bytes.len() != 1 || !bytes[0].is_ascii_graphic() {
                    return Err(Error::runtime(
                        "tile key must be one printable ASCII byte (not space)",
                    ));
                }
                let glyph = plain(&tile, "glyph", 2, true)?;
                let glyph: [u8; 2] = glyph
                    .as_bytes()
                    .try_into()
                    .map_err(|_| Error::runtime("tile glyph must be two printable ASCII bytes"))?;
                if !glyph.iter().all(|b| *b == b' ' || b.is_ascii_graphic()) {
                    return Err(Error::runtime("invalid tile glyph"));
                }
                let ink = Ink::parse(&plain(&tile, "ink", 8, true)?)?;
                let face = tile
                    .raw_get::<Option<mlua::String>>("face")?
                    .map(|value| {
                        let value = value.to_str()?;
                        let mut chars = value.chars();
                        match (chars.next(), chars.next()) {
                            (Some(ch), None)
                                if ch == ' '
                                    || ch.is_ascii_graphic()
                                    || matches!(ch, '♔'..='♟') =>
                            {
                                Ok(ch)
                            }
                            _ => Err(Error::runtime(
                                "tile face must be one printable ASCII character or chess symbol",
                            )),
                        }
                    })
                    .transpose()?;
                let background = tile
                    .raw_get::<Option<mlua::String>>("background")?
                    .map(|value| TileBackground::parse(&value.to_str()?))
                    .transpose()?;
                tiles.insert(
                    bytes[0],
                    Tile {
                        glyph,
                        ink,
                        face,
                        background,
                    },
                );
            }
        }
        Ok(Self {
            id,
            title: plain(t, "title", 80, true)?,
            summary: plain(t, "summary", 240, false)?,
            controls: plain(t, "controls", 240, false)?,
            width: dimension(t, "width", 60)?,
            height: dimension(t, "height", 32)?,
            tiles,
        })
    }
}
/// Each instance owns its own Lua state. Inspection and each play/restart use fresh states.
pub struct Game {
    _lua: Lua,
    fuel: Rc<Cell<u32>>,
    init: Function,
    key: Function,
    tick: Function,
    draw: Function,
    pub info: Info,
}
impl Game {
    pub fn load(name: &str, source: &str) -> Result<Self> {
        if source.len() > MAX_SOURCE {
            return Err(Error::runtime("plugin exceeds 128 KiB"));
        }
        let lua = Lua::new_with(
            StdLib::TABLE | StdLib::STRING | StdLib::MATH,
            LuaOptions::default(),
        )?;
        lua.set_memory_limit(MEMORY)?;
        let fuel = Rc::new(Cell::new(FUEL));
        let count = fuel.clone();
        lua.set_hook(
            HookTriggers::new().every_nth_instruction(SLICE),
            move |_, _| {
                let Some(left) = count.get().checked_sub(1) else {
                    return Err(Error::runtime("plugin instruction limit exceeded"));
                };
                count.set(left);
                Ok(VmState::Continue)
            },
        )?;
        let globals = lua.globals();
        let env = lua.create_table()?;
        for name in [
            "assert", "error", "ipairs", "next", "pairs", "select", "tonumber", "tostring", "type",
            "math", "string", "table",
        ] {
            env.raw_set(name, globals.raw_get::<Value>(name)?)?;
        }
        // A cartridge gets no package loader, file/OS functions, debug hooks, bytecode or protected calls.
        globals
            .raw_get::<Table>("string")?
            .raw_set("dump", Value::Nil)?;
        let t: Table = lua
            .load(source)
            .set_name(name)
            .set_mode(ChunkMode::Text)
            .set_environment(env)
            .eval()?;
        let callback = |key: &str| {
            t.raw_get::<Function>(key)
                .map_err(|_| Error::runtime(format!("missing function '{key}'")))
        };
        Ok(Self {
            info: Info::read(&t)?,
            init: callback("init")?,
            key: callback("key")?,
            tick: callback("tick")?,
            draw: callback("draw")?,
            fuel,
            _lua: lua,
        })
    }
    pub fn start(&self) -> Result<()> {
        self.fuel.set(FUEL);
        self.init.call(())
    }
    pub(crate) fn start_with_chess_style(&self, style: Option<ChessStyle>) -> Result<()> {
        if self.info.uses_chess_board()
            && let Some(style) = style
        {
            self.fuel.set(FUEL);
            self.init.call(style.code())
        } else {
            self.start()
        }
    }
    pub fn key(&self, key: &str) -> Result<()> {
        self.fuel.set(FUEL);
        self.key.call(key)
    }
    pub fn tick(&self, dt: f64) -> Result<()> {
        self.fuel.set(FUEL);
        self.tick.call(dt)
    }
    pub fn frame(&self) -> Result<Frame> {
        self.fuel.set(FUEL);
        let value: Table = self.draw.call(())?;
        let rows = read_rows(&value, self.info.width, self.info.height, "board")?;
        let finished = match value.raw_get::<Value>("finished")? {
            Value::Nil => false,
            Value::Boolean(done) => done,
            _ => return Err(Error::runtime("'finished' must be a boolean")),
        };
        Ok(Frame {
            rows,
            status: plain(&value, "status", 220, false)?,
            finished,
            chess_style: if self.info.uses_chess_board() {
                ChessStyleFrame::read(&value)?
            } else {
                None
            },
            playfield: if self.info.uses_minesweeper_playfield() {
                Playfield::read(&value)?
            } else {
                None
            },
        })
    }
}
