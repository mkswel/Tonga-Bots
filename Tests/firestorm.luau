math.randomseed(777)
local function noop() end
local function no() return false end
local function yes() return true end
local players, scans, snaps, logs = {}, 0, 0, {}
local pm = { GetPlayers=function() return players end }
local nav = { IsAvailable=yes, Snap=function(_, p) snaps += 1 return p end }
local world = { RaycastHits=no }
local env = setmetatable({ PlayerManager=pm, Game={IsOutsideCombatArea=no}, NavMesh=nav,
    RaycastManager=world }, {__index=getfenv()})
local round = setfenv(assert(loadstring(source, "FirestormRound")), env)()
local time, stage, remaining, announced, plane, progress = 0, 2, 200, 1, 0, 0
local function notice(msg) table.insert(logs, msg) end
function pm:ReadFirestorm()
    scans += 1
    return stage, 1, remaining, announced, 0, 0, 10000, 1000, 0, 2500,
        plane, -10000, 0, 10000, 0, -10000+20000*progress, 5000, 0
end
local function unit(id, team)
    local p = {id=id, onlineId=0, teamId=team, soldier={isAlive=true}}
    table.insert(players,p)
    return { player=p, ResetLife=noop, UpdateFall=noop, move={} }
end
local function start(bots)
    round.Reset(bots, notice)
    round.Warmup(true, bots, 0)
    round.Update(0, bots, {}, 0)
    assert(not round.Locked() and bots[1].dakar.state == (bots[1].player.soldier and "Hangar" or "Waiting"))
    round.Warmup(false, bots, 0)
    assert(round.Locked() and bots[1].dakar.state == "Waiting")
end
local a,b,c = unit(1,1),unit(2,1),unit(3,2)
local bots = {a,b,c}
start(bots)
assert(a.dakar.plan == b.dakar.plan and a.dakar.plan ~= c.dakar.plan)
assert(a.dakar.plan.fraction ~= c.dakar.plan.fraction)
a.player.soldier = nil
round.Observe(a, nil, nil, 12, {})
assert(a.dakar.state == "Waiting")
local v = {uniqueId=42, isValid=true, entryCount=6, controllableType="VEH_Airplane_ParaSpawn",
    GetPlayerInEntry=noop}
local fleet = {Planes=function() return {{entity=v}} end}
local leader = {onlineId=1, teamId=1, isSquadLeader=true, inVehicle=true, vehicle=v, soldier={isAlive=true}}
table.insert(players,leader)
local function seat(p)
    p.inVehicle, p.vehicle, p.soldier = true, v, {isAlive=true}
    return 0
end
function a.player:SpawnOnVehicle(vehicle)
    assert(vehicle == v)
    return seat(self)
end
function b.player:EnterVehicle(vehicle, seatId)
    assert(vehicle == v and seatId > 0)
    seat(self)
    return true
end
seat(c.player)
local jumps = {}
for _, bot in ipairs(bots) do
    function bot.player:ExitVehicle()
        if self.id == 3 then return false end
        jumps[self.id] = time
        self.inVehicle, self.vehicle = false, nil
        return true
    end
end
plane = 1
for i = 0, 300 do
    time = i/30
    progress = i/320
    if i == 240 then leader.inVehicle = false end
    round.Update(time, bots, fleet, 0)
    for _, bot in ipairs(bots) do
        local soldier = bot.player.soldier
        round.Observe(bot, soldier, soldier, time, { SelectKit=yes })
    end
end
assert(jumps[1] >= 8 and jumps[2] > jumps[1] and jumps[2] - jumps[1] <= 0.4)
assert(a.dakar.state == "FreeFall" and b.dakar.state == "FreeFall")
assert(c.dakar.state == "OnPlane" and c.dakar.tries <= 8)
for i = 1, 30 do round.Observe(c, c.player.soldier, c.player.soldier, 10+i, {}) end
assert(c.dakar.tries == 8)
print("PASS automatic seats, pilot exclusion, human leader, squad staggering, bounded refusals")

local function fall(t,y)
    round.Air(a,{trans=vector.create(0,y,0)},t,0.1,{Face=noop},0)
end
fall(11,50)
fall(11.3,46)
fall(11.6,45)
assert(a.dakar.state=="Parachuting")
world.RaycastHits=yes
for i=1,4 do fall(12+i*0.3,0) end
assert(a.dakar.state=="Alive")
round.Observe(a,nil,{isInteractiveManDown=true},14,{})
round.Observe(a,nil,{},50,{},true)
assert(a.dakar.state=="Downed")
round.Observe(a,{},nil,51,{})
assert(a.dakar.state=="Alive")
round.Observe(a,nil,nil,52,{})
round.Observe(a,nil,nil,54,{})
round.Observe(a,{},nil,56,{})
assert(a.dakar.state=="Eliminated")
print("PASS cleanup, canopy slowdown, landing, downed, revival and permanent elimination")

players = {}
bots = {}
for i=1,59 do
    local actor = unit(i, math.ceil(i/4))
    actor.player.soldier = nil
    table.insert(bots,actor)
end
start(bots)
local drops, seen, previous = 0, {}, -1
local spawner = {DropFromFlight=function(bot, path)
    assert(not seen[bot] and path.y == 500 and path.t > 0 and path.t < 1)
    assert(time - previous >= 0.079)
    drops += 1
    previous, seen[bot], bot.player.soldier = time, true, {}
    return true
end}
scans, logs = 0, {}
for i=0,900 do
    time = i/30
    progress = math.max(0.5, i/900)
    round.Update(time,bots,{},0)
    for _, bot in ipairs(bots) do
        round.Observe(bot,bot.player.soldier,bot.player.soldier,time,spawner)
    end
    if i < 450 then assert(drops==0, "no drop from a stationary route") end
    round.Report(time,bots,0.001)
end
assert(drops == 59 and scans <= 121 and #logs < 30)
print("PASS 59 unique drops, stale route rejection, measured aircraft, bounded world reads and logs")

plane, progress = 0, 0
local water = { IsDeep=no }
local feet = vector.create(-650,10,0)
for _, bot in ipairs(bots) do bot.dakar.state = "Alive" end
round.Update(31,bots,{},0)
assert(not round.Goal(bots[1],feet,31,water))
remaining = 10
round.Update(32,bots,{},0)
assert(round.Goal(bots[1],feet,32,water).x > feet.x)
announced, remaining = 0, 200
round.Update(33,bots,{},0)
assert(not round.Goal(bots[2],feet,33,water))
stage = 3
snaps = 0
for i=0,299 do
    time = 34+i/30
    round.Update(time,bots,{},1)
    for _,bot in ipairs(bots) do
        local goal = assert(round.Goal(bot,feet,time,water))
        assert(goal.x>feet.x and vector.magnitude(goal-feet) < 120)
    end
end
assert(snaps > 0 and snaps <= 151)
assert(not round.Goal(bots[2],vector.create(100,0,0),44,water))
nav.IsAvailable=no
assert(round.Goal(bots[3],feet,44,water).x>feet.x)
pm.ReadFirestorm=nil
round.Update(48,bots,{},1)
assert(not round.Goal(bots[1],feet,48,water))
round.Reset(bots,notice,true)
assert(not round.Locked() and not bots[1].dakar)
print("PASS 59 runners: stable/early/shrink, budget, missing mesh, stale zone, round reset",snaps)
