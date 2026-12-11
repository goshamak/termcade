-- Standalone: lua5.4 tests/game_2048_rules.lua [optional path to 2048.lua]
local cart = assert(dofile(arg[1] or "games/2048.lua"))
local Puzzle = assert(cart._rules, "2048 rules not exported")

local function eq(actual, expected, label)
  assert(actual == expected, ("%s: expected %s, got %s"):format(label, tostring(expected), tostring(actual)))
end

local function entries(actual, expected, label)
  eq(#actual, #expected, label .. " length")
  for i, value in ipairs(expected) do
    eq(actual[i], value, label .. " index " .. i)
    eq(math.type(actual[i]), "integer", label .. " integer value " .. i)
  end
end

local function copy(a)
  return {table.unpack(a)}
end

local function sum(a)
  local n = 0
  for _, value in ipairs(a) do n = n + value end
  return n
end

local function test(label, fn)
  fn()
  print("PASS: " .. label)
end

-- Queue reference: each input tile is consumed once; new output is never queued.
local function oracle_line(line)
  local source = {}
  for _, value in ipairs(line) do
    if value ~= 0 then source[#source + 1] = value end
  end
  local target, gain = {}, 0
  while #source > 0 do
    local value = table.remove(source, 1)
    if value == source[1] then
      table.remove(source, 1)
      value = 2 * value
      gain = gain + value
    end
    target[#target + 1] = value
  end
  while #target < 4 do target[#target + 1] = 0 end
  return target, gain
end

test("2048 row merge examples and exhaustive queue-oracle comparison", function()
  local huge = 1 << 40
  local examples = {
    {{0, 0, 0, 0}, {0, 0, 0, 0}, 0},
    {{2, 2, 2, 2}, {4, 4, 0, 0}, 8},
    {{4, 4, 8, 0}, {8, 8, 0, 0}, 8},
    {{4, 0, 4, 4}, {8, 4, 0, 0}, 8},
    {{2, 0, 2, 4}, {4, 4, 0, 0}, 4},
    {{2, 2, 4, 4}, {4, 8, 0, 0}, 12},
    {{0, huge, 0, huge}, {huge * 2, 0, 0, 0}, huge * 2},
  }
  for i, fixture in ipairs(examples) do
    local got, gain = Puzzle.merge(fixture[1])
    entries(got, fixture[2], "example " .. i)
    eq(gain, fixture[3], "example gain " .. i)
  end

  local values = {0, 2, 4, 8, 16, 1024, huge}
  for _, a in ipairs(values) do for _, b in ipairs(values) do
    for _, c in ipairs(values) do for _, d in ipairs(values) do
      local line = {a, b, c, d}
      local expected, points = oracle_line(line)
      local got, gain = Puzzle.merge(line)
      entries(got, expected, "oracle line")
      eq(gain, points, "oracle gain")
      eq(sum(got), a + b + c + d, "line conservation")
      entries(line, {a, b, c, d}, "merge leaves its input unchanged")
    end end
  end end
end)

local function oracle_board(board, dir)
  local output, gain, changed = {}, 0, false
  for lane = 1, 4 do
    local positions, sequence = {}, {}
    for distance = 1, 4 do
      local row, column
      if dir == "left" then row, column = lane, distance
      elseif dir == "right" then row, column = lane, 5 - distance
      elseif dir == "up" then row, column = distance, lane
      else row, column = 5 - distance, lane end
      local i = (row - 1) * 4 + column
      positions[distance], sequence[distance] = i, board[i]
    end
    local moved, points = oracle_line(sequence)
    gain = gain + points
    for j, i in ipairs(positions) do
      output[i] = moved[j]
      if moved[j] ~= board[i] then changed = true end
    end
  end
  return output, gain, changed
end

local function board(...)
  local b = {...}
  while #b < 16 do b[#b + 1] = 0 end
  return b
end

test("four directions match an independent row-major oracle without mutation", function()
  local directions = {"left", "right", "up", "down"}
  local inputs = {
    board(), board(2), board(0, 0, 0, 0, 0, 0, 0, 0, 0, 2),
    board(2, 2, 4, 4, 0, 4, 0, 8, 4, 4, 2, 0, 8, 0, 2, 8),
    board(2, 4, 2, 4, 4, 2, 4, 2, 2, 4, 2, 4, 4, 2, 4, 2),
  }
  local values, r = {0, 0, 0, 2, 2, 4, 8, 16, 512, 1 << 36}, 587
  for _ = 1, 160 do
    local next_board = {}
    for i = 1, 16 do
      r = (r * 48271) % 2147483647
      next_board[i] = values[r % #values + 1]
    end
    inputs[#inputs + 1] = next_board
  end
  for _, input in ipairs(inputs) do
    local original, movable = copy(input), false
    for _, dir in ipairs(directions) do
      local expected, points, changes = oracle_board(original, dir)
      local result, gain, changed = Puzzle.shift(input, dir)
      entries(result, expected, "shift " .. dir)
      eq(gain, points, "shift gain " .. dir)
      eq(changed, changes, "shift changed " .. dir)
      eq(sum(result), sum(original), "shift conserves mass " .. dir)
      entries(input, original, "shift leaves original unchanged " .. dir)
      movable = movable or changes
    end
    -- The all-empty grid is not a normal game state; implementations may
    -- factor empty-square detection into can_move without a special case.
    if sum(original) > 0 then eq(Puzzle.can_move(input), movable, "can_move oracle") end
  end
end)

local function rng_script(...)
  local replies, calls = {...}, {}
  return function(n)
    local next_call = #calls + 1
    calls[next_call] = n
    local reply = replies[next_call]
    assert(reply and reply >= 1 and reply <= n, "unexpected RNG call #" .. next_call .. " with n=" .. tostring(n))
    return reply
  end, calls
end

local function no_rng()
  error("unexpected RNG call")
end

test("spawn chooses ordered empty slots uniformly, honors the 1-in-10 roll, and skips a full grid", function()
  local solid = board(2, 0, 4, 0, 8, 16, 32, 0, 64, 128, 256, 512, 1024, 2048, 4096, 0)
  local empties = {2, 4, 8, 16}
  for ordinal, expected_slot in ipairs(empties) do
    for roll = 1, 10 do
      local rng, calls = rng_script(ordinal, roll)
      local candidate = copy(solid)
      local slot, value = Puzzle.spawn(candidate, rng)
      eq(slot, expected_slot, "empty slot selected by RNG")
      eq(value, roll == 1 and 4 or 2, "value from roll")
      entries(calls, {4, 10}, "spawn used exactly two RNG calls")
      local expected = copy(solid)
      expected[expected_slot] = value
      entries(candidate, expected, "spawn writes only the chosen empty slot")
    end
  end
  local full = board(2, 4, 2, 4, 4, 2, 4, 2, 2, 4, 2, 4, 4, 2, 4, 2)
  eq(Puzzle.spawn(full, no_rng), nil, "full board does not spawn")
  eq(Puzzle.can_move(full), false, "checkerboard is terminal")
  eq(Puzzle.highest(full), 4, "highest checkerboard value")
  eq(Puzzle.highest(board(0, 2, 1 << 40, 1024)), 1 << 40, "highest retains large integers")
end)

test("new game spawns two different tiles and counts only real legal moves", function()
  local rng, calls = rng_script(1, 10, 1, 1)
  local state = Puzzle.new(rng)
  entries(calls, {16, 10, 15, 10}, "new RNG call order")
  entries(state.board, board(2, 4), "new state contains exactly the two tiles")
  eq(state.score, 0, "new score")
  eq(state.turns, 0, "new turns")
  eq(state.largest, 4, "new largest")
  eq(state.phase, "playing", "starting phase")
  eq(state.reached, false, "not reached yet")

  eq(Puzzle.play(state, "left", no_rng), false, "no-op result")
  eq(Puzzle.play(state, "up", no_rng), false, "second no-op result")
  entries(state.board, board(2, 4), "no-op board unchanged")
  eq(state.score, 0, "no-op score")
  eq(state.turns, 0, "no-op turns")
  local move_rng, move_calls = rng_script(1, 10)
  eq(Puzzle.play(state, "right", move_rng), true, "right move changes board")
  entries(move_calls, {14, 10}, "one tile spawned after real shift")
  entries(state.board, board(2, 0, 2, 4), "right shift and spawn order")
  eq(state.score, 0, "shift without merge does not score")
  eq(state.turns, 1, "one real turn")
end)

local function fixture(tiles, largest)
  return {board = tiles, score = 0, turns = 0, largest = largest, phase = "playing", reached = false}
end

test("winning is a one-time phase, continuing preserves progress and accepts larger tiles", function()
  local state = fixture(board(1024, 1024, 0, 0, 1024, 0, 0, 0, 1024), 1024)
  local rng, calls = rng_script(13, 10)
  eq(Puzzle.play(state, "left", rng), true, "winning shift")
  entries(calls, {13, 10}, "winning move still spawns")
  eq(state.phase, "won", "first 2048 wins")
  eq(state.reached, true, "first target recorded")
  eq(state.score, 2048, "winning points")
  eq(state.turns, 1, "winning turn")
  eq(state.largest, 2048, "winning largest")
  local won_board = copy(state.board)

  Puzzle.keep_playing(state)
  eq(state.phase, "playing", "continue phase")
  eq(state.reached, true, "continue retains milestone")
  eq(state.score, 2048, "continue preserves score")
  eq(state.turns, 1, "continue preserves turns")
  entries(state.board, won_board, "continue preserves board")

  local last_empty = function(n) return n == 10 and 10 or n end
  eq(Puzzle.play(state, "up", last_empty), true, "another 2048 can be made")
  eq(state.phase, "playing", "another 2048 does not open win phase again")
  eq(state.score, 4096, "second merge scores")
  eq(Puzzle.play(state, "up", last_empty), true, "two 2048 tiles merge")
  eq(state.largest, 4096, "post-goal larger tile")
  eq(state.phase, "playing", "post-goal merge does not pause play")
end)

test("a full dead grid enters the loss phase after its last actual move", function()
  local state = fixture(board(2, 2, 8, 16, 8, 16, 2, 4, 2, 4, 8, 16, 8, 16, 2, 4), 16)
  eq(Puzzle.can_move(state.board), true, "full board with a neighboring pair remains playable")
  local rng, calls = rng_script(1, 2)
  eq(Puzzle.play(state, "left", rng), true, "last successful shift")
  entries(calls, {1, 10}, "used the remaining free slot")
  entries(state.board, board(4, 8, 16, 2, 8, 16, 2, 4, 2, 4, 8, 16, 8, 16, 2, 4), "locked result")
  eq(state.score, 4, "points after final merge")
  eq(state.turns, 1, "final turn counted")
  eq(Puzzle.can_move(state.board), false, "last spawn filled an immovable board")
  eq(state.phase, "lost", "loss detects no adjacent equal tiles")
  eq(Puzzle.play(state, "right", no_rng), false, "lost board cannot move or use RNG")
end)

local function start_fixture(state)
  local original_new = Puzzle.new
  Puzzle.new = function() return state end
  cart.init()
  Puzzle.new = original_new
end

test("actual cartridge frame shows full large numbers and fits its fixed grid", function()
  local tiles = board(2048, 4096, 8192, 16384, 32768, 65536, 131072, 262144,
    524288, 1 << 20, 1 << 23, 1 << 40, 1 << 61, 1 << 62, 0, 2)
  local labels = {"2048", "4096", "8192", "16384", "32768", "65536", "131072",
    "262144", "524288", "2^20", "2^23", "2^40", "2^61", "2^62", ".", "2"}
  start_fixture(fixture(tiles, 1 << 62))
  local frame = cart.draw()
  eq(#frame.rows, 7, "draw height")
  for y, row in ipairs(frame.rows) do
    eq(#row, 15, "draw width")
    if y % 2 == 1 then
      local i = 0
      for encoded in row:gmatch("[^|]+") do
        i = i + 1
        eq(#encoded, 3, "three API cells per number")
        local glyph = encoded:gsub(".", function(key)
          local tile = assert(cart.tiles[key], "missing draw tile")
          return tile.face and (tile.face .. " ") or tile.glyph
        end)
        eq(glyph:gsub(" ", ""), labels[((y - 1) // 2) * 4 + i], "large tile label")
      end
      eq(i, 4, "four logical tiles per row")
    end
  end
  assert(frame.status:find("Best: " .. tostring(1 << 62), 1, true))
end)

test("cartridge callbacks hold winning tiles until Enter and finish only on loss", function()
  local winning = fixture(board(2048, 4, 2), 2048)
  winning.phase, winning.reached, winning.score = "won", true, 2048
  start_fixture(winning)
  local paused = cart.draw()
  assert(paused.status:find("Enter: continue", 1, true))
  eq(paused.finished, false, "winning still accepts Enter")
  cart.key("j")
  eq(table.concat(cart.draw().rows), table.concat(paused.rows), "movement ignored during win")
  cart.key("enter")
  assert(cart.draw().status:find("Score: 2048 | Best: 2048", 1, true))
  eq(table.concat(cart.draw().rows), table.concat(paused.rows), "continue keeps the frame")

  local dead = fixture(board(2, 4, 2, 4, 4, 2, 4, 2, 2, 4, 2, 4, 4, 2, 4, 2), 4)
  start_fixture(dead)
  cart.key("h")
  eq(cart.draw().finished, true, "a blocked game finishes")
  assert(cart.draw().status:find("No moves", 1, true))
  cart.init()
  assert(cart.draw().status:find("Moves: 0", 1, true))
  eq(cart.draw().finished, false, "init resets the game")
end)
