local Rules = {}
local lines = {{1,2,3},{4,5,6},{7,8,9},{1,4,7},{2,5,8},{3,6,9},{1,5,9},{3,5,7}}
local order = {5,1,3,7,9,2,4,6,8}
function Rules.new(loop)
  return {loop=not not loop,board={0,0,0,0,0,0,0,0,0},queues={{},{}}}
end
function Rules.result(board,loop)
  for _, line in ipairs(lines) do
    local v=board[line[1]]
    if v~=0 and v==board[line[2]] and v==board[line[3]] then return v,line end
  end
  if loop then return nil end
  for i=1,9 do if board[i]==0 then return nil end end
  return 0
end
function Rules.oldest(state,player)
  local q=state.queues[player]
  if state.loop and q and #q==3 then return q[1] end
end
function Rules.move(state,player,at)
  if (player~=1 and player~=2) or math.type(at)~="integer" or at<1 or at>9 or state.board[at]~=0
      or Rules.result(state.board,state.loop)~=nil then return false end
  local q=state.queues[player]
  local removed=Rules.oldest(state,player)
  if removed then table.remove(q,1); state.board[removed]=0 end
  state.board[at]=player
  q[#q+1]=at
  return true,removed
end
local function copy_state(state)
  local s=Rules.new(state.loop)
  for i=1,9 do s.board[i]=state.board[i] end
  for p=1,2 do for i,at in ipairs(state.queues[p]) do s.queues[p][i]=at end end
  return s
end
-- A potential line counts less when it depends on an expiring mark.
local function estimate(state,player)
  local enemy=3-player
  local value=0
  local ours,theirs=Rules.oldest(state,player),Rules.oldest(state,enemy)
  for _,line in ipairs(lines) do
    local a,b=0,0
    for _,cell in ipairs(line) do
      if state.board[cell]==player then a=a+(cell==ours and 0.3 or 1)
      elseif state.board[cell]==enemy then b=b+(cell==theirs and 0.3 or 1) end
    end
    if b==0 then value=value+a*a
    elseif a==0 then value=value-b*b end
  end
  if state.board[5]==player then value=value+(ours==5 and 0.2 or 1) end
  return value
end
-- Normal tests each placement and every immediate opposing reply. Easy
-- still takes a winning move, but otherwise picks a legal move at random.
-- There is no recursive minimax over a cyclic position graph.
function Rules.search(state,turn,difficulty,rng)
  return {state=copy_state(state),turn=turn,easy=type(difficulty)=="string" and difficulty:lower()=="easy",
    rng=rng or math.random,next=1,best=-math.huge,choice=nil,choices={}}
end
function Rules.step(search,budget)
  if search.finished then return true,search.choice end
  local player,enemy=search.turn,3-search.turn
  for _=1,math.min(64,budget or 32) do
    local at=order[search.next]
    if not at then
      if search.easy and #search.choices>0 then search.choice=search.choices[search.rng(#search.choices)] end
      search.finished=true
      return true,search.choice
    end
    search.next=search.next+1
    if search.state.board[at]==0 then
      local trial=copy_state(search.state)
      if Rules.move(trial,player,at) then
        local result=Rules.result(trial.board,trial.loop)
        if result==player then search.choice=at; search.finished=true; return true,at end
        if search.easy then
          search.choices[#search.choices+1]=at
        else
          local wins=0
          if result==nil then
            for i=1,9 do
              if trial.board[i]==0 then
                local reply=copy_state(trial)
                if Rules.move(reply,enemy,i) and Rules.result(reply.board,reply.loop)==enemy then wins=wins+1 end
              end
            end
          end
          local value=(result==0 and 0 or estimate(trial,player))-wins*100
          if value>search.best then search.best,search.choice=value,at end
        end
      end
    end
  end
  return false
end


local mode_names = {"CPU Normal","CPU Easy","Two players"}
local rule, mode, state, turn, cursor, phase, outcome, winning, ai, note, reveal, flash, flash_time
local function init()
  rule,mode,state,turn,cursor,phase = 1,1,Rules.new(true),1,5,"rule"
  outcome,winning,ai,note,reveal,flash,flash_time = nil,nil,nil,nil,0,nil,0
end
local function start()
  state,turn,cursor,phase = Rules.new(rule==1),1,5,"play"
  outcome,winning,ai,note,reveal,flash,flash_time = nil,nil,nil,nil,0,nil,0
end
local function move(at)
  local ok,removed = Rules.move(state,turn,at)
  if not ok then note="Occupied"; return end
  note,flash,flash_time = nil,removed,removed and 0.32 or 0
  -- Check only the final position: the previous oldest mark no longer
  -- contributes to a line, even if it would win with the new placement.
  outcome,winning = Rules.result(state.board,state.loop)
  if outcome~=nil then
    phase = winning and "reveal" or "done"
    return
  end
  turn = 3-turn
  if mode~=3 and turn==2 then
    ai = Rules.search(state,turn,mode==2 and "easy" or "normal")
  end
end
local function direction(k)
  if k=="left" or k=="up" or k=="h" or k=="k" then return -1 end
  if k=="right" or k=="down" or k=="l" or k=="j" then return 1 end
  return 0
end
local function key(k)
  local confirm = k=="enter" or k=="space"
  if phase=="rule" then
    if confirm then phase="mode"
    else rule=(rule-1+direction(k))%2+1 end
    return
  end
  if phase=="mode" then
    if confirm then start()
    elseif k=="b" then phase="rule"
    else mode=(mode-1+direction(k))%3+1 end
    return
  end
  if phase~="play" or ai then return end
  local x,y=(cursor-1)%3,(cursor-1)//3
  if k=="left" or k=="h" then x=math.max(0,x-1)
  elseif k=="right" or k=="l" then x=math.min(2,x+1)
  elseif k=="up" or k=="k" then y=math.max(0,y-1)
  elseif k=="down" or k=="j" then y=math.min(2,y+1)
  elseif confirm then move(cursor); return
  else return end
  cursor,note=y*3+x+1,nil
end
local function tick(dt)
  dt=dt or 1/30
  if flash then
    flash_time=math.max(0,flash_time-dt)
    if flash_time==0 then flash=nil end
  end
  if phase=="reveal" then
    reveal=reveal+dt
    if reveal>=0.60 then phase="done" end
    return
  end
  if not ai then return end
  local ready,at=Rules.step(ai,3)
  if ready then
    ai=nil
    if at then move(at) end
  end
end
local tiles = {
  X={glyph="X ",ink="cyan"}, O={glyph="O ",ink="amber"},
  x={glyph="x ",ink="muted"}, o={glyph="o ",ink="muted"}, ["."]={glyph=". ",ink="muted"},
  ["["]={glyph=" [",ink="paper"}, ["]"]={glyph="] ",ink="paper"},
  ["*"]={glyph="**",ink="green"}, ["~"]={glyph="~~",ink="violet"},
  ["|"]={glyph="||",ink="muted"}, ["-"]={glyph="--",ink="muted"}, ["+"]={glyph="++",ink="muted"},
}
local function label(text)
  local left=(11-#text)//2
  return string.rep(" ",left)..text..string.rep(" ",11-left-#text)
end
local function draw()
  local status
  local rows={"           ","           ","---+---+---","           ","---+---+---","           ","           "}
  local expiring = {}
  if phase=="rule" then
    status=rule==1 and "Rule: [Loop]/Classic | Enter" or "Rule: Loop/[Classic] | Enter"
    rows[1]=label(rule==1 and "LOOP" or "CLASSIC")
    rows[7]=label(rule==1 and "3 MAX EACH" or "FULL BOARD")
  elseif phase=="mode" then
    status="Mode: ["..mode_names[mode].."]/"..mode_names[mode%3+1].."/"..mode_names[(mode+1)%3+1].." | Enter/B"
    rows[1]=label("SELECT MODE")
    rows[7]=label(({"TACTICAL","CASUAL","LOCAL 2P"})[mode])
  else
    rows[1]=label(state.loop and "LOOP" or "CLASSIC")
    if phase=="play" then
      for p=1,2 do
        local oldest=Rules.oldest(state,p)
        if oldest then expiring[oldest]=true end
      end
      if next(expiring) then rows[7]=label("x/o: OLDEST") end
    end
    if outcome==0 then status="Draw! | R restart"
    elseif outcome~=nil then status=(outcome==1 and "X wins!" or "O wins!").." | R restart"
    elseif ai then status="CPU (O) thinking..."
    else
      status=(note and note.." | " or "")..(turn==1 and "X" or "O").." to move"
      if Rules.oldest(state,turn) then status=status.." | "..(turn==1 and "x" or "o").." fades" end
    end
  end
  local winners={}
  if winning then
    local count=phase=="reveal" and math.min(3,1+math.floor(reveal/0.13)) or 3
    for i=1,count do winners[winning[i]]=true end
  end
  for y=0,2 do
    local cells={}
    for x=1,3 do
      local at=y*3+x
      local v=state.board[at]
      local mark=v==1 and "X" or (v==2 and "O" or ".")
      if expiring[at] then mark=mark:lower() end
      cells[x]=winners[at] and "*"..mark.."*" or
        ((phase=="play" and not ai and at==cursor) and "["..mark.."]" or
        (flash==at and v==0 and "~"..mark.."~" or " "..mark.." "))
    end
    rows[2+y*2]=table.concat(cells,"|")
  end
  -- Keep the winning line fully visible (the game gates input on its own
  -- finished state, avoiding the host's central FINISHED overlay).
  return {rows=rows,status=status,finished=false}
end
return {
  api=1,id="tic-tac-toe",title="Tic-Tac-Toe",width=11,height=7,tiles=tiles,
  summary="Loop: keep three marks; the oldest fades on your next move. CPU or two players. Classic available.",
  controls="Arrows/HJKL: choose/move | Enter/Space: confirm/place | B: back in setup | Loop: 3 marks each; lowercase x/o is the next to fade | Place on an empty cell; line after removal wins | Classic: full-board draw | R: restart",
  init=init,key=key,tick=tick,draw=draw,_rules=Rules,
}
