local game = assert(dofile(arg[1] or "games/tic-tac-toe.lua"))
local rules = assert(game._rules)
local function equals(a,b) return table.concat(a, ",") == table.concat(b, ",") end
local function snapshot(s)
  return tostring(s.loop)..":"..table.concat(s.board)..":"..table.concat(s.queues[1],",")..":"..table.concat(s.queues[2],",")
end
local function copy(t) local r = {}; for k,v in pairs(t) do r[k]=v end; return r end
local function clone(s) return {loop=s.loop,board=copy(s.board),queues={copy(s.queues[1]),copy(s.queues[2])}} end
local function empty(loop) return {loop=loop,board={0,0,0,0,0,0,0,0,0},queues={{},{}}} end
-- Independent line oracle based on coordinates, and queue oracle using rebuilt board.
local function outcome(b,loop)
  for y=0,2 do for x=0,2 do
    local v=b[y*3+x+1]
    if v~=0 then for _,d in ipairs({{1,0},{0,1},{1,1},{-1,1}}) do
      local ex,ey=x+2*d[1],y+2*d[2]
      if ex>=0 and ex<3 and ey>=0 and ey<3 and b[(y+d[2])*3+x+d[1]+1]==v and b[ey*3+ex+1]==v then
        return v
      end
    end end
  end end
  if not loop then
    for i=1,9 do if b[i]==0 then return nil end end
    return 0
  end
end
local function oracle_move(s,p,at)
  if s.board[at]~=0 then return false,nil end
  local q,removed=s.queues[p]
  if s.loop and #q==3 then removed=q[1]; q={q[2],q[3]} end
  q[#q+1]=at; s.queues[p]=q
  for i=1,9 do s.board[i]=0 end
  for player=1,2 do for _,cell in ipairs(s.queues[player]) do s.board[cell]=player end end
  return true,removed
end
local function step(s,ref,p,at)
  local ok,removed=rules.move(s,p,at)
  local want,old=oracle_move(ref,p,at)
  assert(not not ok==want and removed==old, "move/removed mismatch")
  assert(snapshot(s)==snapshot(ref), "state mismatch: "..snapshot(s).." / "..snapshot(ref))
  assert(rules.result(s.board,s.loop)==outcome(ref.board,ref.loop),"result mismatch")
  for player=1,2 do
    local q=ref.queues[player]
    assert(rules.oldest(s,player)==(ref.loop and #q==3 and q[1] or nil),"oldest mismatch")
  end
  return ok,removed
end
local function play(loop,moves)
  local s,ref=rules.new(loop),empty(loop)
  assert(snapshot(s)==snapshot(ref),"new state")
  for i,at in ipairs(moves) do assert(step(s,ref,(i-1)%2+1,at)) end
  return s,ref
end
local triples={{1,2,3},{4,5,6},{7,8,9},{1,4,7},{2,5,8},{3,6,9},{1,5,9},{3,5,7}}
for _,loop in ipairs({false,true}) do
  for _,line in ipairs(triples) do for p=1,2 do
    local b=empty(loop).board; for _,i in ipairs(line) do b[i]=p end
    local w,c=rules.result(b,loop); assert(w==p and equals(c,line))
  end end
  assert(rules.result(empty(loop).board,loop)==nil)
end
assert(rules.result({1,2,1,1,2,2,2,1,1},false)==0)
assert(rules.result({1,2,1,1,2,2,2,1,1},true)==nil)
assert(rules.result({1,2,1,2,1,2,2,1,1},false)==1,"win takes precedence over full board")
local s,ref=play(true,{1,4,2,6,7,9})
assert(rules.oldest(s,1)==1 and rules.oldest(s,2)==4)
local before=snapshot(s); assert(not step(s,ref,1,1) and snapshot(s)==before,"cannot refresh oldest occupied cell")
assert(not step(s,ref,1,4) and snapshot(s)==before,"cannot steal opponent occupied cell")
local _,removed=step(s,ref,1,3)
assert(removed==1 and s.board[1]==0 and rules.result(s.board,true)==nil,"old square must vanish before win recognition")
assert(rules.oldest(s,1)==2 and rules.oldest(s,2)==4)
_,removed=step(s,ref,2,1); assert(removed==4 and s.board[1]==2 and s.board[4]==0)
_,removed=step(s,ref,1,4); assert(removed==2)
local c,cr=play(false,{1,4,2,6,7,9}); _,removed=step(c,cr,1,3)
assert(removed==nil and c.board[1]==1 and rules.result(c.board,false)==1)
local closed=snapshot(c)
assert(not rules.move(c,2,8) and snapshot(c)==closed,"terminal board rejects moves")
for _,bad in ipairs({0,10,1.5,"5",false}) do
  local clean=rules.new(true); local old=snapshot(clean)
  assert(not rules.move(clean,1,bad) and snapshot(clean)==old,"invalid cell mutated state")
end
print("PASS: all lines, classic draws, legal FIFO refresh and disappearing false win")

-- Exhaustive Classic board reachability oracle (ignoring queue order, which has
-- no gameplay effect in Classic), preserving the original 4520 live positions.
local visited,live,terminal={ },0,0
local function visit(a,b,p)
  local key=table.concat(b.board)
  if visited[key] then return end
  visited[key]=true
  local result=outcome(b.board,false)
  assert(rules.result(a.board,false)==result)
  if result~=nil then terminal=terminal+1; return end
  live=live+1
  for at=1,9 do if b.board[at]==0 then
    local nexta,nextb=clone(a),clone(b)
    assert(step(nexta,nextb,p,at)); visit(nexta,nextb,3-p)
  end end
end
visit(rules.new(false),empty(false),1)
assert(live==4520 and terminal==958, ("Classic oracle counts %d live/%d terminal"):format(live,terminal))
print("PASS: all 5478 reachable Classic boards agree with independent result/move oracle")

-- Seeded pseudo-random games independent of cartridge RNG; include rejected moves.
local seed=8473
local function rng(n) seed=(seed*48271)%2147483647; return seed%n+1 end
local longest,total,loop_wins=0,0,0
for _,loop in ipairs({false,true}) do for run=1,1500 do
  local a,b=rules.new(loop),empty(loop)
  for ply=1,200 do
    local p=(ply-1)%2+1
    assert(rules.result(a.board,loop)==nil)
    local free={}; for i=1,9 do if b.board[i]==0 then free[#free+1]=i end end
    assert(#free>0,"live board with no legal square")
    if ply>1 then
      local occupied={}; for i=1,9 do if b.board[i]~=0 then occupied[#occupied+1]=i end end
      if #occupied>0 then local old=snapshot(a); assert(not step(a,b,p,occupied[rng(#occupied)]) and snapshot(a)==old) end
    end
    assert(step(a,b,p,free[rng(#free)])); total=total+1
    if loop then longest=math.max(longest,ply) end
    local result=outcome(b.board,loop)
    if result~=nil then if loop then assert(result~=0); loop_wins=loop_wins+1 end; break end
  end
end end
assert(longest>20 and loop_wins>1000)
-- Explicit legal cycle (same board, queue order and side to move): never drawn.
local function cycle(s,turn,seen,path,limit)
  if limit==0 then return nil end
  local key=snapshot(s)..":"..turn
  if seen[key] then return seen[key],#path end
  seen[key]=#path
  for i=1,9 do if s.board[i]==0 then
    local n=clone(s); oracle_move(n,turn,i)
    if not outcome(n.board,true) then
      path[#path+1]=i; local a,b=cycle(n,3-turn,seen,path,limit-1)
      if a then return a,b end; path[#path]=nil
    end
  end end
  seen[key]=nil
end
local path={}; local a,b=cycle(empty(true),1,{},path,35)
assert(a and b>a,"reference failed to find a directed cycle")
s,ref=rules.new(true),empty(true)
for i=1,a do assert(step(s,ref,(i-1)%2+1,path[i])) end
local loop_state=snapshot(s)
for rep=1,100 do
  for i=a+1,b do assert(step(s,ref,(i-1)%2+1,path[i])); assert(rules.result(s.board,true)==nil) end
  assert(snapshot(s)==loop_state)
end
print(("PASS: %d seeded legal moves, longest random loop %d, repeated cycle %d moves x100"):format(total,longest,b-a))

local function choose(s,p,diff)
  local snap=snapshot(s)
  local search=rules.search(s,p,diff,rng)
  for _=1,512 do
    local ready,chosen=rules.step(search,160)
    assert(snapshot(s)==snap,"CPU search mutated live state")
    if ready then
      assert(chosen and s.board[chosen]==0,"AI chose illegal square")
      local second,again=rules.step(search,1)
      assert(second and again==chosen,"completed search must stay ready with same choice")
      return chosen
    end
  end
  error("CPU did not finish in bounded search")
end
local function possibilities(s,p)
  local win,safe={},{}
  for i=1,9 do if s.board[i]==0 then
    local n=clone(s); oracle_move(n,p,i)
    if outcome(n.board,n.loop)==p then win[i]=true; safe[i]=true
    else
      safe[i]=true
      for j=1,9 do if n.board[j]==0 then
        local nexts=clone(n); oracle_move(nexts,3-p,j)
        if outcome(nexts.board,nexts.loop)==3-p then safe[i]=nil; break end
      end end
    end
  end end
  return win,safe
end
local win_tests,block_tests,human_wins=0,0,0
for _,loop in ipairs({false,true}) do for run=1,260 do
  local a=rules.new(loop)
  for ply=1,loop and 30 or 9 do
    local p=(ply-1)%2+1
    if p==2 then
      local win,safe=possibilities(a,p)
      local normal=choose(a,p,"normal")
      local easy=choose(a,p,"easy")
      if next(win) then assert(win[normal] and win[easy],"missed immediate victory"); win_tests=win_tests+1
      elseif next(safe) then
        local unsafe=false; for i=1,9 do if a.board[i]==0 and not safe[i] then unsafe=true end end
        if unsafe then assert(safe[normal],"Normal missed a necessary immediate block"); block_tests=block_tests+1 end
      end
      assert(rules.move(a,p,run%2==0 and easy or normal))
    else
      local win=possibilities(a,p)
      local cell=next(win)
      if cell==nil then local free={}; for i=1,9 do if a.board[i]==0 then free[#free+1]=i end end; cell=free[rng(#free)] end
      assert(rules.move(a,p,cell))
    end
    local result=rules.result(a.board,loop)
    if result~=nil then if loop and result==1 and run%2==1 then human_wins=human_wins+1 end; break end
  end
end end
assert(win_tests>30 and block_tests>30,"insufficient tactical coverage")
assert(human_wins>0,"Loop Normal should not make victory impossible")
for _,fixture in ipairs({{loop=true,moves={1,9,7,2,1,3}},{loop=false,moves={1,8,7,4}}}) do
  local a=rules.new(fixture.loop)
  for _,at in ipairs(fixture.moves) do
    assert(rules.move(a,1,at),"scripted player winning move is illegal")
    if rules.result(a.board,a.loop)==1 then break end
    assert(rules.result(a.board,a.loop)==nil)
    assert(rules.move(a,2,choose(a,2,"normal")))
    assert(rules.result(a.board,a.loop)==nil,"CPU unexpectedly ended scripted game")
  end
  assert(rules.result(a.board,a.loop)==1,"scripted player must beat Normal")
end
print(("PASS: AI legality/snapshot, %d immediate wins, %d immediate blocks, %d Loop Normal human wins"):format(win_tests,block_tests,human_wins))

local function press(...)
  for _,key in ipairs({...}) do game.key(key) end
end
local function frame()
  local f=game.draw(); assert(#f.rows==7)
  for _,r in ipairs(f.rows) do assert(#r==11,"board geometry changed") end
  return f
end
-- Loop local UI, both oldest marks visible and occupied square rejects refresh.
game.init(); assert(frame().status:find("[Loop]",1,true))
press("enter","right","right"); assert(frame().status:find("[Two players]",1,true))
press("enter","k","h","enter","j","enter","k","l","enter","j","l","enter","j","h","h","enter","l","l","enter")
local f=frame(); local text=table.concat(f.rows)
assert(text:find("x",1,true) and text:find("o",1,true),"oldest marks missing")
press("k","k","h","h","enter"); assert(frame().status:find("X to move",1,true))
for _=1,160 do game.tick(0.033) end
assert(frame().status:find("X to move",1,true),"local mode must not run CPU")
-- Classic local victory animation, preserving original geometry and gate.
game.init(); press("right","enter","right","right","enter")
press("k","h","enter","j","enter","k","l","enter","j","enter","k","l","enter")
local first=frame(); assert(first.status:find("X wins!",1,true))
local _,sparks=table.concat(first.rows):gsub("%*", ""); assert(sparks==2)
game.tick(0.15); _,sparks=table.concat(frame().rows):gsub("%*", ""); assert(sparks==4)
game.tick(0.50); local final=frame(); _,sparks=table.concat(final.rows):gsub("%*", ""); assert(sparks==6)
press("j","enter"); game.tick(0.033); assert(equals(frame().rows,final.rows) and frame().status==final.status)
-- Both CPU modes and rule selections, measured under the v1 instruction cap.
local peak=0
for _,classic in ipairs({false,true}) do for _,easy in ipairs({false,true}) do
  game.init(); if classic then press("right") end; press("enter"); if easy then press("right") end; press("enter","enter")
  for _=1,512 do
    local used=0; debug.sethook(function() used=used+100 end,"",100); game.tick(0.033); debug.sethook()
    peak=math.max(peak,used)
    if not frame().status:find("thinking",1,true) then break end
  end
  assert(frame().status:find("X to move",1,true),"CPU did not return play")
end end
assert(peak>0 and peak<250000)
print("PASS: local Loop oldest/UI, Classic victory sweep, and CPU callback instruction peak ~"..peak)
