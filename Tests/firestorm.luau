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
env.SoldierWeaponUnlockAsset=function(value) return value end
env.LootItemInteractionData=function(value) return {InteractionDuration=value.InteractionDuration} end
env.InteractionData=function(value)
    return {DistanceToInteract=value.DistanceToInteract,UseWithinRadius=value.UseWithinRadius,
        MaxLookAtAngle=value.MaxLookAtAngle}
end
local interactionEntityReads=0
local function runtimeInteractionEntity(entity)
    interactionEntityReads+=1
    return entity.interactionEntity
end
env.InteractionEntity=runtimeInteractionEntity
local index = setfenv(assert(loadstring(resources,"FirestormResources")),env)()
local round, field, firestorm
local testDoors = {}
local windowCandidate
local testWindows = {Across=function()
    if not windowCandidate then return nil end
    return windowCandidate.wall,windowCandidate.dx,windowCandidate.dz,windowCandidate.key,windowCandidate.info
end}
local testSteering = {Face=noop,LookAround=noop}
local testWater = {IsDeep=no,Depth=function() return 0 end}
local testSquadLead = {}
local testPerception = {HealthFraction=function(health,maximum) return maximum>0 and health/maximum or 0 end,
    EyeHeight=function(pose) return pose==2 and 0.3 or pose==1 and 1.0 or 1.6 end}
env.require = function(name)
    if name=="FirestormResources" then return index end
    if name=="FirestormRound" then return round end
    if name=="Movement/Doors" then return testDoors end
    if name=="Movement/Windows" then return testWindows end
    if name=="Movement/Steering" then return testSteering end
    if name=="Movement/Water" then return testWater end
    if name=="Objectives/SquadLead" then return testSquadLead end
    if name=="Combat/Perception" then return testPerception end
    if name=="../Clock" then return {now=0} end
    if name=="../Log" then return {Info=noop,Limited=noop} end
    if name=="../Stats" then return {Add=noop} end
    error("unexpected Firestorm test dependency "..name)
end
round = setfenv(assert(loadstring(source,"FirestormRound")),env)()
firestorm = setfenv(assert(loadstring(firestormSource,"Firestorm")),env)()
testDoors = setfenv(assert(loadstring(doorsSource,"FirestormDoors")),env)()
field = setfenv(assert(loadstring(fieldSource,"FirestormField")),env)()

do
    env.Game.GetGameMode = function() return "DakarSquad0" end
    players = {}
    firestorm.Reset()
    firestorm.SetWarmup(true)
    assert(not firestorm.CanDeploy(0,5,false),
        "normal Firestorm warmup must still wait for a live human soldier")
    assert(not firestorm.CanDeploy(0,5,true),
        "Bot hangar anchor keeps the same startup delay")
    assert(firestorm.CanDeploy(1.5,5,true),
        "an existing Bot roster must be able to start hangar deployment when pre-round is disabled")
    firestorm.Reset()
    firestorm.SetWarmup(true)
    assert(not firestorm.CanDeploy(0,0,true),
        "an empty Bot roster must not create a hangar anchor")
    players = {{onlineId=42,soldier={isAlive=true}}}
    assert(not firestorm.CanDeploy(0,0,false),
        "a human anchor keeps the startup delay")
    assert(firestorm.CanDeploy(1.5,0,false),
        "a live human soldier remains a valid hangar anchor")
    firestorm.SetWarmup(false)
    assert(firestorm.CanDeploy(0,0,false),"outside warmup deployment is unrestricted")
    print("PASS Firestorm hangar uses a policy-gated Bot anchor without changing the human auto-fill gate")
end

do
    local feet = vector.create(0,0,0)
    local point = vector.create(0,0,4)
    local bot = {steer={viewYaw=0,viewPitch=math.atan2(-1.45,4)}}
    assert(field.PickupAimAligned(bot,feet,point),"3D pickup aim should accept the centered item")
    bot.steer.viewYaw = math.rad(1.1)
    assert(not field.PickupAimAligned(bot,feet,point),"horizontal error beyond 1 degree must block interaction")
    bot.steer.viewYaw = 0
    bot.steer.viewPitch += math.rad(1.1)
    assert(not field.PickupAimAligned(bot,feet,point),"vertical error beyond 1 degree must block interaction")
    local raised = vector.create(0,1,4)
    bot.steer.viewPitch = math.atan2(-0.45,4)
    assert(field.PickupAimAligned(bot,feet,raised),"raised items must use their own 3D aim point")
    local right = vector.create(4,0,0)
    bot.steer.viewYaw,bot.steer.viewPitch = -math.pi/2,math.atan2(-1.45,4)
    assert(field.PickupAimAligned(bot,feet,right),"pickup yaw sign must match the game's view convention")
    bot.steer.viewPitch = math.atan2(-0.85,4)
    assert(field.PickupAimAligned(bot,feet,right,1.0),"crouched eye height")
    bot.steer.viewPitch = math.atan2(-0.15,4)
    assert(field.PickupAimAligned(bot,feet,right,0.3),"prone eye height")
    assert(field.FleeProbability(1,false,8)<0.02 and field.FleeProbability(0.1,false,8)>0.20
        and field.FleeProbability(0.02,false,8)>0.85,"escape chance should rise sharply only near critical health")
    assert(field.WantsResourceSearch(false,0,0.9) and field.WantsResourceSearch(true,8,0.8)
        and not field.WantsResourceSearch(false,0,0.4) and not field.WantsResourceSearch(true,80,0.9),
        "healthy bots with insufficient equipment should prioritize resource navigation")
    local seeker = {dakar={armed=false,inv={health=0.9,rounds=0,firearms=0},cool={},fieldAt=0},
        combat={attackerTimer=0,lastSeenTimer=0},order={kind="objective"},player={id=101,teamId=1},action={},move={}}
    index.Reset()
    assert(field.Decide(seeker,{}, {trans=feet},{},nil,1,0.1,{})=="order",
        "healthy unarmed bots should leave movement for the Firestorm resource route")
    local armed = {dakar={armed=true,inv={health=1.0,rounds=60,firearms=1,wanted=0,plate=1,medicine=2},cool={},fieldAt=0,armorAt=10,healAt=10},
        combat={attackerTimer=0,lastSeenTimer=0},order={kind="objective"},player={id=102,teamId=1},action={}}
    local gun = {weaponsComponent={currentWeaponSlot=0}}
    local enemy = {id=9,position=vector.create(20,0,0)}
    assert(field.Decide(armed,gun,{trans=feet},{},enemy,1,0.1,{})==nil,
        "an equipped bot must hand a visible enemy to the combat controller before resource search")
    armed.combat.firestormSearchTarget = enemy
    local how,point = field.Decide(armed,gun,{trans=feet},{},nil,1,0.1,{})
    assert(how=="navigate" and point==enemy.position,
        "a clear Firestorm search result should produce a bounded pursuit goal")
    print("PASS centered 3D pickup aim, low healthy escape odds, critical-health retreat and resource priority")
end

do
    local entries = {
        {uniqueId=1,transform={trans=vector.create(14,0,0),forward=vector.create(1,0,0)}},
        {uniqueId=2,transform={trans=vector.create(9,0,0),forward=vector.create(1,0,0)}},
    }
    env.BarrierEntity = function(entity) return entity end
    env.EntityManager = {GetIterator=function(_,kind)
        assert(kind=="ServerAnimatedBarrierEntity")
        local i=0
        return {Next=function() i+=1 return entries[i] end}
    end}
    testDoors.Reset()
    testDoors.Update(0)
    local target,from = vector.create(12,0,0),vector.create(0,0,0)
    assert(testDoors.NearestInfo(target,12).x==14,"legacy door lookup should remain nearest-to-target")
    local crossing = testDoors.NearestInfo(target,12,from)
    assert(crossing and crossing.x==9,"loot approach selected door x="..tostring(crossing and crossing.x))
    local barrier=entries[2]
    barrier.edges={{id=1,destination=1},{id=2,destination=2}}
    barrier.isValid,barrier.state=true,0
    barrier.FollowEdge=function(self,id) self.state=id return id end
    local actor={name="test",dakar={},player={}}
    assert(testDoors.OpenAhead(actor,vector.create(7,0,0),1,0))
    assert(actor.dakar.doorOpens==1,"count the confirmed barrier transition")
    assert(not testDoors.OpenAhead(actor,vector.create(7,0,0),1,0) and actor.dakar.doorOpens==1)
    entries = {
        {uniqueId=3,transform={trans=vector.create(19,0,5),forward=vector.create(1,0,0)}},
        {uniqueId=4,transform={trans=vector.create(10,0,0),forward=vector.create(1,0,0)}},
    }
    testDoors.Update(10)
    local throughShortRoute = testDoors.NearestInfo(vector.create(20,0,0),12,vector.create(0,0,0))
    assert(throughShortRoute and throughShortRoute.x==10,
        "door choice should minimize the complete bot-door-loot route and favor doors near its corridor")
    print("PASS indoor loot routing prefers a door on the bot-to-item crossing")
end

do
    local feet,target = vector.create(0,0,0),vector.create(8,0,0)
    windowCandidate = {wall=vector.create(3,0,0),dx=1,dz=0,key="window-test",info={}}
    local route = {}
    assert(field.UpdateWindowRoute(route,feet,target,1) and route.windowEntry,
        "a recognized window between the bot and loot should start an entry route")
    assert(field.UpdateWindowRoute(route,vector.create(4,0,0),target,2) and route.windowCrossed and not route.windowEntry,
        "crossing the selected window should keep the item as the navigation goal")
    local failed = {}
    assert(field.UpdateWindowRoute(failed,feet,target,3),"a selected window should remain active while being attempted")
    assert(not field.UpdateWindowRoute(failed,feet,target,14) and failed.windowFailed,
        "a window that cannot be crossed should time out and allow the door route")
    windowCandidate = nil
    print("PASS Firestorm resource routes try recognized windows and fall back after a bounded attempt")
end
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
assert(a.dakar.plan.slot ~= c.dakar.plan.slot)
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
for i = 0, 2700 do
    time = i/30
    progress = i/3000
    v.transform.trans = vector.create(-1000+2000*progress,500,0)
    if i == 240 then leader.inVehicle = false end
    if time < 20 then assert(not next(jumps)) end
    round.Update(time, bots, fleet, 0)
    for _, bot in ipairs(bots) do
        local soldier = bot.player.soldier
        round.Observe(bot, soldier, soldier, time, { SelectKit=yes })
    end
end
assert(jumps[1] >= 20 and jumps[1]<=50 and jumps[2] > jumps[1] and jumps[2] - jumps[1] <= 0.4)
assert(a.dakar.state == "FreeFall" and b.dakar.state == "FreeFall")
assert(c.dakar.state == "OnPlane" and c.dakar.tries <= 8)
for i=1,30 do
    v.transform.trans += vector.create(20,0,0)
    round.Observe(c, c.player.soldier, c.player.soldier, 90+i, {})
end
assert(c.dakar.tries == 8)
print("PASS automatic seats, pilot exclusion, human leader, squad staggering, bounded refusals")

local function fall(t,y)
    round.Air(a,{trans=vector.create(0,y,0)},t,0.1,{Face=noop},0)
end
local leftAt = a.dakar.left
a.dakar.landing,a.dakar.aimed,a.dakar.knownCircle,a.dakar.nextAirTarget = nil,nil,nil,nil
local waterOnly = {IsDeep=yes,Depth=function() return 5 end}
round.Air(a,{trans=vector.create(0,500,0)},leftAt+0.5,0.1,{Face=noop},0,waterOnly)
assert(a.dakar.landing==nil,"a rejected water destination must not become the fallback glide point")
fall(leftAt+1,500)
local delay = a.dakar.chuteDelay
assert(delay >= 8 and delay <= 18 and delay ~= b.dakar.chuteDelay)
fall(leftAt+delay-0.3,70)
assert(not a.move.parachute and not a.dakar.pressed)
fall(leftAt+delay+0.01,60)
assert(a.move.parachute and a.move.forward > 0)
fall(leftAt+delay+0.31,59)
assert(not a.move.parachute)
assert(a.dakar.state=="Parachuting")
world.RaycastHits=yes
for i=1,4 do fall(leftAt+delay+1+i*0.3,0) end
assert(a.dakar.state=="Alive")
round.Observe(a,nil,{isInteractiveManDown=true},49,{})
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
local intervals = {}
for i=1,59,4 do
    local plan = bots[i].dakar.plan
    assert(plan.due >= plan.earliest and plan.due < plan.earliest+28.8*plan.order/59)
    table.insert(intervals,plan)
end
table.sort(intervals,function(a,b) return a.slot<b.slot end)
local quota = 0
for _,plan in ipairs(intervals) do
    assert(math.abs(plan.earliest-20-28.8*quota/59)<0.0001)
    quota += plan.order
end
assert(quota==59)
local drops, seen, previous = 0, {}, -1
local spawner = {DropFromFlight=function(bot, path, landing)
    assert(not seen[bot] and path.y == 500 and path.t > 0 and path.t < 1)
    assert(landing and type(landing.y) == "number", "drop fallback must receive a validated ground point")
    assert(time >= 20 and time <= 50 and time - previous >= 0.079)
    drops += 1
    previous, seen[bot], bot.player.soldier = time, true, {}
    return true
end}
scans, logs = 0, {}
for i=0,3600 do
    time = i/30
    progress = math.max(0.1, i/3600)
    round.Update(time,bots,{},0)
    for _, bot in ipairs(bots) do
        round.Observe(bot,bot.player.soldier,bot.player.soldier,time,spawner)
    end
    if time < 20 then assert(drops==0, "no drop before deployment + 20 s") end
    round.Report(time,bots,0.001)
end
assert(drops == 59 and scans <= 481 and #logs <= 6*15+6, tostring(drops) .. " drops, " .. #logs .. " records")
print("PASS 59 unique drops, stale route rejection, measured aircraft, bounded world reads and logs")

start(bots)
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
                assert(time >= 20 and time <= 50)
                assert(at.x >= 120 and at.x < 1540, "bad coast " .. at.x)
                assert(not sea(actor.dakar.landing) and actor.dakar.landing.x >= 60)
                left[i], self.inVehicle, last, count = time, false, time, count+1
                return true
            end
            table.insert(bots,actor)
        end
        start(bots)
        local stride = hz/6
        for tick=0,100*hz do
            time = tick/hz
            for j, planeEntity in ipairs(aircraft) do
                planeEntity.transform.trans = vector.create(math.max(0,time-5)*27 - 695 + j*10, 500, j*40)
            end
            round.Update(time,bots,{},1)
            for i,actor in ipairs(bots) do
                if (tick+i)%stride==0 then
                    round.Observe(actor,actor.player.soldier,actor.player.soldier,time,{})
                end
            end
            round.Report(time,bots,0.003)
        end
        assert(count == 59 and terrainRays <= 100*20, "count="..count..", rays="..terrainRays)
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
    assert(plan(4.5)==recovered, 'one failure should not cancel local steering')
    local detour = assert(plan(5.6))
    assert(detour.x > feet.x and vector.magnitude(detour-recovered) > 10)
    local replan = assert(plan(10.7))
    assert(replan ~= detour)
    assert(not round.Goal(runner,vector.create(100,0,0),10.7,water))
    assert(not runner.dakar.rotating and not round.CanRoam(vector.create(100,0,0),feet,7))
    assert(round.CanRoam(vector.create(100,0,0),vector.create(120,0,0),7))
    round.Report(10.7,bots,0.001)
    assert(table.concat(logs):find("offMesh=1 area=1 wet=1 failedPath=1 stalled=2"))
    print("PASS failed mesh, bounds, water, path failure, no progress and in-circle roaming")
end

do
    -- All passengers are falling. A frame with 59 landing checks has one ray slot.
    players, bots, logs = {}, {}, {}
    for i=1,59 do table.insert(bots,unit(i,i)) end
    start(bots)
    for _, actor in ipairs(bots) do
        actor.dakar.state, actor.dakar.left, actor.dakar.checkAt = "FreeFall", 0, 0
        actor.dakar.inAir, actor.dakar.chuteDelay = true, 15
    end
    local rays = 0
    world.RaycastHits = function() rays += 1 return true end
    for i=1,15 do
        local y = math.max(0,130-i*12)
        for _,actor in ipairs(bots) do
            round.Air(actor,{trans=vector.create(1,y,0)},14.25+i*0.31,0.1,{Face=noop},0)
            if i<3 then assert(not actor.move.parachute) end
            if i==3 or i==6 then assert(actor.move.parachute) end
            if i==10 then assert(not actor.move.parachute) end
        end
    end
    assert(rays > 0 and rays <= 6)
    for _,actor in ipairs(bots) do assert(actor.dakar.state=="Alive") end
    print("PASS 59 falling bots, one retry, shared landing ray limit and stable touch-down",rays)
end

do
    -- Four bots are standing on a ridge far above their selected valley.
    -- Each frame grants one ray. Other bots must keep their previous hits.
    local ridge={unit(80,1),unit(81,2),unit(82,3),unit(83,4)}
    local originalRay,originalHits=world.Raycast,world.RaycastHits
    start(ridge)
    local probes=0
    world.RaycastHits=function() probes+=1 return false end
    world.Raycast=function(_,p)
        probes+=1
        return {position=vector.create(p.x,120,p.z)}
    end
    for _,actor in ipairs(ridge) do
        local state=actor.dakar
        state.state,state.inAir,state.left,state.checkAt="Parachuting",true,0,0
        state.aimed,state.knownCircle,state.floor,state.landing=true,true,10,vector.create(90,10,0)
    end
    for tick=1,22 do
        local before=probes
        for _,actor in ipairs(ridge) do
            round.Air(actor,{trans=vector.create(90,120,0)},70+tick*0.25,0.1,testSteering,0)
        end
        assert(probes-before<=1,"landing checks exceeded the global ray budget")
    end
    for _,actor in ipairs(ridge) do assert(actor.dakar.state=="Alive" and not actor.dakar.inAir) end
    local high=ridge[1]
    high.dakar.state,high.dakar.inAir,high.dakar.contact="FreeFall",true,0
    high.dakar.aimed,high.dakar.landing=true,vector.create(100,10,0)
    for tick=1,12 do
        round.Air(high,{trans=vector.create(90,400,0)},200+tick*0.25,0.1,testSteering,0)
    end
    assert(high.dakar.state=="FreeFall","elapsed time cannot land a suspended bot")
    high.player.soldier.isSwimming=true
    for tick=1,4 do
        round.Air(high,{trans=vector.create(90,1,0)},210+tick*0.25,0.1,testSteering,0)
    end
    assert(high.dakar.state=="Alive" and not high.dakar.inAir,"release swimmers to shoreline navigation")
    world.Raycast,world.RaycastHits=originalRay,originalHits
    print("PASS shared landing probes on a ridge, suspended soldier and native swimming")
    local manager=env.EntityManager
    local records={{data={instanceGuid="Guid{E6DDA141-DF49-B03A-1B24-26056FE4BA95}"}},
        {data={instanceGuid="5fb33f98-e1d7-45b0-a7f0-b9e2f25d0590"}},{data={}}}
    env.EntityManager={GetIterator=function(_,kind)
        assert(kind=="ServerSoldierEntity")
        local i=0
        return {Next=function() i+=1 return records[i] end}
    end}
    high.dakarLoadout={native=true,overrides=0,explicitBody=true}
    ridge[2].dakarLoadout={native=true,overrides=0,teamBody=true}
    ridge[3].dakarLoadout={native=true,overrides=0}
    round.Report(215,ridge,0.001)
    assert(table.concat(logs):find("explicit=1 team=1 spawner=1 dakarBodies=1 standardBodies=1 unknownBodies=1"))
    env.EntityManager=manager
    print("PASS separate requested blueprint and observed soldier entity counts")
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
        ServerLootItemEntity=loot,ServerArmorVestLootItemEntity={},
    }
    local visits = 0
    env.EntityManager = {GetIterator=function(_,kind)
        local i=0
        return {Next=function()
            visits += 1
            i += 1
            return (sets[kind] or {})[i]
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
    assert(active==5 and special==3 and errors==0,string.format("sites=%d special=%d errors=%d",active,special,errors))
    lead.dakar.state,lead.dakar.aimed,lead.dakar.knownCircle = "FreeFall",nil,nil
    lead.dakar.landing,lead.dakar.airResource,lead.dakar.airResourceAt = nil,nil,0
    round.Air(lead,{trans=vector.create(0,500,0)},5.4,0.1,{Face=noop},0,testWater)
    assert(lead.dakar.airResource and lead.dakar.landing.x==200,
        "an eligible known Firestorm resource should become the dry glide destination")
    local oldSurface=nav.GetWaterSurface
    nav.GetWaterSurface=function(_,at) return at.x==200 and 17 or nil end
    lead.dakar.aimed,lead.dakar.landing=nil,nil
    round.Air(lead,{trans=vector.create(0,495,0)},5.5,0.1,testSteering,0,testWater)
    assert(not lead.dakar.airResource and (not lead.dakar.landing or lead.dakar.landing.x~=200))
    nav.GetWaterSurface=oldSurface
    print("PASS resource marker over submerged terrain is rejected on actual ground height")
    lead.dakar.state = "Alive"
    assert(not round.Goal(lead,pos,5,water))
    local goal = assert(round.Search(lead,pos,5,water))
    assert(lead.dakar.seeking and lead.dakar.site.at.x==200 and goal.x>90)
    assert(round.Search(mate,pos,5.1,water) and mate.dakar.site == lead.dakar.site)
    assert(round.Search(lead,tf(198,0).trans,5.5,water))
    assert(lead.dakar.site.at.x==80 and lead.dakar.site.rank==2)
    local paused={player={id=9,teamId=4},dakar={heading=0,plan={dx=1,dz=0,recent={}},
        search=vector.create(60,0,0),searchAt=100,checkedAt=0,leftToGoal=100,routeActive=false}}
    assert(round.Search(paused,pos,10,water)==paused.dakar.search)
    assert(paused.dakar.checkedAt==10 and paused.dakar.leftToGoal==60,
        "a route paused for another action should rebase before stall detection")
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
    index.Reset()
    local oldPoints=sets.ServerCapturePointEntity
    sets.ServerCapturePointEntity={}
    for i=1,220 do
        sets.ServerCapturePointEntity[i]={uniqueId=i,transform=tf(i+25,0),isEnabled=true,
            isCaptureEnabled=true,isControlled=false,isLocked=false,playersInside={}}
    end
    table.clear(loot)
    loot[1]={transform=tf(70,0),data={Is=no,LootType=0}}
    loot[2]={transform=tf(72,0),data={Is=no,LootType=4}}
    for tick=0,85 do index.Update(tick*0.1,0) end
    local n,high,errors,guns,ammo=index.Count(8.5)
    assert(n<=192 and high>100 and guns==1 and ammo==1 and errors==0)
    local seeker={plan={},inv={firearms=0}}
    assert(index.Pick(seeker,pos,8.6,yes,testWater).need=="gun")
    seeker.inv.firearms=1
    assert(index.Pick(seeker,pos,8.7,yes,testWater).need=="ammo")
    seeker.armed=true
    assert(index.Pick(seeker,pos,8.8,yes,testWater).rank==3)
    sets.ServerCapturePointEntity=oldPoints
    print("PASS stockpile of special sites preserves gun and ammo navigation, then restores special priority")
    -- Dozens of precise loot positions share the same strategic square.
    -- Unique reservations must survive contention without a per-bot scan.
    index.Reset()
    table.clear(loot)
    for i=1,100 do
        loot[i]={transform=tf(2+i%10,2+math.floor(i/10)),data={Is=no,LootType=0}}
    end
    for tick=0,40 do index.Update(tick*0.1,0) end
    local taken = {}
    for i=1,59 do
        local state = {}
        local selected = index.Nearby(state,pos,4,function() return 0 end,yes)
        assert(selected, "loot selection failed at "..i)
        assert(selected.kind=="weapon" and not taken[selected.id],
            string.format("selection kind=%s id=%s duplicate=%s",tostring(selected.kind),tostring(selected.id),tostring(taken[selected.id])))
        taken[selected.id] = selected
    end
    table.clear(loot)
    for tick=41,110 do index.Update(tick*0.1,0) end
    for _,item in pairs(taken) do assert(not index.Available(item,11)) end
    index.Reset()
    table.clear(loot)
    env.InteractionEntity=runtimeInteractionEntity
    local visualAsset={Name="test weapon visual",Is=function(_,name) return name=="SoldierWeaponUnlockAsset" end}
    loot[1]={transform=tf(4,2),data={Is=no,LootType=0,VisualUnlockAsset=visualAsset}}
    loot[2]={transform=tf(10,2),data={Is=no,LootType=4,WeaponClassForAmmo="Assault",
        AmmoType="Rifle",AmmoPickupAmount=30},interactionEntity={data={DistanceToInteract=2.4,
            MaxLookAtAngle=0.75,InteractionDuration=0.9}}}
    loot[3]={transform=tf(14,2),data={Is=no,LootType=0},interactionEntity={data={UseWithinRadius=2.1,
        MaxLookAtAngle=0.8,InteractionDuration=0.7}}}
    for tick=0,40 do index.Update(tick*0.1,0) end
    local waterCalls=0
    local gatherer={}
    local dry={IsDeep=function(point) waterCalls+=1 return point.x<6 end}
    local dryItem=index.Nearby(gatherer,vector.create(0,10,0),4,function() return 0 end,yes,dry)
    assert(dryItem and dryItem.at.x==10 and dryItem.kind=="ammo")
    assert(dryItem.weaponClassForAmmo=="Assault" and dryItem.ammoType=="Rifle" and dryItem.ammoAmount==30)
    local radiusItem=index.Nearby(gatherer,vector.create(14,10,0),4,function(_,kind) return kind=="weapon" and 0 or nil end,yes,{IsDeep=function() return false end})
    assert(radiusItem and radiusItem.distanceToInteract==2.1,
        "UseWithinRadius should be accepted when DistanceToInteract is absent")
    assert(dryItem.distanceToInteract==2.4 and dryItem.maxLookAtAngle==0.75
        and dryItem.interactionDuration==0.9 and dryItem.hold==0.9,
        string.format("interaction metadata was %s/%s/%s/%s, wrappers=%d", tostring(dryItem.distanceToInteract),
            tostring(dryItem.maxLookAtAngle), tostring(dryItem.interactionDuration), tostring(dryItem.hold), interactionEntityReads))
    assert(interactionEntityReads>0,"loot interaction data should be read from its runtime interaction entity")
    assert(index.Metrics().visualAssets>0 and index.Metrics().weaponAssets>0
        and index.Metrics().ammoClasses>0 and index.Metrics().ammoTypes>0
        and index.Metrics().interactionDistances>0 and index.Metrics().interactionAngles>0
        and index.Metrics().interactionDurations>0)
    local firstWaterCalls=waterCalls
    assert(index.Nearby(gatherer,vector.create(0,10,0),5,function() return 0 end,yes,dry).at.x==10)
    assert(waterCalls==firstWaterCalls,"deep-water classification should be cached across nearby scans")
    env.InteractionEntity=identity
    print("PASS nearby loot rejects cached deep-water positions before approach")
    local clients,served = {},{}
    for i=1,59 do clients[i]={} end
    local servedCount=0
    for tick=1,180 do
        local n = 0
        for _,s in ipairs(clients) do
            if not served[s] and round.LocalSlot(s,tick/30) then
                n+=1
                served[s] = true
                servedCount+=1
            end
        end
        assert(n<=1)
    end
    assert(servedCount==59)
    print("PASS 59 independent claims, stale pickup removal and bounded short path requests")
    index.Reset()
    sets.ServerInteractionEntity={
        {transform=tf(2,0),isEnabled=true,data={Is=yes,FriendlyTextSid="ID_PICKUP_WEAPON"}},
        {transform=tf(3,0),isEnabled=false,data={Is=yes,FriendlyTextSid="ID_PICKUP_AMMO"}},
        {transform=tf(4,0),isEnabled=true,data={Is=yes,EnemyTextSid="ID_SWAP_PICKUP_WEAPON"}}}
    sets.ServerDakarInteractionEntity={
        {transform=tf(5,0),data={Is=yes,InteractionStringId="DAKAR_PICKUP_AMMO"}},
        {transform=tf(6,0),isEnabled=false,data={Is=yes,InteractionStringId="DAKAR_PICKUP_WEAPON"}}}
    loot[1]={transform=tf(7,0),data={Is=no,LootType="LootPickupType_Sidearm",OverrideInteractionDuration=1.25}}
    loot[2]={transform=tf(8,0),data={Is=no,LootType=0,SuppressPickupOnInteract=true}}
    loot[3]={data={Is=no,LootType=0}}
    loot[4]={transform=tf(9,0),data={Is=function(_,k) return k=="ArmorVestLootItemEntityData" end}}
    for tick=0,12 do index.Update(tick*0.1,0) end
    local m=index.Metrics()
    assert(m.hints==2 and m.suppressed==1 and m.unplaced==1)
    assert(m.gunReads==2 and m.ammoReads==1 and m.details==4)
    local function nearest() return index.Nearby({},pos,2,function() return 0 end,yes) end
    assert(nearest().kind=="weapon" and nearest().kind=="ammo")
    local pistol=nearest()
    assert(pistol.kind=="sidearm" and pistol.hold==1.25 and nearest().kind=="vest" and not nearest())
    print("PASS explicit pickup hints, disabled/swap/suppressed filters, hold duration, invalid positions")
    index.Reset()
    sets.ServerInteractionEntity = {
        {uniqueId=77,transform=tf(12,0),isEnabled=true,data={Is=yes,
            InputAction=1573615674,UseWithinRadius=4.0,UseWithinAngle=360.0}},
    }
    sets.ServerDakarInteractionEntity,sets.ServerLootGroupEntity = {},{}
    sets.ServerLootItemEntity,sets.ServerArmorVestLootItemEntity = {},{}
    for tick=0,8 do index.Update(tick*0.1,0) end
    local loose = index.Nearby({},pos,2,function(_,kind) return kind=="unknown" and 0 or nil end,yes)
    assert(loose and loose.kind=="unknown" and loose.distanceToInteract==4.0,
        "no-prompt interaction entities must expose an unknown pickup anchor")
    assert(index.Metrics().interactionEntities>0,
        "no-prompt interaction entities must be counted")
    index.Disable(loose,2,1.75)
    assert(not index.Available(loose,2), "consumed interaction anchors must be disabled immediately")
    print("PASS no-prompt loose interaction anchors and immediate duplicate suppression")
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
    high.dakar.chuteDelay = 15
    local function descend(t,y)
        round.Air(high,{trans=vector.create(80,y,80)},t,0.1,{Face=noop},0)
        return high.move.parachute
    end
    assert(not descend(0.4,500) and not descend(0.7,490))
    assert(not descend(1.1,475) and not descend(4,420) and not descend(5,360))
    assert(not descend(14.7,240) and not high.dakar.pressed)
    assert(descend(15,220) and high.dakar.pressed == 15)
    assert(not descend(15.3,219))
    assert(high.dakar.state=="Parachuting")
    high.dakar.state,high.dakar.pressed,high.dakar.pressUntil="FreeFall",nil,nil
    assert(not descend(58,170) and not high.dakar.pressed,"no delayed parachute on a later fall")
    for i=1,5 do
        world.RaycastHits=no
        descend(16+i*0.3,200)
    end
    assert(high.dakar.state=="Parachuting")
    print("PASS 15-second canopy gate, suspended soldier does not start ground AI")
end

do
    local pilot=unit(1,1)
    local read=pm.ReadFirestorm
    function pm:ReadFirestorm()
        return 0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0
    end
    start({pilot})
    local s=pilot.dakar
    s.state,s.left,s.checkAt="FreeFall",0,0
    s.inland,s.angle=vector.create(1,0,0),0.5
    round.Air(pilot,{trans=vector.create(620,500,0)},1,0.1,{Face=noop},0)
    assert(s.landing.x>620 and s.landing.z>0)
    pm.ReadFirestorm=read
    stage,plane=2,0
    round.Update(2,{pilot},{},0)
    round.Air(pilot,{trans=vector.create(620,460,0)},2,0.1,{Face=noop},0)
    assert(s.knownCircle and s.landing.x<620 and math.abs(s.landing.z)>1)
    print("PASS randomized inland descent switches to inward sector on delayed circle publication")
end

do
    local pilot=unit(97,1)
    local oldSurface=nav.GetWaterSurface
    nav.GetWaterSurface=function(_,p) return p.x>=120 and p.x<230 and 20 or nil end
    start({pilot})
    local s=pilot.dakar
    s.state,s.left,s.checkAt,s.y,s.at="Parachuting",0,0,55,0
    s.aimed,s.knownCircle,s.floor,s.landing=true,true,10,vector.create(250,10,0)
    s.glideFeet,s.glideTime=vector.create(91,55,0),0
    local fwd=vector.create(1,0,0)
    round.Air(pilot,{trans=vector.create(111,50,0),forward=fwd},1,0.1,testSteering,0,testWater)
    assert(s.landing.x==111 and s.landing.y==10 and pilot.move.forward==0,"brake before projected water")
    round.Air(pilot,{trans=vector.create(125,45,0),forward=fwd},2,0.1,testSteering,0,testWater)
    assert(s.landing.x==111 and pilot.move.forward==0,"turn before applying throttle back to shore")
    round.Air(pilot,{trans=vector.create(125,44,0),forward=-fwd},2.1,0.1,testSteering,0,testWater)
    assert(pilot.move.forward>0 and not pilot.move.parachute)
    print("PASS low canopy corrects a projected channel crossing and steers back after overshoot")
    nav.GetWaterSurface=oldSurface
    local team={}
    for i=1,59 do team[i]=unit(i,i) end
    start(team)
    for _,actor in ipairs(team) do
        local a=actor.dakar
        a.state,a.left,a.checkAt,a.y,a.at="Parachuting",0,0,95,0
        a.aimed,a.knownCircle,a.floor,a.landing=true,true,10,vector.create(140,10,0)
    end
    local before=terrainRays
    for tick=1,240 do
        local t=1+tick/30
        local was=terrainRays
        for _,actor in ipairs(team) do
            round.Air(actor,{trans=vector.create(100,95-5*t,0)},t,0.033,testSteering,0,testWater)
        end
        assert(terrainRays-was<=2,"glide checks must be shared across all falling bots")
    end
    for _,actor in ipairs(team) do assert(actor.dakar.glideFeet,"FIFO glide queue starved a seat") end
    assert(terrainRays-before<=240 and terrainRays-before>=59)
    print("PASS bounded 59-bot descent checks without starvation",terrainRays-before)
end

-- Deployment starts late in an existing server session. Neither the
-- absolute server clock nor late seat changes may shift the jump window.
do
    players, logs = {}, {}
    local lead, late, auto = unit(1,1), unit(2,2), unit(3,3)
    bots = {lead,late,auto}
    local origin = 650
    round.Reset(bots,notice)
    round.Warmup(true,bots,10)
    round.Warmup(false,bots,origin)
    local aircraft = {uniqueId=88,isValid=true,controllableType="VEH_Airplane_ParaSpawn",transform={}}
    local fleet = {Planes=function() return {} end}
    local calls = {}
    for _,actor in ipairs(bots) do
        local p = actor.player
        p.inVehicle,p.vehicle = true,aircraft
        function p:ExitVehicle()
            table.insert(calls,time-origin)
            return false
        end
    end
    lead.dakar.plan.leaderLeft = origin+1
    plane,stage = 1,0
    for i=0,1300 do
        local dt=i/10
        time, progress = origin+dt,dt/160
        aircraft.transform.trans = vector.create(dt*15,500,0)
        round.Update(time,bots,fleet,0)
        if i==100 then auto.player.inVehicle=false end
        if i==470 then late.dakar.plan.leaderLeft=time end
        if i<470 then late.dakar.plan.leaderAboard=true end
        for _,actor in ipairs(bots) do round.Observe(actor,actor.player.soldier,nil,time,{}) end
        if i==199 then assert(#calls==0 and auto.dakar.left==origin+10) end
        round.Report(time,bots,0.001)
    end
    assert(#calls>8 and late.dakar.tries>0 and late.dakar.tries<=8,table.concat(calls,",").." late="..late.dakar.tries)
    assert(calls[1]>=20 and calls[#calls]<=50)
    assert(auto.dakar.state=="FreeFall" and table.concat(logs):find("native=1"))
    plane = 0
    print("PASS nonzero round clock, native exit, leader, retry and 50 s cutoff",calls[1],calls[#calls])
end

-- A server can acknowledge ExitVehicle one sample before it publishes the
-- replacement soldier. That gap must use the bounded flight fallback instead
-- of counting the bot as an airborne elimination.
do
    players, logs = {}, {}
    local bot = unit(401,1)
    round.Reset({bot},notice)
    round.Warmup(true,{bot},0)
    round.Warmup(false,{bot},0)
    plane,stage,progress = 1,2,0.5
    round.Update(21,{bot},{},0)
    bot.dakar.state,bot.dakar.exitRequested = "OnPlane",20
    bot.player.inVehicle,bot.player.vehicle,bot.player.soldier = false,nil,nil
    local drops = 0
    local spawner = {DropFromFlight=function(actor,route)
        drops += 1
        actor.player.soldier = {isAlive=true}
        return true
    end}
    round.Observe(bot,nil,nil,21,spawner)
    assert(drops==1 and bot.dakar.state=="FreeFall" and bot.dakar.inAir,
        string.format("fallback drops=%d state=%s inAir=%s",drops,tostring(bot.dakar.state),tostring(bot.dakar.inAir)))
    local point=vector.create(50,120,50)
    bot.dakar.groundSpawn=point
    bot.dakar.landing=vector.create(200,0,500)
    for i=1,5 do
        round.Air(bot,{trans=point},23+i*0.3,0.1,{Face=noop},0)
        assert(bot.move.forward==0 and not bot.move.parachute,"ground replacement must not glide toward another site")
    end
    assert(bot.dakar.state=="Alive" and not bot.dakar.groundSpawn)
    print("PASS delayed soldier publication uses a flight drop fallback")
    plane = 0
end

-- Test actual sequential goals as all runners cross the edge. Positions
-- advance at 5 m/s toward each accepted goal, with no engine physics.
do
    local read = pm.ReadFirestorm
    function pm:ReadFirestorm()
        return 3,1,150,1,0,0,12500,0,0,7500,0,0,0,0,0,0,0,0
    end
    players, bots, logs = {}, {}, {}
    for i=1,59 do
        local runner = unit(i,math.ceil(i/2))
        runner.nav = {failed=0}
        runner.feet = vector.create(i==1 and 745 or 770,10,i-30)
        runner.closest = math.huge
        table.insert(bots,runner)
    end
    start(bots)
    for _,actor in ipairs(bots) do actor.dakar.state="Alive" end
    local function radius(p) return math.sqrt(p.x*p.x+p.z*p.z) end
    local maxWait, explored, longest = 0, 0, ""
    for tick=0,2100 do
        local t = tick/30
        round.Update(t,bots,{},1)
        for _,actor in ipairs(bots) do
            local old = actor.feet
            if tick==150 then actor.nav.failed+=1 end
            local goal = round.Goal(actor,old,t,water)
            if not actor.dakar.rotating then
                assert(radius(old) <= 631 or actor.explored,"abandoned on the rim")
                if not actor.explored then
                    actor.explored, actor.handoff = true,old
                    explored+=1
                end
                goal=round.Search(actor,old,t,water)
            end
            if goal then
                actor.wait = 0
                local dir = goal-old
                actor.feet=old+dir*(math.min(1,5/30/vector.magnitude(dir)))
                if actor.handoff and vector.magnitude(actor.feet-actor.handoff)>20 then actor.movedOn=true end
            elseif radius(old)<750 then
                actor.wait=(actor.wait or 0)+1
                if actor.wait>maxWait then
                    longest = actor.player.id.."/"..t.."/"..tostring(actor.dakar.rotating).."/"..radius(old)
                    maxWait=actor.wait
                end
            end
            actor.closest=math.min(actor.closest,radius(actor.feet))
        end
    end
    assert(explored==59 and maxWait<30,"explored="..explored.." max wait="..maxWait.." at "..longest)
    for _,actor in ipairs(bots) do assert(actor.closest <= 630 and actor.movedOn) end
    print("PASS 59 runners cross 750 m ring, reach at least 120 m inside and keep moving, max wait seconds",maxWait/30)
    pm.ReadFirestorm=read
end

do
    local runner=unit(1,1)
    bots={runner}
    start(bots)
    runner.dakar.state="Alive"
    stage,announced,remaining=2,1,190
    local at=vector.create(345,10,0)
    local bank={IsDeep=function(p) return p.x<340 end}
    local target
    for i=1,12 do
        local t=i*0.5
        round.Update(t,bots,{},0)
        target=round.Goal(runner,at,t,bank)
        if target then break end
    end
    assert(target and not bank.IsDeep(target) and target.x<at.x and round.CanRoam(at,vector.create(200,0,0),6))
    assert(math.abs(target.z)>16 and runner.dakar.rotating and runner.dakar.alongShore)
    local paused=runner.dakar.goal
    round.Update(6,bots,{},0)
    assert(round.Goal(runner,at,6,bank)==paused)
    print("PASS stable-phase edge recovery and dry sideways step around deep water")
end

do
    local opened,checks=0,0
    local host=setmetatable({require=function(name)
        if name=="Doors" then return {OpenAhead=function() opened+=1 return true end} end
        if name=="../Clock" then return {now=1} end
        return {}
    end}, {__index=env})
    local steering=setfenv(assert(loadstring(steeringSource,"Steering")),host)()
    local b={dakar={precise=true,door=vector.create(2,0,0)},action={interact=true},
        move={forward=0,strafe=0},steer={doorTimer=0,viewYaw=-1.2,viewPitch=-0.9},nav={goal=vector.create(1,0,0)}}
    local tf={trans=vector.create(0,0,0),forward=vector.create(0,0,1),right=vector.create(1,0,0)}
    steering.DoorStep(b,tf,0.1)
    assert(opened==0 and b.steer.viewYaw==-1.2 and b.steer.viewPitch==-0.9)
    b.dakar.precise,b.dakar.door,b.action.interact=false,nil,false
    steering.DoorStep(b,tf,0.1)
    assert(opened==0,"a stale nearby navigation goal must not open a door or level pickup aim")
    b.dakar.door=vector.create(2,0,0)
    steering.DoorStep(b,tf,0.1)
    assert(opened==1,"an active selected door must open even when throttle is zero")
    print("PASS actual DoorStep protects exact pickup view and retries a selected stationary door")
end

do
    local function typed(kind,values)
        values.Is=function(_,name) return name==kind end
        return values
    end
    local boxData=typed("DakarInteractionEntityData",{Enabled=true,IsAvailable=true,
        HoldInteractionTime=0,InteractionUsageConstraints={UseWithinRadius=2,UseWithinAngle=75}})
    local box={uniqueId=900,transform={trans=vector.create(101,0.75,0)},data=boxData}
    local gun={uniqueId=901,transform={trans=vector.create(102,0,0)},
        data=typed("LootItemEntityData",{LootType=0,OverrideInteractionDuration=false,
            InteractionDuration=0.7,InteractionRadius=2.5})}
    local loose={}
    env.ResourceManager={SearchForDataContainer=function(_,name)
        return {Objects=name:find("SecureCrate",1,true) and {boxData} or {}}
    end}
    env.DakarInteractionEntityData=function(data) return data end
    env.EntityManager={GetIterator=function(_,kind)
        local set=kind=="ServerDakarInteractionEntity" and {box} or kind=="ServerLootItemEntity" and loose or {}
        local i=0
        return {Next=function() i+=1 return set[i] end}
    end}
    index.Reset()
    for tick=0,12 do index.Update(tick*0.1,0) end
    local selected=assert(index.Nearby({},vector.create(100,0,0),1.3,function() return 0 end,yes))
    assert(selected.kind=="container" and selected.hold==nil and selected.distanceToInteract==2
        and selected.maxLookAtAngle==75 and selected.aimAt==box.transform.trans,
        "empty-SID stock crate must use its prefab data and interaction transform")
    assert(not index.ContainerOpened(selected,1,2),"elapsed input must never count as an opened crate")
    box.isEnabled=false
    for tick=13,78 do index.Update(tick*0.1,0) end
    assert(not index.ContainerOpened(selected,1,7.8),"disabled interaction without loot is not proof")
    loose[1]=gun
    for tick=79,145 do index.Update(tick*0.1,0) end
    assert(index.ContainerOpened(selected,1,14.5),"disabled crate with new nearby loot confirms opening")
    local pickup=assert(index.Nearby({},vector.create(101,0,0),14.5,function(_,kind) return kind=="weapon" and 0 end,yes))
    assert(pickup.hold==0.7 and pickup.distanceToInteract==2.5,"boolean override is not a duration and inherited interaction radius must be read")
    -- This crate keeps its prompt when the gun drops. Exercise the real
    -- controller with a simulated delayed inventory and measured body yaw.
    local actor=unit(11,1)
    start({actor})
    local s=actor.dakar
    s.state="Alive"
    actor.combat,actor.steer,actor.order={attackerTimer=0,lastSeenTimer=0},{},{kind="roam"}
    local forward=vector.create(1,0,0)
    local tf={trans=vector.create(100,0,0),forward=forward}
    local function part(name,n)
        return {data={Is=no,Name=name},primaryAmmo=n,secondaryAmmo=0}
    end
    local parts={part("NoPrimaryWeapon",0),part("NoSecondaryWeapon",0)}
    parts[11],parts[12]=part("SquadLeaderRadio",20),part("HealingItem",1)
    local soldier={health=100,maxHealth=100,pose=0,weaponsComponent={weapons=parts,currentWeaponSlot=7}}
    env.EntryInputActionEnum={EIAInteract=5}
    env.SoldierWeaponData=function(data) return data end
    local down=false
    actor.player.GetInputLevels=function() return {[5]=down and 1 or 0} end
    testPerception.IsSightBlocked=no
    box.isEnabled,box.isValid,boxData.HoldInteractionTime=true,true,0.8
    boxData.Transform={trans=vector.create(101,0.75,0)}
    table.clear(loose)
    local function step(t)
        index.Update(t,0)
        actor.action,actor.move={interact=false},{forward=0,strafe=0}
        field.Prepare(actor,soldier,t)
        field.Decide(actor,soldier,tf,{},nil,t,0.1,{})
        if actor.action.interact and not down then field.Pressed(actor) end
        down=actor.action.interact
    end
    for i=1,16 do step(i/10) end
    local m=index.Metrics()
    assert(s.inv.medicine==11 and s.inv.rounds==0 and s.inv.placeholders==2 and not s.armed)
    assert(down and s.item==s.drop.box and m.presses==1 and m.confirmed==0)
    local at=vector.create(103.5,0,0)
    gun.isValid,gun.hasAmmo=true,false
    gun.transform={trans=at,forward=forward,up=vector.create(0,1,0),right=vector.create(0,0,1)}
    gun.data.InteractionRadius=4
    gun.data.InteractionUsageConstraints={UseWithinRadius=4,UseWithinAngle=75}
    gun.data.UsePointLocal=vector.create(0,0.09,0)
    loose[1]=gun
    for i=17,35 do
        step(i/10)
        if m.handoffs==1 then break end
    end
    assert(not down and m.handoffs==1 and m.containerGains==0 and m.confirmed==0,
        "a live crate must release onto fresh loot without claiming a successful opening")
    assert(s.item.kind=="weapon" and s.item.distanceToInteract==4 and s.item.aimAt==at+gun.data.UsePointLocal)
    step(3.6)
    assert(actor.move.forward>0 and not down,"walk inside the four-metre radius")
    tf.trans,tf.forward=vector.create(102,0,0),-forward
    for i=37,40 do step(i/10) end
    assert(not down and m.presses==1,"commanded yaw cannot certify a backwards body")
    tf.forward=forward
    testPerception.IsSightBlocked=yes
    for i=41,44 do step(i/10) end
    assert(not down and m.looseBlocked>0,"solid walls must prevent use")
    testPerception.IsSightBlocked=function(_,to) return to.y<0.6 end
    for i=45,51 do step(i/10) end
    assert(down and m.loosePresses==1 and m.gunTries==1 and m.looseSeen==1 and m.confirmed==0)
    assert(m.gunLoose==1 and m.gunMelee==1 and m.gunBlank==1 and m.aimNoHand==1)
    assert(math.abs(actor.steer.viewPitch-math.atan2(0.09-1.6,1.5))<0.001,"aim at local point on ground")
    parts[12]=part("HealingItem",3)
    parts[1]=part("NoPrimaryWeapon",0)
    step(5.2)
    assert(m.confirmed==0 and m.slotChanges==0 and not s.armed,"new wrappers and medical stock cannot grant guns")
    gun.isValid=false
    step(5.4)
    assert(not s.item and s.pending and not down,"keep only the pending confirmation after despawn")
    parts[2]=part("EmptySidearm",0)
    parts[2].data.Is=function(_,key)
        if key=="HealingItemData" then error("optional host type unavailable") end
        return key=="SoldierWeaponData"
    end
    parts[2].data.WeaponFiring={PrimaryFire={Shot={ProjectileData=typed("BulletEntityData",{})}}}
    step(5.8)
    assert(m.gunGains==1 and m.slotChanges==1 and s.inv.firearms==1 and not s.armed)
    assert(m.gunPaired==1 and m.gunUnverified==0,"native disappearance must accompany a confirmed weapon")
    testPerception.IsSightBlocked=no
    loose[1]={uniqueId=902,isValid=true,transform={trans=at},data=typed("LootItemEntityData",
        {LootType=4,HasAutomaticAmmoPickup=true,InteractionRadius=2.5})}
    index.ExpectDrops(5.8)
    for i=59,90 do
        step(i/10)
        if s.auto then break end
    end
    assert(s.auto and not down and actor.move.forward>0)
    local last=s.auto.untilAt-0.75
    loose[1].isValid=false
    step(last+0.21)
    parts[2].secondaryAmmo=12
    step(last+0.72)
    assert(s.armed and s.inv.rounds==12 and m.autoGains==1 and m.ammoGains==1 and m.confirmed==2)
    assert(m.presses==2 and m.levelSeen==2 and m.lootErrors==0)
    field.Cancel(actor,last+1)
    assert(not s.drop and not s.auto and not s.pending)
    print("PASS live crate release, independent alignment, occlusion, empty sidearm and late automatic ammo")
    index.Reset()
    box.isEnabled=false
    local unlock={Name="stock",Is=yes}
    local function rifle(id,x)
        return {uniqueId=id,isValid=true,transform={trans=vector.create(x,0,0)},
            data=typed("LootItemEntityData",{LootType=0,Weapons={{UnlockWeaponAndSlot={Weapon=unlock}}}})}
    end
    do
        local wc=soldier.weaponsComponent
        soldier.ApplyCustomization=function() error("no fallback weapons during a pickup") end
        local function request(movement,prepareRelease)
            table.clear(parts)
            wc.currentWeaponSlot,wc.currentWeapon=7,part("Melee",1)
            wc.currentWeapon.GetShootSpace=function()
                local eye=tf.trans+vector.create(0,1.6,0)
                return eye,vector.normalize(loose[1].transform.trans-eye)
            end
            actor.dakar=nil
            start({actor})
            s=actor.dakar
            s.state,down="Alive",false
            m=index.Metrics()
            loose[1]=rifle(905,103.5)
            actor.sentLevels={[5]=1}
            for i=1,20 do step(i/10) end
            assert(m.presses==0 and not down and not s.armed,"release an old interaction before tapping")
            actor.sentLevels[5]=0
            if movement then
                local item=assert(s.item)
                item.checkAt=3
                if movement=="soldier" then
                    tf.trans=vector.create(102.25,0,0)
                elseif movement=="drop" then
                    loose[1].transform.trans=vector.create(103.25,0,0)
                else
                    loose[1].isValid=false
                end
                local function decide(t)
                    actor.action,actor.move={interact=false},{forward=0,strafe=0}
                    field.Prepare(actor,soldier,t)
                    field.Decide(actor,soldier,tf,{},nil,t,0.1,{})
                    return actor.action.interact
                end
                assert(not decide(2.1) and not s.pending and m.presses==0)
                if movement=="soldier" then assert(m.settleResets==1) end
                if movement=="drop" then assert(m.movedBeforeUse==1) end
                if movement=="removed" then
                    assert(not s.item and not item.owner)
                else
                    assert(not decide(2.2) and decide(2.4))
                    assert(math.abs(actor.steer.viewPitch-math.atan2(-1.6,1.25))<0.001)
                end
                tf.trans=vector.create(102,0,0)
                return
            end
            step(2.1)
            assert(down and m.presses==1 and m.taps==1 and m.gunNoSlots==1)
            step(2.2)
            assert(m.aimRead==1 and m.aimInCone==1 and m.aimCentered==1)
            if prepareRelease then prepareRelease(s.pending.item) end
            step(2.4)
            assert(not down and m.presses==1 and m.confirmed==0 and not next(parts))
            return s.pending.item
        end
        request("soldier")
        request("drop")
        request("removed")
        print("PASS settle after deceleration, re-aim at rolling loot and cancel a vanished target before use")
        for _,state in ipairs({"gunStillThere","gunMissing","gunUntracked"}) do
            local item=request()
            if state=="gunMissing" then loose[1].isValid=false end
            if state=="gunUntracked" then loose[1].isEnabled=false end
            field.Prepare(actor,soldier,3.6)
            assert(m[state]==1 and m.gunNoChange==1 and not s.pending and not item.consumed)
            assert(m.gunPaired==0 and m.gunGains==0 and not s.armed and not next(parts))
        end
        print("PASS instant native press, release, timeout and unavailable or missing pickup without grants")
        request()
        tf.trans=vector.create(101,0,0)
        step(3.6)
        tf.trans=vector.create(102.4,0,0)
        step(3.7)
        assert(actor.wantCrouch and not down)
        soldier.pose=1
        step(3.9)
        step(4.1)
        assert(not down and m.presses==1,"wait for fresh aim after the posture change")
        step(4.3)
        assert(down and m.crouchUses==1 and m.presses==2 and m.taps==1)
        assert(math.abs(actor.steer.viewPitch-math.atan2(-1,1.1))<0.001)
        soldier.pose,tf.trans=0,vector.create(102,0,0)
        print("PASS one closer crouched retry with updated eye height")
        do
            request()
            step(2.6)
            assert(m.legacy==1 and m.submitted==0 and not s.armed)
            print("PASS input-only host never reports a server transfer")
            local calls=0
            pm.ReadFirestormLoot=function(_,source)
                assert(source==loose[1])
                return source.nativeState or 1
            end
            pm.TryFirestormPickup=function(_,actorBody,source)
                assert(actorBody==soldier and source==loose[1] and source.isValid)
                assert(s.pending.pressed and s.pending.item.owner==s and not actor.action.interact)
                calls+=1
                return 1
            end
            local item=request()
            step(2.6)
            assert(m.submitted==1 and m.gunSubmitted==1 and m.gunGains==0 and m.confirmed==0 and calls==1)
            assert(not index.Nearby({},tf.trans,2.6,function() return 0 end,yes),"second bot saw reserved gun")
            loose[1].isValid=false
            step(2.9)
            assert(s.pending and not s.item and not s.armed)
            parts[1]={data=typed("SoldierWeaponData",{WeaponClass=17}),primaryAmmo=0,secondaryAmmo=0}
            step(3.5)
            assert(m.gunPaired==1 and m.gunGains==1 and item.consumed and not s.armed and s.inv.firearms==1)
            assert(index.Need(s)=="ammo" and not s.pending and not s.item and calls==1)
            print("PASS exact server item, one dispatch, reservation, late empty weapon, removal and ammo priority")
            request()
            step(2.6)
            assert(calls==2 and s.pending.submitted)
            field.Cancel(actor,2.61)
            assert(not s.pending and not s.item and s.receipt and not s.pickupHeld)
            loose[1].isValid=false
            parts[1]=part("Rifle",12)
            field.Prepare(actor,soldier,2.9)
            assert(m.gunPaired==1 and s.armed and calls==2 and not s.receipt and not s.pending)
            print("PASS urgent movement releases the target and only collects the outstanding receipt")
            calls=0
            request(nil,function() loose[1].isValid=false end)
            step(2.7)
            assert(calls==0 and m.submitted==0 and not s.item and not s.armed)
            request(nil,function() loose[1].nativeState=-8 end)
            step(2.7)
            assert(calls==0 and m.spent>0 and not s.item and not s.armed)
            request(nil,function(item) item.owner={} end)
            step(2.7)
            assert(calls==0 and not s.item)
            print("PASS intervening human pickup, empty model and ownership change cancel pending native use")
            request(nil,function() tf.trans=vector.create(102.15,0,0) end)
            step(2.7)
            assert(m.shifted==1 and calls==0)
            tf.trans=vector.create(102,0,0)
            request(nil,function() actor.player.inVehicle=true end)
            step(2.7)
            assert(m.notOnFoot==1 and calls==0)
            actor.player.inVehicle=false
            request(nil,function() wc.weapons=nil end)
            step(2.7)
            assert(m.inventoryChanged==1 and calls==0)
            wc.weapons=parts
            print("PASS movement after press, entering a vehicle and unreadable inventory prevent dispatch")
            for code,key in pairs({[-1]="mismatch",[-2]="phaseDenied",[-3]="actorDenied",[-4]="itemGone",
                [-5]="tooFar",[-6]="occluded",[-7]="unsupportedLoot",[-8]="spent",[0]="nativeErrors"}) do
                pm.TryFirestormPickup=function() return code end
                request()
                step(2.6)
                assert(m[key]==1 and m.gunGains==0 and m.submitted==0 and not next(parts))
            end
            print("PASS distinguish native server refusal reasons without inventing equipment")
            pm.ReadFirestormLoot,pm.TryFirestormPickup=nil,nil
        end
        local prompt=request()
        prompt.loose=false
        loose[1].isValid=false
        wc.currentWeaponSlot,wc.currentWeapon=0,part("HeldGun",15)
        field.Prepare(actor,soldier,2.5)
        assert(m.gunPaired==0 and m.gunUnverified==1 and not prompt.consumed,
            "a vanishing generic prompt cannot prove removal of the real gun")
        for _,removed in ipairs({false,true}) do
            local item=request()
            -- Only the simulated host can change the held weapon or consume the drop.
            wc.currentWeaponSlot,wc.currentWeapon=0,part("HeldGun",15)
            field.Prepare(actor,soldier,2.5)
            assert(s.armed and s.inv.wanted==0 and m.gunHandOnly==1 and m.gunGains==1 and s.inv.mask==0)
            assert(m.gunPaired==0 and not item.consumed)
            if removed then loose[1].isConsumed=true end
            field.Prepare(actor,soldier,4.6)
            if removed then
                assert(m.gunPaired==1 and m.gunUnverified==0 and item.consumed)
            else
                assert(m.gunPaired==0 and m.gunUnverified==1 and index.Available(item,4.6))
            end
        end
        local ammo={owner=s,source={isValid=true,uniqueId=920},identity="920"}
        s.auto={item=ammo,source=ammo.source,identity=ammo.identity,firearms=1,rounds=15,untilAt=6}
        s.item=ammo
        wc.currentWeapon.secondaryAmmo=5
        field.Prepare(actor,soldier,5.5)
        assert(m.autoGains==1 and not ammo.consumed and not ammo.owner and ammo.blocked<=7.5)
        wc.currentWeaponSlot,wc.currentWeapon=7,nil
        local blank=part(nil,0)
        blank.data=typed("SoldierWeaponData",{WeaponClass="wcUnarmed",WeaponFiring={PrimaryFire={Shot={}}}})
        parts[1],parts[2]=blank,{data=typed("SoldierWeaponData",{WeaponClass=39})}
        field.Prepare(actor,soldier,7)
        assert(not s.armed and s.inv.placeholders==2 and s.inv.unknown==0 and s.inv.firearms==0)
        parts[1]={data=typed("SoldierWeaponData",{WeaponClass=0})}
        field.Prepare(actor,soldier,8)
        assert(not s.armed and s.inv.placeholders==1 and s.inv.unknown==1 and s.inv.firearms==0)
        parts[1]={data=typed("SoldierWeaponData",{WeaponClass=18})}
        field.Prepare(actor,soldier,9)
        assert(not s.armed and s.inv.firearms==1 and s.inv.rounds==0 and index.Need(s)=="ammo")
        parts[1].secondaryAmmo=12
        field.Prepare(actor,soldier,10)
        assert(s.armed and s.inv.wanted==0 and m.gunGains==1,"a later read never credits a different pickup")
        parts[1]=blank
        wc.currentWeaponSlot,wc.currentWeapon=0,{data=typed("SoldierWeaponData",{WeaponClass=27}),primaryAmmo=1}
        field.Prepare(actor,soldier,11)
        assert(not s.armed and s.inv.firearms==0,"a knife cannot replace a published placeholder")
        wc.currentWeapon={data=typed("SoldierWeaponData",{WeaponClass="WeaponClassEnum.wcSmg"})}
        field.Prepare(actor,soldier,12)
        assert(s.inv.handOnly and s.inv.firearms==1 and not s.armed and index.Need(s)=="ammo")
        wc.currentWeapon.primaryAmmo=12
        field.Prepare(actor,soldier,13)
        assert(s.armed and s.inv.rounds==12 and s.inv.wanted==0 and m.gunGains==1)
        print("PASS numeric and named blank slots, default calibre and empty gun without projectile metadata")
        print("PASS explicit held slot, delayed removal, unverified gain and partially consumed ammunition")
        index.Reset()
    end
    do
        local wc=soldier.weaponsComponent
        local function setup()
            table.clear(loose)
            table.clear(parts)
            actor.dakar,actor.sentLevels,down=nil,nil,false
            start({actor})
            s,m=actor.dakar,index.Metrics()
            s.state="Alive"
            wc.currentWeaponSlot,wc.currentWeapon=7,part("Melee",1)
            tf.trans,tf.forward=vector.create(102,0,0),forward
            testPerception.IsSightBlocked=no
            box.isEnabled=false
        end
        local function scanToDispatch()
            for i=1,45 do
                step(i/10)
                if m.submitted>0 then return i/10 end
            end
            error("expected a dispatch after press and release")
        end
        pm.ReadFirestormLoot=function() return 1 end
        pm.TryFirestormPickup=function(_,body,source)
            assert(body==soldier and source==s.pending.source and source.isValid and not actor.action.interact)
            return 1
        end
        for _,replace in ipairs({false,true}) do
            setup()
            parts[1]=part("First",22)
            wc.currentWeaponSlot,wc.currentWeapon=0,parts[1]
            loose[1]=rifle(940,103.2)
            local t=scanToDispatch()
            assert(m.secondSelect==1 and m.secondTries==1 and m.secondSubmitted==1 and m.secondGains==0)
            parts[replace and 1 or 2]=part("Other",12)
            wc.currentWeapon=parts[1]
            step(t+0.2)
            if replace then
                step(t+1.8)
                assert(m.secondSwaps==1 and m.secondGains==0 and m.gunGains==0 and not s.item)
            else
                assert(s.inv.firearms==2 and not s.inv.freeGun and m.secondGains==1 and m.gunGains==1)
                step(t+2.5)
                assert(m.gunLiveAfterGain==1 and m.gunPaired==0 and m.gunUnverified==1)
                loose[2]=rifle(941,103.1)
                for j=1,80 do step(t+2.5+j/10) end
                assert(m.gunTries==1 and not s.item,"never chase a third gun")
            end
        end
        print("PASS second gun selection, primary replacement rejection, live ground payload and full slots")
        setup()
        parts[1]={data=typed("SoldierWeaponData",{WeaponClass=17,SharedAmmoType=4}),primaryAmmo=0}
        for i=1,3 do
            loose[i]={uniqueId=950+i,isValid=true,transform={trans=vector.create(102+i*0.5,0,0)},
                data=typed("LootItemEntityData",{LootType=4,WeaponClassForAmmo=17,AmmoType=i==3 and 4 or 3})}
        end
        local t=scanToDispatch()
        assert(s.pending.source==loose[3] and m.ammoMatched==1)
        parts[1].secondaryAmmo=20
        step(t+0.3)
        assert(s.armed and m.ammoGains==1 and not s.item)
        assert(index.AmmoFit({classes={[0]=17}},{kind="ammo",weaponClassForAmmo=17})==1)
        assert(index.AmmoFit({},{kind="ammo"})==0)
        print("PASS a compatible shared ammunition pool outranks a nearer stack of the same weapon class")
        setup()
        loose[1]=rifle(958,165)
        loose[2]={uniqueId=959,isValid=true,transform={trans=vector.create(103,0,0)},
            data=typed("LootItemEntityData",{LootType=3})}
        for i=0,12 do index.Update(i/10,0) end
        field.Prepare(actor,soldier,1.3)
        s.site=assert(index.Pick(s,tf.trans,1.3,yes,testWater))
        assert(s.site.need=="gun")
        step(1.8)
        assert(s.item and s.item.kind=="armor","a distant gun route must allow a nearby armor plate")
        print("PASS distant strategic gun site allows an immediate local supply stop")
        for _,test in ipairs({{"armor","LootPickupType_ArmorPlate",4,"ArmorPlate"},
            {"health","LootPickupType_HealingItem",9,"HealingItem"},
            {"gadget",1,3,"Launcher"},{"throwable",7,7,"Grenade"},
            {"vest",9,nil,"armorVestLevel"},{"backpack",8,nil,"backpackLevel"}}) do
            setup()
            local kind,code,slot,name=table.unpack(test,1,4)
            if not slot then soldier[name]=1 end
            loose[1]={uniqueId=961,isValid=true,transform={trans=vector.create(103,0,0)},
                data=typed("LootItemEntityData",{LootType=code})}
            local at=scanToDispatch()
            local gear=m.gear[kind]
            assert(gear.tries==1 and gear.submitted==1 and gear.gains==0 and m.gunGains==0)
            loose[1].isValid=false
            if slot then parts[slot]=part(name,1) else soldier[name]=2 end
            step(at+0.3)
            assert(gear.gains==1 and m.confirmed==1 and not s.armed and not s.item,kind)
            if not slot then soldier[name]=nil end
        end
        setup()
        loose[1]={uniqueId=962,isValid=true,transform={trans=vector.create(103,0,0)},
            data=typed("LootItemEntityData",{LootType=8})}
        t=scanToDispatch()
        loose[1].isValid=false
        step(t+2)
        assert(m.confirmed==0 and m.gear.backpack.gone==1 and m.gear.backpack.unreadable==1)
        print("PASS medical, plate, vest, backpack, gadget and throwable receipts require inventory evidence")
        setup()
        loose[1]=rifle(963,103.2)
        testPerception.IsSightBlocked=function(from,to) return math.abs(from.z)<0.01 and to.x>102.2 and math.abs(to.z)<0.01 end
        for i=1,25 do
            step(i/10)
            if s.sideGoal then break end
        end
        assert(s.sideGoal and m.sideSteps==1 and m.presses==0)
        tf.trans=s.sideGoal
        tf.forward=vector.normalize(loose[1].transform.trans-tf.trans)
        for i=26,36 do step(i/10) end
        assert(m.gunSubmitted==1 and m.gunGains==0)
        print("PASS alternate clear viewpoint around a blocked pickup without interaction through a wall")
        setup()
        local originalData,originalTransform=box.data,box.transform
        box.data=typed("DakarInteractionEntityData",{DisableOnInteraction=true,HoldInteractionTime=0,
            HoldToInteractTime=0.9,UsePointLocal=vector.create(0,0,1.8),
            InteractionUsageConstraints={InputAction=1573615674,UseWithinRadius=2,UseWithinAngle=75,FacingInteractorAngle=30}})
        box.transform={trans=vector.create(105,0.75,0),forward=-forward,up=vector.create(0,1,0),right=vector.create(0,0,1)}
        box.isEnabled=true
        for i=1,70 do
            step(i/10)
            if s.sideGoal then
                tf.trans=s.sideGoal
                tf.forward=vector.normalize(s.item.aimAt-tf.trans)
            end
            if m.boxRetries>0 then break end
        end
        assert(m.boxPrompts==2 and m.boxRetries==1 and m.boxNoDrop==1 and m.sideSteps==1 and m.containerGains==0)
        assert(s.item.hold==0.9 and math.abs(s.item.aimAt.x-103.2)<0.01)
        local opened=s.drop.started
        box.isEnabled=false
        loose[1]=rifle(964,104.4)
        for i=1,55 do
            step(opened+i/10)
            if m.handoffs>0 and m.containerGains>0 then break end
        end
        assert(m.handoffs==1 and m.containerGains==1 and m.boxRetries==1 and not down)
        print("PASS empty-SID stock profile, offset approach, alternate-side retry and independently verified opening")
        box.data,box.transform,box.isEnabled=originalData,originalTransform,false
        pm.ReadFirestormLoot,pm.TryFirestormPickup=nil,nil
        index.Reset()
    end
    env.SoldierWeaponData,env.EntryInputActionEnum,testPerception.IsSightBlocked=nil,nil,nil
    loose[1],loose[2]=rifle(910,30),rifle(911,31)
    for i=0,15 do index.Update(i/10,0) end
    local feet=vector.create(29,0,0)
    local function any() return 0 end
    local first=assert(index.Nearby({},feet,1.6,any,yes))
    assert(first.weaponAsset==unlock and not first.visualAsset)
    index.Disable(first,1.6,1.75)
    local other=assert(index.Nearby({},feet,1.7,any,yes))
    assert(other.identity=="911" and other.owner,"another gun in the same pile must remain available")
    local site=assert(index.Pick({plan=s.plan},vector.create(3,0,0),1.7,yes,testWater))
    loose[2].transform.trans=vector.create(31.6,0,0)
    assert(index.Follow(site,2) and site.at==loose[2].transform.trans)
    loose[2].transform.trans=vector.create(32.5,0,0)
    assert(not index.Follow(site,2.3) and not other.owner,"do not chase stale positions across cells")
    for i=24,75 do index.Update(i/10,0) end
    other=assert(index.Nearby({},feet,7.6,any,yes))
    assert(other.identity=="911" and other.at==loose[2].transform.trans)
    loose[2].isPickedUp=true
    assert(not index.Refresh(other,8) and not index.Nearby({},feet,8,any,yes))
    assert(index.Count(8)==0,"consumed drops must stop advertising a strategic destination")
    print("PASS adjacent weapons, nested unlock, moving loot and consumed strategic target removal")
    env.ResourceManager=nil
    print("PASS empty-SID crate discovery, native constraints, observable opening and boolean duration metadata")
end

do
    local point={uniqueId=600,isEnabled=true,isLocked=false,isCaptureEnabled=true,isControlled=false,
        radius=5,team=0,playersInside={},transform={trans=vector.create(100,0,0)}}
    env.CapturePointEntity=function(entity) return entity end
    env.EntityManager={GetIterator=function(_,kind)
        local taken=false
        return {Next=function() if kind=="ServerCapturePointEntity" and not taken then taken=true return point end end}
    end}
    local b=unit(101,1)
    start({b})
    for tick=0,14 do index.Update(tick*0.1,0) end
    local feet=vector.create(92,0,0)
    b.dakar.site=assert(index.Pick(b.dakar,feet,1.5,yes,testWater))
    b.dakar.state="Alive"
    round.Search(b,feet,1.5,testWater)
    assert(not b.dakar.captureHold and b.dakar.site,"eight metres away is outside a five-metre supply zone")
    feet=vector.create(100,0,0)
    assert(not round.Search(b,feet,1.6,testWater) and b.dakar.captureHold)
    local initial=b.dakar.captureStrength
    for tick=1,60 do round.Search(b,feet,1.6+tick*0.1,testWater) end
    assert(b.dakar.captureStrength>initial and b.dakar.site,"uncontested occupancy must strengthen commitment")
    b.dakar.site.captureProgress=0.6
    round.Search(b,feet,7.7,testWater)
    local stronger=b.dakar.captureStrength
    round.Search(b,feet,7.8,testWater)
    assert(stronger>=0.95 and b.dakar.captureStrength==stronger,"unchanged capture progress must not erase commitment")
    round.Search(b,vector.create(107,0,0),7.9,testWater)
    assert(not b.dakar.captureHold,"combat displacement outside the zone must clear stationary hold")
    point.isControlled,point.isCaptureEnabled,point.team=true,false,1
    for tick=80,145 do index.Update(tick*0.1,0) end
    local site=b.dakar.site
    assert(site.controlled and site.captureEnabled==false,"false completion fields must replace previous true values")
    round.Search(b,feet,14.5,testWater)
    assert(not b.dakar.site and not b.dakar.captureHold and b.dakar.plan.recent[site.key]>14.5)
    env.EntityManager=nil
    print("PASS capture radius, persistent progress commitment, displacement and native completion")
end
