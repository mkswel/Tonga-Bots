-- Server simulation only. State belongs to one map/round, never to a reusable player ID.
local Round = {}
local Resources = require('FirestormResources')
local searchBudget, rotationBudget, upgradeBudget, localBudget, roundAt
local EXIT_START, EXIT_END = 20, 50
local phase, locked, plans, zone, route, planes, stats
local nextRead, nextReport, nextBoard, nextExit, flightAt, lastFlight
local log, load, worst, lastZone, lastSignal, previousRoute, movingAt, flightVehicle
local transports, nextTerrain, groundBudget, glideBudget, hasGround, peaks, priority
local function peak(key, start)
    peaks[key] = math.max(peaks[key] or 0, (os.clock()-start)*1000)
end

function Round.InTransit()
    return locked and not hasGround and stats.eliminated < stats.participants
end

function Round.NeedsPlanes()
    return Round.InTransit() and stats.boarded < stats.participants and phase ~= "Active"
end

function Round.Measure(key, start)
    peak(key, start)
end

local function transition(to)
    if phase == to then return end
    phase = to
    log("Firestorm phase: " .. to)
end

-- Shared budgets are FIFO. A later bot cannot lose its turn every tick
-- to earlier player IDs. Remove abandoned requests after a state change.
local function budget(interval)
    return { at=0, interval=interval, waiting={}, seen={} }
end

local function takeSlot(q, s, now)
    local waiting, seen = q.waiting, q.seen
    if not seen[s] then table.insert(waiting,s) end
    seen[s] = now
    if now < q.at then return false end
    while waiting[1] and now-seen[waiting[1]] > (q.expiry or 0.35) do
        seen[table.remove(waiting,1)] = nil
    end
    if waiting[1] ~= s then return false end
    table.remove(waiting,1)
    seen[s] = nil
    q.at = now + q.interval*(1+load)
    return true
end

function Round.LocalSlot(s,now)
    return takeSlot(localBudget,s,now)
end

function Round.Reset(bots, notice, over)
    for _, bot in ipairs(bots) do bot.dakar = nil end
    phase, locked, plans, zone, route, planes = nil, false, {}, nil, nil, {}
    nextRead, nextReport, nextBoard, nextExit = 0, 0, 0, 0
    log, load, worst, lastZone, lastSignal = notice, 0, 0, nil, nil
    flightAt, lastFlight, previousRoute, movingAt, flightVehicle = nil, nil, nil, nil, nil
    transports, nextTerrain, hasGround, peaks = {}, 0, false, {}
    groundBudget = budget(0.02)
    groundBudget.expiry = 0.85
    glideBudget=budget(0.035)
    glideBudget.expiry=0.85
    Resources.Reset()
    priority, roundAt = nil, nil
    searchBudget, rotationBudget, upgradeBudget = budget(0.025), budget(0.02), budget(0.05)
    localBudget = budget(0.02)
    stats = { shore=0, assignments=0, visits=0, detours=0, boarded=0, refused=0, attempts=0, exits=0, jumps=0, drops=0, dropRetries=0, dropFailures=0, landed=0,
        safe=0, blocked=0, sea=0, invalidArea=0, nativeExits=0, waterLandings=0, airResources=0, airLosses=0, missing=0, airRays=0, failedPath=0, offMesh=0, outside=0, wet=0,
        chutes=0, eliminated=0, snaps=0, misses=0, reads=0, stalled=0, localGround=0,
        glideRays=0, wetGlides=0, corrections=0, safetyChutes=0 }
    if notice then transition(over and "RoundOver" or "Loading") end
end

function Round.Locked()
    return locked
end

local function lock(bots, now)
    if locked then return end
    locked, roundAt = true, now
    transition("Deployment")
    nextReport = now + 5
    stats.participants = #bots
    local groups = {}
    for _, bot in ipairs(bots) do
        local player = bot.player
        local plan = plans[player.teamId]
        if not plan then
            local angle = math.random() * math.pi * 2
            plan = { order = 0, turn = (math.random()-0.5)*1.9,
                dx = math.cos(angle), dz = math.sin(angle), recent = {} }
            plans[player.teamId] = plan
            table.insert(groups, plan)
        end
        bot.dakar = { state="Waiting", plan=plan, offset=plan.order * 0.12,
            hangar=bot.dakar and bot.dakar.hangar, tries=0, nextTry=0, boards=0 }
        plan.order += 1
    end
    -- One shuffle for the entire flight. A mixed squad only occupies as
    -- much of the time line as its bot passengers. Reserve the tail for
    -- seat polling, member offsets and a retry.
    for i=#groups,2,-1 do
        local j = math.random(i)
        groups[i], groups[j] = groups[j], groups[i]
    end
    local assigned = 0
    for _,plan in ipairs(groups) do
        local fraction = (0.2 + 0.6*math.random()) * plan.order
        plan.slot = (assigned + fraction)/#bots
        plan.earliest = EXIT_START + (EXIT_END-EXIT_START-1.2)*assigned/#bots
        plan.due = EXIT_START + (EXIT_END-EXIT_START-1.2)*plan.slot
        assigned += plan.order
    end
end

function Round.Warmup(active, bots, now)
    if not phase or locked then return end
    if active then
        transition("Warmup")
        for _, bot in ipairs(bots) do
            local soldier = bot.player.soldier
            bot.dakar = bot.dakar or {}
            bot.dakar.state, bot.dakar.hangar = soldier and "Hangar" or "Waiting", soldier
        end
    elseif phase == "Warmup" then
        lock(bots, now)
    end
end

local function point(x, z, r)
    if math.abs(x) > 320000 or math.abs(z) > 320000 or r <= 0 or r > 100000 then return nil end
    return { x=x/10, z=z/10, radius=r/10 }
end

local function readWorld(now, bots)
    local ok, stage, index, remaining, announced, cx, cz, cr, tx, tz, tr,
        spawned, sx, sz, ex, ez, px, py, pz = pcall(function() return PlayerManager:ReadFirestorm() end)
    stats.reads += 1
    route = nil
    if not ok or type(pz) ~= "number" then
        if zone and now - zone.at > 2 then zone = nil end
        if lastSignal ~= "unavailable" then log("Firestorm flight: runtime data unavailable") end
        lastSignal = "unavailable"
        return
    end
    local current = point(cx, cz, cr)
    local target = (announced == 1 or stage >= 3) and point(tx, tz, tr) or nil
    if current and stage >= 2 and stage <= 4 then
        local key = string.format("stage=%d index=%d announced=%d", stage, index, announced)
        if key ~= lastZone then
            log(string.format("Firestorm zone: %s current=%.1f next=%.1f seconds=%d",
                key, current.radius, target and target.radius or 0, remaining))
            lastZone = key
        end
        zone = { current=current, target=target, stage=stage, index=index, left=remaining, at=now }
    elseif zone and now - zone.at > 2 then
        zone = nil
    end
    if spawned == 1 and math.max(math.abs(sx), math.abs(sz), math.abs(ex), math.abs(ez),
        math.abs(px), math.abs(py), math.abs(pz)) <= 320000 then
        local dx, dz = ex - sx, ez - sz
        local len2 = dx*dx + dz*dz
        if len2 > 1000^2 then
            local t = ((px-sx)*dx + (pz-sz)*dz) / len2
            local cross = ((px-sx)*dz - (pz-sz)*dx) / math.sqrt(len2)
            if t >= -0.1 and t <= 1.1 and py > 650 and math.abs(cross) <= 1500 then
                route = { t=t, x=px/10, y=py/10, z=pz/10,
                    dx=dx/math.sqrt(len2), dz=dz/math.sqrt(len2) }
            end
        end
    end
    if route and previousRoute and route.t > previousRoute.t and
        (route.x-previousRoute.x)^2 + (route.z-previousRoute.z)^2 >= 1 then movingAt = now end
    previousRoute = route
    if not route then movingAt = nil end
    local signal = route and "route" or (spawned == 1 and "plane" or "idle")
    if lastSignal ~= signal then
        log("Firestorm flight: native=" .. signal)
        lastSignal = signal
    end
    if not locked and (movingAt or (zone and zone.stage >= 3)) then lock(bots, now) end
end

local function transport(v)
    if not v or not v.isValid then return false end
    if flightVehicle and flightVehicle == v.uniqueId then return true end
    local name = string.lower(v.controllableType or "")
    if name:find("_paraspawn", 1, true) or name:find("transportplane", 1, true)
        or (name:find("dakar", 1, true) and name:find("plane", 1, true)) then return true end
    -- Only match an otherwise unidentified vehicle to a measured airborne transform.
    local at = route and v.transform and v.transform.trans
    return at and v.entryCount >= 4 and math.abs(at.y-route.y) < 20
        and (at.x-route.x)^2 + (at.z-route.z)^2 < 65^2
end

-- A plane can spawn over open water long before a usable route is published.
-- Sample per aircraft, never per seat. Both rays ignore passengers and water.
local function landBelow(at)
    local flags = bit32.bor(RayCastFlags.DontCheckCharacter, RayCastFlags.DontCheckRagdoll,
        RayCastFlags.DontCheckWater, RayCastFlags.DontCheckPhantoms)
    local hit = RaycastManager:Raycast(at - vector.create(0, 16, 0),
        vector.create(at.x, -200, at.z), flags)
    local ground = hit and hit.position
    if not ground or at.y - ground.y < 65 then return nil end
    local surface = NavMesh:GetWaterSurface(ground)
    if surface and surface > ground.y + 0.6 then
        stats.sea += 1
        return nil
    end
    return ground
end

local function sampleAircraft(id, at, now)
    local track = transports[id]
    if not track then
        track = { check=0 }
        transports[id] = track
    end
    if now >= track.check and now >= nextTerrain then
        local started = os.clock()
        local last = track.last
        local delta = last and vector.create(at.x-last.x, 0, at.z-last.z)
        local step = delta and vector.magnitude(delta) or 0
        local continuous = now - track.check < 0.45
        track.last, track.check, track.ground, track.ahead = at, now + 0.4, nil, nil
        nextTerrain = now + 0.06
        if step >= 1 and step < 300 and at.y > 0 then
            track.dx, track.dz = delta.x / step, delta.z / step
            track.ground = landBelow(at)
            if track.ground then track.ahead = landBelow(at + delta * (110/step)) end
        end
        if track.ground and track.ahead then
            if not continuous then track.inland = nil end
            track.inland = track.inland and track.inland + step or 0
            stats.safe += 1
        else
            track.inland = nil
            stats.blocked += 1
        end
        peak("terrain", started)
    end
    if track.inland and now <= track.check + 0.15 then return track end
    return nil
end

local function jumpDue(s, now, team, vehicle)
    if not flightAt then return false end
    local elapsed = now - roundAt
    -- Prime per-plane motion and coastal samples shortly before the window.
    if elapsed < EXIT_START-3 or elapsed > EXIT_END then return false end
    local track
    if vehicle then
        local tf = vehicle.isValid and vehicle.transform
        if tf and tf.trans then track = sampleAircraft(vehicle.uniqueId, tf.trans, now) end
    elseif route then
        track = sampleAircraft("route", vector.create(route.x, route.y, route.z), now)
    end
    if not track then return false end
    local plan = s.plan
    if s.areaSample ~= track.check then
        s.areaSample = track.check
        s.inside = not Game:IsOutsideCombatArea(track.ground, team)
            and not Game:IsOutsideCombatArea(track.ahead, team)
        if not s.inside then
            stats.invalidArea += 1
            s.entered = nil
        end
    end
    if not s.inside then return false end
    s.entered = math.min(s.entered or track.inland, track.inland)
    local inland = track.inland - s.entered
    -- The round clock starts when native warmup ends. Never let a leader,
    -- an early stretch of land or a retry bypass either end of the window.
    if elapsed < EXIT_START then return false end
    if not plan.jump then
        if inland < 60 or elapsed < (plan.leaderLeft and plan.earliest or plan.due) then return false end
        plan.jump = now
    end
    s.inland = track.ahead - track.ground
    s.landing, s.floor = track.ahead, math.max(track.ground.y, track.ahead.y)
    -- Keep a per-bot release route. The global `route` is derived from the
    -- native Firestorm telemetry and is absent on builds that only expose the
    -- aircraft transform. A successful ExitVehicle must still have a bounded
    -- ground fallback in that case.
    local routeT = route and route.t
    if type(routeT) ~= "number" or routeT <= 0 or routeT >= 1 then routeT = 0.5 end
    s.dropRoute = {
        -- A measured aircraft can be usable while ReadFirestorm still
        -- reports -1. Preserve the route for bounded seat retries.
        t = routeT,
        ground = track.ground,
        x = (vehicle and vehicle.transform and vehicle.transform.trans and vehicle.transform.trans.x) or (route and route.x) or 0,
        y = (vehicle and vehicle.transform and vehicle.transform.trans and vehicle.transform.trans.y) or (route and route.y) or 700,
        z = (vehicle and vehicle.transform and vehicle.transform.trans and vehicle.transform.trans.z) or (route and route.z) or 0,
        dx = track.dx or (route and route.dx) or s.plan.dx,
        dz = track.dz or (route and route.dz) or s.plan.dz,
    }
    return plan.jump and now >= plan.jump + s.offset
end

local function discover(vehicles, now)
    planes = {}
    local seen = {}
    local function collect(list)
        for _, entry in ipairs(list) do
            local v = entry.entity
            if transport(v) and not seen[v.uniqueId] then
                seen[v.uniqueId] = true
                local free = {}
                for seat = 1, math.min(v.entryCount-1, 64) do
                    if not v:GetPlayerInEntry(seat) then table.insert(free, seat) end
                end
                table.insert(planes, { vehicle=v, free=free })
                if #planes >= 8 then break end
            end
        end
    end
    if stats.boarded < stats.participants then
        if vehicles.Planes then collect(vehicles.Planes()) end
        if vehicles.List and #planes < 8 then collect(vehicles.List()) end
    end
    for _, p in ipairs(PlayerManager:GetPlayers()) do
        local plan = plans[p.teamId]
        if p.onlineId ~= 0 and p.inVehicle then
            local v = p.vehicle
            if v and v.isValid and v.entryCount >= 4 and v.transform and v.transform.trans.y > 100
                and string.lower(v.controllableType or ""):find("airplane", 1, true) then
                flightVehicle = v.uniqueId
            end
        end
        if plan and p.onlineId ~= 0 and p.isSquadLeader then
            if p.inVehicle and transport(p.vehicle) then
                plan.leaderAboard = true
            elseif plan.leaderAboard and not p.inVehicle and p.soldier and p.soldier.isAlive then
                plan.leaderLeft = plan.leaderLeft or now
            end
        end
    end
    if (movingAt and now - movingAt <= 1) or #planes > 0 or (lastFlight and now - lastFlight < 0.4) then
        flightAt = flightAt or now
        if #planes > 0 or (movingAt and now-movingAt <= 1) then lastFlight = now end
        if phase == "Deployment" then transition("Flight") end
    elseif phase == "Flight" and now - lastFlight > 2 then
        transition("Active")
    end
end

function Round.Update(now, bots, vehicles, pressure)
    load = pressure
    -- Loot entities are available while the aircraft is in flight on most
    -- Firestorm builds. Warm the shared index before the first landing so
    -- later jumpers can choose a dry resource destination as well.
    if locked and phase ~= "Warmup" and phase ~= "RoundOver" then
        local scan = os.clock()
        Resources.Update(now, pressure)
        peak("resources", scan)
    end
    if not phase or phase == "Warmup" or phase == "RoundOver" or now < nextRead then return end
    local started = os.clock()
    readWorld(now, bots)
    peak("world", started)
    nextRead = now + (phase == "Active" and 1 or 0.25)
    if locked and phase ~= "Active" then
        local scan = os.clock()
        discover(vehicles, now)
        peak("discover", scan)
        if phase == "Deployment" and zone and zone.stage >= 3 then transition("Active") end
    end
end

local function board(bot, s, now, spawner, soldier)
    if now-roundAt > EXIT_END or s.boards >= 4 or now < nextBoard or now < s.nextTry then return end
    local chosen
    for _, plane in ipairs(planes) do
        if plane.vehicle.isValid and #plane.free > 0 then
            if s.plan.plane == plane.vehicle.uniqueId then
                chosen = plane
                break
            end
            if not chosen or #plane.free > #chosen.free then chosen = plane end
        end
    end
    if not chosen then return end
    local v, seat = chosen.vehicle, table.remove(chosen.free)
    if v:GetPlayerInEntry(seat) then return end
    nextBoard, s.nextTry = now + 0.05*(1+load), now + 0.75
    s.boards += 1
    local accepted
    if soldier then
        accepted = bot.player:EnterVehicle(v, seat)
    elseif not bot.player.soldier and spawner.SelectKit(bot) then
        accepted = bot.player:SpawnOnVehicle(v) == 0
    end
    if accepted then
        s.plan.plane, s.accepted = v.uniqueId, now
    else
        stats.refused += 1
    end
end

local function recordExit(now)
    stats.firstExit = stats.firstExit or now-roundAt
    stats.lastExit = now-roundAt
end

local function falling(s, now)
    s.state, s.left, s.checkAt = "FreeFall", now, now + 0.4
    s.contact,s.y,s.at,s.fast,s.settledAt = 0,nil,nil,nil,nil
    -- Reserve one 10 Hz air tick at the end of the 8-18 s window.
    s.chuteDelay = 8 + math.random()*9.9
    s.angle = s.plan.turn + (math.random()-0.5)*0.26
    s.inAir = true
    s.hangar, s.missing = nil, nil
    stats.jumps += 1
end

-- Only deploy once. Hangar cleanup is not death. A downed body can be
-- revived by the game, but a confirmed elimination never requests a spawn.
function Round.Observe(bot, soldier, body, now, spawner, manDown)
    local s, p = bot.dakar, bot.player
    if not s or s.state == "Eliminated" then return end
    if soldier and bot.pendingLoadout and (s.accepted or (bot.pendingLoadout.preparedFor
        and (s.state=="OnPlane" or (p.inVehicle and transport(p.vehicle))))) then
        spawner.FinishBoarding(bot,soldier)
    end
    if s.state == "Waiting" or s.state == "OnPlane" then
        if p.inVehicle and (s.state == "OnPlane" or transport(p.vehicle)) then
            if s.state ~= "OnPlane" then
                stats.boarded += 1
                s.state, s.hangar, s.nextTry = "OnPlane", nil, now + 0.6
                flightAt, lastFlight = flightAt or now, now
                if phase == "Deployment" then transition("Flight") end
                bot:ResetLife()
            end
            lastFlight = now
            if now >= s.nextTry and s.tries < 8 and jumpDue(s, now, p.teamId, p.vehicle)
                and now >= nextExit and (not priority or priority == s.plan or now >= priority.untilAt) then
                local started = os.clock()
                nextExit, s.nextTry, s.tries = now + 0.065 + 0.035*load, now + 0.8, s.tries + 1
                stats.attempts += 1
                if p:ExitVehicle(true) then
                    -- Reserve at most one extra seat update for the next
                    -- squadmate. A blocked member cannot hold the queue.
                    if not s.requested then
                        local plan = s.plan
                        plan.sent = (plan.sent or 0) + 1
                        plan.untilAt = now + 0.3
                        priority = plan.sent < plan.order and plan or nil
                        s.requested = true
                    end
                    stats.exits += 1
                    recordExit(now)
                    s.exitRequested = now
                end
                peak("exit", started)
            end
            return
        elseif s.state == "OnPlane" then
            if not p.inVehicle then
                -- Some BFV builds acknowledge ExitVehicle before publishing
                -- the replacement soldier. Do not turn that short gap into
                -- an airborne death. Keep the participant in the flight
                -- state and use the bounded server-side drop fallback only
                -- after the native soldier had time to appear.
                if soldier or p.soldier then
                    if not s.requested then stats.nativeExits += 1 end
                    falling(s, now)
                    s.departed = true
                else
                    s.exitRequested = s.exitRequested or now
                    local dropRoute = s.dropRoute or route
                    if now-s.exitRequested >= 0.65 and dropRoute and now >= (s.dropTryAt or 0)
                        and (s.dropTries or 0) < 8 then
                        s.dropTryAt, s.dropTries = now + 0.8, (s.dropTries or 0) + 1
                        stats.dropRetries += 1
                        if spawner.DropFromFlight(bot, dropRoute, s.landing) then
                            stats.drops += 1
                            recordExit(now)
                            falling(s, now)
                            s.departed = true
                        else
                            stats.dropFailures += 1
                        end
                    end
                    if now-s.exitRequested >= 30 and not body and not p.soldier then
                        stats.missing += 1
                        s.state, s.goal, s.rotating = "Eliminated", nil, false
                        stats.eliminated += 1
                    end
                end
            end
            return
        elseif soldier and not p.inVehicle and (flightAt or phase == "Active") and (soldier ~= s.hangar or
            (route and soldier.worldTransform and soldier.worldTransform.trans
                and math.abs(soldier.worldTransform.trans.y-route.y) < 35
                and (soldier.worldTransform.trans.x-route.x)^2 + (soldier.worldTransform.trans.z-route.z)^2 < 100^2)) then
            -- Native deployment can skip an observable seat between two samples.
            bot:ResetLife()
            falling(s, now)
            return
        elseif phase == "Flight" and not p.inVehicle then
            if s.accepted and now - s.accepted > 1.5 then s.accepted = nil end
            if not s.accepted and (soldier or not body) then board(bot, s, now, spawner, soldier) end
            local dropRoute = s.dropRoute or route
            if not body and not p.soldier and not s.accepted and dropRoute and dropRoute.t > 0 and dropRoute.t < 1
                and movingAt and now - movingAt < 0.5
                and now >= s.nextTry and s.tries < 3 and jumpDue(s, now, p.teamId) and now >= nextExit then
                nextExit, s.nextTry, s.tries = now + 0.08*(1+load), now + 0.8, s.tries + 1
                if spawner.DropFromFlight(bot, s.dropRoute or dropRoute, s.landing) then
                    stats.drops += 1
                    recordExit(now)
                    falling(s, now)
                end
            end
        end
        return
    end
    if soldier then
        s.departed, s.missing = nil, nil
        if s.state == "Downed" then s.state, s.inAir, hasGround = "Alive", false, true end
    elseif manDown or (body and body.isValid ~= false and body.isInteractiveManDown) then
        s.state, s.missing = "Downed", nil
    else
        s.missing = s.missing or now
        -- A native weapon/soldier publication can disappear for a few frames
        -- while the airborne replacement is being created. Keep that gap
        -- bounded but long enough for the next replicated soldier snapshot.
        if now - s.missing >= (s.departed and 15 or (s.inAir and 8 or 1)) then
            if s.inAir then stats.airLosses += 1 end
            if not body then stats.missing += 1 end
            s.state, s.goal, s.rotating = "Eliminated", nil, false
            stats.eliminated += 1
        end
    end
end

-- Use the soldier's actual change in height. A key press alone does not
-- prove that the canopy opened. Ground contact must persist across samples.
-- Sample before and after publication of the first circle. Rejected water or
-- area candidates get a bounded set of alternate headings, never a forced
-- landing at the current position over water.
local MAX_AIR_RESOURCE_RANGE = 320

local function resourceLanding(bot,s,feet,now,water)
    if not s.plan then return nil end
    local site = s.airResource
    if site and (not Resources.Valid(site,now) or not Round.CanRoam(feet,site.at,now)
        or Game:IsOutsideCombatArea(site.at,bot.player.teamId)
        or (water and water.IsDeep and water.IsDeep(site.at))) then
        s.airResource = nil
        site = nil
    end
    if not site and now >= (s.airResourceAt or 0) then
        s.airResourceAt = now + 1.25
        site = Resources.Pick(s,feet,now,function(from,goal,t)
            local dx,dz = from.x-goal.x,from.z-goal.z
            return dx*dx+dz*dz <= MAX_AIR_RESOURCE_RANGE^2 and Round.CanRoam(from,goal,t)
                and not Game:IsOutsideCombatArea(goal,bot.player.teamId)
        end,water)
        if site then
            s.airResource = site
            stats.airResources += 1
        end
    end
    return site and site.at or nil
end

-- Resolve the actual ground at a proposed position. A floating marker,
-- a roof above a low canopy and the seabed are not interchangeable.
local function glideGround(bot,feet,p,now,water)
    local flags=bit32.bor(RayCastFlags.DontCheckCharacter,RayCastFlags.DontCheckRagdoll,
        RayCastFlags.DontCheckWater,RayCastFlags.DontCheckPhantoms)
    stats.glideRays+=1
    local hit=RaycastManager:Raycast(vector.create(p.x,feet.y+1,p.z),vector.create(p.x,-200,p.z),flags)
    local g=hit and hit.position
    if not g or g.y>feet.y+0.5 or Game:IsOutsideCombatArea(g,bot.player.teamId) then return end
    local surface=NavMesh:GetWaterSurface(g)
    if (surface and surface>g.y+0.1) or (water and water.IsDeep and water.IsDeep(g)) then
        stats.wetGlides+=1
        return nil,true
    end
    if Round.CanRoam(feet,g,now) then return g end
end

local function chooseLanding(bot,s,feet,now,water)
    local c=zone and now-zone.at<=2 and zone.current
    if s.aimed and (not c or s.knownCircle) and (s.landing or now<(s.nextAirTarget or 0)) then return end
    if now<nextTerrain or not RaycastManager.Raycast then return end
    nextTerrain=now+0.06
    s.aimed,s.knownCircle=true,c~=nil
    if s.landing and not Round.CanRoam(feet,s.landing,now) then s.landing=nil end
    local resource=resourceLanding(bot,s,feet,now,water)
    local land
    if resource then
        land=glideGround(bot,feet,resource,now,water)
        if not land then s.airResource=nil end
    end
    if not land then
        local dx,dz=s.plan.dx,s.plan.dz
        if s.inland then dx,dz=s.inland.x,s.inland.z end
        local length=140+90*math.random()
        if c then
            dx,dz=c.x-feet.x,c.z-feet.z
            local d=math.sqrt(dx*dx+dz*dz)
            if d<12 then dx,dz=s.plan.dx,s.plan.dz
            else length=math.min(length,d*0.85) end
            length=math.min(length,c.radius*0.6)
        end
        local angle=math.atan2(dz,dx)+(s.angle or 0)
        land=glideGround(bot,feet,feet+vector.create(math.cos(angle)*length,0,math.sin(angle)*length),now,water)
    end
    if land then
        s.landing,s.floor=land,land.y
    elseif not s.landing then
        s.airSearchCount=(s.airSearchCount or 0)+1
        s.airBaseAngle=s.airBaseAngle or s.angle or 0
        local offsets={0.96,-0.96,1.92,-1.92,math.pi}
        s.angle=s.airBaseAngle+offsets[(s.airSearchCount-1)%#offsets+1]
        s.nextAirTarget=now+0.45
    end
end

-- One projected ground ray and at most one recovery ray per FIFO turn.
-- Leave the aircraft sampling and ground-contact queues independent.
local function correctGlide(bot,s,feet,now,water)
    if not s.aimed or not s.y or feet.y>=s.y-0.01 or not RaycastManager.Raycast or now<(s.glideAt or s.left+0.8)
        or not takeSlot(glideBudget,s,now) then return end
    local start=os.clock()
    local target=s.landing
    local alt=math.max(0,feet.y-(s.floor or 0))
    local low=alt<65 or s.state=="Parachuting"
    s.glideAt=now+(low and 0.65 or 1.45)
    local delta=target and target-feet or vector.create(0,0,0)
    local dir=vector.create(delta.x,0,delta.z)
    local range=vector.magnitude(dir)
    if range>0.01 then dir/=range end
    local move=s.glideFeet and (feet-s.glideFeet)/math.max(0.1,now-s.glideTime) or vector.create(0,0,0)
    s.glideFeet,s.glideTime=feet,now
    local drift=vector.create(move.x,0,move.z)
    local speed=vector.magnitude(drift)
    if speed>24 then drift*=24/speed end
    local ahead=feet+drift*(low and 1.15 or 1.6)+dir*math.min(range*0.5,low and 6 or 14)
    local dry,wet=glideGround(bot,feet,ahead,now,water)
    local tooFar=low and range>math.max(18,alt*2.2)
    if dry and target and not tooFar and Round.CanRoam(feet,target,now) then
        s.lastDry=dry
    else
        local safe=dry
        if not safe then
            safe=glideGround(bot,feet,feet,now,water)
            if safe then s.lastDry=safe end
        end
        local function closer(p)
            if not p or not Round.CanRoam(feet,p,now) or p.y>feet.y+0.5 then return end
            local function d(q) return (q.x-feet.x)^2+(q.z-feet.z)^2 end
            if not safe or d(p)<d(safe) then safe=p end
        end
        closer(s.lastDry)
        closer(s.dropRoute and s.dropRoute.ground)
        if target and not tooFar and not dry then closer(target) end
        if safe and safe~=target then
            s.landing,s.floor,s.airResource=safe,safe.y,nil
            stats.corrections+=1
        end
        if wet then s.brakeUntil=now+0.65 end
    end
    peak("terrain",start)
end

function Round.Air(bot, tf, now, dt, steering, flags, water)
    local s = bot.dakar
    if s.state == "Alive" then return false end
    if s.state ~= "FreeFall" and s.state ~= "Parachuting" then return true end
    local feet = tf.trans
    local elapsed = now - s.left
    -- A body created at a sampled ground point is already at its destination.
    -- Let contact settle there before issuing any further movement input.
    if s.groundSpawn and vector.magnitude(feet-s.groundSpawn)<=1.5 then
        s.landing,s.floor=s.groundSpawn,s.groundSpawn.y
    else
        s.groundSpawn=nil
        chooseLanding(bot, s, feet, now, water)
        correctGlide(bot,s,feet,now,water)
    end
    s.chuteDelay = s.chuteDelay or 8 + math.random()*9.9
    if s.groundSpawn then
        bot.move.forward=0
    elseif s.landing then
        local dx, dz = s.landing.x - feet.x, s.landing.z - feet.z
        local d2 = dx*dx + dz*dz
        if d2 > 3^2 then
            steering.Face(bot, tf, dx, dz, dt)
            local facing=not tf.forward or tf.forward.x*dx+tf.forward.z*dz>0.3*math.sqrt(d2)
            bot.move.forward = facing and (d2>45^2 and 0.8 or d2>12^2 and 0.45 or 0.22) or 0
        else
            bot.move.forward = 0
        end
    else
        local dx,dz = s.inland and s.inland.x or s.plan.dx,s.inland and s.inland.z or s.plan.dz
        steering.Face(bot, tf, dx, dz, dt)
        bot.move.forward = now<(s.brakeUntil or 0) and 0 or 0.35
    end
    if now >= s.checkAt or (not s.pressed and elapsed >= s.chuteDelay and elapsed<=18 and s.state=="FreeFall" and s.at ~= now) then
        s.checkAt = now + 0.18 + load * 0.08
        local speed = s.y and (feet.y-s.y)/math.max(0.01, now-s.at) or 0
        s.y, s.at = feet.y, now
        if speed < -7 then s.fast = true end
        if s.fast and speed >= -7 and speed < -0.5 and s.state == "FreeFall" then
            s.state = "Parachuting"
            stats.chutes += 1
        end
        -- Count from observed seat departure, including automatic exits.
        -- Do not toggle a canopy the game has already opened.
        local estimatedGround = s.floor or (s.landing and s.landing.y)
        local lowAltitude = estimatedGround and feet.y - estimatedGround <= 55 or feet.y <= 55
        local emergency = elapsed >= 8 and lowAltitude
        if s.state == "FreeFall" and speed < -7 and (elapsed >= s.chuteDelay or emergency) and elapsed<=18 and not s.pressed then
            stats.presses = (stats.presses or 0) + 1
            stats.minDelay = math.min(stats.minDelay or elapsed, elapsed)
            stats.maxDelay = math.max(stats.maxDelay or elapsed, elapsed)
            if emergency and elapsed < s.chuteDelay then
                stats.safetyChutes = (stats.safetyChutes or 0) + 1
            end
            s.pressed, s.pressUntil = now, now + 0.15
        elseif speed < -10 and elapsed<=18 and s.pressed and s.state == "FreeFall" and not s.retried and now - s.pressed >= 0.85 then
            s.retried, s.pressUntil = true, now + 0.15
        end
        -- The planned landing elevation can be a valley hundreds of metres
        -- away from the actual roof/hillside. Share real probes fairly and
        -- never turn an unscheduled probe into a negative observation.
        local near,localGround = nil,false
        local soldier = bot.player and bot.player.soldier
        local swimming = soldier and soldier.isSwimming==true
        local steady = math.abs(speed)<0.5 and elapsed>2
        if steady then s.settledAt=s.settledAt or now else s.settledAt=nil end
        if math.abs(speed)<4 and takeSlot(groundBudget,s,now) then
            stats.airRays += 1
            if steady and now-s.settledAt>=1.0 and RaycastManager.Raycast then
                local hit = RaycastManager:Raycast(feet+vector.create(0,1,0),feet-vector.create(0,3,0),flags)
                local y = hit and hit.position and hit.position.y
                near = y~=nil and y>=feet.y-1.3 and y<=feet.y+0.45
                localGround=near
            else
                near = RaycastManager:RaycastHits(flags, feet + vector.create(0,0.25,0),
                    feet - vector.create(0,2,0), 0.98) == true
            end
        end
        local stable = steady and ((s.floor and math.abs(feet.y-s.floor)<=1.5)
            or (s.fast and (not s.floor or feet.y<=s.floor+1.5)))
        if near or stable or swimming then
            s.contact = (s.contact or 0) + 1
            if s.contact >= 3 then
                s.state, s.inAir, bot.fall, bot.move.forward = "Alive", false, nil, 0
                s.landing,s.airResource,s.pressUntil,bot.move.parachute = nil,nil,nil,false
                s.groundSpawn=nil
                if localGround then stats.localGround+=1 end
                local surface = NavMesh:GetWaterSurface(feet)
                if swimming or (surface and surface > feet.y + 0.6) then stats.waterLandings += 1 end
                stats.landed += 1
                hasGround = true
                if phase == "Deployment" then transition("Active") end
                return false
            end
        elseif near==false or math.abs(speed)>=4 then
            s.contact = 0
        end
    end
    bot.move.parachute = s.pressUntil ~= nil and now < s.pressUntil
    return true
end

local function distance(p, c)
    return math.sqrt((p.x-c.x)^2 + (p.z-c.z)^2)
end

-- Aim well beyond the boundary. Each squad approaches a different interior sector.
local function destination(s, feet, c, key)
    local plan = s.plan
    if plan.key ~= key then
        local d = math.max(1, distance(feet, c))
        plan.ax = (feet.x-c.x)/d * 0.48 + plan.dx * 0.12
        plan.az = (feet.z-c.z)/d * 0.48 + plan.dz * 0.12
        plan.key = key
    end
    local offset = (s.offset - 0.18) * math.min(c.radius * 0.25, 18)
    return vector.create(c.x + plan.ax*c.radius - plan.dz*offset, feet.y,
        c.z + plan.az*c.radius + plan.dx*offset)
end

local function edgeBand(c)
    return math.min(60, c.radius*0.09)
end

-- Keep ordinary wandering from undoing a completed rotation. Before shrink,
-- bots already outside the announced circle can still explore the current one.
function Round.CanRoam(feet, goal, now)
    if not zone or now - zone.at > 2 then return true end
    local c = zone.current
    if zone.target and distance(feet, zone.target) <= zone.target.radius then c = zone.target end
    return distance(goal, c) <= c.radius - edgeBand(c)
end

-- Explore along a persistent heading when no resource is in range. New
-- high-value sites may interrupt exploration, never an urgent circle run.
local function abandon(s, now, reached)
    if s.site then
        s.plan.recent[s.site.key] = now + (reached and 75 or 30)
        if reached then stats.visits += 1 end
    end
    s.site, s.search, s.searchAt, s.retry, s.seeking = nil, nil, now, 0, false
    s.captureHold, s.captureSiteKey, s.captureProgress, s.captureStrength = nil,nil,nil,nil
    s.captureAt,s.captureElapsed,s.captureStep = nil,nil,nil
    s.upgrade = nil
    s.resetNavigation = true
    s.heading = (s.heading or 0) + 1.35
end

function Round.Search(bot, feet, now, water)
    local s = bot.dakar
    if s.rotating then return nil end
    s.captureHold = nil
    s.heading = s.heading or math.atan2(s.plan.dz, s.plan.dx)
    local failed = bot.nav and bot.nav.failed or 0
    local routeActive = s.routeActive
    s.routeActive = nil
    s.seeking = s.site ~= nil
    if s.site and Resources.CaptureComplete(s.site,bot.player.teamId) then
        abandon(s, now, true)
    elseif s.site and (not Resources.Follow(s.site, now) or not Round.CanRoam(feet, s.site.at, now)
        or not Resources.WantsSite(s,s.site)
        or (s.site.capture and (not s.site.enabled or s.site.locked or s.site.captureEnabled==false))
        or Resources.IsDeep(s.site,now,water)) then
        abandon(s, now, false)
    elseif s.site and s.site.capture and Resources.CaptureInside(s.site,feet,bot.player.id) then
        s.captureHold = true
        if s.captureSiteKey~=s.site.key then
            s.captureSiteKey,s.captureStrength,s.captureElapsed,s.captureStep = s.site.key,0.35,0,0
            s.captureProgress = s.site.captureProgress or 0
        end
        local elapsed = math.clamp(now-(s.captureAt or now),0,0.5)
        if not s.site.contested then s.captureElapsed += elapsed end
        s.captureAt = now
        local progress = s.site.captureProgress
        -- Current hosts expose occupancy and completion, but may omit the
        -- numeric meter. In that case uninterrupted uncontested occupancy
        -- strengthens commitment every five seconds without faking progress.
        local step = type(progress)=="number" and math.floor(progress/0.1+1e-6)
            or math.floor(s.captureElapsed/5)
        if step>s.captureStep then
            s.captureStrength = math.min(1,s.captureStrength+(step-s.captureStep)*0.2)
            s.captureStep = step
        end
        s.search, s.searchAt, s.retry = nil, now+0.25, 0
        return nil
    elseif s.site and not s.site.capture and distance(feet, s.site.at) < 12 then
        abandon(s, now, true)
    end
    s.captureAt = nil
    local approaching = false
    if s.search then
        local left = distance(feet, s.search)
        approaching = left < 14
        if left < 4 or not Round.CanRoam(feet, s.search, now) then
            s.search, s.searchAt, s.retry = nil, now, 0
        elseif routeActive == false then
            -- Combat, revive, regroup and other field actions can temporarily
            -- own movement. Rebase the search distance when the route resumes
            -- so that another action's movement is not counted as a failed leg.
            s.checkedAt, s.leftToGoal, s.searchFailed = now, left, failed
        elseif (now - s.checkedAt >= 4 or (failed > s.searchFailed and now-s.checkedAt >= 1.5))
            and left >= s.leftToGoal-2 then
            -- A failed global path still permits forward movement via local
            -- steering. Keep that movement until there is no real progress.
            stats.detours += 1
            s.resetNavigation = true
            s.search, s.searchAt, s.retry = nil, now, (s.retry or 0)+1
            if s.retry >= 3 then abandon(s, now, false) end
        elseif now-s.checkedAt >= 4 then
            s.checkedAt, s.leftToGoal, s.retry = now, left, 0
        end
    end
    -- Rechecking nearby resources while already moving must never use a
    -- projection slot needed by an idle runner. Keep the current waypoint
    -- while waiting for a turn and prefetch the next leg before arrival.
    if s.search and approaching and now < (s.lookAheadAt or 0) then return s.search end
    if s.search and not approaching and not s.upgrade then
        if now < (s.searchAt or 0) or (s.site and Resources.Priority(s,s.site)>=(Resources.Need(s) and 4 or 3))
            or not takeSlot(upgradeBudget,s,now) then return s.search end
        s.searchAt = now + 4 + bot.player.id%7*0.2
        local site = Resources.Pick(s,feet,now,Round.CanRoam,water)
        if not site or (s.site and Resources.Priority(s,site)<=Resources.Priority(s,s.site)) then return s.search end
        s.upgrade = site
    end
    if not s.search and now < (s.searchAt or 0) then return nil end
    if not takeSlot(searchBudget,s,now) then return s.search end
    s.lookAheadAt = now+0.75
    s.searchAt = now + 0.3 + bot.player.id%7*0.04
    if not s.site or Resources.Priority(s,s.site)<(Resources.Need(s) and 4 or 3) then
        local site = s.upgrade
        if not site or not Resources.Valid(site,now) or not Round.CanRoam(feet,site.at,now) then
            site = Resources.Pick(s, feet, now, Round.CanRoam,water)
        end
        if site and (not s.site or Resources.Priority(s,site)>Resources.Priority(s,s.site)) then
            s.site, s.search, s.retry, s.seeking = site, nil, 0, true
            s.resetNavigation = true
            stats.assignments += 1
        end
    end
    s.upgrade = nil
    local target = s.site and s.site.at
    local radius = 85
    if not target and zone and now-zone.at <= 2 then
        local c = zone.target or zone.current
        radius = math.clamp(c.radius*0.55, 4, 85)
        if distance(feet,c) > c.radius * 0.65 and (s.retry or 0) == 0 then
            s.heading = math.atan2(c.z-feet.z,c.x-feet.x) + s.plan.dx*0.7
        end
    end
    local angle = target and math.atan2(target.z-feet.z,target.x-feet.x) or s.heading
    local retry = s.retry or 0
    angle += retry == 1 and 0.65 or retry == 2 and -0.65 or 0
    local step = math.min(target and distance(feet,target) or radius, retry == 0 and 95 or (retry == 1 and 45 or 22))
    local probe = feet + vector.create(math.cos(angle)*step, 0, math.sin(angle)*step)
    if target and retry == 0 and distance(feet,target) <= step then probe = target end
    local goal
    if NavMesh:IsAvailable() then
        goal = NavMesh:Snap(probe)
    else
        goal = feet + (probe-feet)*math.min(1, 18/math.max(1, step))
    end
    if goal and distance(feet,goal) > 3 and distance(probe,goal) <= math.max(8,step*0.45)
        and Round.CanRoam(feet,goal,now)
        and not Game:IsOutsideCombatArea(goal,bot.player.teamId) and not water.IsDeep(goal) then
        s.search, s.checkedAt, s.searchFailed = goal, now, failed
        s.leftToGoal, s.searchAt = distance(feet,goal), now+3+bot.player.id%7*0.2
        if not target then s.heading = angle + s.plan.dz*0.45 end
        return goal
    end
    s.retry = retry+1
    if s.retry >= 3 then
        abandon(s, now, false)
        s.searchAt = now + 0.4
    end
    return s.search
end

-- Interior hand-off keeps the active route until Search acquires a new one.
local function finishRotation(s, feet, now, failed)
    if s.goal and distance(feet,s.goal) > 5 and Round.CanRoam(feet,s.goal,now) then
        s.search, s.checkedAt, s.searchFailed = s.goal, now, failed
        s.leftToGoal = distance(feet,s.goal)
    else
        s.resetNavigation = true
    end
    s.rotating, s.goal, s.searchAt = false, nil, now
end

-- A single projection per shared slot. If the inner shoreline is blocked,
-- test short steps parallel to it instead of cycling through the same water.
local angles = { 0, 0.5, -0.5, 0.98, -0.98, 0, 1.46, -1.46, 1.57, -1.57 }
local strides = { 100, 65, 65, 36, 36, 20, 24, 24, 12, 12 }
function Round.Goal(bot, feet, now, water)
    local s = bot.dakar
    s.position = feet
    if not zone or now - zone.at > 2 then
        s.rotating, s.goal, s.outside, s.edge = false, nil, nil, nil
        return nil
    end
    local c = zone.target or zone.current
    local gap = distance(feet,c) - c.radius
    local depth = math.min(120, c.radius*0.20)
    local currentGap = distance(feet,zone.current)-zone.current.radius
    local key = zone.index*2 + (zone.target and 1 or 0)
    local failed = bot.nav and bot.nav.failed or 0
    s.outside = gap > 0
    s.edge = gap <= 0 and gap > -edgeBand(c)
    local urgent = currentGap > -edgeBand(zone.current) or zone.stage >= 3
        or (zone.left >= 0 and gap/4.5 + 12 >= zone.left)
    -- Enter at the outer band even for a bot that landed just inside.
    -- A runner remains committed through the wider inner band.
    if gap <= -depth or (not s.rotating and not s.edge and (gap <= 0 or not urgent)) then
        if s.rotating then finishRotation(s,feet,now,failed) end
        return nil
    end

    local fresh = s.key ~= key or not s.rotating
    if fresh then
        s.key, s.nextPlan, s.goal, s.candidate = key, now, nil, 1
        s.rotating, s.previous, s.progressAt, s.gap = true, feet, now, gap
        s.resetNavigation = true
        s.search, s.site, s.seeking, s.retry, s.searchAt, s.upgrade = nil, nil, false, 0, now, nil
        s.captureHold,s.captureSiteKey,s.captureStrength,s.captureAt = nil,nil,nil,nil
        bot.roamGoal = nil
    else
        local elapsed = now-s.progressAt
        if failed > (s.failed or 0) then stats.failedPath += 1 end
        local blocked = failed > s.baseFailed and elapsed >= 1.5
        if s.goal and (elapsed >= 5 or blocked) then
            local moved = distance(feet, s.previous)
            if moved < 3 or (gap > s.gap-2 and not s.alongShore) then
                stats.stalled += 1
                s.candidate = s.candidate % #angles + 1
                s.goal, s.nextPlan, s.resetNavigation = nil, now, true
            else
                s.candidate = 1
            end
            s.previous, s.progressAt, s.gap, s.baseFailed = feet, now, gap, failed
        end
    end
    if fresh then s.baseFailed = failed end
    s.failed = failed
    if s.goal and (distance(feet,s.goal) < math.min(6,depth*0.25)
        or distance(s.goal,c) > c.radius + gap + 3) then
        s.goal, s.nextPlan, s.candidate = nil, now, 1
    end
    if now < s.nextPlan and (not s.goal or distance(feet,s.goal)>14
        or now < (s.prefetchAt or 0)) then return s.goal end
    if not takeSlot(rotationBudget,s,now) then return s.goal end
    s.prefetchAt = now + 0.75
    local shore = s.candidate >= 7
    local dest = shore and c or destination(s, feet, c, key)
    local length = math.max(0.01,distance(feet,dest))
    local angle = math.atan2(dest.z-feet.z,dest.x-feet.x)
        + angles[s.candidate] * (bot.player.id%2 == 0 and -1 or 1)
    local step = math.min(length, strides[s.candidate])
    local mesh = NavMesh:IsAvailable()
    if not mesh then step = math.min(18, step) end
    local probe = feet + vector.create(math.cos(angle)*step,0,math.sin(angle)*step)
    local snap = probe
    if mesh then
        stats.snaps += 1
        snap = NavMesh:Snap(probe)
    end
    if not snap or distance(probe,snap) > math.max(8,step*0.45) then
        stats.offMesh += 1
    elseif Game:IsOutsideCombatArea(snap, bot.player.teamId) then
        stats.outside += 1
    elseif water.IsDeep(snap) then
        stats.wet += 1
    else
        local nextGap = distance(snap,c) - c.radius
        local lateral = shore and nextGap <= gap+2 and (gap > 0 or nextGap <= 0)
        if (nextGap < gap or lateral) and distance(snap,feet) > math.min(3,depth*0.1) then
            if not s.goal then
                s.previous, s.progressAt, s.gap, s.baseFailed = feet, now, gap, failed
            end
            s.goal, s.alongShore = snap, shore
            s.nextPlan = now + 5.5 + bot.player.id%7*0.2
            if shore then stats.shore += 1 end
            return s.goal
        end
    end
    if mesh then stats.misses += 1 end
    s.candidate = s.candidate % #angles + 1
    s.nextPlan = now + 0.2 + bot.player.id%11*0.02
    return s.goal
end

-- A kit name alone cannot identify the spawned body. Sample only published
-- server entity data and count both humans and bots without player details.
local function bodyCounts()
    local it=EntityManager:GetIterator("ServerSoldierEntity")
    local dakar,standard,unknown=0,0,0
    for _=1,80 do
        local e=it:Next()
        if not e then break end
        local data=e.data
        local id=data and tostring(data.instanceGuid):lower():match("%x%x%x%x%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%-%x%x%x%x%x%x%x%x%x%x%x%x")
        if id=="e6dda141-df49-b03a-1b24-26056fe4ba95" then dakar+=1
        elseif id=="5fb33f98-e1d7-45b0-a7f0-b9e2f25d0590" then standard+=1
        else unknown+=1 end
    end
    return dakar,standard,unknown
end

function Round.Report(now, bots, elapsed)
    worst = math.max(worst or 0, elapsed)
    if not locked or now < nextReport then return end
    nextReport = now + 8
    local counts = { Waiting=0, OnPlane=0, FreeFall=0, Parachuting=0, Alive=0, Downed=0 }
    local rotating, outside, aircraft = 0, 0, 0
    local edge, stopped, noGoal, exploring = 0, 0, 0, 0
    local armed, empty, moving, held, approaching = 0, 0, 0, 0, 0
    local sampled,components,readable,primary,secondary,placeholders,unknown,rounds = 0,0,0,0,0,0,0,0
    local dakarKits,untouched,meleeHand,meleeLocked,emptyLists,utility,doorOpens = 0,0,0,0,0,0,0
    local explicitBody,teamBody,preselected=0,0,0
    for id in pairs(transports) do if id ~= "route" then aircraft += 1 end end
    for _, bot in ipairs(bots) do
        local s = bot.dakar
        if s and counts[s.state] then counts[s.state] += 1 end
        if s then doorOpens += s.doorOpens or 0 end
        if s and s.state == "Alive" then
            local plan = bot.dakarLoadout
            if plan and plan.native then
                dakarKits+=1
                if plan.explicitBody then explicitBody+=1 elseif plan.teamBody then teamBody+=1 end
                if plan.preselected then preselected+=1 end
                if plan.overrides==0 then untouched+=1 end
            end
            if bot.meleeOnly then meleeLocked+=1 end
            local inv = s.inv
            if inv and inv.mask then
                if inv.current==7 then meleeHand+=1 end
                if inv.readable and inv.mask==0 then emptyLists+=1 end
                if bit32.band(inv.mask,2^8+2^10)~=0 then utility+=1 end
                sampled += 1
                if inv.component then components += 1 end
                if inv.readable then readable += 1 end
                if inv.mask%2==1 then primary += 1 end
                if inv.mask%4>=2 then secondary += 1 end
                placeholders += inv.placeholders
                unknown += inv.unknown
                rounds += inv.rounds
            end
            if s.armed then armed += 1
            elseif s.inv and (s.inv.firearms or 0)>0 then empty += 1 end
            if s.walking then moving += 1 end
            if s.branch=="combat hold" then held += 1 end
            if s.item then approaching += 1 end
            if s.rotating then rotating += 1 end
            if s.outside then outside += 1 end
            if s.edge then edge += 1 end
            if s.search then exploring += 1 end
            if not s.goal and not s.search and not s.item and not s.follow and not s.hunt then noGoal += 1 end
            if s.position and s.lastReport and distance(s.position,s.lastReport) < 3 then stopped += 1 end
            s.lastReport = s.position
        end
    end
    local mesh = NavMesh:IsAvailable()
    local layers = mesh and NavMesh.GetLayerCount and NavMesh:GetLayerCount() or 0
    log(string.format("Firestorm flight: planes=%d progress=%.2f waiting=%d aboard=%d boarded=%d refused=%d safe=%d blocked=%d sea=%d area=%d",
        math.max(aircraft, #planes), route and route.t or -1, counts.Waiting, counts.OnPlane, stats.boarded, stats.refused,
        stats.safe, stats.blocked, stats.sea, stats.invalidArea))
    log(string.format("Firestorm jump: attempts=%d exits=%d native=%d drops=%d dropRetries=%d dropFailures=%d jumps=%d airborne=%d chute=%d landing=%d water=%d resourceTargets=%d rays=%d localGround=%d",
        stats.attempts, stats.exits, stats.nativeExits, stats.drops, stats.dropRetries, stats.dropFailures, stats.jumps, counts.FreeFall + counts.Parachuting,
        stats.chutes, stats.landed, stats.waterLandings, stats.airResources, stats.airRays,stats.localGround))
    if counts.OnPlane > 0 or counts.FreeFall + counts.Parachuting > 0 or not stats.reportedLanding then
        log(string.format("Firestorm schedule: elapsed=%.2f firstExit=%.2f lastExit=%.2f presses=%d minDelay=%.2f maxDelay=%.2f glideRays=%d wetGlides=%d corrections=%d",
            now-roundAt, stats.firstExit or -1, stats.lastExit or -1, stats.presses or 0, stats.minDelay or -1, stats.maxDelay or -1,
            stats.glideRays,stats.wetGlides,stats.corrections))
        stats.reportedLanding = stats.landed > 0
    end
    log(string.format("Firestorm movement: stage=%d outside=%d rotating=%d alive=%d downed=%d eliminated=%d preLanding=%d missing=%d",
        zone and zone.stage or 0, outside, rotating, counts.Alive, counts.Downed, stats.eliminated, stats.airLosses, stats.missing))
    log(string.format("Firestorm navigation: mesh=%d layers=%d probes=%d misses=%d offMesh=%d area=%d wet=%d failedPath=%d stalled=%d",
        mesh and 1 or 0, layers, stats.snaps, stats.misses, stats.offMesh, stats.outside, stats.wet, stats.failedPath, stats.stalled))
    log(string.format("Firestorm timings: reads=%d load=%.2f peak=%.2fms vehicles=%.2f world=%.2f discover=%.2f snapshot=%.2f bots=%.2f terrain=%.2f exit=%.2f",
        stats.reads, load, worst*1000, peaks.vehicles or 0, peaks.world or 0, peaks.discover or 0,
        peaks.snapshot or 0, peaks.bots or 0, peaks.terrain or 0, peaks.exit or 0))
    if hasGround then
        log(string.format("Firestorm travel: edge=%d exploring=%d noGoal=%d under3m=%d shore=%d",
            edge, exploring, noGoal, stopped, stats.shore))
        local active, special, errors, guns, ammo = Resources.Count(now)
        log(string.format("Firestorm resources: sites=%d special=%d assignments=%d visits=%d detours=%d errors=%d scan=%.2fms guns=%d ammo=%d",
            active, special, stats.assignments, stats.visits, stats.detours, errors, peaks.resources or 0,guns,ammo))
        local m = Resources.Metrics()
        log(string.format("Firestorm crates: prompts=%d anchors=%d retries=%d interrupted=%d noDrop=%d handoffs=%d opened=%d sideSteps=%d",
            m.boxPrompts,m.boxAnchors,m.boxRetries,m.boxInterrupted,m.boxNoDrop,m.handoffs,m.containerGains,m.sideSteps))
        log(string.format("Firestorm supply: secondTries=%d select=%d submitted=%d secondGains=%d swaps=%d gunRetry=%d retryGains=%d liveAfter=%d spentAfter=%d unknownAfter=%d ammoMatch=%d ammoOther=%d ammoUnknown=%d ammoNoChange=%d",
            m.secondTries,m.secondSelect,m.secondSubmitted,m.secondGains,m.secondSwaps,m.gunRetry,m.gunRetryGains,
            m.gunLiveAfterGain,m.gunSpentAfterGain,m.gunUnknownAfterGain,m.ammoMatched,m.ammoOther,m.ammoUnknown,m.ammoNoChange))
        local gear={}
        for _,kind in ipairs({"health","armor","vest","backpack","gadget","throwable"}) do
            local g=m.gear[kind]
            table.insert(gear,string.format("%s=%d/%d/%d/%d/%d",kind,g.tries,g.submitted,g.gains,g.gone,g.unreadable))
        end
        log("Firestorm gear: "..table.concat(gear," "))
        log(string.format("Firestorm field: armed=%d moving=%d hold=%d approaching=%d details=%d unknown=%d attempts=%d gains=%d doors=%d heal=%d plate=%d recover=%d",
            armed,moving,held,approaching,m.details,m.unknown,m.attempts,m.confirmed,m.doors,m.heal,m.plate,m.recover))
        log(string.format("Firestorm pickup: empty=%d selected=%d interactions=%d aim=%d/%d ready=%d gunReads=%d ammoReads=%d hints=%d suppressed=%d unplaced=%d visual=%d weaponAssets=%d ammoTypes=%d ammoClasses=%d rangeData=%d angleData=%d durationData=%d gunTries=%d ammoTries=%d boxes=%d boxGains=%d pressed=%d retries=%d noChange=%d gunGains=%d ammoGains=%d blocked=%d",
            empty,m.selected,m.interactionEntities,m.aimPasses,m.aimChecks,m.inputReady,m.gunReads,m.ammoReads,m.hints,m.suppressed,m.unplaced,m.visualAssets,m.weaponAssets,m.ammoTypes,m.ammoClasses,
            m.interactionDistances,m.interactionAngles,m.interactionDurations,
            m.gunTries,m.ammoTries,m.containerTries,m.containerGains,m.presses,m.retries,m.timeouts,m.gunGains,m.ammoGains,m.blocked))
        log(string.format("Firestorm inventory: sampled=%d components=%d lists=%d primary=%d secondary=%d placeholders=%d unknownSlots=%d rounds=%d handoffs=%d looseBlocked=%d loosePresses=%d levels=%d/%d looseLevels=%d/%d slotChanges=%d autoGains=%d gunNoList=%d gunNoSlots=%d gunNoChange=%d lootErrors=%d",
            sampled,components,readable,primary,secondary,placeholders,unknown,rounds,m.handoffs,m.looseBlocked,
            m.loosePresses,m.levelSeen,m.levelChecks,m.looseSeen,m.looseChecks,m.slotChanges,m.autoGains,
            m.gunNoList,m.gunNoSlots,m.gunNoChange,m.lootErrors))
        log(string.format("Firestorm kit: dakar=%d untouched=%d meleeHand=%d meleeLocked=%d emptyLists=%d utility=%d taps=%d gunPaired=%d gunUnverified=%d gunStillThere=%d gunMissing=%d gunUntracked=%d gunHandOnly=%d doorOpens=%d",
            dakarKits,untouched,meleeHand,meleeLocked,emptyLists,utility,m.taps,m.gunPaired,m.gunUnverified,
            m.gunStillThere,m.gunMissing,m.gunUntracked,m.gunHandOnly,doorOpens))
        local ok,dakar,standard,unknown=pcall(bodyCounts)
        log(string.format("Firestorm focus: gunLoose=%d gunBlank=%d gunMelee=%d settleResets=%d movedBeforeUse=%d aimNoHand=%d aimUnavailable=%d",
            m.gunLoose,m.gunBlank,m.gunMelee,m.settleResets,m.movedBeforeUse,m.aimNoHand,m.aimUnavailable))
        log(string.format("Firestorm native loot: inspected=%d spent=%d submitted=%d gunSubmitted=%d skipped=%d legacy=%d mismatch=%d phaseDenied=%d actorDenied=%d itemGone=%d tooFar=%d occluded=%d unsupportedLoot=%d nativeErrors=%d",
            m.inspected,m.spent,m.submitted,m.gunSubmitted,m.nativeSkipped,m.legacy,m.mismatch,
            m.phaseDenied,m.actorDenied,m.itemGone,m.tooFar,m.occluded,m.unsupportedLoot,m.nativeErrors))
        log(string.format("Firestorm alignment: aimError=%d aimMissing=%d aimInvalid=%d crouchRequested=%d crouchMiss=%d",
            m.aimError,m.aimMissing,m.aimInvalid,m.crouchRequested,m.crouchMiss))
        if m.nativeSkipped>0 then
            log(string.format("Firestorm skipped: lostAim=%d notOnFoot=%d inventoryChanged=%d lostItem=%d shifted=%d blockedAgain=%d",
                m.lostAim,m.notOnFoot,m.inventoryChanged,m.lostItem,m.shifted,m.blockedAgain))
        end
        log(string.format("Firestorm body: explicit=%d team=%d spawner=%d dakarBodies=%d standardBodies=%d unknownBodies=%d aimRead=%d aimInCone=%d aimCentered=%d preselected=%d crouchUses=%d",
            explicitBody,teamBody,dakarKits-explicitBody-teamBody,ok and dakar or -1,ok and standard or -1,
            ok and unknown or -1,m.aimRead,m.aimInCone,m.aimCentered,preselected,m.crouchUses))
    end
    table.clear(peaks)
    worst = 0
end

return Round
