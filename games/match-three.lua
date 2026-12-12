-- Termcade Lua API v1: Match Three, animated ASCII gems.
-- Match-three mechanics. A board is a dense row-major array of 64 integers.
local Match = {width = 8, height = 8, colors = 6}
local W, H, C = Match.width, Match.height, Match.colors
local SIZE, MAX_MAKE, MAX_SHUFFLE = W * H, 4, 6

local function in_board(at)
  return math.type(at) == "integer" and at >= 1 and at <= SIZE
end

function Match.neighbours(a, b)
  if not in_board(a) or not in_board(b) then return false end
  local delta = math.abs(a - b)
  return delta == W or (delta == 1 and (a - 1) // W == (b - 1) // W)
end

local function scan(board, start, stride, length, marks, count)
  local first, value = 0, board[start]
  for i = 1, length do
    local next_value = i == length and 0 or board[start + i * stride]
    if next_value ~= value or i == length then
      if value ~= 0 and i - first >= 3 then
        for offset = first, i - 1 do
          local at = start + offset * stride
          if not marks[at] then
            marks[at] = true
            count = count + 1
          end
        end
      end
      first, value = i, next_value
    end
  end
  return count
end

function Match.find(board)
  local marks, count = {}, 0
  for row = 0, H - 1 do count = scan(board, 1 + row * W, 1, W, marks, count) end
  for col = 1, W do count = scan(board, col, W, H, marks, count) end
  return marks, count
end

-- Count only around a swap endpoint, against the board as it would look after
-- swapping. We never change the input board, or consider a distant old match.
local function line_after_swap(board, at, other, wanted)
  local col, row = (at - 1) % W, (at - 1) // W
  local before = col > 0 and at - 1 ~= other and board[at - 1] == wanted
  local after = col < W - 1 and at + 1 ~= other and board[at + 1] == wanted
  if (before and after)
    or (before and col > 1 and board[at - 2] == wanted)
    or (after and col < W - 2 and board[at + 2] == wanted)
  then
    return true
  end
  before = row > 0 and at - W ~= other and board[at - W] == wanted
  after = row < H - 1 and at + W ~= other and board[at + W] == wanted
  return (before and after)
    or (before and row > 1 and board[at - 2 * W] == wanted)
    or (after and row < H - 2 and board[at + 2 * W] == wanted)
end

local function makes_match(board, a, b)
  local first, second = board[a], board[b]
  return first ~= 0 and second ~= 0 and first ~= second
    and (line_after_swap(board, a, b, second) or line_after_swap(board, b, a, first))
end

function Match.swap(board, a, b)
  if not Match.neighbours(a, b) or not makes_match(board, a, b) then return nil end
  local copy = {}
  for i = 1, SIZE do copy[i] = board[i] end
  copy[a], copy[b] = copy[b], copy[a]
  local marks, count = Match.find(copy)
  return copy, marks, count
end

function Match.first_move(board)
  for at = 1, SIZE do
    if at % W ~= 0 and makes_match(board, at, at + 1) then return at, at + 1 end
    if at <= SIZE - W and makes_match(board, at, at + W) then return at, at + W end
  end
  return nil
end

function Match.has_move(board)
  return Match.first_move(board) ~= nil
end

-- Moving bottom-up allows a whole column to fall together, while no single
-- gem can move more than one row this step; only the top row is refilled.
function Match.fall_step(board, rng)
  rng = rng or math.random
  local changed = false
  for at = SIZE - W, 1, -1 do
    if board[at] ~= 0 and board[at + W] == 0 then
      board[at + W], board[at], changed = board[at], 0, true
    end
  end
  for at = 1, W do
    if board[at] == 0 then board[at], changed = rng(C), true end
  end
  for at = W + 1, SIZE do
    if board[at] == 0 then return changed, false end
  end
  return changed, true
end

local function random_without_matches(rng)
  local board = {}
  for at = 1, SIZE do
    local left, above = 0, 0
    if (at - 1) % W >= 2 and board[at - 1] == board[at - 2] then left = board[at - 1] end
    if at > 2 * W and board[at - W] == board[at - 2 * W] then above = board[at - W] end
    if left == above then above = 0 end
    if left > above then left, above = above, left end
    local value = rng(C - (left > 0 and 1 or 0) - (above > 0 and 1 or 0))
    if left > 0 and value >= left then value = value + 1 end
    if above > 0 and value >= above then value = value + 1 end
    board[at] = value
  end
  return board
end

-- A striped grid has no lines. The two modified squares make an A-B-A
-- pattern plus an A directly below its center, without introducing any line.
local function fallback(rng)
  local board, color_shift = {}, rng(C) - 1
  for y = 0, H - 1 do
    for x = 0, W - 1 do
      local code = ((y == 0 and x == 2) or (y == 1 and x == 1)) and 0 or x + 2 * y
      board[1 + y * W + x] = (code + color_shift) % C + 1
    end
  end
  return board
end

function Match.make_board(rng)
  rng = rng or math.random
  for _ = 1, MAX_MAKE do
    local board = random_without_matches(rng)
    if Match.has_move(board) then return board end
  end
  return fallback(rng)
end

-- Retain the color multiset where possible; return a fresh valid board either
-- way, so the caller can leave its score/progress untouched.
function Match.reshuffle(board, rng)
  rng = rng or math.random
  local copy = {}
  for i = 1, SIZE do
    if board[i] == 0 then return Match.make_board(rng) end
    copy[i] = board[i]
  end
  for _ = 1, MAX_SHUFFLE do
    for i = SIZE, 2, -1 do
      local j = rng(i)
      copy[i], copy[j] = copy[j], copy[i]
    end
    local _, matches = Match.find(copy)
    if matches == 0 and Match.has_move(copy) then return copy end
  end
  return Match.make_board(rng)
end

local W, H = Match.width, Match.height
local GOAL, TURNS, MAX_CHAIN = 1000, 20, 8
local gems = {
  { "<>", "cyan" }, { "()", "amber" }, { "/\\", "violet" },
  { "{}", "pink" }, { "[]", "green" }, { "**", "red" },
}

-- A gem uses precisely four terminal columns. Its outline tells the whole
-- story even when NO_COLOR or an older API v1 renderer drops backgrounds.
local tiles, palette, next_code = {}, {}, 33
local function tile_code(glyph, ink, background)
  local id = glyph .. ink .. ":" .. background
  if palette[id] then return palette[id] end
  assert(next_code <= 126, "Match Three palette is too large")
  local code = string.char(next_code)
  next_code = next_code + 1
  local tile = { glyph = glyph, ink = ink, background = background }
  if glyph == "  " then
    tile.glyph, tile.face = ". ", " "
  end
  tiles[code], palette[id] = tile, code
  return code
end

local function two_cells(display, ink, background)
  return tile_code(display:sub(1, 2), ink, background)
    .. tile_code(display:sub(3, 4), ink, background)
end

local faces = {plain = {}, cursor = {}, picked = {}, near = {}, glow = {}}
for i, item in ipairs(gems) do
  local glyph, ink = item[1], item[2]
  faces.plain[i] = two_cells(" " .. glyph .. " ", ink, "dark")
  faces.cursor[i] = two_cells("[" .. glyph .. "]", ink, "cursor")
  faces.picked[i] = two_cells("{" .. glyph .. "}", ink, "selected")
  faces.near[i] = two_cells("." .. glyph .. ".", ink, "last")
  faces.glow[i] = two_cells("*" .. glyph .. "*", "amber", "light")
end
local gap = two_cells("    ", "muted", "dark")
local dust = two_cells(" .. ", "muted", "dark")

local motion = {
  h = {-1, 0}, left = {-1, 0}, l = {1, 0}, right = {1, 0},
  k = {0, -1}, up = {0, -1}, j = {0, 1}, down = {0, 1},
}

local function coordinate(i)
  return string.char(65 + ((i - 1) % W)) .. ((i - 1) // W + 1)
end

local function new_game(rng)
  return {
    board = Match.make_board(rng), rng = rng, score = 0, turns = TURNS,
    cursor = 1, selected = nil, phase = "ready", chain = 0, points = 0,
  }
end

local function phase(g, name, seconds)
  g.phase, g.remaining = name, seconds
end

local function animate(g, ordinary, fast)
  return g.chain >= 4 and fast or ordinary
end

local function input(g, key)
  if g.phase ~= "ready" then return end
  if motion[key] then
    local dx, dy = motion[key][1], motion[key][2]
    local x, y = (g.cursor - 1) % W, (g.cursor - 1) // W
    x = math.max(0, math.min(W - 1, x + dx))
    y = math.max(0, math.min(H - 1, y + dy))
    g.cursor, g.note = y * W + x + 1, nil
  elseif key == "x" then
    g.selected, g.note = nil, nil
  elseif key == "enter" or key == "space" then
    if not g.selected then
      g.selected, g.note = g.cursor, "Picked " .. coordinate(g.cursor)
    elseif g.selected == g.cursor then
      g.selected, g.note = nil, nil
    elseif not Match.neighbours(g.selected, g.cursor) then
      g.note = "Choose a neighbour"
    else
      local board, marks, count = Match.swap(g.board, g.selected, g.cursor)
      if not board then
        g.note = "No match"
        return
      end
      g.board, g.marks, g.count = board, marks, count
      g.swap_from, g.swap_to = g.selected, g.cursor
      g.selected, g.note = nil, nil
      g.turns, g.chain, g.points = g.turns - 1, 1, 0
      phase(g, "swap", 0.14)
    end
  end
end

local function finish_turn(g)
  g.marks, g.count = nil, nil
  if g.score >= GOAL then
    phase(g, "victory", 0.80)
  elseif g.turns == 0 then
    phase(g, "lost")
  else
    phase(g, "ready")
    g.note = g.chain > 1 and ("Chain x" .. g.chain .. " +" .. g.points) or nil
  end
end

local function reshuffle(g)
  g.board = Match.reshuffle(g.board, g.rng)
  g.marks, g.count = nil, nil
  phase(g, "shuffle", 0.27)
end

local function step(g, dt)
  if not g.remaining then return end
  g.remaining = g.remaining - dt
  if g.remaining > 0 then return end

  if g.phase == "swap" then
    phase(g, "match", 0.18)
  elseif g.phase == "match" then
    for i in pairs(g.marks) do g.board[i] = 0 end
    local earned = g.count * 10 * g.chain
    g.score, g.points = g.score + earned, g.points + earned
    phase(g, "fade", animate(g, 0.12, 0.07))
  elseif g.phase == "fade" then
    g.fall_steps = 0
    phase(g, "fall", animate(g, 0.075, 0.045))
  elseif g.phase == "fall" then
    g.fall_steps = g.fall_steps + 1
    local changed, full = Match.fall_step(g.board, g.rng)
    if full then
      phase(g, "settle", animate(g, 0.105, 0.065))
    elseif not changed or g.fall_steps > H then
      -- Guard against an unexpected stalled refill. Progress is in g,
      -- never replaced during a shuffle.
      reshuffle(g)
    else
      phase(g, "fall", animate(g, 0.075, 0.045))
    end
  elseif g.phase == "settle" then
    local marks, count = Match.find(g.board)
    if count > 0 and g.chain < MAX_CHAIN then
      g.chain, g.marks, g.count = g.chain + 1, marks, count
      phase(g, "match", animate(g, 0.16, 0.095))
    elseif count > 0 or (g.score < GOAL and g.turns > 0 and not Match.has_move(g.board)) then
      reshuffle(g)
    else
      finish_turn(g)
    end
  elseif g.phase == "shuffle" then
    finish_turn(g)
    if g.phase == "ready" then g.note = "New swaps ready" end
  elseif g.phase == "victory" then
    phase(g, "won")
  end
end

local function face(g, i)
  local value = g.board[i]
  if value == 0 then
    return g.phase == "fade" and g.marks[i] and dust or gap
  end
  local v = "plain"
  if g.phase == "ready" then
    if i == g.selected then
      v = "picked"
    elseif i == g.cursor then
      v = "cursor"
    elseif g.selected and Match.neighbours(g.selected, i) then
      v = "near"
    end
  elseif g.phase == "swap" then
    if i == g.swap_from then v = "picked" end
    if i == g.swap_to then v = "cursor" end
  elseif g.phase == "match" and g.marks[i] then
    v = "glow"
  elseif g.phase == "victory" or g.phase == "shuffle" then
    local x, y = (i - 1) % W, (i - 1) // W
    local pulse = math.floor(g.remaining * 18)
    if (x + y * 2 + pulse) % 5 == 0 then v = "glow" end
  end
  return faces[v][value]
end

local function draw(g)
  local rows = {}
  for y = 0, H - 1 do
    local row = {}
    for x = 1, W do row[x] = face(g, y * W + x) end
    rows[y + 1] = table.concat(row)
  end
  local tally = ("Score: %d/%d | Left: %d"):format(g.score, GOAL, g.turns)
  local title
  if g.phase == "ready" then
    title = g.note
  elseif g.phase == "swap" then
    title = "Swap"
  elseif g.phase == "match" then
    title = ("Match %d | x%d"):format(g.count, g.chain)
  elseif g.phase == "fade" then
    title = "Clear +" .. (g.count * 10 * g.chain)
  elseif g.phase == "fall" then
    title = "Fall " .. g.fall_steps
  elseif g.phase == "settle" then
    title = "Settle"
  elseif g.phase == "shuffle" then
    title = "Shuffling"
  elseif g.phase == "victory" or g.phase == "won" then
    title = "Victory"
  elseif g.phase == "lost" then
    title = "Goal missed"
  end
  local status = title and (title .. " | " .. tally) or tally
  if g.phase == "won" or g.phase == "lost" then status = status .. " | R: restart" end
  return {rows = rows, status = status, finished = g.phase == "won" or g.phase == "lost"}
end

local game
return {
  api = 1, id = "match-three", title = "Match Three", width = W * 2, height = H, tiles = tiles,
  summary = "Swap nearby gems, set off cascades and score 1000 points in 20 moves.",
  controls = "Arrows/HJKL: move | Enter/Space: pick or swap a neighbour | X: cancel | Match 3+. Score 1000 in 20 moves; R restarts.",
  init = function() game = new_game() end,
  key = function(key) input(game, key) end,
  tick = function(dt) step(game, dt) end,
  draw = function() return draw(game) end,
  _rules = Match,
  _model = {new = new_game, key = input, tick = step, draw = draw, goal = GOAL, moves = TURNS, max_chain = MAX_CHAIN},
}
