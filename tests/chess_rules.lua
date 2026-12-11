-- Run from the checkout: lua tests/chess_rules.lua [optional cartridge path]
local cartridge = assert(dofile(arg[1] or "games/chess.lua"))
local Chess = assert(cartridge._rules, "cartridge does not expose its pure rule engine")
local function square(name)
  return (name:byte(2) - string.byte("1")) * 16 + name:byte(1) - string.byte("a")
end
local function pos(fen) return assert(Chess.from_fen(fen)) end
local function status(name, fn)
  fn()
  print("PASS: " .. name)
end
local function eq(actual, expected, why)
  assert(actual == expected, ("%s: expected %s; got %s"):format(why, tostring(expected), tostring(actual)))
end
local function snapshot(t)
  if type(t) ~= "table" then return ("%s:%s"):format(type(t), tostring(t)) end
  local out = {}
  for key, value in pairs(t) do out[#out + 1] = snapshot(key) .. "=" .. snapshot(value) end
  table.sort(out)
  return "{" .. table.concat(out, ",") .. "}"
end
local function candidate(p, from, to, promotion)
  for _, m in ipairs(Chess.legal(p)) do
    if m.from == square(from) and m.to == square(to) and m.promotion == promotion then return m end
  end
end
local function play(p, from, to, promotion)
  local m = candidate(p, from, to, promotion)
  assert(m, "missing legal move " .. from .. to .. (promotion or ""))
  return Chess.push(p, m), m
end
local function perft(p, depth)
  if depth == 0 then return 1 end
  local moves = Chess.legal(p)
  if depth == 1 then return #moves end
  local n = 0
  for _, m in ipairs(moves) do
    local undo = Chess.push(p, m)
    n = n + perft(p, depth - 1)
    Chess.pop(p, undo)
  end
  return n
end
local function perft_matches(p, expected, label)
  local original = snapshot(p)
  for depth, count in ipairs(expected) do
    eq(perft(p, depth), count, label .. " depth " .. depth)
    eq(snapshot(p), original, label .. " restored state depth " .. depth)
  end
end

status("starting position perft: 20 / 400 / 8902 / 197281", function()
  perft_matches(Chess.initial(), {20, 400, 8902, 197281}, "starting position")
end)
status("Kiwipete perft: 48 / 2039 / 97862", function()
  local p = pos("r3k2r/p1ppqpb1/bn2pnp1/3PN3/1p2P3/2N2Q1p/PPPBBPPP/R3K2R w KQkq - 0 1")
  perft_matches(p, {48, 2039, 97862}, "Kiwipete")
end)
status("rook and pawn endgame perft: 14 / 191 / 2812 / 43238", function()
  local p = pos("8/2p5/3p4/KP5r/1R3p1k/8/4P1P1/8 w - - 0 1")
  perft_matches(p, {14, 191, 2812, 43238}, "rook endgame")
end)

status("castling is forbidden in, through or into check; legal castling and undo", function()
  for _, attacked in ipairs({
    "k3r3/8/8/8/8/8/8/R3K2R w KQ - 0 1",
    "k4r2/8/8/8/8/8/8/R3K2R w KQ - 0 1",
    "k5r1/8/8/8/8/8/8/R3K2R w KQ - 0 1",
  }) do
    assert(not candidate(pos(attacked), "e1", "g1"), "castle through an attacked square")
  end
  local p = pos("r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 15 45")
  local original = snapshot(p)
  local undo = play(p, "e1", "g1")
  eq(p.board[square("e1")], nil, "king vacated e1")
  eq(p.board[square("g1")], "K", "castled king on g1")
  eq(p.board[square("h1")], nil, "rook vacated h1")
  eq(p.board[square("f1")], "R", "castled rook on f1")
  eq(p.turn, "b", "turn after White")
  eq(p.halfmove, 16, "castle counts as a noncapture")
  eq(p.fullmove, 45, "fullmove increments only after Black")
  local black = play(p, "e8", "c8")
  eq(p.board[square("c8")], "k", "queenside castled king")
  eq(p.board[square("d8")], "r", "queenside castled rook")
  eq(p.fullmove, 46, "fullmove after Black")
  Chess.pop(p, black)
  Chess.pop(p, undo)
  eq(snapshot(p), original, "both castles undone")
  local sequence = {}
  for _, pair in ipairs({{"h1", "h2"}, {"h8", "h7"}, {"h2", "h1"}, {"h7", "h8"}}) do
    sequence[#sequence + 1] = play(p, pair[1], pair[2])
  end
  assert(not candidate(p, "e1", "g1"), "kingside right restored despite rook history")
  assert(candidate(p, "e1", "c1"), "unaffected queenside right disappeared")
  for i = #sequence, 1, -1 do Chess.pop(p, sequence[i]) end
  eq(snapshot(p), original, "undo restores rook castling rights")
end)

status("en passant removes the passed pawn, must be immediate, and may not uncover check", function()
  local p = pos("4k3/3p4/8/4P3/8/8/8/4K3 b - - 11 23")
  local original = snapshot(p)
  local double = play(p, "d7", "d5")
  local before_capture = snapshot(p)
  local ep, m = play(p, "e5", "d6")
  eq(m.capture, "p", "capture metadata")
  eq(p.board[square("d5")], nil, "captured pawn disappeared")
  eq(p.board[square("d6")], "P", "capturing pawn appeared")
  eq(p.halfmove, 0, "capture/pawn move reset halfmove clock")
  Chess.pop(p, ep)
  eq(snapshot(p), before_capture, "en passant undone")
  local delay_white = play(p, "e1", "f1")
  local delay_black = play(p, "e8", "f8")
  assert(not candidate(p, "e5", "d6"), "en passant survived a turn")
  Chess.pop(p, delay_black)
  Chess.pop(p, delay_white)
  Chess.pop(p, double)
  eq(snapshot(p), original, "double pawn push undone")

  local pinned = pos("k7/8/8/r4pPK/8/8/8/8 w - f6 0 1")
  assert(not Chess.in_check(pinned, "w"), "white initially in check")
  assert(not candidate(pinned, "g5", "f6"), "en passant would expose king to the rook")
end)

status("promotion has all four choices, including capture underpromotion and undo", function()
  local original = "1r2k3/P7/8/8/8/8/8/4K3 w - - 4 50"
  for _, promotion in ipairs({"q", "r", "b", "n"}) do
    local p = pos(original)
    local before = snapshot(p)
    assert(candidate(p, "a7", "a8", promotion), "quiet promotion missing " .. promotion)
    local undo, m = play(p, "a7", "b8", promotion)
    eq(m.capture, "r", "captured rook metadata")
    eq(p.board[square("b8")], promotion:upper(), "new piece on b8")
    eq(p.board[square("a7")], nil, "pawn removed")
    eq(p.halfmove, 0, "promotion reset halfmove clock")
    Chess.pop(p, undo)
    eq(snapshot(p), before, "promotion/capture undone")
    assert(not candidate(p, "a7", "a8"), "unpromoted pawn reached last rank")
  end
  local p = pos("4k3/8/8/8/8/8/p7/1R2K3 b - - 17 55")
  local undo = play(p, "a2", "b1", "n")
  eq(p.board[square("b1")], "n", "Black's promotion preserves its piece color")
  eq(p.fullmove, 56, "Black's promotion increments fullmove")
  Chess.pop(p, undo)
  eq(p.fullmove, 55, "Black's promotion undo restores fullmove")
end)

status("checkmate vs stalemate, and king safety", function()
  local mate = pos("7k/6Q1/6K1/8/8/8/8/8 b - - 0 1")
  assert(Chess.in_check(mate, "b"), "mate should be check")
  eq(#Chess.legal(mate), 0, "mate legal moves")
  local stalemate = pos("7k/5Q2/6K1/8/8/8/8/8 b - - 0 1")
  assert(not Chess.in_check(stalemate, "b"), "stalemate must not be check")
  eq(#Chess.legal(stalemate), 0, "stalemate legal moves")
  -- A rook gives check without being a legal capture target for the king when protected.
  local check = pos("7k/7R/6K1/8/8/8/8/8 b - - 0 1")
  assert(Chess.in_check(check, "b"))
  assert(not candidate(check, "h8", "h7"), "king moved into defended square")
end)

status("repetition key: piece placement, turn, retained rights, and only legal en passant", function()
  local p = Chess.initial()
  local initial = Chess.key(p)
  for _, pair in ipairs({{"g1", "f3"}, {"g8", "f6"}, {"f3", "g1"}, {"f6", "g8"}}) do
    play(p, pair[1], pair[2])
  end
  eq(Chess.key(p), initial, "knight cycle with changed move counters")
  local function key(fen) return Chess.key(pos(fen)) end
  local start = "r3k2r/8/8/8/8/8/8/R3K2R"
  assert(key(start .. " w KQkq - 0 1") ~= key(start .. " b KQkq - 0 1"))
  assert(key(start .. " w KQkq - 0 1") ~= key(start .. " w KQk - 0 1"))
  local ep = "4k3/8/8/3pP3/8/8/8/4K3 w - "
  assert(key(ep .. "d6 0 1") ~= key(ep .. "- 0 1"), "legal ep must change repetition identity")
  local pinned = "k7/8/8/r4pPK/8/8/8/8 w - "
  eq(key(pinned .. "f6 0 1"), key(pinned .. "- 0 1"), "pinned pawn does not create ep repetition identity")
  local uncapturable = "4k3/8/8/3p4/8/8/8/4K3 w - "
  eq(key(uncapturable .. "d6 0 1"), key(uncapturable .. "- 0 1"), "uncapturable ep does not change repetition identity")
end)

status("insufficient material only for dead positions", function()
  local cases = {
    {"4k3/8/8/8/8/8/8/4K3 w - - 0 1", true},
    {"4k3/8/8/8/8/8/8/2B1K3 w - - 0 1", true},
    {"4k3/8/8/8/8/8/8/1N2K3 w - - 0 1", true},
    {"4k3/8/b7/8/8/8/8/3BK3 w - - 0 1", true}, -- a6 and d1 are the same color
    {"4k3/8/b7/8/8/8/8/2B1K3 w - - 0 1", false},
    {"4k3/8/8/8/8/8/8/1NN1K3 w - - 0 1", false}, -- not forceable, but mate is possible
    {"4k3/8/8/8/8/8/4P3/4K3 w - - 0 1", false},
  }
  for _, case in ipairs(cases) do eq(Chess.dead(pos(case[1])), case[2], case[1]) end
end)

-- The optional rules-only development adapter has no UI. In the actual cartridge,
-- independently track a board while playing via the same controls as the player.
if cartridge.init then



  status("piece styles preview without changing chess state, apply/cancel, and initialize safely", function()
    local function expect_style(applied, preview)
      local frame = cartridge.draw()
      eq(frame.chess_style.applied, applied, "applied style")
      eq(frame.chess_style.preview, preview, "preview style")
      return frame
    end
    cartridge.init()
    local initial = expect_style("D", nil)
    cartridge.key("h")
    cartridge.key("enter")
    for _, code in ipairs({"D", "E", "F", "A", "B", "C"}) do
      local shown = expect_style("D", code)
      eq(snapshot(shown.rows), snapshot(initial.rows), "preview altered the logical board")
      cartridge.key("right")
    end
    expect_style("D", "D")
    cartridge.key("up")
    expect_style("D", "C")
    cartridge.key("b")
    expect_style("D", nil)
    cartridge.key("enter")
    expect_style("D", "D")
    cartridge.key("down")
    cartridge.key("j")
    expect_style("D", "F")
    cartridge.key("enter")
    expect_style("F", nil)
    for _, key in ipairs({"right", "enter", "enter", "enter"}) do cartridge.key(key) end
    local real = expect_style("F", nil)
    assert(real.status:match("White to move"), real.status)

    cartridge.init("C")
    expect_style("C", nil)
    for _, key in ipairs({"right", "enter", "enter"}) do cartridge.key(key) end
    local training = expect_style("C", nil)
    assert(training.status:match("I hint"), training.status)
    for _, invalid in ipairs({"", "AF", "d", "%", 5, {}}) do
      cartridge.init(invalid)
      expect_style("D", nil)
    end
    cartridge.init()
    expect_style("D", nil)
  end)

  status("Training rolls back an incorrect attempt, gives a hint, and advances after success", function()
    local function expect_status(pattern)
      local text = cartridge.draw().status
      assert(text:match(pattern), ("%s not in %s"):format(pattern, text))
      return text
    end
    local function board_identity()
      local pieces = {}
      local rows = cartridge.draw().rows
      for rank_row = 2, 9 do
        for file = 0, 7 do
          local i = 2 * file + 3
          pieces[#pieces + 1] = rows[rank_row]:sub(i, i)
        end
      end
      return table.concat(pieces)
    end
    local function cursor_square()
      local rows = cartridge.draw().rows
      for rank_row = 2, 9 do
        for file = 0, 7 do
          local i = 2 * file + 2
          local m = rows[rank_row]:sub(i, i)
          if m == ">" or m == "=" then return 16 * (9 - rank_row) + file end
        end
      end
    end
    cartridge.init()
    cartridge.key("l")
    cartridge.key("enter")
    expect_status("Lesson 1/")
    cartridge.key("enter")
    eq(cursor_square(), square("e2"), "lesson cursor on e2")
    local before = board_identity()
    cartridge.key("i")
    expect_status("Hint")
    for _, key in ipairs({"enter", "k", "h", "enter"}) do cartridge.key(key) end -- e2-d3
    eq(board_identity(), before, "wrong pawn move must not move any piece")
    assert(not cartridge.draw().finished, "wrong move must not end Training")
    cartridge.key("t")
    eq(cursor_square(), square("e2"), "lesson cursor on e2")
    eq(board_identity(), before, "retry loads the same displayed position")
    for _, key in ipairs({"enter", "up", "left", "enter"}) do cartridge.key(key) end -- fail again
    eq(board_identity(), before, "second incorrect attempt changed the board")
    cartridge.key("x")
    local retry = cursor_square()
    if retry == square("d3") then
      cartridge.key("right")
      cartridge.key("down")
    else
      eq(retry, square("e2"), "retry cursor after cleared selection")
    end
    for _, key in ipairs({"enter", "up", "up", "enter"}) do cartridge.key(key) end -- e2-e4, no second T
    assert(board_identity() ~= before, "correct pawn move did not change the board")
    assert(not cartridge.draw().finished, "completing lesson 1 must not end Training")
    cartridge.key("enter")
    expect_status("I hint")
    cartridge.key("b")
    expect_status("Lesson 2/")
  end)


  status("all ten lessons complete via the documented moves and preserve the course", function()
    local lessons = {
      {"e2", "e4", "advanced two squares"},
      {"e4", "f5", "captured diagonally"},
      {"g1", "f3", "jumped over"},
      {"c1", "h6", "five squares diagonally"},
      {"d1", "d7", "six squares"},
      {"d1", "h5", "like a bishop"},
      {"e1", "f2", "one square"},
      {"c1", "e3", "blocks the attack"},
      {"f7", "g7", "Checkmate"},
      {"e1", "g1", "rook is on f1"},
    }
    local function cell(square_name)
      local at = square(square_name)
      local row = cartridge.draw().rows[9 - at // 16]
      local i = 2 * (at % 16) + 2
      return row:sub(i, i), row:sub(i+1, i+1)
    end
    local function present(symbol) return symbol ~= "_" and symbol ~= "." end
    cartridge.init()
    cartridge.key("right")
    cartridge.key("enter")
    cartridge.key("enter")
    for index, spec in ipairs(lessons) do
      local from, to, feedback = table.unpack(spec)
      local mark, piece = cell(from)
      assert((mark == ">" or mark == "=") and present(piece), from .. " should be selected at start")
      local _, previous_destination = cell(to)
      if index == 2 then
        assert(previous_destination:match("[a-z]"), "pawn capture exercise should start with a black pawn at target")
      end
      cartridge.key("enter")
      local dx = square(to)%16 - square(from)%16
      local dy = square(to)//16 - square(from)//16
      for _ = 1, math.abs(dx) do cartridge.key(dx < 0 and "h" or "l") end
      for _ = 1, math.abs(dy) do cartridge.key(dy < 0 and "down" or "up") end
      cartridge.key("enter")
      local frame = cartridge.draw()
      assert(frame.status:find("Correct!", 1, true) and frame.status:find(feedback, 1, true),
        ("lesson %d: %s"):format(index, frame.status))
      assert(not frame.finished, "Training must not exit when a position is solved")
      local _, source_after = cell(from)
      local _, destination_after = cell(to)
      assert(not present(source_after), "origin not emptied")
      assert(destination_after:match("[A-Z]"), "destination not occupied by a white piece")
      if index == 10 then
        local _, rook = cell("f1")
        assert(rook == "R" or rook == "W", "castling lesson must move both pieces")
      end
      cartridge.key("enter")
    end
    assert(cartridge.draw().status:match("Lesson 10/10"), cartridge.draw().status)
    cartridge.key("b")
    assert(cartridge.draw().status:find("Mode: Play / [Training]", 1, true), cartridge.draw().status)
  end)

  status("all difficulty selections reach a legal CPU response", function()
    local measurements = {}
    for _, level in ipairs({"Easy", "Normal", "Hard"}) do
      cartridge.init()
      cartridge.key("enter")
      if level == "Easy" then cartridge.key("left") end
      if level == "Hard" then cartridge.key("right") end
      cartridge.key("enter")
      cartridge.key("right") -- Black: CPU opens without a human move.
      cartridge.key("enter")
      for i = 1, 130 do
        local result = cartridge.draw()
        assert(result.status:find("CPU: " .. level, 1, true), result.status)
        local from, to = result.status:match("Computer played ([a-h][1-8])-([a-h][1-8])")
        if from then
          assert(candidate(Chess.initial(), from, to), "CPU opening is not a legal move")
          assert(result.status:find("Black to move", 1, true), result.status)
          measurements[level] = i - 1
          break
        end
        cartridge.tick(1 / 30)
      end
      assert(measurements[level], "no " .. level .. " CPU opening in the tick budget")
    end
    assert(measurements.Easy < measurements.Normal,
      ("Easy/Normal search tick counts were not differentiated: %d/%d"):format(measurements.Easy, measurements.Normal))
    assert(measurements.Normal < measurements.Hard,
      ("Normal/Hard search tick counts were not differentiated: %d/%d"):format(measurements.Normal, measurements.Hard))
    print(("  CPU opening ticks Easy/Normal/Hard: %d/%d/%d"):format(measurements.Easy, measurements.Normal, measurements.Hard))
    local replies = {}
    local after_e4 = Chess.initial()
    play(after_e4, "e2", "e4")
    for _, level in ipairs({"Easy", "Normal", "Hard"}) do
      math.randomseed(251537)
      cartridge.init()
      cartridge.key("enter")
      if level == "Easy" then cartridge.key("left") end
      if level == "Hard" then cartridge.key("right") end
      for _, key in ipairs({"enter", "enter", "enter", "up", "up", "enter"}) do cartridge.key(key) end
      assert(cartridge.draw().status:find("You played e2-e4", 1, true), cartridge.draw().status)
      for _ = 1, 130 do
        cartridge.tick(1 / 30)
        local from, to = cartridge.draw().status:match("Computer played ([a-h][1-8])-([a-h][1-8])")
        if from then
          assert(candidate(after_e4, from, to), "illegal reply after e2-e4")
          replies[level] = from .. "-" .. to
          break
        end
      end
      assert(replies[level], "no " .. level .. " CPU reply after e2-e4")
    end
    assert(replies.Easy ~= replies.Normal and replies.Normal ~= replies.Hard and replies.Easy ~= replies.Hard,
      ("Expected distinct replies after e2-e4; got %s/%s/%s"):format(replies.Easy, replies.Normal, replies.Hard))
    print(("  Seeded e2-e4 reply Easy/Normal/Hard: %s / %s / %s"):format(replies.Easy, replies.Normal, replies.Hard))

  end)

  status("CPU replies stay legal across three seeded interactive games", function()
    local function aim(from, to)
      local dx, dy = to % 16 - from % 16, to // 16 - from // 16
      for _ = 1, math.abs(dx) do cartridge.key(dx < 0 and "left" or "right") end
      for _ = 1, math.abs(dy) do cartridge.key(dy < 0 and "down" or "up") end
    end
    local function reported(status_text, player)
      local from, to, promote = status_text:match(player .. " played ([a-h][1-8])-([a-h][1-8])=?([QRBN]?)")
      if from then return from, to, promote ~= "" and promote:lower() or nil end
    end
    local total_replies = 0
    math.randomseed(251537)
    for index, level in ipairs({"Easy", "Normal", "Hard"}) do
      local p = Chess.initial()
      cartridge.init()
      cartridge.key("enter") -- Play
      if index == 1 then cartridge.key("h") elseif index == 3 then cartridge.key("l") end
      cartridge.key("enter") -- chosen difficulty
      cartridge.key("enter") -- White
      assert(cartridge.draw().status:find("CPU: " .. level, 1, true), cartridge.draw().status)
      for _ = 1, 20 do
        local frame = cartridge.draw()
        if frame.finished then break end
        local choices = Chess.legal(p)
        local m = choices[math.random(#choices)]
        local old_from, old_to, old_promo = reported(frame.status, "Computer")
        local here = assert(frame.status:match("Cursor ([a-h][1-8])"), frame.status)
        aim(square(here), m.from)
        cartridge.key("enter")
        aim(m.from, m.to)
        cartridge.key("enter")
        if m.promotion then
          cartridge.key(({q = "1", r = "2", b = "3", n = "4"})[m.promotion])
        end
        frame = cartridge.draw()
        local from, to, promo = reported(frame.status, "You")
        eq(square(assert(from, frame.status)), m.from, "player move origin")
        eq(square(to), m.to, "player move destination")
        eq(promo, m.promotion, "player promotion")
        Chess.push(p, m)
        if frame.finished then break end

        local resolved = false
        for _ = 1, (level == "Hard" and 130 or 70) do
          cartridge.tick(1 / 30)
          frame = cartridge.draw()
          assert(#frame.status <= 220, "status exceeds Lua cartridge API's limit")
          local a, b, promotion = reported(frame.status, "Computer")
          if a and (a ~= old_from or b ~= old_to or promotion ~= old_promo) then
            play(p, a, b, promotion)
            total_replies = total_replies + 1
            resolved = true
            break
          end
          if frame.finished then
            assert(frame.status:match("Draw"), frame.status)
            resolved = true
            break
          end
        end
        assert(resolved, level .. " CPU failed to respond within its simulation budget")
      end
    end
    assert(total_replies >= 20, "CPU game coverage was unexpectedly short")
  end)
end
