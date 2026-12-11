-- Run from repository root: lua tests/minesweeper_rules.lua [optional cartridge].
local cart = assert(dofile(arg[1] or "games/minesweeper.lua"))
local core = assert(cart._core, "Minesweeper test API not exported")
local W, H = core.width, core.height
local function ok(name, test)
  test()
  print("PASS: " .. name)
end
local function eq(got, want, context)
  assert(got == want, ("%s: expected %s, got %s"):format(context, tostring(want), tostring(got)))
end
local function neighbors(x, y)
  local points = {}
  for dy = -1, 1 do
    for dx = -1, 1 do
      local xx, yy = x + dx, y + dy
      if (dx ~= 0 or dy ~= 0) and xx >= 1 and xx <= W and yy >= 1 and yy <= H then
        points[#points + 1] = {xx, yy}
      end
    end
  end
  return points
end
local index_to_xy = {}
for y = 1, H do
  for x = 1, W do
    local i = assert(core.index(x,y), "missing index for a board square")
    assert(not index_to_xy[i], "indices are not unique")
    index_to_xy[i] = {x, y}
  end
end
local function audit(board, start)
  assert(type(board.signature) == "string" and #board.signature > 0)
  assert(not board.mines[start], "first open was mined")
  local n, safe = 0, nil
  for y = 1, H do
    for x = 1, W do
      local i = core.index(x, y)
      if board.mines[i] then
        n = n + 1
        assert(type(board.mines[i]) == "boolean", "truthy mine must be a boolean")
      else
        safe = i
        local want = 0
        for _, xy in ipairs(neighbors(x, y)) do
          if board.mines[core.index(xy[1], xy[2])] then want = want + 1 end
        end
        eq(board.clues[i], want, ("clue at %d,%d"):format(x,y))
      end
    end
  end
  assert(safe and n > 0 and n < W * H)
  eq(board.count, n, "declared mine count")
end
local function generate(x, y, previous, opts, quota)
  local start = core.index(x,y)
  local gen = assert(core.new_generator(start, previous, opts))
  for calls = 1, 25000 do
    local status, board, where = core.generate_step(gen, quota)
    if status == "ready" then
      assert(board, "ready has no board")
      audit(board, start)
      assert(core.verify(board, start), ("generator accepted an unverified board at %d,%d"):format(x,y))
      assert(where == "random" or where == "fallback", "missing generation path")
      return board, where, calls
    end
    eq(status, "checking", ("generator status at %d,%d"):format(x,y))
    assert(not board, "generator exposed an unverified board while checking")
  end
  error(("generator exceeded 25000 slices at %d,%d"):format(x,y))
end

ok("board dimensions and 120 seeded first-click-solvable random generations", function()
  eq(W, 12, "width"); eq(H, 10, "height")
  local points = {{1,1},{W,1},{W,H},{1,H},{1,5},{6,1},{W,6},{7,H},{6,5},{7,6}}
  local signatures, diversity = {}, 0
  local random_count, fallback_count = 0, 0
  for index, xy in ipairs(points) do
    local previous
    for n = 1, 12 do
      math.randomseed(27091 + n * 40501 + index * 87011)
      local board, where = generate(xy[1], xy[2], previous, nil, 31)
      assert(board.signature ~= previous, "restart reused previous layout")
      previous = board.signature
      if not signatures[previous] then diversity = diversity + 1 end
      signatures[previous] = true
      if where == "random" then random_count = random_count + 1 else fallback_count = fallback_count + 1 end
    end
  end
  assert(random_count >= 60, "ordinary generator falls back too often")
  assert(diversity >= 85, ("seeded runs yielded only %d distinct masks"):format(diversity))
  print(("  %d unique masks; %d random, %d fallback"):format(diversity, random_count, fallback_count))
end)

ok("forced fallback stays first-click-safe and verified on every square", function()
  local sliced = false
  for y = 1, H do
    for x = 1, W do
      local _, where, slices = generate(x, y, nil, {random_limit=0}, 31)
      eq(where, "fallback", "forced fallback")
      sliced = sliced or slices > 1
    end
  end
  assert(sliced, "forcing fallback ignored the finite quota")
  local a = generate(1, 1, nil, {random_limit=0}, 1)
  local b = generate(1, 1, a.signature, {random_limit=0}, 7)
  assert(a.signature ~= b.signature, "fallback reused the previous mask despite available alternatives")
end)

local function reference_flood(board, start, flags)
  if flags[start] then return {} end
  local revealed, queue = {[start]=true}, {start}
  for j = 1, W * H do
    local i = queue[j]
    if not i then break end
    if board.clues[i] == 0 then
      local xy = index_to_xy[i]
      for _, neighbor in ipairs(neighbors(xy[1], xy[2])) do
        local next_i = core.index(neighbor[1], neighbor[2])
        if not revealed[next_i] and not flags[next_i] and not board.mines[next_i] then
          revealed[next_i] = true
          queue[#queue + 1] = next_i
        end
      end
    end
  end
  return revealed
end

ok("flood opening respects flags, is idempotent, and detects a mine", function()
  math.randomseed(125)
  local board = generate(6, 5, nil, {random_limit=0}, 31)
  local zero, flag, mine
  for i, xy in pairs(index_to_xy) do
    if board.mines[i] then mine = i
    elseif board.clues[i] == 0 and not zero then
      zero = i
      local adj = neighbors(xy[1], xy[2])[1]
      flag = core.index(adj[1], adj[2])
    end
  end
  assert(zero and flag and mine, "a verified fallback needs empty, safe and mine cells")
  local flags, opened = {[flag]=true}, {}
  local expected = reference_flood(board, zero, flags)
  eq(core.reveal(board, opened, flags, flag), 0, "flagged tile did not block opening")
  local want = 0
  for _ in pairs(expected) do want = want + 1 end
  assert(want > 1, "test did not exercise flood")
  eq(core.reveal(board, opened, flags, zero), want, "number of flooded cells")
  for i in pairs(index_to_xy) do eq(not not opened[i], not not expected[i], "flood mask at " .. i) end
  assert(not opened[flag])
  eq(core.reveal(board, opened, flags, zero), 0, "second open must be idempotent")
  flags[flag] = nil
  assert(core.reveal(board, opened, flags, flag) > 0, "unflagged tile is still protected")
  eq(core.reveal(board, opened, flags, mine), -1, "opening a mine must report defeat")
end)

ok("every fixed level is parsed, independently counted, and solved without a guess", function()
  eq(#core.levels, 3, "the fixed course has three levels")
  local expected_titles = {"Garden", "Switchyard", "Fault Line"}
  local signatures = {}
  for i, level in ipairs(core.levels) do
    eq(level.title, expected_titles[i], "level order")
    eq(#level.rows, H, "height of " .. level.title)
    for _, row in ipairs(level.rows) do
      eq(#row, W, "width of " .. level.title)
      assert(row:match("^[.#]+$"), "invalid fixed level tile")
    end
    local start = core.index(level.start[1], level.start[2])
    local board = assert(core.parse(level.rows))
    audit(board, start)
    assert(not signatures[board.signature], "duplicate fixed level")
    signatures[board.signature] = true
    assert(core.verify(board, start), level.title .. " is not no-guess solvable")
    local seen = {}
    local solver = assert(core.new_solver(start, board.count, function(index)
      assert(not board.mines[index], level.title .. " solver tried to open a mine without proof")
      assert(not seen[index], "solver duplicated an already observed safe clue")
      seen[index] = true
      return board.clues[index]
    end))
    local result = "checking"
    for _ = 1, 25000 do
      result = core.solve_step(solver, 5)
      if result ~= "checking" then break end
    end
    eq(result, "solved", level.title .. " solver result")
    local safe_count = 0
    for _ in pairs(seen) do safe_count = safe_count + 1 end
    eq(safe_count, W * H - board.count, level.title .. " solver certified every safe square")
  end
end)

ok("ambiguous first clue stalls without reading any covered number", function()
  -- At (1,1), a clue of 1 can come from any of its three neighbors. Ten
  -- additional mines elsewhere cannot identify any particular hidden square.
  local start = core.index(1,1)
  local reads = 0
  local solver = assert(core.new_solver(start, 11, function(index)
    reads = reads + 1
    eq(index, start, "the solver read an unproven hidden clue")
    return 1
  end))
  local state
  for _ = 1, 10000 do
    state = core.solve_step(solver, 1)
    if state ~= "checking" then break end
  end
  eq(state, "stalled", "ambiguous position may not be guessed")
  eq(reads, 1, "only the clicked square was observed")

  local mined = assert(core.new_solver(start, 11, function(index)
    eq(index, start, "invalid board read outside the clicked square")
    return nil
  end))
  local rejected
  for _ = 1, 100 do
    rejected = core.solve_step(mined,1)
    if rejected ~= "checking" then break end
  end
  eq(rejected, "rejected", "an invalid safe-start clue rejected rather than assumed safe")
end)

ok("overlapping clues deduce a safe square by subset subtraction", function()
  -- Clues 2 and 3 first restrict {4,5}=1 and {4,5,6}=1. Neither clue
  -- alone yields a cell; subtraction proves 6 safe. Only after reading
  -- its clue can the solver prove 4 is a mine and open 5.
  local adjacent = {{2,3}, {1,4,5}, {1,4,5,6}, {2,3,6}, {2,3}, {3,4}}
  local observations, clues = {}, {[1]=0,[2]=1,[3]=1,[5]=0,[6]=1}
  local solver = assert(core.new_solver(1, 1, function(i)
    assert(clues[i], "solver tried to read a closed mine")
    observations[#observations + 1] = i
    return clues[i]
  end, adjacent))
  local result
  for _ = 1, 1000 do
    result = core.solve_step(solver,1)
    if result ~= "checking" then break end
  end
  eq(result, "solved", "subset puzzle")
  eq(table.concat(observations, ","), "1,2,3,6,5", "evidence became available in deductive order")
end)

if cart.init then
  ok("a fixed game recognizes genuine completion through the input callbacks", function()
    cart.init()
    cart.key("right")
    cart.key("enter")
    local level = core.levels[1]
    local start_x, start_y = level.start[1], level.start[2]
    local x, y = start_x, start_y
    assert(cart.draw().status:match("Start:"), cart.draw().status)
    cart.key("enter")
    for _ = 1, 200 do
      if not cart.draw().status:match("^Checking") then break end
      cart.tick(1/30)
    end
    assert(cart.draw().status:match("Safe start:"), cart.draw().status)
    local function aim(tx, ty)
      for _ = 1, math.abs(tx - x) do cart.key(tx > x and "l" or "h") end
      for _ = 1, math.abs(ty - y) do cart.key(ty > y and "j" or "k") end
      x, y = tx, ty
    end
    local function won() return cart.draw().status:match("^You win") end
    for yy = 1, H do
      for xx = 1, W do
        if not won() and level.rows[yy]:sub(xx,xx) == "." then
          aim(xx,yy)
          cart.key("enter")
        end
      end
    end
    assert(won(), cart.draw().status)
    cart.key("n")
    assert(cart.draw().status:match("^Start:"), cart.draw().status)
    cart.key("b")
    assert(cart.draw().status:match("^Choose a board:"), cart.draw().status)
  end)
end

ok("all 960 fallback/start pairs are safe, certified and still playable", function()
  eq(core.fallback_count, 8, "fallback patterns")
  local count = 0
  for y = 1, H do
    for x = 1, W do
      local start = core.index(x, y)
      local masks = {}
      for pattern = 1, core.fallback_count do
        local board = core.fallback_board(start, pattern)
        eq(board.count, 18, "fallback total")
        eq(board.clues[start], 0, "fallback zero starter")
        assert(not masks[board.signature], "duplicate fallback for the same opening")
        masks[board.signature] = true
        assert(core.verify(board, start), "fallback lost its proof")
        local opened = core.reveal(board, {}, {}, start)
        assert(opened > 0 and opened < W * H - board.count, "fallback gives no puzzle after its flood")
        count = count + 1
      end
    end
  end
  eq(count, 960, "verified fallback combinations")
end)
