-- Server simulation only. State belongs to one map/round, never to a reusable player ID.
local Round = {}
local Resources = require('FirestormResources')
local nextSearch
local phase, locked, plans, zone, route, planes, stats
local nextRead, nextReport, nextBoard, nextExit, nextSnap, flightAt, lastFlight
local log, load, worst, lastZone, lastSignal, previousRoute, movingAt, flightVehicle
local transports, nextTerrain, nextAirRay, hasGround, peaks, priority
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

function Round.Reset(bots, notice, over)
    for _, bot in ipairs(bots) do bot.dakar = nil end
    phase, locked, plans, zone, route, planes = nil, false, {}, nil, nil, {}
    nextRead, nextReport, nextBoard, nextExit, nextSnap = 0, 0, 0, 0, 0
    log, load, worst, lastZone, lastSignal = notice, 0, 0, nil, nil
    flightAt, lastFlight, previousRoute, movingAt, flightVehicle = nil, nil, nil, nil, nil
    transports, nextTerrain, nextAirRay, hasGround, peaks = {}, 0, 0, false, {}
    Resources.Reset()
    priority, nextSearch = nil, 0
    stats = { assignments=0, visits=0, detours=0, boarded=0, refused=0, attempts=0, exits=0, jumps=0, drops=0, landed=0,
        safe=0, blocked=0, sea=0, invalidArea=0, nativeExits=0, waterLandings=0, airLosses=0, missing=0, airRays=0, failedPath=0, offMesh=0, outside=0, wet=0,
        chutes=0, eliminated=0, snaps=0, misses=0, reads=0, stalled=0 }
    if notice then transition(over and "RoundOver" or "Loading") end
end

function Round.Locked()
    return locked
end

local function lock(bots, now)
    if locked then return end
    locked = true
    transition("Deployment")
    nextReport = now + 5
    stats.participants = #bots
    for _, bot in ipairs(bots) do
        local player = bot.player
        local plan = plans[player.teamId]
        if not plan then
            local angle = math.random() * math.pi * 2
            plan = { fraction = 0.26 + math.random() * 0.44, order = 0,
                dx = math.cos(angle), dz = math.sin(angle) }
            plans[player.teamId] = plan
        end
        bot.dakar = { state="Waiting", plan=plan, offset=plan.order * 0.12,
            hangar=bot.dakar and bot.dakar.hangar, tries=0, nextTry=0, boards=0 }
        plan.order += 1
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
end

local function jumpDue(s, now, team, vehicle)
    if not flightAt then return false end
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
    -- A human leader may choose the first safe stretch. Even followers must
    -- pass both land checks. No timeout can override the coastal checks.
    local measured = route and movingAt and now-movingAt <= 0.5
    if measured and (route.t < 0.12 or route.t > 0.88) then return false end
    if not plan.jump then
        local due = measured and route.t >= plan.fraction
            or not measured and inland >= 120 + (plan.fraction-0.26)*1200
        local late = measured and route.t >= 0.76 or not measured and inland >= 760
        if plan.leaderLeft or (inland >= 60 and (late or (not plan.leaderAboard and due))) then
            plan.jump = now
        end
    end
    s.landing, s.floor = track.ahead, math.max(track.ground.y, track.ahead.y)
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
    if locked and hasGround then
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
    if s.boards >= 4 or now < nextBoard or now < s.nextTry then return end
    local chosen
    for _, plane in ipairs(planes) do
        if plane.vehicle.isValid and #plane.free > 0 then
            if s.plan.plane == plane.vehicle.uniqueId then chosen = plane break end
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

local function falling(s, now)
    s.state, s.left, s.checkAt = "FreeFall", now, now + 0.4
    s.inAir = true
    s.hangar, s.missing = nil, nil
    stats.jumps += 1
end

-- Only deploy once. Hangar cleanup is not death. A downed body can be
-- revived by the game, but a confirmed elimination never requests a spawn.
function Round.Observe(bot, soldier, body, now, spawner, manDown)
    local s, p = bot.dakar, bot.player
    if not s or s.state == "Eliminated" then return end
    if soldier and s.accepted and bot.pendingLoadout then spawner.FinishBoarding(bot, soldier) end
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
                end
                peak("exit", started)
            end
            return
        elseif s.state == "OnPlane" then
            if not p.inVehicle then
                if not s.requested then stats.nativeExits += 1 end
                falling(s, now)
                s.departed = true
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
            if not body and not p.soldier and not s.accepted and route and route.t > 0 and route.t < 1
                and movingAt and now - movingAt < 0.5
                and now >= s.nextTry and s.tries < 3 and jumpDue(s, now, p.teamId) and now >= nextExit then
                nextExit, s.nextTry, s.tries = now + 0.08*(1+load), now + 0.8, s.tries + 1
                if spawner.DropFromFlight(bot, route) then
                    stats.drops += 1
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
        if now - s.missing >= (s.departed and 8 or (s.inAir and 3 or 1)) then
            if s.inAir then stats.airLosses += 1 end
            if not body then stats.missing += 1 end
            s.state, s.goal, s.rotating = "Eliminated", nil, false
            stats.eliminated += 1
        end
    end
end

-- Use the soldier's actual change in height. A key press alone does not
-- prove that the canopy opened. Ground contact must persist across samples.
function Round.Air(bot, tf, now, dt, steering, flags)
    local s = bot.dakar
    if s.state == "Alive" then return false end
    if s.state ~= "FreeFall" and s.state ~= "Parachuting" then return true end
    local feet = tf.trans
    local elapsed = now - s.left
    if s.landing then
        local dx, dz = s.landing.x - feet.x, s.landing.z - feet.z
        local d2 = dx*dx + dz*dz
        if d2 > 12^2 then
            steering.Face(bot, tf, dx, dz, dt)
            bot.move.forward = d2 > 45^2 and 0.8 or 0.35
        else
            bot.move.forward = 0
        end
    else
        steering.Face(bot, tf, s.plan.dx, s.plan.dz, dt)
        bot.move.forward = 0.35
    end
    if now >= s.checkAt then
        s.checkAt = now + 0.18 + load * 0.08
        local speed = s.y and (feet.y-s.y)/math.max(0.01, now-s.at) or 0
        s.y, s.at = feet.y, now
        if speed < -7 then s.fast = true end
        if s.fast and speed >= -7 and speed < -0.5 and s.state == "FreeFall" then
            s.state = "Parachuting"
            stats.chutes += 1
        end
        -- The ordinary infantry fall helper raycasts every think at high
        -- speed. Here every entrant started in flight and shares a ray budget.
        -- Use the higher of the two land samples and allow extra clearance
        -- at speed. An unobserved exit has no floor estimate, so open early.
        local low = not s.floor or feet.y-s.floor < 110 + math.max(0,-speed)*2
        if speed < -7 and elapsed >= 0.65 and (low or elapsed >= 5) and not s.pressed then
            s.pressed, s.pressUntil = now, now + 0.15
        elseif speed < -10 and s.pressed and s.state == "FreeFall" and not s.retried and now - s.pressed >= 0.85 then
            s.retried, s.pressUntil = true, now + 0.15
        end
        local near = false
        if speed > -4 and now >= nextAirRay then
            nextAirRay = now + 0.02 * (1+load)
            stats.airRays += 1
            near = RaycastManager:RaycastHits(flags, feet + vector.create(0,0.25,0),
                feet - vector.create(0,2,0), 0.98) == true
        end
        local stable = math.abs(speed) < 0.5 and elapsed > 2
            and (not s.floor or feet.y <= s.floor + 15)
        if (near and speed > -4) or stable then
            s.contact = (s.contact or 0) + 1
            if s.contact >= 3 then
                s.state, s.inAir, bot.fall, bot.move.forward = "Alive", false, nil, 0
                local surface = NavMesh:GetWaterSurface(feet)
                if surface and surface > feet.y + 0.6 then stats.waterLandings += 1 end
                stats.landed += 1
                hasGround = true
                if phase == "Deployment" then transition("Active") end
                return false
            end
        else
            s.contact = 0
        end
    end
    bot.move.parachute = s.pressUntil ~= nil and now < s.pressUntil
    return true
end

local function distance(p, c)
    return math.sqrt((p.x-c.x)^2 + (p.z-c.z)^2)
end

-- One squad direction, biased toward the near side of the target. Remaining
-- in the interior is sufficient. Avoid oscillating around the moving edge.
local function destination(s, feet, c, key)
    local plan = s.plan
    if plan.key ~= key then
        local d = math.max(1, distance(feet, c))
        plan.ax = (feet.x-c.x)/d * 0.62 + plan.dx * 0.12
        plan.az = (feet.z-c.z)/d * 0.62 + plan.dz * 0.12
        plan.key = key
    end
    local offset = (s.offset - 0.18) * math.min(c.radius * 0.25, 18)
    return vector.create(c.x + plan.ax*c.radius - plan.dz*offset, feet.y,
        c.z + plan.az*c.radius + plan.dx*offset)
end

-- Keep ordinary wandering from undoing a completed rotation. Before shrink,
-- bots already outside the announced circle can still explore the current one.
function Round.CanRoam(feet, goal, now)
    if not zone or now - zone.at > 2 then return true end
    local c = zone.current
    if zone.target and distance(feet, zone.target) <= zone.target.radius then c = zone.target end
    return distance(goal, c) <= c.radius - math.min(8, c.radius * 0.08)
end

-- Explore along a persistent heading when no resource is in range. New
-- high-value sites may interrupt exploration, never an urgent circle run.
local function abandon(s, now, reached)
    if s.site then
        s.plan.recent[s.site.key] = now + (reached and 75 or 30)
        if reached then stats.visits += 1 end
    end
    s.site, s.search, s.searchAt, s.retry, s.seeking = nil, nil, now, 0, false
    s.resetNavigation = true
    s.heading = (s.heading or 0) + 1.35
end

function Round.Search(bot, feet, now, water)
    local s = bot.dakar
    if s.rotating then return nil end
    s.heading = s.heading or math.atan2(s.plan.dz, s.plan.dx)
    local failed = bot.nav and bot.nav.failed or 0
    s.seeking = s.site ~= nil
    if s.site and (not Resources.Valid(s.site, now) or not Round.CanRoam(feet, s.site.at, now)) then
        abandon(s, now, false)
    elseif s.site and distance(feet, s.site.at) < 12 then
        abandon(s, now, true)
    end
    if s.search then
        local left = distance(feet, s.search)
        if left < 5 or not Round.CanRoam(feet, s.search, now) then
            s.search, s.searchAt, s.retry = nil, now, 0
        elseif failed > s.searchFailed or (now - s.checkedAt >= 4 and left >= s.leftToGoal-2) then
            stats.detours += 1
            s.resetNavigation = true
            s.search, s.searchAt, s.retry = nil, now, (s.retry or 0)+1
            if s.retry >= 3 then abandon(s, now, false) end
        elseif now-s.checkedAt >= 4 then
            s.checkedAt, s.leftToGoal, s.retry = now, left, 0
        end
    end
    if now < (s.searchAt or 0) or now < nextSearch then return s.search end
    -- A special destination cannot be upgraded. Keep following it.
    if s.search and s.site and s.site.rank == 3 then return s.search end
    nextSearch = now + 0.025*(1+load)
    s.searchAt = now + 0.3 + bot.player.id%7*0.04
    if not s.site or s.site.rank < 3 then
        local site = Resources.Pick(s, feet, now, Round.CanRoam)
        if site and (not s.site or site.rank > s.site.rank) then
            s.site, s.search, s.retry, s.seeking = site, nil, 0, true
            s.resetNavigation = true
            stats.assignments += 1
        end
    end
    if s.search then
        s.searchAt = now + 3 + bot.player.id%7*0.2
        return s.search
    end
    local target = s.site and s.site.at
    local radius = 85
    if not target and zone and now-zone.at <= 2 then
        local c = zone.target or zone.current
        radius = math.clamp(c.radius*0.55, 4, 85)
        if distance(feet,c) > c.radius * 0.65 then
            s.heading = math.atan2(c.z-feet.z,c.x-feet.x) + s.plan.dx*0.7
        end
    end
    local angle = target and math.atan2(target.z-feet.z,target.x-feet.x) or s.heading
    local retry = s.retry or 0
    angle += retry == 1 and 0.65 or retry == 2 and -0.65 or 0
    local step = math.min(target and distance(feet,target) or radius, retry == 0 and 95 or 45)
    local probe = feet + vector.create(math.cos(angle)*step, 0, math.sin(angle)*step)
    if target and retry == 0 and distance(feet,target) <= step then probe = target end
    local goal
    if NavMesh:IsAvailable() then
        goal = NavMesh:Snap(probe)
    else
        goal = feet + (probe-feet)*math.min(1, 18/math.max(1, step))
    end
    if goal and distance(feet,goal) > 3 and Round.CanRoam(feet,goal,now)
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
    return nil
end

-- Try progressively shorter left/right detours. Each attempt consumes one
-- shared slot, including failed projections. Never retry a whole fan per tick.
local bends = { 0, 0.55, -0.55, 1.3, -1.3, 0 }
local strides = { 100, 65, 65, 36, 36, 20 }
function Round.Goal(bot, feet, now, water)
    local s = bot.dakar
    if not zone or now - zone.at > 2 then
        s.rotating, s.goal, s.outside = false, nil, nil
        return nil
    end
    local c = zone.target or zone.current
    local margin = math.min(18, c.radius*0.12)
    local gap = distance(feet, c) - c.radius
    s.outside = gap > 0
    local urgent = distance(feet, zone.current) > zone.current.radius
        or zone.stage >= 3 or (zone.left >= 0 and gap/4.5 + 12 >= zone.left)
    if gap <= -margin or (not s.rotating and (gap <= 0 or not urgent)) then
        if s.rotating then s.resetNavigation = true end
        s.rotating, s.goal = false, nil
        return nil
    end
    local key = zone.index*2 + (zone.target and 1 or 0)
    local failed = bot.nav and bot.nav.failed or 0
    local fresh = s.key ~= key or not s.rotating
    if fresh then
        s.key, s.nextPlan, s.goal, s.candidate = key, now, nil, 1
        s.rotating, s.previous, s.progressAt, s.gap = true, feet, now, gap
        s.resetNavigation = true
        s.search, s.site, s.seeking, s.retry, s.searchAt = nil, nil, false, 0, now
        bot.roamGoal = nil
    elseif now - s.progressAt >= 5 then
        if distance(feet, s.previous) < 3 or gap > s.gap - 2 then
            stats.stalled += 1
            s.resetNavigation = true
            s.candidate = s.candidate % #bends + 1
            s.goal, s.nextPlan = nil, now
        else
            s.candidate = 1
        end
        s.previous, s.progressAt, s.gap = feet, now, gap
    elseif failed > (s.failed or 0) then
        stats.failedPath += 1
        s.candidate = s.candidate % #bends + 1
        s.goal, s.nextPlan = nil, now
    end
    s.failed = failed
    if s.goal and distance(feet, s.goal) < math.min(6, margin) then
        s.goal, s.nextPlan = nil, now
    end
    if now < s.nextPlan or now < nextSnap then return s.goal end
    nextSnap = now + 0.02*(1 + load)
    local dest = destination(s, feet, c, key)
    local length = math.max(1, distance(feet, dest))
    local bend = bends[s.candidate] * (bot.player.id%2 == 0 and -1 or 1)
    local step = math.min(length, strides[s.candidate])
    local direction = dest-feet + vector.create(dest.z-feet.z, 0, feet.x-dest.x) * bend
    local probe = feet + direction * (step / (length*math.sqrt(1 + bend*bend)))
    local mesh = NavMesh:IsAvailable()
    local snap
    if mesh then
        stats.snaps += 1
        snap = NavMesh:Snap(probe)
    else
        -- Local steering still handles a short step when no mesh is loaded.
        snap = feet + (probe-feet) * math.min(1, 18/math.max(1, step))
    end
    if not snap then
        stats.offMesh += 1
    elseif Game:IsOutsideCombatArea(snap, bot.player.teamId) then
        stats.outside += 1
    elseif water.IsDeep(snap) then
        stats.wet += 1
    elseif distance(snap, c) < distance(feet, c) and distance(snap, feet) > 0.5 then
        s.goal = snap
        s.nextPlan = now + 4 + bot.player.id%7*0.2
        return s.goal
    end
    if mesh then stats.misses += 1 end
    s.candidate = s.candidate % #bends + 1
    s.nextPlan = now + 0.25 + bot.player.id%11*0.025
    return s.goal
end

function Round.Report(now, bots, elapsed)
    worst = math.max(worst, elapsed)
    if not locked or now < nextReport then return end
    nextReport = now + 8
    local counts = { Waiting=0, OnPlane=0, FreeFall=0, Parachuting=0, Alive=0, Downed=0 }
    local rotating, outside, aircraft = 0, 0, 0
    for id in pairs(transports) do if id ~= "route" then aircraft += 1 end end
    for _, bot in ipairs(bots) do
        local s = bot.dakar
        if s and counts[s.state] then counts[s.state] += 1 end
        if s and s.state == "Alive" then
            if s.rotating then rotating += 1 end
            if s.outside then outside += 1 end
        end
    end
    local mesh = NavMesh:IsAvailable()
    local layers = mesh and NavMesh.GetLayerCount and NavMesh:GetLayerCount() or 0
    log(string.format("Firestorm flight: planes=%d progress=%.2f waiting=%d aboard=%d boarded=%d refused=%d safe=%d blocked=%d sea=%d area=%d",
        math.max(aircraft, #planes), route and route.t or -1, counts.Waiting, counts.OnPlane, stats.boarded, stats.refused,
        stats.safe, stats.blocked, stats.sea, stats.invalidArea))
    log(string.format("Firestorm jump: attempts=%d exits=%d native=%d drops=%d jumps=%d airborne=%d chute=%d landing=%d water=%d rays=%d",
        stats.attempts, stats.exits, stats.nativeExits, stats.drops, stats.jumps, counts.FreeFall + counts.Parachuting,
        stats.chutes, stats.landed, stats.waterLandings, stats.airRays))
    log(string.format("Firestorm movement: stage=%d outside=%d rotating=%d alive=%d downed=%d eliminated=%d preLanding=%d missing=%d",
        zone and zone.stage or 0, outside, rotating, counts.Alive, counts.Downed, stats.eliminated, stats.airLosses, stats.missing))
    log(string.format("Firestorm navigation: mesh=%d layers=%d probes=%d misses=%d offMesh=%d area=%d wet=%d failedPath=%d stalled=%d",
        mesh and 1 or 0, layers, stats.snaps, stats.misses, stats.offMesh, stats.outside, stats.wet, stats.failedPath, stats.stalled))
    log(string.format("Firestorm timings: reads=%d load=%.2f peak=%.2fms vehicles=%.2f world=%.2f discover=%.2f snapshot=%.2f bots=%.2f terrain=%.2f exit=%.2f",
        stats.reads, load, worst*1000, peaks.vehicles or 0, peaks.world or 0, peaks.discover or 0,
        peaks.snapshot or 0, peaks.bots or 0, peaks.terrain or 0, peaks.exit or 0))
    if hasGround then
        local active, special, errors = Resources.Count(now)
        log(string.format("Firestorm resources: sites=%d special=%d assignments=%d visits=%d detours=%d errors=%d scan=%.2fms",
            active, special, stats.assignments, stats.visits, stats.detours, errors, peaks.resources or 0))
    end
    table.clear(peaks)
    worst = 0
end

return Round
