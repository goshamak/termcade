-- Standalone tests: lua5.4 tests/match_three_rules.lua [optional cartridge path]
local cart = assert(dofile(arg[1] or "games/match-three.lua"))
local M = assert(cart._rules)
local W, H, C = 8, 8, 6

local function eq(got, expected, what)
  assert(got == expected, ("%s: expected %s, got %s"):format(what, tostring(expected), tostring(got)))
end

local function copy(a)
  return {table.unpack(a)}
end

local function identical(a, b, what)
  eq(#a, #b, what .. " length")
  for i = 1, #b do eq(a[i], b[i], what .. " cell " .. i) end
end

local function test(label, fn)
  fn()
  print("PASS: " .. label)
end

local function at(x, y)
  return (y - 1) * W + x
end

local function blank()
  local b = {}
  for i = 1, W * H do b[i] = 0 end
  return b
end

-- In each possible line triple, mark all three nonempty equal gems. The
-- union over windows also covers longer runs and counts intersections once.
local function reference_lines(b)
  local marked, count = {}, 0
  local function triple(a, c, d)
    if b[a] ~= 0 and b[a] == b[c] and b[c] == b[d] then
      for _, i in ipairs({a, c, d}) do
        if not marked[i] then marked[i], count = true, count + 1 end
      end
    end
  end
  for y = 1, H do
    for x = 1, W do
      if x + 2 <= W then triple(at(x,y), at(x+1,y), at(x+2,y)) end
      if y + 2 <= H then triple(at(x,y), at(x,y+1), at(x,y+2)) end
    end
  end
  return marked, count
end

local function reference_neighbour(a, b)
  if math.type(a) ~= "integer" or math.type(b) ~= "integer"
    or a < 1 or a > W * H or b < 1 or b > W * H then return false end
  return math.abs((a-1)%W - (b-1)%W) + math.abs((a-1)//W - (b-1)//W) == 1
end

local function reference_swap(board, a, b)
  if not reference_neighbour(a,b) or board[a] == 0 or board[b] == 0 or board[a] == board[b] then
    return nil
  end
  local after = copy(board)
  after[a], after[b] = after[b], after[a]
  local marks, count = reference_lines(after)
  if marks[a] or marks[b] then return after, marks, count end
  return nil
end

local function reference_move(board)
  for y = 1, H do
    for x = 1, W do
      local i = at(x,y)
      if x < W and reference_swap(board, i, at(x+1,y)) then return i, at(x+1,y) end
      if y < H and reference_swap(board, i, at(x,y+1)) then return i, at(x,y+1) end
    end
  end
end

local function compare_marks(actual, expected, what)
  for at = 1, W * H do eq(not not actual[at], not not expected[at], what .. " " .. at) end
end

local function no_moves()
  local b = {}
  for y = 1, H do for x = 1, W do
    b[at(x,y)] = ((x - 1) + 2 * (y - 1)) % C + 1
  end end
  return b
end

local function rng(seed)
  local state = seed
  return function(n)
    assert(math.type(n) == "integer" and n >= 1, "invalid RNG request")
    state = (state * 48271) % 2147483647
    return 1 + state % n
  end
end

test("orthogonal neighbours, unique crossing marks, long runs, and separate lines", function()
  eq(M.width, W, "width")
  eq(M.height, H, "height")
  eq(M.colors, C, "colors")
  for a = 0, W*H+1 do for b = 0, W*H+1 do
    eq(M.neighbours(a,b), reference_neighbour(a,b), "adjacency " .. a .. ":" .. b)
  end end
  assert(not M.neighbours(1.5, 2) and not M.neighbours(nil, 2))
  local board = blank()
  for x = 2, 6 do board[at(x,4)] = 1 end
  for y = 2, 5 do board[at(4,y)] = 1 end
  for x = 1, 3 do board[at(x,7)] = 2 end
  for y = 6, 8 do board[at(8,y)] = 3 end
  local expected, count = reference_lines(board)
  eq(count, 14, "5+4 crossing plus two disjoint triples")
  local before = copy(board)
  local marks, actual = M.find(board)
  eq(actual, count, "combined unique marks")
  compare_marks(marks, expected, "combined runs")
  assert(marks[at(4,4)] and not marks[at(1,1)])
  identical(board, before, "find leaves its input unchanged")
  local zero, n = M.find(blank())
  eq(n, 0, "empty cells are not gems")
  assert(next(zero) == nil, "empty board has sparse marks only")
end)

test("invalid swaps are nonmutating; remote lines do not legalize a swap", function()
  local b = no_moves()
  local before = copy(b)
  eq(reference_move(b), nil, "striped fixture has no possible move")
  eq(M.has_move(b), false, "no-move fixture")
  if M.first_move then eq(M.first_move(b), nil, "no possible first move") end
  for _, pair in ipairs({{8,9},{16,17},{1,10},{1,1},{0,1},{64,65},{2,3}}) do
    eq(M.swap(b, pair[1], pair[2]), nil, "illegal swap")
    identical(b, before, "rejected swap caller's board")
  end
  b[1], b[2], b[3] = 6, 6, 6
  before = copy(b)
  eq(M.swap(b, 63, 64), nil, "pre-existing unrelated marks don't count")
  eq(M.swap(b, 1, 2), nil, "identical gems don't swap")
  b[64] = 0
  eq(M.swap(b, 63, 64), nil, "empty slot can't be swapped")
  eq(b[63], before[63], "invalid move doesn't change its nonempty endpoint")
  eq(b[64], 0, "invalid move doesn't change its empty endpoint")
end)

test("all adjacency candidates agree with independent legality and mark oracle", function()
  local next_value = rng(8319281)
  local boards = {no_moves()}
  for _ = 1, 40 do boards[#boards+1] = M.make_board(next_value) end
  for _ = 1, 20 do
    local b = {}
    for i = 1, W*H do b[i] = next_value(C+1)-1 end
    boards[#boards+1] = b
  end
  local legal, rejected = 0, 0
  for _, b in ipairs(boards) do
    local before = copy(b)
    local _, old_marks = reference_lines(b)
    eq(M.has_move(b), reference_move(b) ~= nil, "has_move matches oracle")
    if M.first_move then
      local a, d = M.first_move(b)
      if a then assert(reference_swap(b,a,d), "first_move must identify a legal pair") end
    end
    for y = 1, H do for x = 1, W do
      local a = at(x,y)
      for _, d in ipairs({x<W and at(x+1,y) or 0, y<H and at(x,y+1) or 0}) do
        if d ~= 0 then
          -- Generated grids are stable. Also verify categorical no-op cases
          -- on random marked grids, without prescribing how unrelated old
          -- matches are reported after a valid swap on such a grid.
          if old_marks == 0 or b[a] == b[d] or b[a] == 0 or b[d] == 0 then
            local after, marks, n = reference_swap(b,a,d)
            local got, actual, count = M.swap(b,a,d)
            if after then
              legal = legal + 1
              assert(got ~= b, "successful swap returns a fresh board")
              identical(got, after, "valid swapped result")
              compare_marks(actual, marks, "valid swapped marks")
              eq(count, n, "valid swapped unique mark count")
            else
              rejected = rejected + 1
              eq(got, nil, "oracle rejected swap")
            end
            identical(b, before, "swap never mutates its input")
          end
        end
      end
    end end
  end
  assert(legal > 40 and rejected > 1000, "oracle samples should include plenty of both outcomes")
  print(("  %d legal and %d rejected candidate swaps"):format(legal, rejected))
end)

test("one swap can create two simultaneous disjoint lines", function()
  local b = blank()
  b[at(4,3)], b[at(4,4)], b[at(4,5)] = 1, 2, 1
  b[at(5,3)], b[at(5,4)], b[at(5,5)] = 2, 1, 2
  local _, before_marks = M.find(b)
  eq(before_marks, 0, "setup has no existing match")
  local after, marks, count = M.swap(b, at(4,4), at(5,4))
  assert(after, "paired matches after the swap must be legal")
  eq(count, 6, "both separate triples are marked at once")
  local expected = {}
  for y = 3, 5 do expected[at(4,y)], expected[at(5,y)] = true, true end
  compare_marks(marks, expected, "simultaneous line matches")
  eq(b[at(4,4)], 2, "left original gem unchanged")
  eq(b[at(5,4)], 1, "right original gem unchanged")
end)

local function valid_playable(b)
  eq(#b, W*H, "board cell count")
  for i = 1, W*H do
    assert(math.type(b[i]) == "integer" and b[i] >= 1 and b[i] <= C, "invalid color at " .. i)
  end
  local _, n = reference_lines(b)
  eq(n, 0, "new board has no existing run")
  assert(reference_move(b), "stable board still needs a legal move")
  assert(M.has_move(b), "production agrees board is playable")
end

test("one-step gravity moves each old gem one row at most and spawns only at the top", function()
  local b = blank()
  local column = {1, 2, 0, 3, 0, 4, 0, 5}
  for y = 1, H do
    b[at(3,y)] = column[y]
    for x = 1, W do
      if x ~= 3 then b[at(x,y)] = (x+y)%C + 1 end
    end
  end
  local before = copy(b)
  local function positions()
    local p = {}
    for y = 1, H do
      local gem = b[at(3,y)]
      if gem > 0 and gem < 6 then
        assert(not p[gem], "old gem duplicated")
        p[gem] = y
      end
    end
    return p
  end
  local n, complete = 0, false
  for _ = 1, H+1 do
    local old, spawns = positions(), n
    local changed, full = M.fall_step(b, function(limit)
      eq(limit, C, "gravity RNG color limit")
      n = n+1
      return 6
    end)
    local now = positions()
    assert(changed, "an unfinished column must work toward completion")
    for i = 1, 5 do
      assert(now[i] == old[i] or now[i] == old[i]+1, "old gem vanished or moved more than one row")
      if i > 1 then assert(now[i] > now[i-1], "old gems passed each other") end
    end
    if n > spawns then
      eq(n-spawns, 1, "one empty column allows only one spawn per tick")
      eq(b[at(3,1)], 6, "new gem appears in top row")
    end
    for y = 1, H do for x = 1, W do
      if x ~= 3 then eq(b[at(x,y)], before[at(x,y)], "full neighboring column unchanged") end
    end end
    local no_empty = true
    for _, value in ipairs(b) do no_empty = no_empty and value ~= 0 end
    eq(full, no_empty, "full result describes the resulting board")
    if full then complete = true; break end
  end
  assert(complete, "the field should fill within a bounded number of steps")
  eq(n, 3, "a hole consumes exactly one new gem")
  local done = copy(b)
  local changed, full = M.fall_step(b, function() error("full board asked for RNG") end)
  eq(changed, false, "full board no-op")
  eq(full, true, "full board remains full")
  identical(b, done, "full board remains unchanged")

  b = blank()
  local spawns = 0
  changed, full = M.fall_step(b, function() spawns = spawns+1; return spawns%C+1 end)
  assert(changed and not full)
  eq(spawns, W, "empty field refills only the top row")
  for y = 2, H do for x = 1, W do eq(b[at(x,y)], 0, "no below-top spawn") end end
end)

test("1,000 seeded boards are stable, playable, and not a repeating template", function()
  local seen, unique = {}, 0
  for seed = 1, 1000 do
    local b = M.make_board(rng(seed*19081+1801))
    valid_playable(b)
    local key = table.concat(b)
    if not seen[key] then seen[key], unique = true, unique+1 end
  end
  assert(unique >= 950, ("only %d distinct boards from 1,000 seeds"):format(unique))
  print(("  %d distinct boards from 1,000 seeds"):format(unique))
end)

local function with_budget(fn)
  local instructions = 0
  debug.sethook(function()
    instructions = instructions + 1000
    assert(instructions < 250000, "board operation exceeded the cartridge's Lua fuel")
  end, "", 1000)
  local ok, result = pcall(fn)
  debug.sethook()
  assert(ok, result)
  return result, instructions
end

test("adversarial RNG terminates; dead and partial boards can reshuffle without mutation", function()
  local policies = {
    function() return 1 end,
    function(n) return n end,
    function(n,call) return call%2 == 0 and 1 or n end,
    function(n,call) return ((call-1)%n)+1 end,
  }
  local peak, max_calls = 0, 0
  for _, policy in ipairs(policies) do
    local calls = 0
    local function adversarial(n)
      calls = calls+1
      assert(math.type(n) == "integer" and n >= 1 and calls <= 10000, "unbounded or invalid RNG requests")
      return policy(n,calls)
    end
    local generated, used = with_budget(function() return M.make_board(adversarial) end)
    valid_playable(generated)
    peak, max_calls = math.max(peak,used), math.max(max_calls,calls)
    for _, original in ipairs({no_moves(), blank(), generated}) do
      local snapshot = copy(original)
      calls = 0
      local shuffled, cost = with_budget(function() return M.reshuffle(original, adversarial) end)
      peak, max_calls = math.max(peak,cost), math.max(max_calls,calls)
      assert(shuffled ~= original, "reshuffle returned its original array")
      valid_playable(shuffled)
      identical(original, snapshot, "reshuffle must preserve caller's board")
    end
  end
  print(("  max observed Lua instructions ~%d; max RNG requests %d"):format(peak,max_calls))
end)

local Model = assert(cart._model, "Match Three cartridge did not export deterministic model controls")

local function cascade_fixture(score, turns)
  local initial = "1316531254523154414653422551224351546156533463566143164426623522"
  local g = Model.new(rng(9182))
  local b = {}
  for i = 1, #initial do b[i] = tonumber(initial:sub(i,i)) end
  valid_playable(b)
  g.board, g.rng, g.score, g.turns, g.cursor = b, rng(887), score or 0, turns or Model.moves, 10
  return g
end

local function begin_cascade(g)
  Model.key(g, "enter")
  eq(g.selected, 10, "selected B2")
  Model.key(g, "j")
  eq(g.cursor, 18, "cursor moved to B3")
  Model.key(g, "space")
  eq(g.phase, "swap", "valid input begins an animation")
  eq(g.chain, 1, "player move starts chain x1")
  eq(g.count, 3, "three gems in first wave")
  eq(g.selected, nil, "swap clears selection")
end

local function frame_contract(g)
  local frame = Model.draw(g)
  eq(#frame.rows, H, "render row count")
  assert(#frame.status <= 220 and not frame.status:find("%c"), "invalid host status")
  for _, row in ipairs(frame.rows) do
    eq(#row, W*2, "each gem occupies two Lua cells")
    for i = 1, #row do assert(cart.tiles[row:sub(i,i)], "unmapped tile in animation") end
  end
  return frame
end

local function play_until(g, seconds, predicate)
  for _ = 1, math.ceil(seconds / 0.01) do
    Model.tick(g, 0.01)
    frame_contract(g)
    if predicate(g) then return end
  end
  error("animation did not reach the expected phase; stopped at " .. g.phase)
end

test("invalid selections and swaps never spend turns or alter the board", function()
  local g = Model.new(rng(31))
  g.board = no_moves()
  local saved = copy(g.board)
  Model.key(g, "enter")
  Model.key(g, "right")
  Model.key(g, "space")
  eq(g.note, "No match", "invalid neighbor feedback")
  eq(g.phase, "ready", "invalid move has no animation")
  eq(g.turns, Model.moves, "invalid move doesn't spend a turn")
  identical(g.board, saved, "invalid move leaves grid unchanged")
  Model.key(g, "right")
  Model.key(g, "enter")
  eq(g.note, "Choose a neighbour", "invalid non-neighbor feedback")
  Model.key(g, "x")
  eq(g.selected, nil, "cancel clears picked gem")
  identical(g.board, saved, "cancel leaves grid unchanged")
end)

test("deterministic two-wave cascade has visible phases and spends one turn for 30+60 points", function()
  local g = cascade_fixture()
  begin_cascade(g)
  eq(g.turns, Model.moves-1, "the input spends one move immediately")
  eq(g.score, 0, "score is not awarded before animation")
  local swapped = copy(g.board)
  for _, key in ipairs({"h", "k", "enter", "x", "space"}) do Model.key(g,key) end
  eq(g.cursor, 18, "animation ignores extra input")
  identical(g.board, swapped, "animation ignores extra swaps")
  local phases, awards = {}, {}
  local old_score = 0
  play_until(g, 8, function(state)
    phases[state.phase] = true
    if state.score ~= old_score then awards[#awards+1], old_score = state.score-old_score, state.score end
    return state.phase == "ready"
  end)
  for _, name in ipairs({"swap","match","fade","fall","settle","ready"}) do
    assert(phases[name], "did not render animation phase " .. name)
  end
  identical(awards, {30,60}, "first clear and x2 cascade scoring")
  eq(g.turns, Model.moves-1, "cascade does not spend any additional move")
  eq(g.score, 90, "aggregate cascade score")
  eq(g.chain, 2, "2-step cascade")
  assert(frame_contract(g).status:find("Chain x2 +90",1,true), "chain bonus displayed")
  valid_playable(g.board)

  local snapshot = copy(g.board)
  for _ = 1, 20 do Model.tick(g,0.1) end
  identical(g.board, snapshot, "ready state no longer advances")
  eq(g.score, 90, "ready state doesn't rescore")
end)

test("the last move finishes all cascades and resolves victory before loss", function()
  local win = cascade_fixture(Model.goal-30, 1)
  begin_cascade(win)
  play_until(win, 8, function(g)
    if g.phase ~= "victory" then assert(not frame_contract(g).finished, "animation ended too soon") end
    return g.phase == "victory"
  end)
  eq(win.turns, 0, "used the last turn")
  eq(win.score, Model.goal+60, "victory waits for the last cascade")
  assert(not frame_contract(win).finished, "victory wave must remain visible")
  Model.tick(win, 0.2)
  assert(not frame_contract(win).finished, "victory still animates after 200 ms")
  play_until(win, 2, function(g) return g.phase == "won" end)
  assert(frame_contract(win).finished and frame_contract(win).status:find("Victory",1,true))

  local loss = cascade_fixture(Model.goal-100, 1)
  begin_cascade(loss)
  play_until(loss, 8, function(g) return g.phase == "lost" end)
  eq(loss.turns, 0, "used the last losing move")
  eq(loss.score, Model.goal-10, "all cascade gains included even on last move")
  assert(frame_contract(loss).finished and frame_contract(loss).status:find("Goal missed",1,true))
end)

test("automatic deadlock reshuffle keeps score, turn budget and accumulated bonus", function()
  local g = Model.new(rng(817))
  g.board, g.phase, g.remaining = no_moves(), "settle", 0
  g.score, g.turns, g.chain, g.points = 275, 4, 2, 75
  Model.tick(g, 0.1)
  eq(g.phase, "shuffle", "dead stable grid enters reshuffle animation")
  valid_playable(g.board)
  play_until(g, 2, function(g) return g.phase == "ready" end)
  eq(g.score, 275, "reshuffle preserves score")
  eq(g.turns, 4, "reshuffle preserves turn budget")
  eq(g.chain, 2, "reshuffle preserves chain metadata")
  eq(g.points, 75, "reshuffle preserves accumulated bonus")
  assert(frame_contract(g).status:find("New swaps ready",1,true), "player sees deadlock recovery")
end)

test("a pathological refill reaches the cascade cap and exits through a stable shuffle", function()
  local g = cascade_fixture(0, 2)
  g.rng = function() return 1 end
  begin_cascade(g)
  local shuffled, clears = false, 0
  local score = 0
  play_until(g, 12, function(state)
    if state.phase == "shuffle" then shuffled = true end
    assert(state.chain <= Model.max_chain, "cascade exceeded configured cap")
    if state.score ~= score then clears, score = clears+1, state.score end
    return state.phase == "victory" or state.phase == "ready" or state.phase == "lost"
  end)
  eq(g.chain, Model.max_chain, "persistent refills reached the configured limit")
  eq(clears, Model.max_chain, "no bonus awarded after reaching the cap")
  eq(g.turns, 1, "recovery does not consume another player move")
  assert(shuffled, "nonclosing cascade has a reshuffle escape")
  valid_playable(g.board)
end)
