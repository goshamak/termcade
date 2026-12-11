-- API v1 example: copy this file to a plugin directory. No Rust changes needed.
local x, y, moves
local width, height = 12, 7
return {
  api = 1, id = "orbit-dot", title = "Orbit Dot",
  summary = "A tiny cartridge you can use as a starting point.",
  controls = "Arrows: move the dot",
  width = width, height = height,
  tiles = { ["@"] = {glyph = "()", ink = "pink"} },
  init = function() x, y, moves = 6, 4, 0 end,
  key = function(k)
    local dx = (k == "right" and 1) or (k == "left" and -1) or 0
    local dy = (k == "down" and 1) or (k == "up" and -1) or 0
    local nx, ny = math.max(1, math.min(width, x + dx)), math.max(1, math.min(height, y + dy))
    if nx ~= x or ny ~= y then x, y, moves = nx, ny, moves + 1 end
  end,
  tick = function(dt) end,
  draw = function()
    local rows = {}
    for yy = 1, height do
      rows[yy] = yy == y and ((" "):rep(x - 1) .. "@" .. (" "):rep(width - x)) or (" "):rep(width)
    end
    return {rows = rows, status = "Moves: " .. moves}
  end,
}
