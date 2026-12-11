-- Termcade Lua API v1: classic 2048.
-- Pure game rules. Boards are 4x4 arrays, indexed row-major; 0 is empty.
local Puzzle = {}
local target = 2048
local offsets = {
  left  = {line = 4, cell = 1, first = 1},
  right = {line = 4, cell = -1, first = 4},
  up    = {line = 1, cell = 4, first = 1},
  down  = {line = 1, cell = -4, first = 13},
}

-- Compress each line toward its first cell; no newly merged tile is reused.
function Puzzle.merge(line)
  local out, previous, gain = {}, 0, 0
  for i = 1, 4 do
    local value = line[i]
    if value ~= 0 then
      if previous == value then
        local doubled = value * 2
        out[#out + 1], gain, previous = doubled, gain + doubled, 0
      else
        if previous ~= 0 then out[#out + 1] = previous end
        previous = value
      end
    end
  end
  if previous ~= 0 then out[#out + 1] = previous end
  for i = #out + 1, 4 do out[i] = 0 end
  return out, gain
end

function Puzzle.shift(board, dir)
  local layout = assert(offsets[dir], "invalid 2048 direction")
  local out, gain, changed = {}, 0, false
  for n = 0, 3 do
    local first = layout.first + n * layout.line
    local line = {}
    for i = 1, 4 do line[i] = board[first + (i - 1) * layout.cell] end
    local merged, points = Puzzle.merge(line)
    gain = gain + points
    for i = 1, 4 do
      local at = first + (i - 1) * layout.cell
      out[at] = merged[i]
      if merged[i] ~= board[at] then changed = true end
    end
  end
  return out, gain, changed
end

function Puzzle.can_move(board)
  local empty, occupied = false, false
  for i = 1, 16 do
    local value = board[i]
    if value == 0 then
      empty = true
    else
      occupied = true
      if (i <= 12 and value == board[i + 4]) or (i % 4 ~= 0 and value == board[i + 1]) then
        return true
      end
    end
  end
  return empty and occupied
end

function Puzzle.highest(board)
  local largest = 0
  for i = 1, 16 do if board[i] > largest then largest = board[i] end end
  return largest
end

function Puzzle.spawn(board, rng)
  local empty = {}
  for i = 1, 16 do if board[i] == 0 then empty[#empty + 1] = i end end
  if #empty == 0 then return nil end
  rng = rng or math.random
  local slot = empty[rng(#empty)]
  local value = rng(10) == 1 and 4 or 2
  board[slot] = value
  return slot, value
end

function Puzzle.new(rng)
  local board = {}
  for i = 1, 16 do board[i] = 0 end
  Puzzle.spawn(board, rng)
  Puzzle.spawn(board, rng)
  return {board = board, score = 0, turns = 0, largest = Puzzle.highest(board), phase = "playing", reached = false}
end

function Puzzle.play(state, dir, rng)
  if state.phase ~= "playing" or not offsets[dir] then return false end
  local board, gain, changed = Puzzle.shift(state.board, dir)
  if not changed then
    if not Puzzle.can_move(state.board) then state.phase = "lost" end
    return false
  end
  Puzzle.spawn(board, rng)
  state.board, state.score, state.turns = board, state.score + gain, state.turns + 1
  state.largest = Puzzle.highest(board)
  if not state.reached and state.largest >= target then
    state.reached, state.phase = true, "won"
  elseif not Puzzle.can_move(board) then
    state.phase = "lost"
  end
  return true
end

function Puzzle.keep_playing(state)
  if state.phase ~= "won" then return false end
  state.phase = Puzzle.can_move(state.board) and "playing" or "lost"
  return true
end

-- One logical 2048 tile spans three API cells, or six terminal columns.
-- ASCII separators and numbers keep the board legible without ANSI colors.
local tiles = {
  ["|"] = {glyph = " |", ink = "muted"},
  ["-"] = {glyph = "--", ink = "muted"},
  ["+"] = {glyph = "-+", ink = "muted"},
}
local colors = {
  {"paper", "dark"}, {"paper", "light"}, {"cyan", "cursor"}, {"green", "target"},
  {"amber", "last"}, {"pink", "selected"}, {"violet", "dark"}, {"paper", "cursor"},
  {"paper", "check"}, {"amber", "selected"}, {"amber", "check"},
}
local big_color = {"amber", "dark"}
local cached, codes, next_code = {}, {}, 33

local function code_for(pair, ink, bg)
  local key = ink .. ":" .. bg .. ":" .. pair
  if cached[key] then return cached[key] end
  local code
  repeat
    assert(next_code <= 126, "2048 palette is too large")
    code = string.char(next_code)
    next_code = next_code + 1
  until not tiles[code]
  if pair == "  " then
    -- The first API v1 hosts do not know face/background, so keep a
    -- harmless ASCII glyph there rather than an invalid all-space glyph.
    tiles[code] = {glyph = ". ", face = " ", ink = ink, background = bg}
  else
    tiles[code] = {glyph = pair, ink = ink, background = bg}
  end
  cached[key] = code
  return code
end

local function badge(label, ink, bg)
  local left = (6 - #label) // 2
  local text = (" "):rep(left) .. label .. (" "):rep(6 - #label - left)
  return code_for(text:sub(1, 2), ink, bg)
    .. code_for(text:sub(3, 4), ink, bg) .. code_for(text:sub(5, 6), ink, bg)
end

codes[0] = badge(".", "muted", "dark")
local overflow = badge("HIGH", big_color[1], big_color[2])
local value = 2
for exponent = 1, 62 do
  local color = colors[exponent] or big_color
  local label = value <= 999999 and tostring(value) or ("2^" .. exponent)
  codes[value] = badge(label, color[1], color[2])
  if exponent < 62 then value = value * 2 end
end

local state
local direction = {left = "left", right = "right", up = "up", down = "down",
  h = "left", l = "right", k = "up", j = "down"}

local function init()
  state = Puzzle.new()
end

local function key(k)
  if k == "enter" then
    Puzzle.keep_playing(state)
  elseif direction[k] then
    Puzzle.play(state, direction[k])
  end
end

local function draw()
  local rows = {}
  for y = 0, 3 do
    if y ~= 0 then rows[#rows + 1] = "---+---+---+---" end
    local row = {}
    for x = 1, 4 do row[x] = codes[state.board[y * 4 + x]] or overflow end
    rows[#rows + 1] = table.concat(row, "|")
  end
  local score = "Score: " .. state.score
  local status
  if state.phase == "won" then
    status = "2048! Enter: continue | " .. score
  elseif state.phase == "lost" then
    status = "No moves | " .. score .. " | R: restart"
  else
    status = score .. " | Best: " .. state.largest .. " | Moves: " .. state.turns
  end
  return {rows = rows, status = status, finished = state.phase == "lost"}
end

return {
  api = 1, id = "2048", title = "2048",
  summary = "Slide and merge equal numbers on a 4x4 board. Reach 2048, then keep going.",
  controls = "Arrows/HJKL: slide all tiles | Equal tiles merge once per move | Enter: continue after 2048 | R: restart",
  width = 15, height = 7, tiles = tiles,
  init = init, key = key, tick = function() end, draw = draw,
  _rules = Puzzle, -- Repository tests use the pure rules; the host ignores this field.
}
