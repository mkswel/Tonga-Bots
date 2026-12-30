-- Server simulation only. State belongs to one map/round, never to a reusable player ID.
local Round = {}
local phase, locked, plans, zone, route, planes, stats
local nextRead, nextReport, nextBoard, nextExit, nextSnap, flightAt, lastFlight
local log, load, worst, lastZone, lastSignal, previousRoute, movingAt, flightVehicle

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
    stats = { boarded=0, refused=0, attempts=0, exits=0, jumps=0, drops=0, landed=0,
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
    for _, bot in ipairs(bots) do
        local player = bot.player
        local plan = plans[player.teamId]
        if not plan then
            local angle = math.random() * math.pi * 2
            plan = { fraction = 0.16 + math.random() * 0.65, order = 0,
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

local function discover(vehicles, now)
    planes = {}
    local function collect(list)
        for _, entry in ipairs(list) do
            local v = entry.entity
            if transport(v) then
                local free = {}
                for seat = 1, math.min(v.entryCount-1, 64) do
                    if not v:GetPlayerInEntry(seat) then table.insert(free, seat) end
                end
                table.insert(planes, { vehicle=v, free=free })
                if #planes >= 8 then break end
            end
        end
    end
    if vehicles.Planes then collect(vehicles.Planes()) end
    if vehicles.List and #planes < 8 then collect(vehicles.List()) end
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
    if (movingAt and now - movingAt <= 1) or #planes > 0 then
        flightAt, lastFlight = flightAt or now, now
        if phase == "Deployment" then transition("Flight") end
    elseif phase == "Flight" and now - lastFlight > 2 then
        transition("Active")
    end
end

function Round.Update(now, bots, vehicles, pressure)
    load = pressure
    if not phase or phase == "Warmup" or phase == "RoundOver" or now < nextRead then return end
    readWorld(now, bots)
    nextRead = now + (phase == "Active" and 1 or 0.25)
    if locked and phase ~= "Active" then
        discover(vehicles, now)
        if phase == "Deployment" and zone and zone.stage >= 3 then transition("Active") end
    end
end

local function jumpDue(s, now)
    if not flightAt then return false end
    local plan = s.plan
    if plan.leaderLeft then plan.jump = plan.leaderLeft end
    if not plan.jump then
        local late = route and route.t >= 0.9 or (not route or not movingAt or now-movingAt > 1) and now-flightAt >= 24
        local random = route and route.t >= plan.fraction or not route and now-flightAt >= plan.fraction * 25
        if late or (not plan.leaderAboard and random) then plan.jump = now end
    end
    return plan.jump and now >= plan.jump + s.offset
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
            if jumpDue(s, now) and now >= nextExit and now >= s.nextTry and s.tries < 8 then
                nextExit, s.nextTry, s.tries = now + 0.04, now + 0.6, s.tries + 1
                stats.attempts += 1
                if p:ExitVehicle(true) then stats.exits += 1 end
            end
            return
        elseif s.state == "OnPlane" then
            if not p.inVehicle then
                falling(s, now)
                s.departed = true
            end
            return
        elseif soldier and not p.inVehicle and (soldier ~= s.hangar or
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
                and now >= nextExit and now >= s.nextTry and jumpDue(s, now) and s.tries < 3 then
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
        if s.state == "Downed" then s.state = "Alive" end
    elseif manDown or (body and body.isValid ~= false and body.isInteractiveManDown) then
        s.state, s.missing = "Downed", nil
    else
        s.missing = s.missing or now
        if now - s.missing >= (s.departed and 4 or 1) then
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
    steering.Face(bot, tf, s.plan.dx, s.plan.dz, dt)
    bot.move.forward = 0.8
    if now >= s.checkAt then
        s.checkAt = now + 0.2 + load * 0.1
        local speed = s.y and (feet.y-s.y)/math.max(0.01, now-s.at) or 0
        s.y, s.at = feet.y, now
        if speed < -7 then s.fast = true end
        if s.fast and speed >= -7 and speed < -0.5 and s.state == "FreeFall" then
            s.state = "Parachuting"
            stats.chutes += 1
        end
        local near = false
        if speed > -4 or speed < -9 then
            near = RaycastManager:RaycastHits(flags, feet + vector.create(0,0.25,0),
                feet - vector.create(0,2,0), 0.98) == true
        end
        if (near and speed > -4) or (math.abs(speed) < 0.5 and elapsed > 2) then
            s.contact = (s.contact or 0) + 1
            if s.contact >= 3 then
                s.state, bot.fall, bot.move.forward = "Alive", nil, 0
                stats.landed += 1
                if phase == "Deployment" then transition("Active") end
                return false
            end
        else
            s.contact = 0
        end
        if near and speed < -9 then bot.move.crouch = true end
    end
    bot:UpdateFall(tf, dt)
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

function Round.Goal(bot, feet, now, water)
    local s = bot.dakar
    if not zone or now - zone.at > 2 then
        s.rotating, s.goal = false, nil
        return nil
    end
    local c = zone.target or zone.current
    local margin = math.min(18, c.radius*0.12)
    local gap = distance(feet, c) - c.radius
    local urgent = distance(feet, zone.current) > zone.current.radius
        or zone.stage >= 3 or (zone.left >= 0 and gap/4.5 + 12 >= zone.left)
    if gap <= -margin or (not s.rotating and (gap <= 0 or not urgent)) then
        s.rotating, s.goal = false, nil
        return nil
    end
    local key = zone.index*2 + (zone.target and 1 or 0)
    if s.key ~= key or not s.rotating then
        s.key, s.nextPlan, s.goal, s.progressAt = key, now, nil, nil
        s.rotating = true
    end
    if now >= s.nextPlan or (s.goal and distance(feet, s.goal) < 6 and distance(feet, c) > c.radius) then
        local dest = destination(s, feet, c, key)
        local length = math.max(1, distance(feet, dest))
        local stride = math.min(1, 110/length)
        local probe = feet + (dest-feet)*stride
        if s.progressAt and now - s.progressAt >= 5 then
            if distance(feet, s.previous) < 3 then
                stats.stalled += 1
                s.side = s.side == 1 and -1 or 1
            else
                s.side = nil
            end
            s.progressAt = nil
        end
        if not s.progressAt then s.progressAt, s.previous = now, feet end
        if s.side and length > 35 then
            probe += vector.create(dest.z-feet.z, 0, feet.x-dest.x) * (s.side*15/length)
        end
        -- A plain direction is immediately available even while waiting for
        -- the shared snap budget or on a map without a navigation mesh.
        if not s.goal or distance(feet, s.goal) < 12 then s.goal = probe end
        if now >= nextSnap then
            nextSnap = now + 0.02*(1 + load)
            local snap = NavMesh:IsAvailable() and NavMesh:Snap(probe)
            stats.snaps += 1
            if snap and distance(snap, c) < distance(feet, c)
                and not Game:IsOutsideCombatArea(snap, bot.player.teamId) and not water.IsDeep(snap) then
                s.goal = snap
            else
                s.goal = probe
                stats.misses += 1
            end
            s.nextPlan = now + 4 + bot.player.id%7*0.2
        else
            s.nextPlan = now + 0.12 + bot.player.id%11*0.025
        end
    end
    return s.goal
end

function Round.Report(now, bots, elapsed)
    worst = math.max(worst, elapsed)
    if not locked or now < nextReport then return end
    nextReport = now + 8
    local counts = { Waiting=0, OnPlane=0, FreeFall=0, Parachuting=0, Alive=0, Downed=0 }
    local rotating = 0
    for _, bot in ipairs(bots) do
        local s = bot.dakar
        if s and counts[s.state] then counts[s.state] += 1 end
        if s and s.rotating and s.state == "Alive" then rotating += 1 end
    end
    log(string.format("Firestorm flight: planes=%d progress=%.2f waiting=%d aboard=%d boarded=%d refused=%d",
        #planes, route and route.t or -1, counts.Waiting, counts.OnPlane, stats.boarded, stats.refused))
    log(string.format("Firestorm jump: attempts=%d exits=%d drops=%d jumps=%d airborne=%d chute=%d landing=%d",
        stats.attempts, stats.exits, stats.drops, stats.jumps, counts.FreeFall + counts.Parachuting, stats.chutes, stats.landed))
    log(string.format("Firestorm movement: stage=%d rotating=%d alive=%d downed=%d eliminated=%d",
        zone and zone.stage or 0, rotating, counts.Alive, counts.Downed, stats.eliminated))
    log(string.format("Firestorm navigation: probes=%d misses=%d stalled=%d reads=%d load=%.2f peak=%.2fms",
        stats.snaps, stats.misses, stats.stalled, stats.reads, load, worst*1000))
    worst = 0
end

return Round
