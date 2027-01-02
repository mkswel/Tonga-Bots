-- Walk to the nearest eligible teammate and let BFV own the entire revive.
-- The plugin never advances or completes a soldier's health state.

local Behavior = require('Behavior')
local Clock = require('Clock')
local Log = require('Log')
local Stats = require('Stats')
local Navigator = require('Movement/Navigator')
local Steering = require('Movement/Steering')
local Water = require('Movement/Water')
local Perception = require('Combat/Perception')
local GameMode = require('Objectives/GameMode')
local Airborne = require('Objectives/Airborne')

local Revive = {}

-- A medic revives any teammate, quickly; another class only its own squad, more slowly (the game's rule).
local MEDIC_RANGE = 60.0
local SQUAD_RANGE = 40.0
local MEDIC_PREFERENCE = 15.0 -- metres a squadmate must be closer by to be picked over a medic
local START_DISTANCE = 1.6    -- flat metres from the downed soldier to start the revive
local STALL_SECONDS = 6.0     -- no metre closer in this long: give the assignment up
local IGNORE_SECONDS = 20.0   -- ... and leave that teammate to others this long
local MAX_REVIVE_SECONDS = 15.0
local ROUTE_REVIVE_RANGE = 8.0 -- a bot on a recorded route revives only this close (flat metres)

-- Downed player ids with a reviver assigned (a downed bot holds on for it).
local incoming = {}
local assignTime = 0.0
local lastMapKey = nil

-- Whether a body lies where a reviver can walk (navmesh within 1.5 m at its level), else revivers get stuck on it.
-- Cached per body: player id -> { position, ok }.
local reachable = {}

local function isHoldingInteract(bot)
    local rush = bot.objective and bot.objective.rush
    return rush ~= nil and (rush.hold or 0) > 0 and Clock.now - (rush.holdAt or -1e9) <= 0.5
end

local function flatDistance(a, b)
    return math.sqrt((a.x - b.x) ^ 2 + (a.z - b.z) ^ 2)
end

local function bodyReachable(id, position)
    local known = reachable[id]
    if known and flatDistance(known.position, position) < 1.0 and math.abs(known.position.y - position.y) < 1.5 then
        return known.ok
    end
    local onMesh = Navigator.NearestMeshAtLevel(position)
    local ok = onMesh ~= nil and flatDistance(onMesh, position) <= 1.5
    reachable[id] = { position = position, ok = ok }
    if not ok then
        Stats.Add("reviveBodiesOffMesh")
        Log.Limited("revive off mesh", string.format("downed soldier at [%.1f, %.1f, %.1f] has no navmesh within 1.5 m at its level - no reviver sent",
            position.x, position.y, position.z))
    end
    return ok
end

function Revive.Reset(bot)
    local r = bot.revive
    if not r then
        return
    end
    if incoming[r.id] == r then
        incoming[r.id] = nil
    end
    bot.revive = nil
    if r.started then
        -- Release only our own interaction. The target may now belong to another reviver.
        bot.action.interact = false
        if bot.player.isValid then
            bot:SetLevel(EntryInputActionEnum.EIAInteract, 0)
        end
        bot.poseTimer = 0.5
        bot.steer.viewYawKnown = false
    end
end

function Revive.IsActive(player)
    local r = incoming[player.id]
    return r ~= nil and r.started and r.player == player
end

-- True while a bot is on its way to revive `player`.
function Revive.IsIncoming(player)
    local r = incoming[player.id]
    return r ~= nil and r.player == player and r.soldier == player.soldier
end

local function drop(bot, why, ignore)
    local r = bot.revive
    Revive.Reset(bot)
    if ignore and r then
        -- One ignored teammate at a time: a new one replaces the last.
        bot.reviveIgnoreId, bot.reviveIgnoreUntil = r.id, Clock.now + IGNORE_SECONDS * (1 - 0.4 * Behavior.For(bot.player.teamId).revive)
    end
    if r and why then
        Log.Limited("revive dropped", string.format("%s: revive of %s given up - %s", bot.name, r.name, why))
    end
end

-- Called from the ordinary damage notification. Do not consume or edit damage.
function Revive.OnHurt(bot, soldier)
    local r = bot.revive
    if r and r.started and r.reviver == soldier then
        Stats.Add("reviveInterruptedByDamage")
        drop(bot, "reviver hit", true)
    end
end

-- Why a walk to a downed teammate stalled (fighting, path failed, not moving, detour ...), for the log and stats.
local function stallReason(bot, r, feet, distance)
    local nav, steer = bot.nav, bot.steer
    local moved = r.stallFrom and flatDistance(feet, r.stallFrom) or 0
    local pathLeft = 0
    if nav and #nav.path > 0 then
        local from = feet
        for k = nav.index, #nav.path do
            pathLeft += flatDistance(nav.path[k], from)
            from = nav.path[k]
        end
    end
    local reason
    if (r.stallUnderFire or 0) > STALL_SECONDS * 0.5 then
        reason = "underFire"
    elseif (r.stallFighting or 0) > STALL_SECONDS * 0.5 then
        reason = "fighting" -- an enemy in view beyond the under-fire range: the fight held it
    elseif (r.stallSupplying or 0) > STALL_SECONDS * 0.5 then
        reason = "supplying" -- a pouch / crate action held it
    elseif nav and nav.failed > 0 then
        reason = "pathFailed"
    elseif nav and nav.request ~= 0 and #nav.path == 0 then
        reason = "pathPending"
    elseif moved < 2 then
        reason = "notMoving"
    elseif nav and #nav.path > 0 and pathLeft > distance * 1.5 + 5 then
        reason = "detour"
    else
        reason = "noProgress"
    end
    Stats.Add("reviveStallBy_" .. reason)
    return string.format("%s (fighting %.1f s, supplying %.1f s, moved %.1f m, under fire %.1f s, path %d waypoint(s), %.0f m of path left, failed %d, stuck streak %d)",
        reason, r.stallFighting or 0, r.stallSupplying or 0, moved, r.stallUnderFire or 0, nav and #nav.path or 0, pathLeft, nav and nav.failed or 0, steer and steer.stuckStreak or 0)
end

-- Every other tick (with the objectives): re-checks the assignments and gives every downed soldier without a reviver
-- the best free bot. alive: the soldier snapshot (Perception.Snapshot; the downed come from Perception.Downed).
function Revive.Assign(bots, alive, deltaTime)
    -- Every 0.25 s (every tick costs too much), with the time since the last pass.
    assignTime += deltaTime
    if assignTime < 0.25 then
        return
    end
    deltaTime, assignTime = assignTime, 0.0
    local mapKey = tostring(Game:GetMapName() or "") .. ":" .. tostring(Game:GetGameMode() or "")
    if mapKey ~= lastMapKey then
        lastMapKey = mapKey
        table.clear(reachable)
    end
    local downed = {}
    for _, entry in ipairs(Perception.Downed()) do
        local p = entry.position
        -- (Not one down in water: the reviver would swim after it.)
        if entry.soldier.isValid and entry.soldier.isInteractiveManDown
            and not Water.IsWaterAt(p.x, p.y + 1.0, p.z) and bodyReachable(entry.id, p) then
            downed[entry.id] = entry
        end
    end

    table.clear(incoming)
    for _, bot in ipairs(bots) do
        local r = bot.revive
        if r then
            local target = downed[r.id]
            local soldier = bot:Soldier()
            local me = soldier and Perception.Find(alive, bot.player.id)
            if soldier and bot.player.vehicle then
                -- Got into a vehicle: someone else revives (Revive.Update doesn't run in a seat).
                Stats.Add("reviveDroppedInVehicle")
                drop(bot, "got into a vehicle")
            elseif not soldier or (not me and not r.started) then
                Revive.Reset(bot)
            elseif not r.started and (not target or target.soldier ~= r.soldier) then
                Revive.Reset(bot)
            elseif not r.started and (isHoldingInteract(bot)
                or (GameMode.IsAirborne() and Airborne.IsCarrier(bot.player.id))) then
                drop(bot, "busy with objective")
            else
                if target then
                    r.position = target.position
                end
                incoming[r.id] = r
                -- Airborne: drop an unstarted revive when the bot is sent for a loose bomb no farther than the teammate.
                if not r.started and GameMode.IsAirborne()
                    and Airborne.IsFetcher(bot.player.id, me.position, flatDistance(me.position, r.position)) then
                    Stats.Add("reviveDropBombFetcher")
                    incoming[r.id] = nil
                    drop(bot, "sent for the loose bomb", true)
                elseif not r.started then
                    -- Not a metre closer in STALL_SECONDS (plain time, fighting included): give it up for someone else,
                    -- so the teammate isn't held down waiting.
                    local distance = flatDistance(me.position, r.position)
                    if not r.best or distance < r.best - 1.0 then
                        r.best, r.stall, r.stallFrom, r.stallUnderFire = distance, 0.0, me.position, 0.0
                        r.stallFighting, r.stallSupplying = 0.0, 0.0
                    end
                    r.stall += deltaTime
                    if r.stall > STALL_SECONDS * (1 + 0.35 * Behavior.For(bot.player.teamId).revive) then
                        Stats.Add("reviveStalls")
                        incoming[r.id] = nil
                        drop(bot, string.format("%.1f m away, no metre closer in %.0f s - %s", distance, STALL_SECONDS,
                            stallReason(bot, r, me.position, distance)), true)
                    end
                end
            end
        end
    end

    -- Humans first: they get the pick of the revivers, and their squadmates come from twice SQUAD_RANGE.
    local order = {}
    for id, target in pairs(downed) do
        table.insert(order, { id = id, target = target, human = target.player and target.player.isValid and target.player.onlineId ~= 0 })
    end
    table.sort(order, function(a, b)
        return a.human and not b.human
    end)
    for _, item in ipairs(order) do
        local id, target = item.id, item.target
        if not incoming[id] and target.player and target.player.isValid then
            local best, bestCost, bestMedic = nil, math.huge, false
            local squad = target.player.squadId
            for _, bot in ipairs(bots) do
                local ignored = bot.reviveIgnoreId == id and Clock.now < (bot.reviveIgnoreUntil or 0)
                if not bot.revive and not bot.passive and bot.player.teamId == target.team and bot.player.id ~= id
                    and not ignored and bot:Soldier()
                    and not (bot.drive and (bot.drive.phase == "walking" or bot.drive.phase == "swimming"))
                    and not isHoldingInteract(bot)
                    and not (GameMode.IsAirborne() and Airborne.IsCarrier(bot.player.id)) then
                    local inVehicle = bot.player.vehicle ~= nil
                    local me = Perception.Find(alive, bot.player.id)
                    local seat = inVehicle and bot.player.seatTransform
                    local position = me and me.position or (seat and seat.trans)
                    if position then
                        local distance = flatDistance(position, target.position)
                        local medic = bot.kitClass == "Medic"
                        local squadmate = squad ~= 0 and bot.player.squadId == squad
                        local profile = Behavior.For(bot.player.teamId)
                        local reach = 1 + (item.human and 0.65 or 0.50) * profile.revive
                        local inRange = (medic and distance < MEDIC_RANGE * reach)
                            or (squadmate and distance < SQUAD_RANGE * reach * (1 + 0.25 * profile.squad) * (item.human and 2 or 1))
                        -- A bot on a recorded route only revives right beside it, so it doesn't leave the route.
                        local onRoute = bot.nav and bot.nav.route ~= nil
                        if inRange and onRoute and distance > ROUTE_REVIVE_RANGE then
                            inRange = false
                            Stats.Add("reviveSkipOnRoute")
                        end
                        -- Airborne: a bot sent for a loose bomb no farther than the teammate fetches it first.
                        if inRange and GameMode.IsAirborne() and Airborne.IsFetcher(bot.player.id, position, distance) then
                            inRange = false
                            Stats.Add("reviveSkipBombFetcher")
                        end
                        if inRange and inVehicle then
                            -- Not from a vehicle: it can't reach the body.
                            Stats.Add("reviveSkipInVehicle")
                        elseif inRange then
                            local cost = distance + (medic and 0 or MEDIC_PREFERENCE)
                            if cost < bestCost then
                                best, bestCost, bestMedic = bot, cost, medic
                            end
                        end
                    end
                end
            end
            if best then
                best.revive = {
                    id = id, name = target.player.name, player = target.player, soldier = target.soldier, position = target.position,
                    started = false, elapsed = 0.0, best = nil, stall = 0.0,
                }
                incoming[id] = best.revive
                Stats.Add(bestMedic and "reviveAssignedMedic" or "reviveAssignedSquad")
                Log.Limited("revive assigned", string.format("%s (%s) goes to revive %s, %.0f m away", best.name,
                    bestMedic and "medic" or "squadmate", target.player.name, bestCost - (bestMedic and 0 or MEDIC_PREFERENCE)))
            end
        end
    end
end

local function eligible(bot, soldier, r)
    local player, other = bot.player, r.player
    return bot:Soldier() == soldier and not player.inVehicle and not player.vehicle
        and (not r.started or r.reviver == soldier)
        and other.isValid and other.soldier == r.soldier and r.soldier.isValid
        and not other.inVehicle and other.teamId == player.teamId and other.id ~= player.id
        and (bot.kitClass == "Medic" or (player.squadId ~= 0 and player.squadId == other.squadId))
end

function Revive.Update(bot, soldier, transform, deltaTime)
    local r = bot.revive
    if not r then
        return false
    end
    if not eligible(bot, soldier, r) then
        drop(bot, "soldier or eligibility changed")
        return false
    end
    local target = r.soldier
    if r.started then
        r.elapsed += deltaTime
        if Perception.CanAct(target) then
            -- Ignore a single contradictory live sample during the native transition.
            r.recoveredFor = r.recoveredFor and r.recoveredFor + deltaTime or 0.0
        else
            r.recoveredFor = nil
        end
        if r.recoveredFor and r.recoveredFor >= 0.15 then
            Stats.Add("revivesDone")
            Stats.Add("revivesDoneTeam" .. tostring(bot.player.teamId))
            Revive.Reset(bot)
            return false
        end
        if r.elapsed >= MAX_REVIVE_SECONDS then
            Stats.Add("reviveTimeouts")
            drop(bot, "native interaction timed out", true)
            return false
        end
    elseif not target.isInteractiveManDown then
        drop(bot, "no longer downed")
        return false
    end

    local targetTransform = target.worldTransform
    if not transform or not targetTransform then
        drop(bot, "missing transform")
        return false
    end
    r.position = targetTransform.trans
    local feet = transform.trans
    local distance = flatDistance(feet, r.position)
    local height = math.abs(r.position.y - feet.y)
    if not r.started and (distance > START_DISTANCE or height > 1.25) then
        r.facing = false
        Navigator.NavigateTo(bot, transform, r.position, deltaTime, true)
        Stats.Add("reviveMovingTicks")
        return true
    end
    -- Ignore smoke and soldiers, but don't start through solid walls or across floors.
    if distance > 2.6 or height > 1.75 or Perception.SightFraction(feet + vector.create(0, 0.85, 0),
        r.position + vector.create(0, 0.45, 0)) < 0.98 then
        drop(bot, "teammate out of reach", true)
        return false
    end
    if not r.started then
        -- Let the steering input reach the engine before requesting the interaction.
        local dx, dz = r.position.x - feet.x, r.position.z - feet.z
        Steering.Face(bot, transform, dx, dz, deltaTime)
        local fwd = transform.forward
        if not r.facing or (distance > 0.25 and fwd.x * dx + fwd.z * dz < distance * 0.7) then
            r.facing = true
            return true
        end
        local kind = soldier:Revive(target)
        if not kind or kind == 0 or bot.revive ~= r then
            Stats.Add("reviveRefusals")
            drop(bot, "native interaction refused", true)
            return false
        end
        r.started, r.reviver, r.elapsed = true, soldier, 0.0
        Stats.Add(kind == 1 and "revivesStartedMedic" or "revivesStartedSquad")
    end
    bot.action.interact = true
    return true
end

return Revive
