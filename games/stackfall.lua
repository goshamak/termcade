-- Termcade cartridge API v1: classic falling blocks with a seven-piece bag.
local width, height = 10, 20
local names = {"I", "J", "L", "O", "S", "T", "Z"}
-- 0-based offsets, rotating in a 3x3 box (4x4 for I, static for O).
local starts = {
  I = {0, 1, 1, 1, 2, 1, 3, 1},
  J = {0, 0, 0, 1, 1, 1, 2, 1},
  L = {2, 0, 0, 1, 1, 1, 2, 1},
  O = {1, 0, 2, 0, 1, 1, 2, 1},
  S = {1, 0, 2, 0, 0, 1, 1, 1},
  T = {1, 0, 0, 1, 1, 1, 2, 1},
  Z = {0, 0, 1, 0, 1, 1, 2, 1},
}
local forms = {}
for _, kind in ipairs(names) do
  forms[kind] = {starts[kind]}
  for n = 2, 4 do
    local prev, new = forms[kind][n - 1], {}
    local side = kind == "I" and 3 or 2
    for i = 1, 8, 2 do
      if kind == "O" then new[i], new[i + 1] = prev[i], prev[i + 1]
      else new[i], new[i + 1] = side - prev[i + 1], prev[i] end
    end
    forms[kind][n] = new
  end
end

local board, bag, piece, next_kind, x, y, angle
local score, lines, level, elapsed, lock_time, lock_moves, finished
local lock_delay, max_lock_moves = 0.45, 12
local clear_points = {100, 300, 500, 800}
local wall_kicks = {{0, 0}, {-1, 0}, {1, 0}, {-2, 0}, {2, 0}, {0, -1}, {0, -2}}

local function new_row()
  local r = {}
  for col = 1, width do r[col] = " " end
  return r
end

local function draw_piece()
  if #bag == 0 then
    for i, kind in ipairs(names) do bag[i] = kind end
    for i = #bag, 2, -1 do
      local j = math.random(i)
      bag[i], bag[j] = bag[j], bag[i]
    end
  end
  return table.remove(bag)
end

local function fits(tx, ty, rotation)
  local coords = forms[piece][rotation]
  for i = 1, 8, 2 do
    local col, row = tx + coords[i], ty + coords[i + 1]
    if col < 1 or col > width or row > height then return false end
    if row >= 1 and board[row][col] ~= " " then return false end
  end
  return true
end

local function spawn()
  piece, x, y, angle = next_kind, width // 2 - 1, 0, 1
  next_kind = draw_piece()
  elapsed, lock_time, lock_moves = 0, 0, 0
  if not fits(x, y, angle) then finished = true end
end

local function init()
  board, bag = {}, {}
  for row = 1, height do board[row] = new_row() end
  score, lines, level, finished = 0, 0, 1, false
  next_kind = draw_piece()
  spawn()
end

local function lock()
  local coords = forms[piece][angle]
  for i = 2, 8, 2 do
    if y + coords[i] < 1 then finished = true; return end
  end
  for i = 1, 8, 2 do board[y + coords[i + 1]][x + coords[i]] = piece end

  local write = height
  for row = height, 1, -1 do
    local full = true
    for col = 1, width do
      if board[row][col] == " " then full = false; break end
    end
    if not full then board[write] = board[row]; write = write - 1 end
  end
  local cleared = write
  if cleared > 0 then
    for row = 1, cleared do board[row] = new_row() end
    score, lines = score + clear_points[cleared] * level, lines + cleared
    level = 1 + lines // 10
  end
  spawn()
end

local function shift(tx, ty, rotation)
  if not fits(tx, ty, rotation) then return false end
  local grounded = not fits(x, y + 1, angle)
  x, y, angle = tx, ty, rotation
  if grounded and lock_moves < max_lock_moves then
    lock_time, lock_moves = 0, lock_moves + 1
  end
  return true
end

local function landing_row()
  local drop = y
  while fits(x, drop + 1, angle) do drop = drop + 1 end
  return drop
end

local vim_motion = {h = "left", j = "down", k = "up", l = "right"}

local function key(k)
  if finished then return end
  k = vim_motion[k] or k
  if k == "left" or k == "a" then shift(x - 1, y, angle)
  elseif k == "right" or k == "d" then shift(x + 1, y, angle)
  elseif k == "up" or k == "w" or k == "z" or k == "x" then
    if piece == "O" then return end
    local rotation = k == "z" and ((angle + 2) % 4 + 1) or (angle % 4 + 1)
    for _, kick in ipairs(wall_kicks) do
      if shift(x + kick[1], y + kick[2], rotation) then break end
    end
  elseif k == "down" or k == "s" then
    if fits(x, y + 1, angle) then
      y, score, elapsed = y + 1, score + 1, 0
    end
  elseif k == "space" then
    local goal = landing_row()
    score, y = score + (goal - y) * 2, goal
    lock()
  end
end

local function tick(dt)
  if finished then return end
  dt = math.max(0, math.min(0.25, dt))
  if fits(x, y + 1, angle) then
    elapsed = elapsed + dt
    local interval = math.max(0.07, 0.78 * 0.83 ^ (level - 1))
    while elapsed >= interval and fits(x, y + 1, angle) do
      y, elapsed = y + 1, elapsed - interval
    end
  else
    lock_time = lock_time + dt
    if lock_time >= lock_delay then lock() end
  end
end

local function draw()
  local matrix, rows = {}, {}
  for row = 1, height do
    matrix[row] = {}
    for col = 1, width do matrix[row][col] = board[row][col] end
  end
  if not finished then
    local coords, goal = forms[piece][angle], landing_row()
    for i = 1, 8, 2 do
      local row, col = goal + coords[i + 1], x + coords[i]
      if row >= 1 and matrix[row][col] == " " then matrix[row][col] = "." end
    end
    for i = 1, 8, 2 do
      local row, col = y + coords[i + 1], x + coords[i]
      if row >= 1 then matrix[row][col] = piece end
    end
  end
  for row = 1, height do rows[row] = table.concat(matrix[row]) end
  return {
    rows = rows, finished = finished,
    status = "Score: " .. score .. "  |  Lines: " .. lines .. "  |  Level: " .. level
      .. "  |  Next: " .. next_kind .. (finished and "  |  Game over" or ""),
  }
end

return {
  api = 1, id = "stackfall", title = "Stackfall",
  summary = "Stack seven falling shapes, clear rows and keep pace as gravity speeds up.",
  controls = "Left/Right or H/L or A/D: move   Up/K/W/X: rotate   Z: reverse rotate   Down/J/S: soft drop   Space: hard drop",
  width = width, height = height,
  tiles = {
    I = {glyph = "[]", ink = "cyan"}, J = {glyph = "[]", ink = "blue"},
    L = {glyph = "[]", ink = "amber"}, O = {glyph = "[]", ink = "pink"},
    S = {glyph = "[]", ink = "green"}, T = {glyph = "[]", ink = "violet"},
    Z = {glyph = "[]", ink = "red"}, ["."] = {glyph = "..", ink = "muted"},
  },
  init = init, key = key, tick = tick, draw = draw,
}
