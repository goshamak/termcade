local Rules = {}
local lines = {{1,2,3},{4,5,6},{7,8,9},{1,4,7},{2,5,8},{3,6,9},{1,5,9},{3,5,7}}
local order = {5,1,3,7,9,2,4,6,8}
local powers = {1,3,9,27,81,243,729,2187,6561}

function Rules.result(board)
  for _, line in ipairs(lines) do
    local v = board[line[1]]
    if v ~= 0 and v == board[line[2]] and v == board[line[3]] then return v, line end
  end
  for i = 1,9 do if board[i] == 0 then return nil end end
  return 0
end

-- Depth-first negamax with memoization, advanced by a fixed number of stack
-- operations per tick. The search board is independent of the displayed one.
function Rules.search(board, turn)
  local copy, code = {}, 0
  for i = 1,9 do copy[i] = board[i]; code = code + board[i] * powers[i] end
  return {board=copy, stack={{turn=turn,code=code,next=1,best=-2}}, memo={}}
end

function Rules.step(search, budget)
  local stack, board, memo = search.stack, search.board, search.memo
  for _ = 1,budget do
    local node = stack[#stack]
    if not node then return true, search.move end
    local key = node.code * 2 + node.turn - 1
    local score, descend
    if not node.checked then
      node.checked = true
      local outcome = Rules.result(board)
      if outcome ~= nil then score = outcome == 0 and 0 or (outcome == node.turn and 1 or -1)
      elseif node.via then score = memo[key] end
    end
    if score == nil then
      while node.next <= 9 do
        local cell = order[node.next]
        node.next = node.next + 1
        if board[cell] == 0 then descend = cell; break end
      end
      if descend == nil or node.best == 1 then score = node.best end
    end
    if score ~= nil then
      memo[key] = score
      stack[#stack] = nil
      if not node.via then search.move = node.move; return true, search.move end
      board[node.via] = 0
      local parent = stack[#stack]
      if -score > parent.best then parent.best, parent.move = -score, node.via end
    else
      board[descend] = node.turn
      stack[#stack+1] = {turn=3-node.turn, code=node.code+node.turn*powers[descend],
        via=descend,next=1,best=-2}
    end
  end
  return false
end

local mode, board, turn, cursor, phase, outcome, winning, ai, note, reveal
local function init()
  mode, board, turn, cursor, phase = 1,{0,0,0,0,0,0,0,0,0},1,5,"select"
  outcome, winning, ai, note, reveal = nil,nil,nil,nil,0
end
local function move(at)
  if board[at] ~= 0 then note = "Occupied"; return end
  board[at], note = turn, nil
  outcome, winning = Rules.result(board)
  if outcome ~= nil then
    phase = winning and "reveal" or "done"
    return
  end
  turn = 3-turn
  if mode == 1 and turn == 2 then ai = Rules.search(board,turn) end
end
local function key(k)
  local confirm = k == "enter" or k == "space"
  if phase == "select" then
    if confirm then phase = "play"
    elseif k=="left" or k=="right" or k=="up" or k=="down" or k=="h" or k=="j" or k=="k" or k=="l" then mode = 3-mode end
    return
  end
  if phase ~= "play" or ai then return end
  local x,y=(cursor-1)%3,(cursor-1)//3
  if k=="left" or k=="h" then x=math.max(0,x-1)
  elseif k=="right" or k=="l" then x=math.min(2,x+1)
  elseif k=="up" or k=="k" then y=math.max(0,y-1)
  elseif k=="down" or k=="j" then y=math.min(2,y+1)
  elseif confirm then move(cursor); return
  else return end
  cursor, note = y*3+x+1, nil
end
local function tick(dt)
  if phase == "reveal" then
    reveal = reveal + (dt or 1/30)
    if reveal >= 0.60 then phase = "done" end
    return
  end
  if not ai then return end
  local ready, at = Rules.step(ai,160)
  if ready then ai=nil; move(at) end
end
local tiles = {
  X={glyph="X ",ink="cyan"}, O={glyph="O ",ink="amber"}, ["."]={glyph=". ",ink="muted"},
  ["["]={glyph=" [",ink="paper"}, ["]"]={glyph="] ",ink="paper"},
  ["*"]={glyph="**",ink="green"}, ["|"]={glyph="||",ink="muted"},
  ["-"]={glyph="--",ink="muted"}, ["+"]={glyph="++",ink="muted"},
}
local function draw()
  local status
  if phase == "select" then status = "Mode: " .. (mode==1 and "[CPU]/Two players" or "CPU/[Two players]") .. " | Arrows/HJKL, Enter"
  elseif outcome == 0 then status = "Draw! | R restart"
  elseif outcome ~= nil then status = (outcome==1 and "X wins!" or "O wins!") .. " | R restart"
  elseif ai then status = "CPU (O) thinking..."
  else status = (note and note.." | " or "") .. (turn==1 and "X" or "O") .. " to move" end
  local rows={"           ","           ","---+---+---","           ","---+---+---","           ","           "}
  local winners = {}
  if winning then
    local count = phase=="reveal" and math.min(3, 1 + math.floor(reveal / 0.13)) or 3
    for i = 1,count do winners[winning[i]]=true end
  end
  for y=0,2 do
    local cells={}
    for x=1,3 do
      local at=y*3+x
      local v=board[at]
      local mark=v==1 and "X" or (v==2 and "O" or ".")
      cells[x]=winners[at] and "*"..mark.."*" or
        ((phase=="play" and not ai and at==cursor) and "["..mark.."]" or " "..mark.." ")
    end
    rows[2+y*2]=table.concat(cells,"|")
  end
  -- The game gates input itself on win/draw. Keeping the last frame live
  -- avoids the host's FINISHED banner covering an occupied middle square.
  return {rows=rows,status=status,finished=false}
end
return {
  api=1,id="tic-tac-toe",title="Tic-Tac-Toe",width=11,height=7,tiles=tiles,
  summary="Line up three Xs or Os against the computer or a friend.",
  controls="Arrows/HJKL: choose/move | Enter/Space: place | R: restart | ?: controls",
  init=init,key=key,tick=tick,draw=draw,_rules=Rules,
}
