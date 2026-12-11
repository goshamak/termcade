-- Minesweeper for Termcade API v1. The whole cartridge ships as one file.
local WIDTH, HEIGHT = 12, 10
local AREA, RANDOM_MINES = WIDTH * HEIGHT, 18
local SLICE, PROOF_LIMIT, RANDOM_LIMIT, RANDOM_WORK_LIMIT = 384, 26000, 20, 12000
local function index(x, y)
  return (y - 1) * WIDTH + x
end
local function xy(i)
  return (i - 1) % WIDTH + 1, (i - 1) // WIDTH + 1
end
local function neighbours(width, height)
  local adjacent = {}
  for y = 1, height do
    for x = 1, width do
      local near = {}
      for yy = math.max(1, y - 1), math.min(height, y + 1) do
        for xx = math.max(1, x - 1), math.min(width, x + 1) do
          if xx ~= x or yy ~= y then near[#near + 1] = (yy - 1) * width + xx end
        end
      end
      adjacent[(y - 1) * width + x] = near
    end
  end
  return adjacent
end
local NEAR = neighbours(WIDTH, HEIGHT)

local function new_board(mines)
  local clues, picture, count = {}, {}, 0
  for i = 1, AREA do
    if mines[i] then
      count, picture[i] = count + 1, "#"
    else
      local n = 0
      for _, cell in ipairs(NEAR[i]) do
        if mines[cell] then n = n + 1 end
      end
      clues[i], picture[i] = n, "."
    end
  end
  return {mines = mines, clues = clues, count = count, signature = table.concat(picture)}
end
local function parse(rows)
  assert(#rows == HEIGHT, "wrong minefield height")
  local mines = {}
  for y, row in ipairs(rows) do
    assert(#row == WIDTH and not row:find("[^.#]"), "invalid minefield row")
    for x = 1, WIDTH do
      if row:sub(x, x) == "#" then mines[index(x, y)] = true end
    end
  end
  return new_board(mines)
end

-- Player-side reveal. A flag protects its square from opening or flood expansion.
local function reveal(board, opened, flags, start)
  if opened[start] ~= nil or flags[start] then return 0 end
  if board.mines[start] then return -1 end
  local queue, head, n = {start}, 1, 0
  opened[start] = board.clues[start]
  while head <= #queue do
    local cell = queue[head]
    head, n = head + 1, n + 1
    if opened[cell] == 0 then
      for _, next_cell in ipairs(NEAR[cell]) do
        if opened[next_cell] == nil and not flags[next_cell] then
          opened[next_cell] = board.clues[next_cell]
          queue[#queue + 1] = next_cell
        end
      end
    end
  end
  return n
end

-- The proof engine has no access to mines or unopened clues. Its only oracle
-- opens a square after it was the given starter or was proved safe.
local function new_solver(start, total_mines, open_safe, adjacent)
  adjacent = adjacent or NEAR
  local size = #adjacent
  assert(math.type(start) == "integer" and start >= 1 and start <= size, "invalid first square")
  assert(math.type(total_mines) == "integer" and total_mines >= 0 and total_mines < size,
    "invalid mine count")
  return {
    near = adjacent, area = size, total = total_mines, open_safe = open_safe,
    seen = {}, mined = {}, queued = {[start] = true}, queue = {start}, head = 1,
    opens = 0, mines = 0, work = 0, subsets = 0, state = "open", status = "checking",
  }
end

local function prove(s, cell, mine)
  if s.pending[cell] == not mine then
    s.status = "rejected"
    return
  end
  s.pending[cell] = mine
  s.progress = true
end

local function queue_open(s, cell)
  if s.mined[cell] then
    s.status = "rejected"
  elseif s.seen[cell] == nil and not s.queued[cell] then
    s.queued[cell] = true
    s.queue[#s.queue + 1] = cell
  end
end

local function scan_clue(s, cell)
  if s.seen[cell] == nil then return end
  local remaining, unknown, in_set = s.seen[cell], {}, {}
  for _, neighbour in ipairs(s.near[cell]) do
    if s.mined[neighbour] then
      remaining = remaining - 1
    elseif s.seen[neighbour] == nil then
      unknown[#unknown + 1] = neighbour
      in_set[neighbour] = true
    end
  end
  if remaining < 0 or remaining > #unknown then s.status = "rejected"; return end
  if #unknown == 0 then return end
  if remaining == 0 or remaining == #unknown then
    for _, neighbour in ipairs(unknown) do prove(s, neighbour, remaining > 0) end
  else
    s.constraints[#s.constraints + 1] = {cells = unknown, in_set = in_set, left = remaining}
  end
end

local function apply_proofs(s)
  for cell, mine in pairs(s.pending) do
    if mine then
      if s.seen[cell] ~= nil or s.queued[cell] then
        s.status = "rejected"
        return
      end
      if not s.mined[cell] then
        s.mined[cell] = true
        s.mines = s.mines + 1
      end
    else
      queue_open(s, cell)
    end
  end
  if s.mines > s.total then s.status = "rejected" end
  s.state = "open"
end

local function compare_constraints(s, a, b)
  if #a.cells == #b.cells then return end
  if #a.cells > #b.cells then a, b = b, a end
  for _, cell in ipairs(a.cells) do
    if not b.in_set[cell] then return end
  end
  -- When A is a subset of B, exactly b.left-a.left mines lie in B minus A.
  local difference, size = b.left - a.left, #b.cells - #a.cells
  if difference < 0 or difference > size then
    s.status = "rejected"
  elseif difference == 0 or difference == size then
    for _, cell in ipairs(b.cells) do
      if not a.in_set[cell] then prove(s, cell, difference > 0) end
    end
    s.subsets = s.subsets + 1
  end
end

local function solve_step(s, quota)
  for _ = 1, quota or SLICE do
    if s.status ~= "checking" then break end
    if s.work >= PROOF_LIMIT then s.status = "stalled"; break end
    s.work = s.work + 1
    if s.state == "open" then
      local cell = s.queue[s.head]
      if cell then
        local clue = s.open_safe(cell)
        if math.type(clue) ~= "integer" or clue < 0 or clue > #s.near[cell] then
          s.status = "rejected"
        else
          s.seen[cell], s.head, s.opens = clue, s.head + 1, s.opens + 1
          if clue == 0 then
            for _, neighbour in ipairs(s.near[cell]) do queue_open(s, neighbour) end
          end
          if s.status == "checking" and s.opens >= s.area - s.total then
            s.status = "solved"
          end
        end
      else
        s.state, s.scan = "scan", 1
        s.constraints, s.pending, s.progress = {}, {}, false
      end
    elseif s.state == "scan" then
      if s.scan <= s.area then
        scan_clue(s, s.scan)
        s.scan = s.scan + 1
      else
        if s.mines == s.total then
          for cell = 1, s.area do
            if s.seen[cell] == nil and not s.mined[cell] then prove(s, cell, false) end
          end
        end
        if s.progress then
          apply_proofs(s)
        else
          s.state, s.a, s.b = "subset", 1, 2
        end
      end
    else
      local a, b = s.constraints[s.a], s.constraints[s.b]
      if b == nil then
        s.status = "stalled"
      else
        compare_constraints(s, a, b)
        if s.progress then
          apply_proofs(s)
        elseif s.b == #s.constraints then
          s.a = s.a + 1
          s.b = s.a + 1
        else
          s.b = s.b + 1
        end
      end
    end
  end
  return s.status
end

local function proof_for(board, start)
  return new_solver(start, board.count, function(cell) return board.clues[cell] end)
end
local function verify(board, start)
  local proof = proof_for(board, start)
  while solve_step(proof, SLICE) == "checking" do end
  return proof.status == "solved", proof
end

local function random_board(start)
  local safe, candidates, mines = {[start] = true}, {}, {}
  for _, adjacent in ipairs(NEAR[start]) do safe[adjacent] = true end
  for cell = 1, AREA do
    if not safe[cell] then candidates[#candidates + 1] = cell end
  end
  for i = 1, RANDOM_MINES do
    local j = math.random(i, #candidates)
    candidates[i], candidates[j] = candidates[j], candidates[i]
    mines[candidates[i]] = true
  end
  return new_board(mines)
end

-- Fallback boards use different 18-mine corner patterns, mirrored away from
-- the chosen starter. They are only fallback candidates, not trusted proofs:
-- they pass exactly the same checking path as uniformly sampled boards.
local FALLBACKS = {
  {"###...", "######", "####.#", "#.###."},
  {"####..", "######", "####..", "#.###."},
  {"######", "#####.", "##...#", "###.#."},
  {"####.", "#####", "#..#.", "##.##", ".#.##"},
  {"#####.", "##.###", "##...#", "####.#"},
  {"###..#", "####.#", "####..", "##.###"},
  {"####.", "####.", "###.#", "#.##.", "#..##"},
  {"####.#", "#####.", "###..#", "#.##.#"},
}
local function fallback_board(start, which)
  local sx, sy = xy(start)
  local flip_x, flip_y, mines = (sx * 2 <= WIDTH), (sy * 2 <= HEIGHT), {}
  for row, pattern in ipairs(FALLBACKS[which]) do
    for col = 1, #pattern do
      if pattern:sub(col, col) == "#" then
        local x = flip_x and WIDTH + 1 - col or col
        local y = flip_y and HEIGHT + 1 - row or row
        mines[index(x, y)] = true
      end
    end
  end
  return new_board(mines)
end

local function new_generator(start, previous_signature, options)
  assert(math.type(start) == "integer" and start >= 1 and start <= AREA, "invalid first square")
  local order = {}
  for i = 1, #FALLBACKS do order[i] = i end
  for i = #order, 2, -1 do
    local j = math.random(i)
    order[i], order[j] = order[j], order[i]
  end
  return {
    start = start, previous = previous_signature, random_tried = 0, random_work = 0, fallback_tried = 0,
    random_limit = math.max(0, math.min(RANDOM_LIMIT, math.floor(options and options.random_limit or RANDOM_LIMIT))),
    fallback_order = order, status = "checking",
  }
end
local function generate_step(gen, quota)
  if gen.status ~= "checking" then return gen.status, gen.board, gen.where end
  if not gen.proof then
    local board
    if gen.random_tried < gen.random_limit and gen.random_work < RANDOM_WORK_LIMIT then
      gen.random_tried, gen.where = gen.random_tried + 1, "random"
      board = random_board(gen.start)
    elseif gen.fallback_tried < #gen.fallback_order then
      gen.fallback_tried, gen.where = gen.fallback_tried + 1, "fallback"
      board = fallback_board(gen.start, gen.fallback_order[gen.fallback_tried])
    else
      gen.status = "failed"
      return gen.status
    end
    -- A preferred first click always opens a zero and can start a flood.
    if board.signature ~= gen.previous and board.clues[gen.start] == 0 then
      gen.board, gen.proof = board, proof_for(board, gen.start)
    else
      return "checking"
    end
  end
  local allowance, random = quota or SLICE, gen.where == "random"
  if random then allowance = math.min(allowance, RANDOM_WORK_LIMIT - gen.random_work) end
  local before = gen.proof.work
  local status = solve_step(gen.proof, allowance)
  if random then gen.random_work = gen.random_work + gen.proof.work - before end
  if status == "solved" then
    gen.status = "ready"
    return gen.status, gen.board, gen.where
  elseif status ~= "checking" or (random and gen.random_work >= RANDOM_WORK_LIMIT) then
    gen.board, gen.proof = nil, nil
  end
  return "checking"
end

local LEVELS = {
  {
    title = "Garden",
    blurb = "Start in the open garden and use the numbers around its edge.",
    start = {6, 5},
    rows = {
      "............",
      "............",
      "....#....#..",
      ".......#....",
      "...#.....#..",
      "............",
      "..#....#....",
      "............",
      "#...........",
      "..#......#..",
    },
  },
  {
    title = "Switchyard",
    blurb = "Work out from a safe corner and compare overlapping numbers.",
    start = {2, 2},
    rows = {
      "....#.......",
      "...#........",
      "...#........",
      "....#..#....",
      "..........#.",
      ".#.#....#...",
      "............",
      "...#.##.#...",
      "............",
      ".....#.#....",
    },
  },
  {
    title = "Fault Line",
    blurb = "A narrow opening gives way to a dense, interconnected field.",
    start = {11, 8},
    rows = {
      ".....#.....#",
      "...........#",
      "...##..#....",
      ".#..#.....#.",
      "............",
      ".....#......",
      "#...#.#.#...",
      "#.....#.....",
      "#...........",
      "...##...#...",
    },
  },
}

local selected, phase, cursor, board, starter, opened, flags, opened_count, flag_count
local previous_random, generated, checking, boom, note
local vectors = {
  left = {-1, 0}, right = {1, 0}, up = {0, -1}, down = {0, 1},
}
local vim = {h = "left", j = "down", k = "up", l = "right"}
local options = {"Random"}
for i, level in ipairs(LEVELS) do options[i + 1] = level.title end

local function coordinate(cell)
  local x, y = xy(cell)
  return ("ABCDEFGHIJKL"):sub(x, x) .. y
end

local function menu()
  phase, board, starter, boom = "menu", nil, nil, nil
  opened, flags, opened_count, flag_count = {}, {}, 0, 0
  cursor, generated, checking, note = index(6, 5), nil, nil, nil
end
local function init()
  selected, previous_random = 1, nil
  menu()
end

local function choose()
  menu()
  if selected == 1 then
    phase = "first"
  else
    local level = LEVELS[selected - 1]
    starter = index(level.start[1], level.start[2])
    board, cursor, phase = parse(level.rows), starter, "fixed_start"
  end
end

local function round_open(cell)
  local count = reveal(board, opened, flags, cell)
  if count == -1 then
    boom, phase, note = cell, "lost", nil
  elseif count > 0 then
    opened_count = opened_count + count
    if opened_count == AREA - board.count then
      phase, note, flag_count = "won", nil, board.count
      for i = 1, AREA do flags[i] = board.mines[i] or nil end
    end
  end
  return count
end

local function rescan_open(cell)
  local clue, n = opened[cell], 0
  if not clue or clue == 0 then return 0, false end
  for _, neighbour in ipairs(NEAR[cell]) do
    if flags[neighbour] then n = n + 1 end
  end
  if n ~= clue then return 0, false end
  local count = 0
  for _, neighbour in ipairs(NEAR[cell]) do
    local opened_here = round_open(neighbour)
    if phase ~= "play" then return count, true end
    count = count + opened_here
  end
  return count, true
end

local function ready(candidate)
  board, phase, note = candidate, "play", "Safe start: " .. coordinate(starter)
  round_open(starter)
end

local function tick(dt)
  if phase == "generate" then
    local state, candidate = generate_step(generated, SLICE)
    if state == "ready" then
      previous_random = candidate.signature
      generated = nil
      ready(candidate)
    elseif state == "failed" then
      phase, generated = "blocked", nil
    end
  elseif phase == "certify" then
    local state = solve_step(checking, SLICE)
    if state == "solved" then
      checking = nil
      ready(board)
    elseif state ~= "checking" then
      phase, checking = "blocked", nil
    end
  end
end

local function key(input)
  local vector = vectors[vim[input] or input]
  local enter = input == "enter" or input == "space"
  if phase == "menu" then
    if vector then
      local inc = (vector[1] + vector[2] > 0) and 1 or -1
      selected = (selected - 1 + inc) % #options + 1
    elseif enter then choose() end
    return
  end
  if input == "b" then menu(); return end
  if input == "n" then choose(); return end
  if phase == "generate" or phase == "certify" or phase == "blocked" then return end
  if vector then
    local x, y = xy(cursor)
    cursor = index(
      math.max(1, math.min(WIDTH, x + vector[1])),
      math.max(1, math.min(HEIGHT, y + vector[2]))
    )
    return
  end
  if phase == "won" or phase == "lost" then return end
  if phase == "first" then
    if enter then
      starter, phase = cursor, "generate"
      generated = new_generator(starter, previous_random)
    elseif input == "f" then note = "Open a square to begin." end
  elseif phase == "fixed_start" then
    if enter and cursor == starter then
      phase, checking, note = "certify", proof_for(board, starter), nil
    elseif enter or input == "f" then note = "Open the starred square first." end
  elseif input == "f" then
    if opened[cursor] ~= nil then
      note = "Already open: " .. coordinate(cursor)
    elseif flags[cursor] then
      flags[cursor], flag_count = nil, flag_count - 1
      note = "Flag removed at " .. coordinate(cursor)
    elseif flag_count < board.count then
      flags[cursor], flag_count = true, flag_count + 1
      note = "Flag set at " .. coordinate(cursor)
    else note = "No flags left; remove one with F." end
  elseif enter then
    if flags[cursor] then
      note = "Remove the flag with F before opening " .. coordinate(cursor)
    elseif opened[cursor] ~= nil then
      local count, matched = rescan_open(cursor)
      if phase == "play" then
        note = matched and ("Opened " .. count .. " around " .. coordinate(cursor))
          or "To open around a number, match its flags first."
      end
    else
      local count = round_open(cursor)
      if phase == "play" and count > 0 then
        note = "Opened " .. count .. " at " .. coordinate(cursor)
      end
    end
  end
end

local palette = {
  ["#"] = {"[]", "muted"}, ["_"] = {" .", "muted"}, ["*"] = {" *", "green"},
  F = {" F", "amber"}, M = {" *", "red"}, ["!"] = {"!!", "red"}, X = {" x", "pink"},
  ["1"] = {" 1", "cyan"}, ["2"] = {" 2", "green"}, ["3"] = {" 3", "red"},
  ["4"] = {" 4", "blue"}, ["5"] = {" 5", "pink"}, ["6"] = {" 6", "violet"},
  ["7"] = {" 7", "amber"}, ["8"] = {" 8", "paper"},
}
local tiles, cursors = {}, {}
local markers, codes = "#_*FM!X12345678", "abcdefghijklmno"
for i = 1, #markers do
  local marker = markers:sub(i, i)
  local cursor_code = codes:sub(i, i)
  tiles[marker] = {glyph = palette[marker][1], ink = palette[marker][2]}
  local icon = marker == "#" and "?" or marker == "_" and "." or marker
  tiles[cursor_code] = {glyph = ">" .. icon, ink = "amber"}
  cursors[marker] = cursor_code
end

local function symbol(cell)
  if phase == "lost" then
    if cell == boom then return "!" end
    if flags[cell] and not board.mines[cell] then return "X" end
    if board.mines[cell] and not flags[cell] then return "M" end
  end
  if flags[cell] then return "F" end
  if opened[cell] ~= nil then
    return opened[cell] == 0 and "_" or tostring(opened[cell])
  end
  if cell == starter and (phase == "fixed_start" or phase == "generate" or phase == "certify") then
    return "*"
  end
  return "#"
end

local function draw()
  local rows = {}
  for y = 1, HEIGHT do
    local parts = {}
    for x = 1, WIDTH do
      local cell = index(x, y)
      local mark = symbol(cell)
      parts[x] = (phase ~= "menu" and cell == cursor) and cursors[mark] or mark
    end
    rows[y] = table.concat(parts)
  end
  local name, coord, status = options[selected], coordinate(cursor), ""
  if phase == "menu" then
    local choices = {}
    for i, choice in ipairs(options) do choices[i] = i == selected and ("[" .. choice .. "]") or choice end
    local context = selected == 1 and "New no-guess field" or LEVELS[selected - 1].blurb
    status = "Choose a board: " .. table.concat(choices, " / ")
      .. " | " .. context .. " | Arrows/HJKL / Enter"
  elseif phase == "first" then
    status = "First open is safe | Choose any square | Cursor " .. coord
      .. " | Random: " .. RANDOM_MINES .. " mines" .. (note and " | " .. note or "")
  elseif phase == "fixed_start" then
    status = "Start: " .. coordinate(starter) .. " (*) | " .. name .. " | Enter on * starts"
      .. (note and " | " .. note or "") .. " | Cursor " .. coord
  elseif phase == "generate" then
    status = "Generating... | Checking logical moves from " .. coordinate(starter) .. " | B: back"
  elseif phase == "certify" then
    status = "Checking " .. name .. " from " .. coordinate(starter) .. " | B: back"
  elseif phase == "blocked" then
    status = "No certified board found | N: retry / B: boards"
  elseif phase == "lost" then
    status = "Mine hit at " .. coordinate(boom) .. " | Game over | N: retry / B: boards"
  elseif phase == "won" then
    status = "You win! All safe squares open | N: new board / B: boards"
  else
    status = (note or name) .. " | Cursor " .. coord .. " | Flags " .. flag_count .. "/" .. board.count
      .. " | Cleared " .. opened_count .. "/" .. (AREA - board.count)
  end
  -- N and B remain available after a round so the cartridge itself isn't finished.
  return {rows = rows, status = status, finished = false}
end

return {
  api = 1, id = "minesweeper", title = "Minesweeper",
  summary = "Sweeping puzzles with a proven, no-guess solution: three levels or a new random board.",
  controls = "Arrows/HJKL: choose/move | Enter: open or open around a number | F: flag | N: retry/new | B: boards | *: safe start",
  width = WIDTH, height = HEIGHT, tiles = tiles,
  init = init, key = key, tick = tick, draw = draw,
  _core = {
    width = WIDTH, height = HEIGHT, index = index, neighbours = neighbours,
    new_solver = new_solver, solve_step = solve_step, verify = verify,
    parse = parse, new_generator = new_generator, generate_step = generate_step,
    reveal = reveal, levels = LEVELS,
    fallback_board = fallback_board, fallback_count = #FALLBACKS,
  },
}
