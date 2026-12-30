-- Support bots repairing nearby damaged friendly armoured vehicles and halftracks with the slot 3 repair tool.
-- One Support claims a vehicle at a time, preferring human-crewed hulls, walks outside the hull footprint, then
-- delegates tool draw, aim stepping, and health tracking to Build.StepVehicle. Yields to active human squad orders,
-- escort, threatened-flag relief, active flag capture, and in-progress fortification builds (a Support only walking
-- toward a fortification may divert to repair an adjacent damaged vehicle).

local Behavior = require('../Behavior')
local Clock = require('../Clock')
local Log = require('../Log')
local Stats = require('../Stats')
local Vehicles = require('../Vehicles')
local Navigator = require('../Movement/Navigator')
local Bounds = require('../Movement/Bounds')
local Water = require('../Movement/Water')
local Points = require('Points')
local SquadLead = require('SquadLead')
local Build = require('Build')

local RepairVehicles = {}

local SEARCH_RANGE = 30.0 -- m horizontal radius to look for a damaged friendly vehicle
local ABANDON_RANGE = 40.0 -- m horizontal distance at which a chased vehicle is dropped
local WORK_HULL_RANGE = 2.1 -- m from vehicle hull surface to stop walking and start repairing
local WORK_HULL_LEAVE = 2.9 -- m from hull surface before leaving repair stance to chase again
local STAND_FROM_HULL = 1.1 -- m outside vehicle hull surface targeted by approach navigation
local APPROACH_SPRINT_DIST = 4.0 -- m from hull beyond which the bot sprints while closing
local MAX_HEIGHT_DIFF = 2.5 -- m vertical offset between bot feet and vehicle base to repair
local APPROACH_MAX_HEIGHT_DIFF = 5.5 -- m vertical offset allowed when picking a candidate to approach
local REPAIR_START_FRAC = 0.90 -- health fraction below which a friendly vehicle is claimed
local REPAIR_STOP_FRAC = 0.98 -- health fraction at which repair finishes
local MIN_DAMAGE_HP = 5.0 -- minimum missing health points before starting a repair job
local MAX_CHASE_SPEED = 5.5 -- m/s horizontal vehicle speed cap for starting or chasing a repair
local HUMAN_PRIORITY_M = 12.0 -- m score bonus preferring human-crewed friendly vehicles
local CLAIM_TTL = 0.8 -- s before an unrefreshed claim expires (combat interruption, death, or vehicle entry)
local FAIL_COOLDOWN = 15.0 -- s cooldown per bot/vehicle after stall, draw failure, water block, or approach abort
local EFFORT_WINDOW = 15.0 -- s to retain no-progress work timers for the same soldier and vehicle across claim expiries
local MAX_APPROACH_S = 14.0 -- s accumulated chase/no-progress time before abandoning a vehicle
local MAX_APPROACH_PRIORITY_S = 45.0 -- s the same budget for a human's priority repair request (follows a moving tank)
local STALL_WORK_BUDGET = 6.0 -- s accumulated active welding time without health gain across interrupts
local DRAW_WORK_BUDGET = 4.0 -- s accumulated tool-draw time without health gain across interrupts
local NAV_FAIL_ABORT = 2 -- repair-owned nav failures during approach before abandoning the vehicle
local PRIORITY_NAV_FAIL_ABORT = 6 -- priority requests tolerate more nav failures while the tank keeps moving
local SCAN_INTERVAL = 0.4 -- s between candidate scans when a Support bot has no active repair job
local DAMAGED_CACHE_REFRESH = 0.25 -- s fallback cache period when Vehicles.List() is reused in place
local ACTIVITY_UPDATE_EVERY = 0.25 -- s between o.activity string refreshes while welding or chasing
local NEAR_RESCUE_RANGE = 60.0 -- m matching Conquest local relief radius for threatened flags
local MIN_HEALED_PARTIAL = 0.5 -- hp threshold distinguishing partial/completed repair from zero-heal

local TANK_DIMS = { halfLen = 3.4, halfWid = 1.65 }
local ARMORED_CAR_DIMS = { halfLen = 2.7, halfWid = 1.2 }
local HALFTRACK_DIMS = { halfLen = 2.6, halfWid = 1.15 }
local TRANSPORT_DIMS = { halfLen = 2.1, halfWid = 0.95 }

local jobs = {} -- botId -> active repair job state
local claims = {} -- vehicleId -> { botId, soldier, at }
local requests = {} -- botId -> { vehicleId, entity, team, untilAt }: Pro player-tank priority requests
local cooldowns = {} -- botId -> { vehicleId -> untilAt }
local efforts = {} -- botId -> { vehicleId -> { soldier, weldWorkTime, drawWorkTime, chaseWorkTime, totalHealed, lastAt } }
local effortVehicles = {} -- vehicleId -> true when any bot has a saved effort record for it
local nextScanAt = {} -- botId -> next Clock.now to scan damagedList
local dimsCache = {} -- controllableType -> dims table or false
local damagedList = {} -- parallel arrays synced to Vehicles.List() identity
local damagedDims = {}
local damagedHuman = {}
local damagedCacheSource = nil
local damagedCacheSourceLen = -1
local damagedCacheAt = -1e9

function RepairVehicles.Reset()
    jobs = {}
    claims = {}
    requests = {}
    cooldowns = {}
    efforts = {}
    effortVehicles = {}
    nextScanAt = {}
    dimsCache = {}
    table.clear(damagedList)
    table.clear(damagedDims)
    table.clear(damagedHuman)
    damagedCacheSource = nil
    damagedCacheSourceLen = -1
    damagedCacheAt = -1e9
end

local function activeRequest(botId)
    local request = requests[botId]
    if not request then
        return nil
    end
    if Clock.now >= request.untilAt or not request.entity or not request.entity.isValid then
        requests[botId] = nil
        return nil
    end
    return request
end

-- A Support kit only gets its repair/build tool when the loadout kept it in kit slot 3 (U_BuildTool_Shared).
-- Server rules can disable build tools, leaving an empty No... placeholder there; such a bot can never repair.
local function hasRepairTool(bot)
    local names = bot and bot.loadoutNames
    local tool = names and names[3]
    if not tool or tool == "" then
        return false
    end
    local tail = tostring(tool):match("[^/]+$") or ""
    return tail ~= "" and not tail:find("^No")
end

-- Whether this bot can actually be sent on a repair job right now: Support with the tool, alive and not downed,
-- on foot and not swimming, inside its combat area, and not working on something else.
local function canBeRepairer(bot)
    if not bot or not bot.player or bot.kitClass ~= "Support" then
        return false
    end
    local soldier = bot.player.soldier
    if not soldier or not soldier.isAlive or soldier.isInteractiveManDown then
        return false
    end
    if bot.player.inVehicle then
        return false
    end
    if soldier.isSwimming == true then
        return false
    end
    local water = bot.steer and bot.steer.water
    if water ~= nil and water.swimming == true then
        return false
    end
    if bot.bounds and bot.bounds.outside then
        return false
    end
    if bot.build and bot.build.kind ~= "vehicle" then
        return false
    end
    return hasRepairTool(bot)
end

local function hasPriorityForVehicle(vehicleId)
    for botId, request in pairs(requests) do
        if Clock.now >= request.untilAt or not request.entity or not request.entity.isValid then
            requests[botId] = nil
        elseif request.vehicleId == vehicleId then
            return true
        end
    end
    return false
end

-- True while a bot has a live Pro player-tank request. Bot.Update uses this to skip combat, ammo and driving
-- exactly like the original repair order, while still using this module's job/claim/Build.StepVehicle lifecycle.
function RepairVehicles.HasPriority(bot)
    return bot ~= nil and bot.player ~= nil and Behavior.ProEnabled() and activeRequest(bot.player.id) ~= nil
end

-- A request is assigned by RepairCall after it has selected an idle Support bot. It does not create a job yet;
-- MovePriority will resolve the requested entity and reuse Build.StepVehicle on the unified repair path.
function RepairVehicles.AssignRequest(bot, teamId, entity, duration)
    if not Behavior.ProEnabled() or not bot or not bot.player or not bot.player.id then
        return false
    end
    if not entity or not entity.isValid or not entity.uniqueId or not canBeRepairer(bot) then
        return false
    end
    local botId = bot.player.id
    if activeRequest(botId) or jobs[botId] then
        return false
    end
    requests[botId] = { vehicleId = entity.uniqueId, entity = entity, team = teamId,
        untilAt = Clock.now + (duration or 45.0) }
    return true
end

-- Total repairers already assigned or working on one hull. Requests and ordinary jobs are de-duplicated by bot,
-- so the caller can top up to at most three without creating a second independent repair queue.
function RepairVehicles.CountRepairers(vehicleId)
    local seen, count = {}, 0
    for botId, request in pairs(requests) do
        if Clock.now >= request.untilAt or not request.entity or not request.entity.isValid then
            requests[botId] = nil
        elseif request.vehicleId == vehicleId then
            seen[botId] = true
            count += 1
        end
    end
    for botId, job in pairs(jobs) do
        if job.vehicleId == vehicleId and not seen[botId] then
            count += 1
        end
    end
    return count
end

function RepairVehicles.CanAssign(bot)
    if not bot or not bot.player or bot.kitClass ~= "Support" then
        return false
    end
    local botId = bot.player.id
    if activeRequest(botId) or jobs[botId] then
        return false
    end
    return canBeRepairer(bot)
end

-- Drops all pending Pro assignments (used when switching into Firestorm). Existing jobs release themselves on
-- their next move tick because their request is gone.
function RepairVehicles.ClearPlayerRequests()
    requests = {}
end

local function flatDist(ax, az, bx, bz)
    local dx = ax - bx
    local dz = az - bz
    return math.sqrt(dx * dx + dz * dz)
end

local function vehicleDims(v)
    if v.airplane then
        return nil
    end
    local vtype = v.type
    if not vtype or vtype == "" or vtype == "?" then
        return v.armour and TANK_DIMS or nil
    end
    local cached = dimsCache[vtype]
    if cached ~= nil then
        return cached or nil
    end
    local lower = vtype:lower()
    local dims = false
    if lower:find("/veh_tank_", 1, true) then
        dims = TANK_DIMS
    elseif lower:find("/veh_armoredcar_", 1, true) then
        dims = ARMORED_CAR_DIMS
    elseif lower:find("/veh_halftrack_", 1, true) then
        dims = HALFTRACK_DIMS
    elseif lower:find("/veh_transport_", 1, true) and not lower:find("higgins", 1, true)
        and not lower:find("boat", 1, true) and not lower:find("ship", 1, true) then
        -- Land transports (Willys / Kubelwagen / trucks) were repairable by the old Pro repair order; keep that
        -- after the move to hull-based positioning. Watercraft are not repaired on foot.
        dims = TRANSPORT_DIMS
    end
    dimsCache[vtype] = dims
    return dims or nil
end

-- True when the target is a vehicle type Support bots can repair (tank, armoured car, halftrack or land transport).
-- RepairCall uses this so it never promises repairers for a target RepairVehicles would immediately drop.
function RepairVehicles.CanRepairEntity(entity)
    if not entity or not entity.isValid then
        return false
    end
    local kind = tostring(entity.controllableType or "")
    if kind == "" or kind == "?" then
        return false
    end
    return vehicleDims({ type = kind, airplane = false }) ~= nil
end

-- Reads live crew team from the first occupied seat (fast path for active jobs and winning candidates).
local function liveCrewTeam(entity, fallbackTeam)
    local count = entity.entryCount or 0
    if count <= 0 then
        return fallbackTeam or 0
    end
    for seat = 0, count - 1 do
        local player = entity:GetPlayerInEntry(seat)
        if player and (player.isValid == nil or player.isValid) then
            return player.teamId or fallbackTeam or 0
        end
    end
    return 0
end

-- Reads live crew team and human presence across all seats (used once per vehicle during cache refresh).
local function liveCrewInfo(entity, fallbackTeam)
    local count = entity.entryCount or 0
    if count <= 0 then
        return fallbackTeam or 0, false
    end
    local crewTeam = 0
    local human = false
    for seat = 0, count - 1 do
        local player = entity:GetPlayerInEntry(seat)
        if player and (player.isValid == nil or player.isValid) then
            if crewTeam == 0 then
                crewTeam = player.teamId or fallbackTeam or 0
            end
            if player.onlineId ~= 0 then
                human = true
            end
        end
    end
    return crewTeam, human
end

local function isBotSwimming(bot, soldier)
    if soldier.isSwimming == true then
        return true
    end
    local water = bot.steer and bot.steer.water
    return water ~= nil and water.swimming == true
end

-- True when the bot has a higher-priority objective commitment that must not be preempted by vehicle repair:
-- retreating, escorting a human squad leader, following an active human squad order, filling a threatened-flag
-- relief slot, or actively capturing an unsecured flag.
local function busyWithObjective(bot, feet)
    local o = bot.objective
    if not o then
        return false
    end
    if o.retreating or o.escort ~= nil or o.squadLeadFlag ~= nil or (SquadLead.HasActiveOrder and SquadLead.HasActiveOrder(bot)) then
        return true
    end
    local flag = o.flag
    if not flag then
        return false
    end
    if flag.rescuing and (flag.timer or 0) > 0 then
        return true
    end
    local point = flag.key and Points.Get and Points.Get(flag.key) or nil
    if not point or not point.position then
        return false
    end
    local team = bot.player.teamId
    local dist = flatDist(point.position.x, point.position.z, feet.x, feet.z)
    if not Points.Secured(point, team) then
        if Points.IsInside(point, bot.player) or dist < Points.Radius(point) * 1.5 then
            return true
        end
    elseif Points.Threatened(point, team) then
        if Points.IsInside(point, bot.player) or dist <= NEAR_RESCUE_RANGE then
            return true
        end
    end
    return false
end

local function claimTakenByOther(vehicleId, botId)
    local c = claims[vehicleId]
    if not c or c.botId == botId then
        return false
    end
    if Clock.now < c.at or (Clock.now - c.at) > CLAIM_TTL then
        return false
    end
    return c.soldier ~= nil and c.soldier.isValid
end

local function jobOwnsClaim(vehicleId, botId)
    local c = claims[vehicleId]
    if not c or c.botId ~= botId then
        return false
    end
    return Clock.now >= c.at and (Clock.now - c.at) <= CLAIM_TTL
end

local function touchClaim(vehicleId, botId, soldier)
    local c = claims[vehicleId]
    if c then
        c.botId = botId
        c.soldier = soldier
        c.at = Clock.now
    else
        claims[vehicleId] = { botId = botId, soldier = soldier, at = Clock.now }
    end
end

local function setCooldown(botId, vehicleId)
    local byVeh = cooldowns[botId]
    if not byVeh then
        byVeh = {}
        cooldowns[botId] = byVeh
    end
    byVeh[vehicleId] = Clock.now + FAIL_COOLDOWN
end

local function isOnCooldown(botId, vehicleId)
    local byVeh = cooldowns[botId]
    return byVeh ~= nil and byVeh[vehicleId] ~= nil and Clock.now < byVeh[vehicleId]
end

local function saveEffort(botId, job)
    local byVeh = efforts[botId]
    if not byVeh then
        byVeh = {}
        efforts[botId] = byVeh
    end
    local e = byVeh[job.vehicleId]
    if not e then
        e = {}
        byVeh[job.vehicleId] = e
    end
    e.soldier = job.soldier
    e.weldWorkTime = job.weldWorkTime
    e.drawWorkTime = job.drawWorkTime
    e.chaseWorkTime = job.chaseWorkTime
    e.totalHealed = job.totalHealed
    e.lastAt = Clock.now
    effortVehicles[job.vehicleId] = true
end

local function loadEffort(botId, vehicleId, soldier)
    local byVeh = efforts[botId]
    local e = byVeh and byVeh[vehicleId] or nil
    if not e or e.soldier ~= soldier or Clock.now < e.lastAt or (Clock.now - e.lastAt) > EFFORT_WINDOW then
        return 0.0, 0.0, 0.0, 0.0
    end
    return e.weldWorkTime, e.drawWorkTime, e.chaseWorkTime, e.totalHealed
end

local function clearEffort(botId, vehicleId)
    local byVeh = efforts[botId]
    if byVeh then
        byVeh[vehicleId] = nil
    end
end

-- Invalidates every bot's saved effort record for `vehicleId` when that vehicle reaches full repair.
local function clearVehicleEfforts(vehicleId)
    if not effortVehicles[vehicleId] then
        return
    end
    effortVehicles[vehicleId] = nil
    for _, byVeh in pairs(efforts) do
        byVeh[vehicleId] = nil
    end
end

local function releaseJob(bot, botId, vehicleId)
    jobs[botId] = nil
    requests[botId] = nil
    local c = vehicleId and claims[vehicleId]
    if c and c.botId == botId then
        claims[vehicleId] = nil
    end
    if bot.build and bot.build.kind == "vehicle" then
        Build.Stop(bot)
    end
    if bot.action then
        bot.action.fire = false
        bot.action.toolbox = false
    end
end

-- Releases any active repair job and claim held by `bot` when a higher-priority objective branch takes the tick.
function RepairVehicles.Release(bot)
    if not bot or not bot.player then
        return
    end
    local botId = bot.player.id
    local existing = jobs[botId]
    if existing then
        releaseJob(bot, botId, existing.vehicleId)
    end
end

-- Computes horizontal distance from `feet` to the oriented vehicle hull box without querying water.
local function hullMetrics(feet, vPos, vFwd, dims)
    local fx = vFwd and vFwd.x or 0.0
    local fz = vFwd and vFwd.z or 1.0
    local fLen = math.sqrt(fx * fx + fz * fz)
    if fLen > 1e-3 then
        fx = fx / fLen
        fz = fz / fLen
    else
        fx = 0.0
        fz = 1.0
    end
    local rx = -fz
    local rz = fx
    local dx = feet.x - vPos.x
    local dz = feet.z - vPos.z
    local along = dx * fx + dz * fz
    local across = dx * rx + dz * rz
    local cAlong = math.clamp(along, -dims.halfLen, dims.halfLen)
    local cAcross = math.clamp(across, -dims.halfWid, dims.halfWid)
    local hullX = vPos.x + fx * cAlong + rx * cAcross
    local hullZ = vPos.z + fz * cAlong + rz * cAcross
    local ox = feet.x - hullX
    local oz = feet.z - hullZ
    local hullDist = math.sqrt(ox * ox + oz * oz)
    return hullDist, along, across, hullX, hullZ, ox, oz, fx, fz, rx, rz
end

-- Computes a dry stand spot STAND_FROM_HULL outside the vehicle hull (only called when approaching).
local function computeStandSpot(vPos, dims, hullDist, along, across, hullX, hullZ, ox, oz, fx, fz, rx, rz)
    local standX
    local standZ
    local inFrontCone = along > dims.halfLen * 0.6 and math.abs(across) < dims.halfWid
    if inFrontCone then
        local sideSign = across >= 0 and 1.0 or -1.0
        local sideOffset = sideSign * (dims.halfWid + STAND_FROM_HULL)
        local frontOffset = dims.halfLen * 0.3
        standX = vPos.x + fx * frontOffset + rx * sideOffset
        standZ = vPos.z + fz * frontOffset + rz * sideOffset
        if Water.IsWaterAt(standX, vPos.y, standZ) then
            local altOffset = -sideOffset
            local altX = vPos.x + fx * frontOffset + rx * altOffset
            local altZ = vPos.z + fz * frontOffset + rz * altOffset
            if not Water.IsWaterAt(altX, vPos.y, altZ) then
                standX = altX
                standZ = altZ
            end
        end
    elseif hullDist > 0.1 then
        standX = hullX + (ox / hullDist) * STAND_FROM_HULL
        standZ = hullZ + (oz / hullDist) * STAND_FROM_HULL
    else
        local rearOffset = dims.halfLen + STAND_FROM_HULL
        standX = vPos.x - fx * rearOffset
        standZ = vPos.z - fz * rearOffset
    end
    local standInWater = Water.IsWaterAt(standX, vPos.y, standZ)
    return standX, standZ, standInWater
end

-- Refreshes the shared damaged-vehicle cache whenever Vehicles.List() replaces its table (or on fallback period).
-- Pre-checks crew team, speed, combat-area bounds, water depth, and human crew once per vehicle per snapshot.
local function refreshDamagedCache()
    local list = Vehicles.List()
    local now = Clock.now
    if list == damagedCacheSource and #list == damagedCacheSourceLen
        and now >= damagedCacheAt and (now - damagedCacheAt) < DAMAGED_CACHE_REFRESH then
        return
    end
    damagedCacheSource = list
    damagedCacheSourceLen = #list
    damagedCacheAt = now
    table.clear(damagedList)
    table.clear(damagedDims)
    table.clear(damagedHuman)
    local maxSpeedSq = MAX_CHASE_SPEED * MAX_CHASE_SPEED
    local count = 0
    for _, v in ipairs(list) do
        local crewTeam = v.crewTeam or 0
        if crewTeam ~= 0 and v.entity and v.entity.isValid then
            local dims = vehicleDims(v)
            if dims then
                local speedSq = (v.velocityX or 0) ^ 2 + (v.velocityZ or 0) ^ 2
                if speedSq <= maxSpeedSq then
                    local hp = v.entity.health or 0
                    local maxHp = v.entity.maxHealth or 0
                    if effortVehicles[v.id] and maxHp > 0 and hp >= maxHp * REPAIR_STOP_FRAC then
                        clearVehicleEfforts(v.id)
                    end
                    local vTransform = v.entity.transform
                    local vPos = vTransform and vTransform.trans or v.position
                    if vPos and hp > 0 and maxHp > 0 and (hp / maxHp) < REPAIR_START_FRAC + 0.07 * math.max(0, Behavior.For(1).engineer, Behavior.For(2).engineer)
                        and (maxHp - hp) >= MIN_DAMAGE_HP then
                        local liveTeam, human = liveCrewInfo(v.entity, crewTeam)
                        if liveTeam ~= 0 and not Bounds.IsOutside(vPos, liveTeam)
                            and not Water.IsWaterAt(vPos.x, vPos.y, vPos.z) then
                            count += 1
                            damagedList[count] = v
                            damagedDims[count] = dims
                            damagedHuman[count] = human
                        end
                    end
                end
            end
        end
    end
end

local function repairThreshold(team)
    local willingness = Behavior.For(team).engineer
    return REPAIR_START_FRAC + willingness * (willingness > 0 and 0.07 or 0.30)
end

local function pickCandidate(botId, team, feet)
    refreshDamagedCache()
    local count = #damagedList
    if count == 0 then
        return nil, nil, nil, nil, 0, 0
    end
    local maxSpeedSq = MAX_CHASE_SPEED * MAX_CHASE_SPEED
    while true do
        local bestIdx = nil
        local best = nil
        local bestDims = nil
        local bestPos = nil
        local bestFwd = nil
        local bestScore = math.huge
        local bestHp = 0
        local bestMaxHp = 0
        for i = 1, count do
            local v = damagedList[i]
            if v and v.crewTeam == team and v.entity and v.entity.isValid then
                if not isOnCooldown(botId, v.id) and not claimTakenByOther(v.id, botId)
                    and not hasPriorityForVehicle(v.id) then
                    local vTransform = v.entity.transform
                    local vPos = vTransform and vTransform.trans or v.position
                    if vPos then
                        local dist = flatDist(feet.x, feet.z, vPos.x, vPos.z)
                        if dist <= SEARCH_RANGE * (1 + 0.6 * Behavior.For(team).engineer) and math.abs(feet.y - vPos.y) <= APPROACH_MAX_HEIGHT_DIFF then
                            local speedSq = (v.velocityX or 0) ^ 2 + (v.velocityZ or 0) ^ 2
                            local hp = v.entity.health or 0
                            local maxHp = v.entity.maxHealth or 0
                            if speedSq <= maxSpeedSq and hp > 0 and maxHp > 0
                                and (hp / maxHp) < repairThreshold(team) and (maxHp - hp) >= MIN_DAMAGE_HP then
                                local score = dist - (damagedHuman[i] and HUMAN_PRIORITY_M or 0.0)
                                if score < bestScore then
                                    bestIdx = i
                                    best = v
                                    bestDims = damagedDims[i]
                                    bestPos = vPos
                                    bestFwd = vTransform and vTransform.forward or v.forward
                                    bestScore = score
                                    bestHp = hp
                                    bestMaxHp = maxHp
                                end
                            end
                        end
                    end
                end
            end
        end
        if not best then
            return nil, nil, nil, nil, 0, 0
        end
        -- Verify live crew, combat-area bounds, and water depth once for the winning candidate (evicts stale entries).
        local liveTeam = liveCrewTeam(best.entity, best.crewTeam)
        if liveTeam == team and not Bounds.IsOutside(bestPos, team)
            and not Water.IsWaterAt(bestPos.x, bestPos.y, bestPos.z) then
            return best, bestDims, bestPos, bestFwd, bestHp, bestMaxHp
        end
        damagedList[bestIdx] = false
    end
end

-- The direct entity record for a requested player tank. Vehicles.List discovers entities every 6 s, but the
-- damage event carries the entity immediately, so a Pro request must not wait for that scan.
local function requestedVehicle(request, team)
    local entity = request and request.entity
    if not entity or not entity.isValid then
        return nil
    end
    local known = Vehicles.Find(entity.uniqueId)
    if known and known.entity == entity then
        return known
    end
    local transform = entity.transform
    local position = transform and transform.trans
    if not position then
        return nil
    end
    return {
        id = entity.uniqueId,
        entity = entity,
        position = position,
        forward = transform and transform.forward,
        velocityX = 0.0,
        velocityZ = 0.0,
        crewTeam = team,
        type = tostring(entity.controllableType or "?"),
    }
end

-- Nothing to fight: if this Support bot has or finds a nearby damaged friendly vehicle, approach and repair it.
local function move(bot, transform, deltaTime, priority)
    if bot.kitClass ~= "Support" or bot.buildTest or not hasRepairTool(bot) then
        return false
    end
    local soldier = bot:Soldier()
    local botId = bot.player.id
    local feet = transform.trans
    local priorityRequest = priority and activeRequest(botId) or nil
    if priority and (not Behavior.ProEnabled() or not priorityRequest) then
        local existing = jobs[botId]
        if existing then
            releaseJob(bot, botId, existing.vehicleId)
        end
        return false
    end
    if not soldier or bot.player.inVehicle or isBotSwimming(bot, soldier)
        or (not priority and busyWithObjective(bot, feet)) then
        local existing = jobs[botId]
        if existing or priority then
            releaseJob(bot, botId, existing and existing.vehicleId
                or (priorityRequest and priorityRequest.vehicleId))
        end
        return false
    end
    if bot.build and bot.build.kind ~= "vehicle" then
        if priority then
            releaseJob(bot, botId, priorityRequest.vehicleId)
        end
        return false
    end
    local o = bot.objective
    local team = priority and priorityRequest and priorityRequest.team or bot.player.teamId
    local job = jobs[botId]
    local target = nil
    local dims = nil
    local livePos = nil
    local liveFwd = nil
    local liveHp = 0
    local liveMaxHp = 0

    if job then
        -- Expired or transferred claims invalidate the old job so a returning bot cannot double-count completion.
        -- Pro priority jobs are owned by their live request instead of the one-bot-per-hull normal claim.
        if job.soldier ~= soldier
            or (job.priority and (not priorityRequest or job.vehicleId ~= priorityRequest.vehicleId))
            or (not job.priority and not jobOwnsClaim(job.vehicleId, botId)) then
            releaseJob(bot, botId, job.vehicleId)
            job = nil
        else
            local v = job.priority and requestedVehicle(priorityRequest, team) or Vehicles.Find(job.vehicleId)
            local validDims = v and v.entity and v.entity.isValid and v.crewTeam == team and vehicleDims(v) or nil
            if validDims then
                local liveTeam = liveCrewTeam(v.entity, v.crewTeam)
                local vTransform = v.entity.transform
                local vPos = vTransform and vTransform.trans or v.position
                local hp = v.entity.health or 0
                local maxHp = v.entity.maxHealth or 0
                local dist = vPos and flatDist(feet.x, feet.z, vPos.x, vPos.z) or math.huge
                local speedSq = (v.velocityX or 0) ^ 2 + (v.velocityZ or 0) ^ 2
                local activeBuild = job.welding and bot.build and bot.build.kind == "vehicle" and bot.build.id == job.vehicleId
                if (liveTeam == team or (job.priority and liveTeam == 0)) and maxHp > 0
                    and hp >= maxHp * REPAIR_STOP_FRAC and not activeBuild then
                    if job.everWelded and job.totalHealed >= MIN_HEALED_PARTIAL then
                        Stats.Add("supportVehRepairsDone")
                        Log.Limited("support repair done", string.format("repair: %s finished %s (%.0f -> %.0f / %.0f hp, +%.0f hp in %.1f s)",
                            bot.name, tostring(v.type), job.hpStart, hp, maxHp, job.totalHealed, Clock.now - job.startedAt))
                    end
                    releaseJob(bot, botId, job.vehicleId)
                    clearVehicleEfforts(job.vehicleId)
                    job = nil
                elseif (liveTeam ~= team and not (job.priority and liveTeam == 0)) or not vPos or hp <= 0 or maxHp <= 0
                    or (not job.priority and dist > ABANDON_RANGE * (1 + 0.6 * Behavior.For(team).engineer))
                    or (not job.priority and speedSq > MAX_CHASE_SPEED * MAX_CHASE_SPEED)
                    or (not job.priority and (Bounds.IsOutside(vPos, team) or Water.IsWaterAt(vPos.x, vPos.y, vPos.z))) then
                    if job.loggedStart then
                        Stats.Add("supportVehRepairAborts")
                    end
                    releaseJob(bot, botId, job.vehicleId)
                    job = nil
                else
                    target = v
                    dims = validDims
                    livePos = vPos
                    liveFwd = vTransform and vTransform.forward or v.forward
                    liveHp = hp
                    liveMaxHp = maxHp
                end
            else
                if job.loggedStart then
                    Stats.Add("supportVehRepairAborts")
                end
                releaseJob(bot, botId, job.vehicleId)
                job = nil
            end
        end
    end

    if not job then
        local picked, pickedDims, pickedPos, pickedFwd, hp, maxHp
        local isPriority = false
        if priority then
            local direct = requestedVehicle(priorityRequest, team)
            local directDims = direct and vehicleDims(direct) or nil
            local directHp = direct and direct.entity.health or 0
            local directMax = direct and direct.entity.maxHealth or 0
            local directPos = direct and direct.entity.transform and direct.entity.transform.trans
            if direct and directDims and directPos and directMax > 0 and directHp > 0
                and directHp < directMax * REPAIR_STOP_FRAC and (directMax - directHp) >= MIN_DAMAGE_HP then
                picked, pickedDims, pickedPos, pickedFwd, hp, maxHp = direct, directDims, directPos,
                    direct.entity.transform.forward, directHp, directMax
                isPriority = true
            end
            if not picked then
                releaseJob(bot, botId, priorityRequest.vehicleId)
                return false
            end
        else
            if Clock.now < (nextScanAt[botId] or 0) then
                return false
            end
            nextScanAt[botId] = Clock.now + SCAN_INTERVAL
            picked, pickedDims, pickedPos, pickedFwd, hp, maxHp = pickCandidate(botId, team, feet)
            if not picked then
                return false
            end
        end
        target = picked
        dims = pickedDims
        livePos = pickedPos
        liveFwd = pickedFwd
        liveHp = hp
        liveMaxHp = maxHp
        local weldWork, drawWork, chaseWork, prevHealed = loadEffort(botId, picked.id, soldier)
        job = {
            vehicleId = picked.id,
            soldier = soldier,
            startedAt = Clock.now,
            welding = false,
            everWelded = false,
            totalHealed = prevHealed,
            weldWorkTime = weldWork,
            drawWorkTime = drawWork,
            chaseWorkTime = chaseWork,
            chaseFails = 0,
            ownedRequest = 0,
            activityAt = -1e9,
            lastActivity = "",
            hpStart = hp,
            loggedStart = false,
            priority = isPriority,
        }
        jobs[botId] = job
        if not isPriority then
            touchClaim(picked.id, botId, soldier)
            Stats.Add("supportVehRepairClaims")
        end
        Log.Limited("support repair claim", string.format("repair: %s (team %d) -> %s (%.0f/%.0f hp, %.0f m away)",
            bot.name, team, tostring(picked.type), hp, maxHp, flatDist(feet.x, feet.z, livePos.x, livePos.z)))
    else
        if not job.priority then
            touchClaim(target.id, botId, soldier)
        end
    end

    -- Only vehicle types with hull dimensions can be repaired (the priority path above rejects the rest before a
    -- job is made; a partially constructed job is dropped here instead of calling hullMetrics with nil dims).
    if not dims then
        releaseJob(bot, botId, target.id)
        return false
    end

    -- When already welding and live HP reached completion, let Build.StepVehicle record the final delta and finish.
    if job.welding and liveMaxHp > 0 and liveHp >= liveMaxHp * REPAIR_STOP_FRAC then
        local _, stepHp, stepMaxHp, _, tickDelta = Build.StepVehicle(bot, soldier, transform, target, deltaTime)
        job.totalHealed += tickDelta
        if (job.everWelded or tickDelta > 0.01) and job.totalHealed >= MIN_HEALED_PARTIAL then
            Stats.Add("supportVehRepairsDone")
            Log.Limited("support repair done", string.format("repair: %s finished %s (%.0f -> %.0f / %.0f hp, +%.0f hp in %.1f s)",
                bot.name, tostring(target.type), job.hpStart, stepHp, stepMaxHp, job.totalHealed, Clock.now - job.startedAt))
        end
        releaseJob(bot, botId, target.id)
        clearVehicleEfforts(target.id)
        return false
    end

    local hullDist, along, across, hullX, hullZ, ox, oz, fx, fz, rx, rz = hullMetrics(feet, livePos, liveFwd, dims)
    local dy = math.abs(feet.y - livePos.y)
    local workLimit = job.welding and WORK_HULL_LEAVE or WORK_HULL_RANGE

    if hullDist > workLimit or dy > MAX_HEIGHT_DIFF then
        if job.welding then
            job.welding = false
            job.ownedRequest = 0
        end
        if bot.build and bot.build.kind == "vehicle" then
            Build.Stop(bot)
        end
        local standX, standZ, standInWater = computeStandSpot(livePos, dims, hullDist, along, across, hullX, hullZ, ox, oz, fx, fz, rx, rz)
        if standInWater then
            setCooldown(botId, target.id)
            Stats.Add("supportVehRepairWaterSkips")
            releaseJob(bot, botId, target.id)
            clearEffort(botId, target.id)
            return false
        end
        job.chaseWorkTime += deltaTime
        local approachLimit = job.priority and MAX_APPROACH_PRIORITY_S or MAX_APPROACH_S
        if job.chaseWorkTime > approachLimit then
            setCooldown(botId, target.id)
            Stats.Add("supportVehRepairAborts")
            Log.Limited("support repair abort", string.format("repair: %s aborted approach to %s (hull %.1f m, dy %.1f m, %.1f s)",
                bot.name, tostring(target.type), hullDist, dy, job.chaseWorkTime))
            releaseJob(bot, botId, target.id)
            clearEffort(botId, target.id)
            return false
        end
        if o then
            o.why = "repair friendly vehicle"
            if Clock.now - job.activityAt >= ACTIVITY_UPDATE_EVERY or job.lastActivity == "" then
                job.activityAt = Clock.now
                job.lastActivity = string.format("to damaged %s (%.0f m)", tostring(target.type), hullDist)
            end
            o.activity = job.lastActivity
        end
        local nav = bot.nav
        local reqBefore = nav and nav.request or 0
        local failBefore = nav and nav.failed or 0
        Navigator.NavigateTo(bot, transform, vector.create(standX, livePos.y, standZ), deltaTime, hullDist > APPROACH_SPRINT_DIST, true)
        if nav then
            local reqAfter = nav.request or 0
            local failAfter = nav.failed or 0
            -- Charge only failures of a NavMesh request actually issued by this repair approach.
            if job.ownedRequest ~= 0 then
                if reqBefore == job.ownedRequest and reqAfter ~= job.ownedRequest then
                    if failAfter > failBefore then
                        job.chaseFails += (failAfter - failBefore)
                    end
                    job.ownedRequest = 0
                elseif reqBefore ~= job.ownedRequest then
                    job.ownedRequest = 0
                end
            end
            if reqAfter ~= 0 and reqAfter ~= reqBefore then
                job.ownedRequest = reqAfter
            end
            local navAbort = job.priority and PRIORITY_NAV_FAIL_ABORT or NAV_FAIL_ABORT
            if job.chaseFails >= navAbort then
                setCooldown(botId, target.id)
                Stats.Add("supportVehRepairAborts")
                Log.Limited("support repair abort", string.format("repair: %s aborted approach to %s (%d nav fails, hull %.1f m)",
                    bot.name, tostring(target.type), job.chaseFails, hullDist))
                releaseJob(bot, botId, target.id)
                clearEffort(botId, target.id)
                -- Movement already steered once on this tick; keep tick ownership so no second NavigateTo runs.
                return true
            end
        end
        saveEffort(botId, job)
        return true
    end

    job.welding = true
    job.ownedRequest = 0
    local move = bot.move
    move.forward = 0
    move.strafe = 0
    move.sprint = false
    move.prone = false
    bot.wantCrouch = false

    local centerDist = flatDist(feet.x, feet.z, livePos.x, livePos.z)
    if not job.loggedStart then
        job.loggedStart = true
        Stats.Add("supportVehRepairStarted")
        Log.Limited("support repair start", string.format("repair: %s starting on %s (%.0f/%.0f hp, hull %.1f m, center %.1f m)",
            bot.name, tostring(target.type), liveHp, liveMaxHp, hullDist, centerDist))
    end

    local state, stepHp, stepMaxHp, _, tickDelta = Build.StepVehicle(bot, soldier, transform, target, deltaTime)
    if tickDelta > 0.01 then
        job.totalHealed += tickDelta
        job.weldWorkTime = 0.0
        job.drawWorkTime = 0.0
        job.chaseWorkTime = 0.0
    elseif state == "repairing" then
        job.everWelded = true
        job.weldWorkTime += deltaTime
        if job.weldWorkTime > STALL_WORK_BUDGET then
            state = "stalled"
        end
    elseif state == "drawing" then
        job.drawWorkTime += deltaTime
        if job.drawWorkTime > DRAW_WORK_BUDGET then
            state = "drawFailed"
        end
    end
    if state == "repairing" then
        job.everWelded = true
    end
    if o then
        o.why = "repair friendly vehicle"
        if Clock.now - job.activityAt >= ACTIVITY_UPDATE_EVERY or job.lastActivity == "" then
            job.activityAt = Clock.now
            job.lastActivity = string.format("repairing: %.0f / %.0f (%s, %s)", stepHp, stepMaxHp, state, Build.Describe(bot))
        end
        o.activity = job.lastActivity
    end
    if state == "done" then
        if (job.everWelded or tickDelta > 0.01) and job.totalHealed >= MIN_HEALED_PARTIAL then
            Stats.Add("supportVehRepairsDone")
            Log.Limited("support repair done", string.format("repair: %s finished %s (%.0f -> %.0f / %.0f hp, +%.0f hp in %.1f s)",
                bot.name, tostring(target.type), job.hpStart, stepHp, stepMaxHp, job.totalHealed, Clock.now - job.startedAt))
        end
        releaseJob(bot, botId, target.id)
        clearVehicleEfforts(target.id)
        return false
    end
    if state == "stalled" then
        setCooldown(botId, target.id)
        Stats.Add(job.totalHealed >= MIN_HEALED_PARTIAL and "supportVehRepairPartial" or "supportVehRepairNoHeal")
        local weapons = soldier.weaponsComponent
        local slot = weapons and weapons.currentWeaponSlot
        Log.Limited("support repair stall", string.format("repair: %s stalled on %s (%.0f -> %.0f / %.0f hp, +%.0f hp, hull %.1f m, center %.1f m, slot %s)",
            bot.name, tostring(target.type), job.hpStart, stepHp, stepMaxHp, job.totalHealed, hullDist, centerDist, tostring(slot)))
        releaseJob(bot, botId, target.id)
        clearEffort(botId, target.id)
        return false
    end
    if state == "drawFailed" then
        setCooldown(botId, target.id)
        Stats.Add("supportVehRepairDrawFailed")
        local weapons = soldier.weaponsComponent
        local slot = weapons and weapons.currentWeaponSlot
        Log.Limited("support repair drawfail", string.format("repair: %s failed to draw tool for %s (slot %s, hull %.1f m)",
            bot.name, tostring(target.type), tostring(slot), hullDist))
        releaseJob(bot, botId, target.id)
        clearEffort(botId, target.id)
        return false
    end
    if state == "gone" then
        releaseJob(bot, botId, target.id)
        clearEffort(botId, target.id)
        return false
    end
    saveEffort(botId, job)
    return true
end

function RepairVehicles.Move(bot, transform, deltaTime)
    return move(bot, transform, deltaTime, false)
end

function RepairVehicles.MovePriority(bot, transform, deltaTime)
    if not RepairVehicles.HasPriority(bot) then
        return false
    end
    return move(bot, transform, deltaTime, true)
end

return RepairVehicles
