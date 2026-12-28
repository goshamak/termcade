local game = assert(dofile(arg[1] or "games/tic-tac-toe.lua"))
local rules = assert(game._rules)
local triples = {{1,2,3},{4,5,6},{7,8,9},{1,4,7},{2,5,8},{3,6,9},{1,5,9},{3,5,7}}
local function board() return {0,0,0,0,0,0,0,0,0} end
for _, line in ipairs(triples) do
  for player = 1,2 do
    local b = board()
    for _, i in ipairs(line) do b[i] = player end
    local winner, cells = rules.result(b)
    assert(winner == player and table.concat(cells) == table.concat(line))
  end
end
assert(rules.result(board()) == nil)
assert(rules.result({1,2,1,1,2,2,2,1,1}) == 0)
assert(rules.result({1,2,1,2,1,2,2,1,1}) == 1, "full-board win takes precedence")

-- Independent reference: absolute X score, exhaustive children, terminal
-- recognition from coordinate pairs rather than the implementation's lines.
local function outcome(b)
  for i = 1,9 do
    for _, delta in ipairs({1,3,4,2}) do
      local j = i + 2 * delta
      local col = (i - 1) % 3
      if j <= 9 and (delta == 3 or (delta == 2 and col == 2) or
        ((delta == 1 or delta == 4) and col == 0)) then
        local v = b[i]
        if v ~= 0 and b[i+delta] == v and b[j] == v then return v end
      end
    end
  end
  for i = 1,9 do if b[i] == 0 then return nil end end
  return 0
end
local memo, visited, checked = {}, {}, 0
local function value(b, turn)
  local key = table.concat(b)
  if memo[key] ~= nil then return memo[key] end
  local result = outcome(b)
  if result ~= nil then return result == 0 and 0 or (result == 1 and 1 or -1) end
  local best = turn == 1 and -2 or 2
  for i = 1,9 do
    if b[i] == 0 then
      b[i] = turn
      local score = value(b, 3-turn)
      b[i] = 0
      best = turn == 1 and math.max(best, score) or math.min(best, score)
    end
  end
  memo[key] = best
  return best
end
local function traverse(b, turn)
  local key = table.concat(b)
  if visited[key] then return end
  visited[key] = true
  local result = outcome(b)
  assert(rules.result(b) == result, key)
  if result ~= nil then return end
  local search = rules.search(b, turn)
  local ready, chosen
  for _ = 1,512 do
    ready, chosen = rules.step(search, 160)
    if ready then break end
  end
  assert(ready and b[chosen] == 0 and table.concat(b) == key, key)
  local expected = value(b, turn)
  b[chosen] = turn
  assert(value(b, 3-turn) == expected, "suboptimal move: " .. key)
  b[chosen] = 0
  checked = checked + 1
  for i = 1,9 do
    if b[i] == 0 then
      b[i] = turn
      traverse(b, 3-turn)
      b[i] = 0
    end
  end
end
traverse(board(), 1)
assert(checked == 4520, checked)
print("PASS: all standard lines, full-board precedence, and optimal play on " .. checked .. " reachable live boards")

game.init()
game.key("right")
assert(game.draw().status:find("[Two players]", 1, true))
game.key("enter")
game.key("enter") -- X at center
game.key("enter") -- illegal, O still to move
assert(game.draw().status:find("O to move", 1, true))
for _ = 1,160 do game.tick(0.033) end
assert(game.draw().status:find("O to move", 1, true), "local mode must not run CPU")

local max = 0
game.init()
game.key("enter")
game.key("enter")
for _ = 1,512 do
  local instructions = 0
  debug.sethook(function() instructions = instructions + 100 end, "", 100)
  game.tick(0.033)
  debug.sethook()
  max = math.max(max, instructions)
  if not game.draw().status:find("thinking", 1, true) then break end
end
assert(max > 0 and max < 250000 and game.draw().status:find("X to move", 1, true))
print("PASS: local two-player and CPU callback budget (observed peak ~" .. max .. " instructions)")

game.init()
game.key("right")
game.key("enter")
local function press(...)
  for _, key in ipairs({...}) do game.key(key) end
end
press("k","h","enter") -- X at 1
press("j","enter") -- O at 4
press("k","l","enter") -- X at 2
press("j","enter") -- O at 5
press("k","l","enter") -- X at 3
local first_glow = game.draw()
assert(first_glow.status:find("X wins!", 1, true))
local _, first_sparks = table.concat(first_glow.rows):gsub("%*", "")
assert(first_sparks == 2, "one square highlights first")
game.tick(0.15)
local _, second_sparks = table.concat(game.draw().rows):gsub("%*", "")
assert(second_sparks == 4, "the winning line sweeps across the board")
game.tick(0.50)
local win = game.draw()
local _, final_sparks = table.concat(win.rows):gsub("%*", "")
assert(final_sparks == 6 and win.status:find("X wins!", 1, true))
local snapshot = table.concat(win.rows)
press("j","enter")
game.tick(0.033)
assert(game.draw().status == win.status and table.concat(game.draw().rows) == snapshot)
print("PASS: real local win reaches a stable terminal frame and rejects further moves")
