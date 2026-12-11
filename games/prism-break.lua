-- Termcade cartridge API v1: a grid-rendered game with continuous ball movement.
local width, height = 28, 17
local paddle_row, paddle_width = height - 1, 6
local brick_top, brick_rows, brick_cols = 3, 4, 7
local left, x, y, vx, vy
local score, lives, bricks, remaining, speed, state

local function clamp(v, lo, hi)
  return math.min(hi, math.max(lo, v))
end

local function park_ball()
  x, y = left + (paddle_width - 1) / 2, paddle_row - 1
  vx, vy = 0, 0
  state = "serve"
end

local function init()
  left = (width - paddle_width) // 2 + 1
  score, lives, speed = 0, 3, 9
  remaining, bricks = brick_cols * brick_rows, {}
  for row = 1, brick_rows do
    bricks[row] = {}
    for col = 1, brick_cols do bricks[row][col] = true end
  end
  park_ball()
end

-- One blank cell separates each three-cell-wide brick.
local function brick_at(px, py)
  local gx, gy = math.floor(px + 0.5), math.floor(py + 0.5)
  local bx, by = (gx - 1) // 4 + 1, gy - brick_top + 1
  if gx >= 1 and gx <= width and (gx - 1) % 4 ~= 0 and bricks[by] and bricks[by][bx] then
    return bx, by
  end
end

local function hit(bx, by)
  bricks[by][bx] = nil
  score, remaining = score + (brick_rows - by + 1) * 10, remaining - 1
  local scale = math.min(14, speed + 0.18) / speed
  speed, vx, vy = speed * scale, vx * scale, vy * scale
  if remaining == 0 then state = "won" end
end

local function key(k)
  if state ~= "serve" and state ~= "play" then return end
  local direction = (k == "left" or k == "a" or k == "h") and -1
    or (k == "right" or k == "d" or k == "l") and 1
  if direction then
    left = clamp(left + direction * 2, 1, width - paddle_width + 1)
    if state == "serve" then park_ball() end
  elseif k == "space" and state == "serve" then
    local sign = lives % 2 == 1 and 1 or -1
    vx, vy, state = sign * speed * 0.47, -speed, "play"
  end
end

local function step(dt)
  local nx, ny = x + vx * dt, y + vy * dt
  if nx < 0.5 then nx, vx = 1 - nx, math.abs(vx) end
  if nx > width + 0.5 then nx, vx = 2 * width + 1 - nx, -math.abs(vx) end
  if ny < 0.5 then ny, vy = 1 - ny, math.abs(vy) end

  local bx, by = brick_at(nx, y)
  if bx then
    nx, vx = x, -vx
    hit(bx, by)
  else
    bx, by = brick_at(x, ny)
    if not bx then bx, by = brick_at(nx, ny) end
    if bx then
      ny, vy = y, -vy
      hit(bx, by)
    end
  end

  local surface = paddle_row - 0.5
  if vy > 0 and y < surface and ny >= surface then
    local contact = x + (nx - x) * ((surface - y) / (ny - y))
    if contact >= left - 0.5 and contact <= left + paddle_width - 0.5 then
      local offset = (contact - (left + (paddle_width - 1) / 2)) / (paddle_width / 2)
      vx, vy = offset * speed * 1.25, -speed
      if math.abs(vx) < 0.8 then vx = (offset < 0 and -1 or 1) * 0.8 end
      ny = 2 * surface - ny
    end
  end

  x, y = nx, ny
  if y > height + 0.5 then
    lives = lives - 1
    speed = 9 + math.min(4, (brick_rows * brick_cols - remaining) * 0.15)
    if lives == 0 then state = "lost" else park_ball() end
  end
end

local function tick(dt)
  -- Keep each substep smaller than a cell so fast shots cannot skip the paddle or bricks.
  local duration = clamp(dt, 0, 0.2)
  local steps = math.max(1, math.ceil(duration * 100))
  for _ = 1, steps do
    if state ~= "play" then break end
    step(duration / steps)
  end
end

local function draw()
  local rows = {}
  for row = 1, height do
    local cells = {}
    for col = 1, width do cells[col] = " " end
    local br = row - brick_top + 1
    if bricks[br] then
      for col = 1, brick_cols do
        if bricks[br][col] then
          local b = (col - 1) * 4
          local mark = tostring(br)
          cells[b + 2], cells[b + 3], cells[b + 4] = mark, mark, mark
        end
      end
    elseif row == paddle_row then
      for col = left, left + paddle_width - 1 do cells[col] = "=" end
    end
    if state ~= "lost" and math.floor(y + 0.5) == row then
      cells[clamp(math.floor(x + 0.5), 1, width)] = "o"
    end
    rows[row] = table.concat(cells)
  end
  local message = ({serve = "  |  Space: serve", won = "  |  You win!", lost = "  |  Game over"})[state] or ""
  return {
    rows = rows,
    status = "Score: " .. score .. "  |  Lives: " .. lives .. "  |  Bricks: " .. remaining .. message,
    finished = state == "won" or state == "lost",
  }
end

return {
  api = 1, id = "prism-break", title = "Prism Break",
  summary = "Angle your shots, shatter every brick and keep the ball alive. A breakout-style cartridge.",
  controls = "Left/Right or H/L or A/D: move   Space: serve",
  width = width, height = height,
  tiles = {
    ["1"] = {glyph = "##", ink = "pink"}, ["2"] = {glyph = "##", ink = "violet"},
    ["3"] = {glyph = "##", ink = "cyan"}, ["4"] = {glyph = "##", ink = "amber"},
    ["="] = {glyph = "==", ink = "green"}, o = {glyph = "()", ink = "paper"},
  },
  init = init, key = key, tick = tick, draw = draw,
}
