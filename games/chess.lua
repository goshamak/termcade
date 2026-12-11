-- Lua 5.4 chess rules. Squares use 0x88, with a1 = 0; an absent board entry is empty.
local Chess = {}
local opponent = {w = "b", b = "w"}
local sign = {w = 16, b = -16}
local piece_color = {P="w",N="w",B="w",R="w",Q="w",K="w",p="b",n="b",b="b",r="b",q="b",k="b"}
local kind = {P="p",N="n",B="b",R="r",Q="q",K="k",p="p",n="n",b="b",r="r",q="q",k="k"}
local pawn, king = {w="P",b="p"}, {w="K",b="k"}
local choices = {"q", "r", "b", "n"}
local promotions = {w={q="Q",r="R",b="B",n="N"}, b={q="q",r="r",b="b",n="n"}}
local diagonal = {-17, -15, 15, 17}
local straight = {-16, -1, 1, 16}
local adjacent = {-17, -16, -15, -1, 1, 15, 16, 17}
local knight = {-33, -31, -18, -14, 14, 18, 31, 33}
local castle_flags = {K=1, Q=2, k=4, q=8}
-- Moving from, or capturing on, a home square removes the relevant right.
local castle_clear = {[0]=2,[4]=3,[7]=1,[112]=8,[116]=12,[119]=4}
local castles = {
  w={{1,4,5,6,7,"R"},{2,4,3,2,0,"R",1}},
  b={{4,116,117,118,119,"r"},{8,116,115,114,112,"r",113}},
}
local start_fen = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"
local notation = "abcdefgh"

function Chess.from_fen(fen)
  if type(fen) ~= "string" then return nil, "FEN must be a string" end
  local placement, turn, rights, target, half, full = fen:match("^%s*(%S+)%s+([wb])%s+(%S+)%s+(%S+)%s+(%d+)%s+(%d+)%s*$")
  if not placement then return nil, "expected six FEN fields" end
  local board, kings, rank, file = {}, {}, 7, 0
  for ch in placement:gmatch(".") do
    if ch == "/" then
      if file ~= 8 or rank == 0 then return nil, "invalid FEN rank" end
      rank, file = rank - 1, 0
    elseif piece_color[ch] then
      if file >= 8 then return nil, "FEN rank too long" end
      local at, c = rank * 16 + file, piece_color[ch]
      if kind[ch] == "k" then
        if kings[c] then return nil, "more than one king of a color" end
        kings[c] = at
      elseif kind[ch] == "p" and (rank == 0 or rank == 7) then
        return nil, "pawn on a promotion rank"
      end
      board[at], file = ch, file + 1
    else
      local n = tonumber(ch)
      if not n or n < 1 or n > 8 or file + n > 8 then return nil, "invalid FEN board" end
      file = file + n
    end
  end
  if rank ~= 0 or file ~= 8 or not kings.w or not kings.b then return nil, "invalid FEN board or missing king" end
  local castling = 0
  if rights ~= "-" then
    for c in rights:gmatch(".") do
      local bit = castle_flags[c]
      if not bit or castling & bit ~= 0 then return nil, "invalid FEN castling rights" end
      castling = castling | bit
    end
  end
  local ep
  if target ~= "-" then
    local f, r = target:match("^([a-h])([36])$")
    if not f or (turn == "w" and r ~= "6") or (turn == "b" and r ~= "3") then return nil, "invalid FEN en passant square" end
    ep = (tonumber(r) - 1) * 16 + notation:find(f, 1, true) - 1
    if board[ep] or board[ep - sign[turn]] ~= pawn[opponent[turn]] then return nil, "missing en passant pawn" end
  end
  half, full = tonumber(half), tonumber(full)
  if math.type(half) ~= "integer" or math.type(full) ~= "integer" or full < 1 then return nil, "invalid FEN clocks" end
  return {board=board, kings=kings, turn=turn, castling=castling, ep=ep, halfmove=half, fullmove=full}
end

function Chess.initial()
  return Chess.from_fen(start_fen)
end

local function attacked(board, sq, by)
  local p = sq - sign[by]
  if (((p - 1) & 0x88) == 0 and board[p - 1] == pawn[by]) or
     (((p + 1) & 0x88) == 0 and board[p + 1] == pawn[by]) then return true end
  local n = by == "w" and "N" or "n"
  for i = 1, 8 do
    local at = sq + knight[i]
    if (at & 0x88) == 0 and board[at] == n then return true end
  end
  local k = king[by]
  for i = 1, 8 do
    local d = adjacent[i]
    local at = sq + d
    if (at & 0x88) == 0 and board[at] == k then return true end
    while (at & 0x88) == 0 do
      local piece = board[at]
      if piece then
        if piece_color[piece] == by then
          local t = kind[piece]
          if t == "q" or (t == "b" and (d == 15 or d == 17 or d == -15 or d == -17)) or
             (t == "r" and (d == 1 or d == -1 or d == 16 or d == -16)) then return true end
        end
        break
      end
      at = at + d
    end
  end
  return false
end

function Chess.in_check(pos, color)
  return attacked(pos.board, pos.kings[color], opponent[color])
end

function Chess.push(pos, move)
  local b, color, from, to = pos.board, pos.turn, move.from, move.to
  local piece, victim_square = b[from], move.ep_capture or to
  local victim = b[victim_square]
  local undo = {
    move=move, piece=piece, victim=victim, victim_square=victim_square,
    turn=color, castling=pos.castling, ep=pos.ep, halfmove=pos.halfmove, fullmove=pos.fullmove,
    king=pos.kings[color],
  }
  b[from], b[victim_square] = nil, nil
  b[to] = move.promotion and promotions[color][move.promotion] or piece
  if move.rook_from then
    b[move.rook_to], b[move.rook_from] = b[move.rook_from], nil
  end
  pos.castling = pos.castling & ~((castle_clear[from] or 0) | (castle_clear[to] or 0))
  if kind[piece] == "k" then pos.kings[color] = to end
  pos.ep = kind[piece] == "p" and (to == from + 2 * sign[color]) and (from + sign[color]) or nil
  if victim or kind[piece] == "p" then pos.halfmove = 0 else pos.halfmove = pos.halfmove + 1 end
  if color == "b" then pos.fullmove = pos.fullmove + 1 end
  pos.turn = opponent[color]
  return undo
end

function Chess.pop(pos, undo)
  local b, m = pos.board, undo.move
  if m.rook_from then
    b[m.rook_from], b[m.rook_to] = b[m.rook_to], nil
  end
  b[m.to], b[m.from] = nil, undo.piece
  if undo.victim then b[undo.victim_square] = undo.victim end
  pos.turn, pos.castling, pos.ep = undo.turn, undo.castling, undo.ep
  pos.halfmove, pos.fullmove, pos.kings[undo.turn] = undo.halfmove, undo.fullmove, undo.king
end

local function pawn_moves(out, from, to, captured)
  if to < 8 or to >= 112 then
    for i = 1, 4 do out[#out + 1] = {from=from,to=to,capture=captured,promotion=choices[i]} end
  else
    out[#out + 1] = {from=from,to=to,capture=captured}
  end
end

local function pseudo(pos)
  local b, us = pos.board, pos.turn
  local them, delta, out = opponent[us], sign[us], {}
  local home_pawn = us == "w" and 1 or 6
  for row = 0, 7 do
    for file = 0, 7 do
      local from = row * 16 + file
      local piece = b[from]
      if piece_color[piece] == us then
        local p = kind[piece]
        if p == "p" then
          local forward = from + delta
          if (forward & 0x88) == 0 and not b[forward] then
            pawn_moves(out, from, forward, nil)
            if row == home_pawn and not b[forward + delta] then
              pawn_moves(out, from, forward + delta, nil)
            end
          end
          for offset = -1, 1, 2 do
            local target = forward + offset
            if (target & 0x88) == 0 then
              local captured = b[target]
              if piece_color[captured] == them and kind[captured] ~= "k" then
                pawn_moves(out, from, target, captured)
              elseif target == pos.ep and not captured and b[target - delta] == pawn[them] then
                out[#out + 1] = {from=from,to=target,capture=pawn[them],ep_capture=target-delta}
              end
            end
          end
        else
          local dirs = p == "n" and knight or p == "b" and diagonal or p == "r" and straight or adjacent
          local step_only = p == "n" or p == "k"
          for i = 1, #dirs do
            local d = dirs[i]
            local to = from + d
            while (to & 0x88) == 0 do
              local captured = b[to]
              if piece_color[captured] == us or kind[captured] == "k" then break end
              out[#out + 1] = {from=from,to=to,capture=captured}
              if captured or step_only then break end
              to = to + d
            end
          end
        end
      end
    end
  end
  if pos.castling ~= 0 then
    for i = 1, 2 do
      local c = castles[us][i]
      local from, via, to, rook, rook_kind, extra = c[2], c[3], c[4], c[5], c[6], c[7]
      if pos.castling & c[1] ~= 0 and b[from] == king[us] and b[rook] == rook_kind
         and not b[via] and not b[to] and (not extra or not b[extra])
         and not attacked(b, from, them) and not attacked(b, via, them) then
        out[#out + 1] = {from=from,to=to,rook_from=rook,rook_to=via}
      end
    end
  end
  return out
end

function Chess.legal(pos)
  local us, legal, moves = pos.turn, {}, pseudo(pos)
  for i = 1, #moves do
    local m = moves[i]
    local undo = Chess.push(pos, m)
    local safe = not Chess.in_check(pos, us)
    Chess.pop(pos, undo)
    if safe then legal[#legal + 1] = m end
  end
  return legal
end

local function effective_ep(pos)
  local to, us = pos.ep, pos.turn
  if not to then return nil end
  local b, capture = pos.board, to - sign[us]
  for offset = -1, 1, 2 do
    local from = capture + offset
    if (from & 0x88) == 0 and b[from] == pawn[us] and b[capture] == pawn[opponent[us]] then
      local undo = Chess.push(pos, {from=from,to=to,capture=b[capture],ep_capture=capture})
      local safe = not Chess.in_check(pos, us)
      Chess.pop(pos, undo)
      if safe then return to end
    end
  end
  return nil
end

function Chess.key(pos)
  local b, s = pos.board, {}
  for row = 0, 7 do
    for file = 0, 7 do
      s[#s + 1] = b[row * 16 + file] or "."
    end
  end
  return table.concat(s) .. pos.turn .. ":" .. pos.castling .. ":" .. (effective_ep(pos) or "-")
end

function Chess.dead(pos)
  local b, minors, knights, square_color = pos.board, 0, 0, nil
  for row = 0, 7 do
    for file = 0, 7 do
      local p = kind[b[row * 16 + file]]
      if p and p ~= "k" then
        if p ~= "n" and p ~= "b" then return false end
        minors = minors + 1
        if p == "n" then
          knights = knights + 1
        else
          local color = (row + file) % 2
          if square_color ~= nil and square_color ~= color then return false end
          square_color = color
        end
      end
    end
  end
  return minors < 2 or knights == 0
end

-- The cartridge UI and AI depend on the rules above, not on the Rust host.
do
  local WHITE, BLACK = "w", "b"
  local names = {w="White", b="Black"}
  local signs = {w=1,b=-1}
  local mode_choices = {"Play", "Training", "Piece Style"}
  local style_codes = "ABCDEF"
  local style_names = {"A Classic", "B Geometry", "C Outlines",
                       "D Pixel silhouettes", "E Line art", "F Mosaic"}
  local applied_style, preview_style, style_notice
  local difficulty_choices = {"Easy", "Normal", "Hard"}
  local side_choices = {"White", "Black", "Random"}
  local lessons = {
    {
      id = "pawn", title = "Pawn: push",
      fen = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1",
      goal = "Pawns go one square forward, or two on their first move. Push to e4.",
      hint = "From its starting square a pawn may move two empty squares: e2 to e4.",
      success = "Your pawn advanced two squares on its first move.",
      from = "e2", to = "e4", cursor = "e2",
    },
    {
      id = "capture", title = "Pawn: capture",
      fen = "7k/8/8/5p2/4P3/8/8/K7 w - - 0 1",
      goal = "A pawn captures one square diagonally forward. Take the black pawn on f5.",
      hint = "Move e4 to f5. Capturing a piece replaces it with your pawn.",
      success = "Your pawn captured diagonally.",
      from = "e4", to = "f5", cursor = "e4",
    },
    {
      id = "knight", title = "Knight: jump",
      fen = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1",
      goal = "A knight jumps in an L shape. Hop over your own pawns and land on f3.",
      hint = "Jump from g1 to f3: two ranks up and one file left.",
      success = "The knight jumped over its own pawns.",
      from = "g1", to = "f3", cursor = "g1",
    },
    {
      id = "bishop", title = "Bishop: diagonal",
      fen = "k7/p7/8/8/8/8/8/2B1K3 w - - 0 1",
      goal = "A bishop slides diagonally. Follow the open diagonal to h6.",
      hint = "A bishop stays on its starting square color. Try c1 to h6.",
      success = "Your bishop crossed five squares diagonally.",
      from = "c1", to = "h6", cursor = "c1",
    },
    {
      id = "rook", title = "Rook: rank or file",
      fen = "7k/8/8/8/8/8/8/K2R4 w - - 0 1",
      goal = "A rook slides along a rank or file. Take the open d-file up to d7.",
      hint = "Go straight up without changing files: d1 to d7.",
      success = "The rook crossed six squares in a straight line.",
      from = "d1", to = "d7", cursor = "d1",
    },
    {
      id = "queen", title = "Queen: straight or diagonal",
      fen = "k7/8/8/8/8/8/8/3QK3 w - - 0 1",
      goal = "A queen slides straight or diagonally. Use the diagonal to reach h5.",
      hint = "The queen can move like a rook or bishop. Try d1 to h5.",
      success = "The queen moved like a bishop along the diagonal.",
      from = "d1", to = "h5", cursor = "d1",
    },
    {
      id = "king", title = "King: one safe square",
      fen = "7k/p7/8/8/8/8/8/4K3 w - - 0 1",
      goal = "A king steps one safe square in any direction. Move your king to f2.",
      hint = "From e1, step one file right and one rank up to f2.",
      success = "The king moved one square on a diagonal.",
      from = "e1", to = "f2", cursor = "e1",
    },
    {
      id = "check", title = "Check: block the attack",
      fen = "4r2k/8/8/8/8/8/8/2B1K3 w - - 0 1",
      goal = "Check means your king is attacked. Block the rook with your bishop.",
      hint = "Put the c1 bishop on e3, between the rook and your king.",
      success = "The bishop blocks the attack on your king.",
      from = "c1", to = "e3", cursor = "c1",
    },
    {
      id = "mate", title = "Checkmate in one",
      fen = "7k/5Q2/6K1/8/8/8/8/8 w - - 0 1",
      goal = "Mate is check with no legal escape. Deliver it with your queen.",
      hint = "Move f7 to g7. Your king protects the queen on g7.",
      success = "Checkmate! The black king has no legal reply.",
      from = "f7", to = "g7", mate = true, cursor = "f7",
    },
    {
      id = "castle", title = "Castle kingside",
      fen = "4k3/8/8/8/8/8/8/4K2R w K - 0 1",
      goal = "Castling moves king and rook together. Castle to the kingside.",
      hint = "Move the king two squares, e1 to g1. The rook moves with it.",
      success = "Your king is on g1 and your rook is on f1.",
      from = "e1", to = "g1", cursor = "e1",
    },
  }
  local promotion_choices = {"Queen", "Rook", "Bishop", "Knight"}
  local promotion_codes = {"q","r","b","n"}
  local files, file_tiles = "abcdefgh", "ACDEFGHI"
  local width, height = 18, 10
  local pieces = {P=100,N=320,B=335,R=510,Q=935,K=0}
  local value = {}

  -- Precompute square values so hundreds of reply evaluations need no temporary moves.
  for upper, base in pairs(pieces) do
    local lower = upper:lower()
    value[upper], value[lower] = {}, {}
    for r = 0, 7 do
      for f = 0, 7 do
        local center = 7 - (math.abs(2*f - 7) + math.abs(2*r - 7)) // 2
        local bonus
        if upper == "P" then
          bonus = 4*r + ((f == 3 or f == 4) and (r >= 2 and 14 or 0) or 0)
        elseif upper == "N" then bonus = 9*center - (r == 0 and 8 or 0)
        elseif upper == "B" then bonus = 5*center - (r == 0 and 10 or 0)
        elseif upper == "R" then bonus = 2*center + (r == 6 and 15 or 0)
        elseif upper == "Q" then bonus = center - (r > 2 and 5 or 0)
        else bonus = -7*r + (r == 0 and (f == 1 or f == 6) and 23 or 0) end
        value[upper][r*16+f] = base + bonus
        value[lower][(7-r)*16+f] = -base - bonus
      end
    end
  end

  local function algebraic(s)
    return files:sub(s%16+1,s%16+1) .. (s//16+1)
  end

  local function notation(m)
    return algebraic(m.from) .. "-" .. algebraic(m.to)
      .. (m.promotion and "=" .. m.promotion:upper() or "")
  end

  local function computer_base(position)
    local score = 0
    for r = 0, 7 do
      for f = 0, 7 do
        local s = r*16+f
        local p = position.board[s]
        if p then score = score + value[p][s] end
      end
    end
    return score
  end

  local function after_score(position, move, base)
    local a, b = move.from, move.to
    local p = position.board[a]
    local moved = move.promotion and (position.turn == WHITE and move.promotion:upper() or move.promotion) or p
    local score = base - value[p][a] + value[moved][b]
    if move.capture then
      score = score - value[move.capture][move.ep_capture or b]
    end
    if (p == "K" or p == "k") and math.abs(a-b) == 2 then
      local rook = value[position.turn == WHITE and "R" or "r"]
      if b > a then score = score + rook[a+1] - rook[a+3]
      else score = score + rook[a-1] - rook[a-4] end
    end
    return score
  end

  local mode_index, difficulty, side_index, lesson_index, lesson_hint
  local human, phase, pos, cursor, selected, promotion
  local legal, checked, history, repetitions, last, human_last, cpu_last, note, conclusion, ai

  local function square(name)
    return (name:byte(2)-49)*16 + name:byte(1)-97
  end

  local function preview_lesson()
    local lesson = lessons[lesson_index]
    pos = assert(Chess.from_fen(lesson.fen))
    cursor, selected, promotion = square(lesson.cursor or lesson.from), nil, nil
    last, note, lesson_hint = nil, nil, false
    checked = Chess.in_check(pos,pos.turn)
    legal = {}
  end

  local function start_lesson()
    preview_lesson()
    phase = "lesson"
    legal = Chess.legal(pos)
  end

  local function choose_lesson()
    phase = "lesson_picker"
    preview_lesson()
  end

  local function lesson_attempt(move)
    local lesson = lessons[lesson_index]
    if move.from ~= square(lesson.from) or (not lesson.mate and move.to ~= square(lesson.to))
        or move.promotion ~= lesson.promotion then
      note, promotion = "Try again. Aim for the lesson's goal.", nil
      return
    end
    local undo = Chess.push(pos,move)
    local in_check = Chess.in_check(pos,pos.turn)
    if lesson.mate and (not in_check or #Chess.legal(pos) ~= 0) then
      Chess.pop(pos,undo)
      note = "Try again. Black still has a way out."
      return
    end
    last, selected, promotion, legal, checked = move, nil, nil, {}, in_check
    phase, note, lesson_hint = "lesson_done", nil, false
  end

  local function claim_reason(count, halfmoves)
    if count >= 3 then return "threefold repetition" end
    if halfmoves >= 100 then return "50-move rule" end
  end

  local function finish(text)
    conclusion, phase, ai = text, "done", nil
    selected, promotion = nil, nil
  end

  local function refresh()
    local key = Chess.key(pos)
    repetitions = (history[key] or 0) + 1
    history[key] = repetitions
    legal, checked = Chess.legal(pos), Chess.in_check(pos, pos.turn)
    if #legal == 0 then
      if checked then
        finish("Checkmate - " .. names[pos.turn == WHITE and BLACK or WHITE] .. " wins")
      else finish("Draw - stalemate") end
    elseif Chess.dead(pos) then
      finish("Draw - insufficient material")
    elseif repetitions >= 5 then
      finish("Draw - fivefold repetition")
    elseif pos.halfmove >= 150 then
      finish("Draw - 75-move rule")
    end
  end

  local function init(saved_style)
    applied_style = type(saved_style) == "string" and #saved_style == 1
      and style_codes:find(saved_style,1,true) or 4
    preview_style, style_notice = nil, nil
    mode_index, difficulty, side_index, lesson_index, lesson_hint = 1, 2, 1, 1, false
    human, phase = nil, "mode"
    pos, cursor, selected, promotion = Chess.initial(), 20, nil, nil
    legal, checked, history, repetitions = {}, false, {}, 0
    last, human_last, cpu_last, note, conclusion, ai = nil, nil, nil, nil, nil, nil
  end

  local function begin()
    human = side_index == 1 and WHITE or side_index == 2 and BLACK or (math.random(2) == 1 and WHITE or BLACK)
    cursor, phase = human == WHITE and 20 or 100, "play"
    refresh()
  end

  local function commit(move)
    if phase == "lesson" then lesson_attempt(move); return end
    local human_move = pos.turn == human
    if human_move then human_last = notation(move) else cpu_last = notation(move) end
    Chess.push(pos, move)
    last, selected, promotion, ai, note = move, nil, nil, nil, nil
    refresh()
  end

  local MATE = 100000
  local ROOT_LIMIT, HARD_ROOTS, HARD_REPLIES = 48, 6, 5

  local function setup_search()
    local base, sign = computer_base(pos), signs[pos.turn]
    local candidates = {}
    for i, move in ipairs(legal) do
      local score = after_score(pos, move, base)
      candidates[i] = {move=move, abs=score, order=sign*score, serial=i}
    end
    table.sort(candidates,function(a,b)
      if a.order == b.order then return a.serial < b.serial end
      return a.order > b.order
    end)
    ai = {stage="root", candidates=candidates, sign=sign, index=1,
          limit=math.min(#candidates,ROOT_LIMIT), best=candidates[1].move, score=-math.huge}
    if difficulty == 1 then
      -- Easy looks at its own move only. Pick among plausible moves rather
      -- than immediately punishing every tactical error.
      local last_plausible = 1
      while last_plausible < math.min(8,#candidates)
          and candidates[last_plausible+1].order >= candidates[1].order - 75 do
        last_plausible = last_plausible + 1
      end
      local chosen = candidates[math.random(last_plausible)]
      ai.stage, ai.best, ai.score = "commit", chosen.move, chosen.order
    end
  end

  local function auto_draw(count)
    return count >= 5 or pos.halfmove >= 150 or Chess.dead(pos)
  end

  local function analyse(candidate, sign, deeper)
    local undo = Chess.push(pos,candidate.move)
    local replies = Chess.legal(pos)
    local score
    if #replies == 0 then
      score = Chess.in_check(pos,pos.turn) and MATE or 0
    else
      local repeated = (history[Chess.key(pos)] or 0) + 1
      if auto_draw(repeated) then score = 0
      else
        local ranked, worst, raw_worst = {}, math.huge, nil
        for i, reply in ipairs(replies) do
          local absolute = after_score(pos,reply,candidate.abs)
          local signed = sign*absolute
          if deeper then
            -- Favor forced responses, while always retaining the most
            -- damaging immediate reply even when it isn't a check.
            local back = Chess.push(pos,reply)
            local check = Chess.in_check(pos,pos.turn)
            Chess.pop(pos,back)
            ranked[i] = {move=reply,abs=absolute,signed=signed,
                         order=signed-(check and 120 or 0),serial=i}
          end
          if signed < worst then worst, raw_worst = signed, ranked[i] end
        end
        score = worst*0.93 + sign*candidate.abs*0.07 - math.min(60,#replies)*0.24
        candidate.claim = claim_reason(repeated,pos.halfmove) ~= nil
        if candidate.claim then score = math.min(0,score) end
        if deeper then
          table.sort(ranked,function(a,b)
            if a.order == b.order then return a.serial < b.serial end
            return a.order < b.order
          end)
          local kept = {raw_worst}
          for _, option in ipairs(ranked) do
            if #kept >= HARD_REPLIES then break end
            if option ~= raw_worst then kept[#kept+1] = option end
          end
          candidate.options = kept
        end
      end
    end
    Chess.pop(pos,undo)
    return score
  end

  local function counterplay(candidate, reply, sign)
    local root = Chess.push(pos,candidate.move)
    local response = Chess.push(pos,reply.move)
    local counters = Chess.legal(pos)
    local score
    if #counters == 0 then
      score = Chess.in_check(pos,pos.turn) and -MATE or 0
    else
      local repeated = (history[Chess.key(pos)] or 0) + 1
      if auto_draw(repeated) then score = 0
      else
        local best = -math.huge
        for _, counter in ipairs(counters) do
          best = math.max(best,sign*after_score(pos,counter,reply.abs))
        end
        -- Discount material gains at the horizon; the opponent moves next.
        score = best*0.66 + reply.signed*0.34
        if claim_reason(repeated,pos.halfmove) then score = math.max(0,score) end
      end
    end
    Chess.pop(pos,response)
    Chess.pop(pos,root)
    return score
  end

  local function finish_cpu_search()
    local reason = claim_reason(repetitions,pos.halfmove)
    if reason and ai.score < 0 then finish("Draw - "..reason.." (claimed by computer)")
    else commit(ai.best) end
  end

  local function tick(dt)
    if phase ~= "play" or pos.turn == human then return end
    if not ai then setup_search(); return end
    if ai.stage == "commit" then finish_cpu_search(); return end

    if ai.stage == "root" then
      if ai.index <= ai.limit and ai.score < MATE then
        local candidate = ai.candidates[ai.index]
        candidate.normal = analyse(candidate,ai.sign,difficulty == 3)
        if candidate.normal > ai.score then ai.best, ai.score = candidate.move, candidate.normal end
        ai.index = ai.index + 1
      elseif difficulty ~= 3 or ai.score >= MATE then finish_cpu_search()
      else
        -- Revisit the six best two-ply moves with one more half-move of
        -- selective search. Store indices/scores only, never a mutated board.
        local shortlist = {}
        for i = 1, ai.limit do shortlist[i] = ai.candidates[i] end
        table.sort(shortlist,function(a,b)
          if a.normal == b.normal then return a.serial < b.serial end
          return a.normal > b.normal
        end)
        ai.stage, ai.shortlist, ai.root, ai.reply = "deep", shortlist, 1, 1
        ai.deep_limit, ai.best_deep_score, ai.lowest = math.min(#shortlist,HARD_ROOTS), -math.huge, math.huge
      end
      return
    end

    if ai.root > ai.deep_limit then
      ai.best, ai.score = ai.best_deep, ai.best_deep_score
      finish_cpu_search()
      return
    end
    local candidate = ai.shortlist[ai.root]
    local reply = candidate.options and candidate.options[ai.reply]
    if reply then
      ai.lowest = math.min(ai.lowest,counterplay(candidate,reply,ai.sign))
      ai.reply = ai.reply + 1
    end
    if not reply or ai.reply > #candidate.options or ai.lowest == -MATE then
      local score = candidate.normal
      if candidate.options then
        score = ai.lowest == -MATE and -MATE or ai.lowest*0.78 + candidate.normal*0.22
        if candidate.claim then score = math.min(0,score) end
      end
      if not ai.best_deep or score > ai.best_deep_score then ai.best_deep, ai.best_deep_score = candidate.move, score end
      ai.root, ai.reply, ai.lowest = ai.root + 1, 1, math.huge
    end
    -- Exactly one Chess.legal generation in each search callback. Committing a
    -- finished search is a separate callback so even busy positions stay bounded.
  end

  local function current_candidates()
    local ans = {}
    for _, move in ipairs(legal) do
      if move.from == selected and move.to == cursor then ans[#ans+1]=move end
    end
    return ans
  end

  local vectors = {
    left={-1,0}, right={1,0}, up={0,1}, down={0,-1},
  }

  local vim_motion = {h="left",j="down",k="up",l="right"}

  local function key(k)
    local vector = vectors[vim_motion[k] or k]
    local inc = vector and ((vector[1] > 0 or vector[2] < 0) and 1 or -1)
    local enter = k == "enter" or k == "space"
    local back = k == "b" or k == "x"
    if phase == "mode" then
      if inc then
        mode_index = (mode_index - 1 + inc) % #mode_choices + 1
        style_notice = nil
      elseif enter then
        style_notice = nil
        if mode_index == 1 then phase = "difficulty"
        elseif mode_index == 2 then choose_lesson()
        else phase, preview_style = "piece_style", applied_style end
      end
      return
    elseif phase == "piece_style" then
      if inc then
        preview_style = (preview_style - 1 + inc) % #style_names + 1
      elseif back then
        phase, preview_style, style_notice = "mode", nil, "Kept: " .. style_names[applied_style]
      elseif enter then
        applied_style = preview_style
        phase, preview_style, style_notice = "mode", nil, "Applied: " .. style_names[applied_style]
      end
      return
    elseif phase == "difficulty" then
      if inc then difficulty = (difficulty - 1 + inc) % #difficulty_choices + 1
      elseif back then phase = "mode"
      elseif enter then phase = "setup" end
      return
    elseif phase == "setup" then
      if inc then side_index = (side_index - 1 + inc) % #side_choices + 1
      elseif back then phase = "difficulty"
      elseif enter then begin() end
      return
    elseif phase == "lesson_picker" then
      if inc then
        lesson_index = (lesson_index - 1 + inc) % #lessons + 1
        preview_lesson()
      elseif back then
        phase, pos, checked = "mode", Chess.initial(), false
      elseif enter then start_lesson() end
      return
    elseif phase == "lesson_done" then
      if k == "b" or k == "x" then choose_lesson()
      elseif k == "t" then start_lesson()
      elseif enter then
        if lesson_index == #lessons then choose_lesson()
        else lesson_index = lesson_index + 1; start_lesson() end
      end
      return
    end

    local training = phase == "lesson"
    if not training and (phase ~= "play" or pos.turn ~= human) then return end
    if training and k == "b" then choose_lesson(); return end
    if training and k == "t" then start_lesson(); return end
    if training and k == "i" then note = nil; lesson_hint = not lesson_hint; return end

    if promotion then
      if vector then
        promotion.choice = (promotion.choice - 1 + inc) % 4 + 1
      elseif k == "x" then promotion = nil
      elseif enter or (tonumber(k) and #k == 1 and tonumber(k) >= 1 and tonumber(k) <= 4) then
        local code = promotion_codes[tonumber(k) or promotion.choice]
        for _, m in ipairs(promotion.moves) do
          if m.promotion == code then commit(m); return end
        end
      end
      return
    end

    note = nil
    -- The source/target can also designate a written move for a prospective draw claim.
    if k == "d" and not training then
      local reason = claim_reason(repetitions,pos.halfmove)
      if not reason and selected then
        local m = current_candidates()[1]
        if m then
          local undo = Chess.push(pos,m)
          reason = claim_reason((history[Chess.key(pos)] or 0)+1,pos.halfmove)
          Chess.pop(pos,undo)
        end
      end
      if reason then finish("Draw - "..reason.." (claimed)")
      else note = "No draw claim here" end
      return
    elseif vector then
      local factor = training and signs[pos.turn] or signs[human]
      local f = math.max(0,math.min(7,cursor%16+vector[1]*factor))
      local rank = math.max(0,math.min(7,cursor//16+vector[2]*factor))
      cursor = rank*16+f
    elseif k == "x" then selected = nil
    elseif enter then
      local p = pos.board[cursor]
      if selected and cursor == selected then selected = nil
      elseif p and piece_color[p] == pos.turn then
        selected = cursor
        local can_move = false
        for _, m in ipairs(legal) do if m.from == selected then can_move = true; break end end
        if not can_move then note = training and "Try again. This piece cannot move here." or "No legal move with this piece" end
      elseif selected then
        local choices = current_candidates()
        if #choices == 0 then note = training and "Try again. That move is illegal." or "Illegal move"
        elseif #choices > 1 then promotion = {moves=choices,choice=1}
        else commit(choices[1]) end
      else note = training and "First choose a white piece." or "Select one of your pieces" end
    end
  end

  local tiles = {
    ["."]={glyph="..",face=" ",ink="muted",background="dark"},
    ["_"]={glyph=" .",face=" ",ink="muted",background="light"},
    [">"]={glyph="> ",ink="paper",background="cursor"},
    ["="]={glyph="> ",ink="paper",background="selected"},
    ["*"]={glyph="* ",ink="paper",background="selected"},
    ["+"]={glyph="+ ",ink="green",background="target"},
    ["~"]={glyph="~ ",ink="cyan",background="last"},
    ["!"]={glyph="! ",ink="paper",background="check"},
  }
  for i = 1, 8 do
    tiles[file_tiles:sub(i,i)] = {glyph=files:sub(i,i).." ",ink="muted"}
    tiles[tostring(i)] = {glyph=tostring(i).." ",ink="muted"}
  end
  local glyphs = {
    {"K","♔","♚"}, {"Q","♕","♛"}, {"R","♖","♜"},
    {"B","♗","♝"}, {"N","♘","♞"}, {"P","♙","♟"},
  }
  local dark_keys = {}
  for i, piece in ipairs(glyphs) do
    local letter = piece[1]
    local dark = ("UVWXYZ"):sub(i,i)
    for side = 2, 3 do
      if side == 3 then letter, dark = letter:lower(), dark:lower() end
      local ink = side == 2 and "paper" or "cyan"
      tiles[letter] = {glyph=letter.." ",face=piece[side],ink=ink,background="light"}
      tiles[dark] = {glyph=letter.." ",face=piece[side],ink=ink,background="dark"}
      dark_keys[letter] = dark
    end
  end

  local function choice_line(choices, index)
    local words={}
    for i, choice in ipairs(choices) do words[i] = (i==index) and ("["..choice.."]") or choice end
    return table.concat(words," / ")
  end

  local function draw()
    local rows, labels, targets = {}, {" "}, {}
    local reversed = (phase == "setup" and side_index == 2) or human == BLACK
    local your_turn = phase == "lesson" or (phase == "play" and pos.turn == human)
    local king = checked and pos.kings[pos.turn] or nil
    for col = 0, 7 do
      local f = reversed and 7-col or col
      labels[#labels+1] = " "..file_tiles:sub(f+1,f+1)
    end
    labels[#labels+1] = " "
    rows[1] = table.concat(labels)
    if selected then for _, m in ipairs(legal) do if m.from == selected then targets[m.to]=true end end end
    if phase == "lesson" and lesson_hint then targets[square(lessons[lesson_index].to)] = true end
    for row = 0, 7 do
      local r = reversed and row or 7-row
      local line = {tostring(r+1)}
      for col = 0, 7 do
        local f = reversed and 7-col or col
        local s = r*16+f
        local dark = (r+f)%2 == 0
        local empty = dark and "." or "_"
        local mark = empty
        if your_turn and s == cursor then mark = s == selected and "=" or ">"
        elseif s == king then mark = "!"
        elseif selected == s then mark = "*"
        elseif targets[s] then mark = "+"
        elseif last and (s == last.from or s == last.to) then mark = "~" end
        local piece = pos.board[s]
        line[#line+1] = mark .. (piece and (dark and dark_keys[piece] or piece) or empty)
      end
      line[#line+1] = " "
      rows[row+2] = table.concat(line)
    end
    rows[10] = rows[1]

    local status
    if phase == "mode" then
      status = "Mode: " .. choice_line(mode_choices,mode_index)
        .. " | " .. (style_notice or "Arrows/HJKL choose, Enter selects")
    elseif phase == "piece_style" then
      status = "Style: [" .. style_names[preview_style] .. "] | Enter apply / B cancel | "
        .. table.concat(style_names," / ")
    elseif phase == "difficulty" then
      status = "Difficulty: " .. choice_line(difficulty_choices,difficulty)
        .. " | Enter selects / B back"
    elseif phase == "setup" then
      status = "Choose a side: " .. choice_line(side_choices,side_index)
        .. " | Enter starts / B back"
    elseif phase == "lesson_picker" then
      status = "Lesson " .. lesson_index .. "/" .. #lessons .. ": " .. lessons[lesson_index].title
        .. " | Arrows/HJKL browse / Enter starts / B back"
    elseif phase == "lesson_done" then
      local next_tip = lesson_index == #lessons and "Enter: lessons" or "Enter: next"
      status = "Correct! " .. next_tip .. " | " .. lessons[lesson_index].success
        .. " | T retry / B lessons"
    elseif promotion then
      status = "Choose promotion: [" .. promotion_choices[promotion.choice] .. "]"
        .. " | Arrows/HJKL + Enter or 1Q 2R 3B 4N | X cancel"
    elseif phase == "lesson" then
      local lesson = lessons[lesson_index]
      if note then status = note .. " I: hint."
      elseif lesson_hint then status = "Hint: " .. lesson.hint .. " | I: goal / T retry"
      else status = "I hint | " .. lesson.goal .. " | T retry / B lessons" end
    else
      local parts = {conclusion or (names[pos.turn] .. " to move")}
      if checked and not conclusion then parts[#parts+1] = "Check" end
      parts[#parts+1] = "You: " .. names[human]
      if phase == "play" and not your_turn then parts[#parts+1] = "Computer thinking..."
      elseif your_turn then
        parts[#parts+1] = selected and ("From " .. algebraic(selected) .. " to " .. algebraic(cursor))
            or ("Cursor " .. algebraic(cursor))
        if claim_reason(repetitions,pos.halfmove) then parts[#parts+1] = "D: claim draw" end
      end
      parts[#parts+1] = "CPU: " .. difficulty_choices[difficulty]
      if note then parts[#parts+1] = note end
      if human_last then parts[#parts+1] = "You played " .. human_last end
      if cpu_last then parts[#parts+1] = "Computer played " .. cpu_last end
      status = table.concat(parts," | ")
    end
    local style = {applied=style_codes:sub(applied_style,applied_style)}
    if preview_style then style.preview = style_codes:sub(preview_style,preview_style) end
    return {rows=rows,status=status:sub(1,220),finished=phase=="done",chess_style=style}
  end

  return {
    api=1, id="chess", title="Chess",
    summary="Learn each chess piece, or play a local computer at three difficulty levels.",
    controls="Arrows/HJKL + Enter: select/move | B: back | X: clear | Play: D draw claim | Training: I hint, T retry | Promotion: arrows/Enter or 1-4",
    width=width,height=height,tiles=tiles,
    init=init,key=key,tick=tick,draw=draw,
    _rules=Chess, -- Exposed to repository tests; ignored by the Termcade host.
  }
end
