math.randomseed(777)
local function noop() end
local function no() return false end
local function yes() return true end
local players, scans, snaps, logs = {}, 0, 0, {}
local pm = { GetPlayers=function() return players end }
local nav = { IsAvailable=yes, Snap=function(_, p) snaps += 1 return p end }
nav.GetWaterSurface = noop
nav.GetLayerCount = function() return 2 end
local terrainRays = 0
local world = { RaycastHits=no, Raycast=function(_, at)
    terrainRays += 1
    return {position=vector.create(at.x, 10, at.z)}
end }
local env = setmetatable({ PlayerManager=pm, Game={IsOutsideCombatArea=no}, NavMesh=nav,
    RaycastManager=world, RayCastFlags=setmetatable({}, {__index=function() return 0 end}) }, {__index=getfenv()})
local index = setfenv(assert(loadstring(resources,"FirestormResources")),env)()
env.require = function(name) assert(name=="FirestormResources") return index end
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
    transform={}, GetPlayerInEntry=noop}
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
    v.transform.trans = vector.create(-1000+2000*progress,500,0)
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
for i=1,30 do
    v.transform.trans += vector.create(20,0,0)
    round.Observe(c, c.player.soldier, c.player.soldier, 10+i, {})
end
assert(c.dakar.tries == 8)
print("PASS automatic seats, pilot exclusion, human leader, squad staggering, bounded refusals")

local function fall(t,y)
    round.Air(a,{trans=vector.create(0,y,0)},t,0.1,{Face=noop},0)
end
fall(11,50)
fall(11.3,46)
assert(a.move.parachute and a.move.forward > 0)
fall(11.6,45)
assert(not a.move.parachute)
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
assert(drops == 59 and scans <= 121 and #logs < 30, tostring(drops) .. " drops, " .. #logs .. " records")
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
        local goal = round.Goal(bot,feet,time,water)
        assert(bot.dakar.rotating)
        if goal then
            bot.advanced = true
            assert(goal.x>feet.x and vector.magnitude(goal-feet) < 120)
        end
    end
end
assert(snaps > 0 and snaps <= 151)
for _,bot in ipairs(bots) do assert(bot.advanced, "no starvation") end
assert(not round.Goal(bots[2],vector.create(100,0,0),44,water))
nav.IsAvailable=no
round.Update(45,bots,{},1)
bots[3].dakar.rotating = false
assert(round.Goal(bots[3],feet,45,water).x>feet.x)
local readWorld=pm.ReadFirestorm
pm.ReadFirestorm=nil
round.Update(48,bots,{},1)
assert(not round.Goal(bots[1],feet,48,water))
pm.ReadFirestorm=readWorld
round.Reset(bots,notice,true)
assert(not round.Locked() and not bots[1].dakar)
print("PASS 59 runners: stable/early/shrink, budget, missing mesh, stale zone, round reset",snaps)

-- Four transports over sea, a short island, an excluded shore and continuous land.
-- No native path (the spawn flag alone is present). Use the manager's 6 Hz slots.
do
    nav.IsAvailable = yes
    local read = pm.ReadFirestorm
    function pm:ReadFirestorm()
        return 0,0,0,0,0,0,0,0,0,0,1,0,0,0,0,0,0,0
    end
    local function sea(p)
        return (p.x < -200 or p.x > -140 and p.x < 0 or p.x > 1650) and 20 or nil
    end
    nav.GetWaterSurface = function(_, p) return sea(p) end
    env.Game.IsOutsideCombatArea = function(_, p) return p.x < 60 end
    for _, hz in ipairs({30,60}) do
        players, bots, logs, terrainRays = {}, {}, {}, 0
        local aircraft, left, last, count = {}, {}, -1, 0
        for j=1,4 do
            aircraft[j] = {uniqueId=j, isValid=true, entryCount=18, controllableType="VEH_Airplane_ParaSpawn",
                transform={},GetPlayerInEntry=noop}
        end
        for i=1,59 do
            local actor = unit(i, math.ceil(i/2))
            local p = actor.player
            p.inVehicle, p.vehicle = true, aircraft[1+((p.teamId-1)%4)]
            function p:ExitVehicle()
                local at = self.vehicle.transform.trans
                assert(not left[i] and time-last >= 0.099, "burst or duplicate")
                assert(at.x >= 180 and at.x < 1540, "bad coast " .. at.x)
                assert(not sea(actor.dakar.landing) and actor.dakar.landing.x >= 60)
                left[i], self.inVehicle, last, count = time, false, time, count+1
                return true
            end
            table.insert(bots,actor)
        end
        start(bots)
        local stride = hz/6
        for tick=0,40*hz do
            time = tick/hz
            for j, planeEntity in ipairs(aircraft) do
                planeEntity.transform.trans = vector.create(math.max(0,time-5)*85 - 820 + j*10, 500, j*40)
            end
            round.Update(time,bots,{},1)
            for i,actor in ipairs(bots) do
                if (tick+i)%stride==0 then
                    round.Observe(actor,actor.player.soldier,actor.player.soldier,time,{})
                end
            end
            round.Report(time,bots,0.003)
        end
        assert(count == 59 and terrainRays <= 40*20, "count="..count..", rays="..terrainRays)
        local spread = 0
        for i=2,58,2 do spread = math.max(spread,math.abs(left[i]-left[i-1])) end
        assert(spread <= 0.35, "squad spread " .. spread)
        assert(table.concat(logs):find("Firestorm timings:") and table.concat(logs):find("mesh=1 layers=2"))
        print("PASS",hz,"Hz, four planes without a route, 59 land-directed exits, rays",terrainRays,"max pair delay",spread)
    end
    pm.ReadFirestorm, nav.GetWaterSurface, env.Game.IsOutsideCombatArea = read, noop, no
end

do
    players, logs = {}, {}
    stage, announced, plane, remaining = 3, 1, 0, 1
    local runner = unit(1,1)
    bots = {runner}
    start(bots)
    runner.dakar.state = "Alive"
    runner.nav = {failed=0}
    local function plan(t)
        round.Update(t,bots,{},0)
        return round.Goal(runner,feet,t,water)
    end
    local snap = nav.Snap
    nav.Snap = noop
    assert(not plan(1) and runner.dakar.rotating)
    nav.Snap = snap
    env.Game.IsOutsideCombatArea = yes
    assert(not plan(2))
    env.Game.IsOutsideCombatArea, water.IsDeep = no, yes
    assert(not plan(3))
    water.IsDeep = no
    local recovered = assert(plan(4))
    assert(recovered.x > feet.x and vector.magnitude(recovered-feet) <= 40)
    runner.nav.failed = 1
    local detour = assert(plan(4.5))
    assert(detour.x > feet.x and vector.magnitude(detour-recovered) > 10)
    local replan = assert(plan(7))
    assert(replan ~= detour)
    assert(not round.Goal(runner,vector.create(100,0,0),7,water))
    assert(not runner.dakar.rotating and not round.CanRoam(vector.create(100,0,0),feet,7))
    assert(round.CanRoam(vector.create(100,0,0),vector.create(120,0,0),7))
    round.Report(7,bots,0.001)
    assert(table.concat(logs):find("offMesh=1 area=1 wet=1 failedPath=1 stalled=1"))
    print("PASS failed mesh, bounds, water, path failure, no progress and in-circle roaming")
end

do
    -- All passengers are falling. A frame with 59 landing checks has one ray slot.
    players, bots, logs = {}, {}, {}
    for i=1,59 do table.insert(bots,unit(i,i)) end
    start(bots)
    for _, actor in ipairs(bots) do
        actor.dakar.state, actor.dakar.left, actor.dakar.checkAt = "FreeFall", 0, 0
        actor.dakar.inAir = true
    end
    local rays = 0
    world.RaycastHits = function() rays += 1 return true end
    for i=1,15 do
        local y = math.max(0,130-i*12)
        for _,actor in ipairs(bots) do
            round.Air(actor,{trans=vector.create(1,y,0)},i*0.3,0.1,{Face=noop},0)
            if i==3 or i==6 then assert(actor.move.parachute) end
            if i==10 then assert(not actor.move.parachute) end
        end
    end
    assert(rays > 0 and rays <= 6)
    for _,actor in ipairs(bots) do assert(actor.dakar.state=="Alive") end
    print("PASS 59 falling bots, one retry, shared landing ray limit and stable touch-down",rays)
end

do
    local function tf(x,z) return {trans=vector.create(x,10,z)} end
    local function identity(p) return p end
    local loot = {{transform=tf(34,0)}}
    local sets = {
        ServerCapturePointEntity={
            {transform=tf(60,-100),isEnabled=true,isCaptureEnabled=true,isLocked=true},
            {transform=tf(700,0),isEnabled=true,isCaptureEnabled=true}},
        ServerInteractionEntity={
            {transform=tf(150,40),isEnabled=false,data={Is=yes,FriendlyTextSid="OPEN_SAFE"}},
            {transform=tf(200,0),isEnabled=true,data={Is=yes,FriendlyTextSid="ID_DAKAR_SECURE_CRATE"}}},
        ServerDakarInteractionEntity={
            {transform=tf(15,390), data={Is=yes,InteractionStringId="SUPPLY_DROP"}}},
        ServerLootGroupEntity={{transform=tf(80,0)}},
        ServerLootItemEntity=loot,
    }
    local visits = 0
    env.EntityManager = {GetIterator=function(_,kind)
        local i=0
        return {Next=function()
            visits += 1
            i += 1
            return sets[kind][i]
        end}
    end}
    env.CapturePointEntity, env.InteractionEntity = identity, identity
    env.GameInteractionEntityData, env.DakarInteractionEntityData = identity, identity
    local lead, mate = unit(1,1), unit(2,1)
    bots = {lead,mate}
    start(bots)
    local pos = tf(0,0).trans
    stage, announced, plane, remaining = 2,1,0,100
    for _,actor in ipairs(bots) do
        actor.dakar.state = "FreeFall"
        actor.dakar.left,actor.dakar.checkAt = 0,0
        for i=1,4 do round.Air(actor,tf(0,0),2+i*0.3,0.1,{Face=noop},0) end
    end
    for i=1,5 do round.Update(4+i*0.2,bots,{},0) end
    local active,special,errors = index.Count(5)
    assert(active==5 and special==3 and errors==0)
    assert(not round.Goal(lead,pos,5,water))
    local goal = assert(round.Search(lead,pos,5,water))
    assert(lead.dakar.seeking and lead.dakar.site.at.x==200 and goal.x>90)
    assert(round.Search(mate,pos,5.1,water) and mate.dakar.site == lead.dakar.site)
    assert(round.Search(lead,tf(198,0).trans,5.5,water))
    assert(lead.dakar.site.at.x==80 and lead.dakar.site.rank==2)
    local previous = lead.dakar.search
    round.Update(10,bots,{},0)
    assert(round.Search(lead,tf(198,0).trans,10,water)~=previous)
    stage = 3
    round.Update(11,bots,{},0)
    assert(round.Goal(lead,feet,11,water) and not lead.dakar.seeking and not lead.dakar.site)
    assert(not round.Search(lead,feet,11,water))
    assert(index.Count(100)==0)
    print("PASS shared resource scan, disabled sites, special priority, squad travel, arrival cooldown, detour, shrink override")
    index.Reset()
    for i=1,800 do loot[i]={transform=tf(100+60*(i%40),100+60*math.floor(i/40))} end
    visits = 0
    for tick=0,300 do
        local before = visits
        index.Update(tick/30,1)
        assert(visits-before<=12)
    end
    assert(visits<=12*63 and index.Count(10)<=192)
    print("PASS scan and memory limits at full pressure",visits,index.Count(10))
    env.EntityManager = nil
    start(bots)
    lead.dakar.state = "Alive"
    local first = assert(round.Search(lead,pos,1,water))
    assert(not lead.dakar.seeking and vector.magnitude(first-pos)>60)
    assert(round.Search(lead,pos,2,water)==first)
    assert(round.Search(lead,pos,6,water)~=first)
    print("PASS no resource positions, sustained exploration, reroute when blocked")
end

do
    local high = unit(1,1)
    start({high})
    high.dakar.state,high.dakar.left,high.dakar.checkAt,high.dakar.floor = "FreeFall",0,0,30
    local function descend(t,y)
        round.Air(high,{trans=vector.create(80,y,80)},t,0.1,{Face=noop},0)
        return high.move.parachute
    end
    assert(not descend(0.4,500) and not descend(0.7,490))
    assert(not descend(1.1,475) and descend(4,220))
    assert(not descend(4.3,219))
    assert(high.dakar.state=="Parachuting")
    for i=1,5 do
        world.RaycastHits=no
        descend(5+i*0.3,200)
    end
    assert(high.dakar.state=="Parachuting")
    print("PASS high exit waits for clearance threshold, suspended soldier does not start ground AI")
end
