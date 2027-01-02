-- Offline checks for the BF1-inspired combat ledger and derived behavior profile.
local checks = 0
local function check(value, message)
    checks += 1
    assert(value, message)
end

local loaded = {}
local host = setmetatable({
    Game = { GetGameMode = function() return "Conquest0" end },
}, { __index = getfenv() })

function host.require(path)
    local name = path:match("([^/]+)$")
    if not loaded[name] then
        loaded[name] = setfenv(assert(loadstring(assert(sources[name], path), name)), host)()
    end
    return loaded[name]
end

math.randomseed(20270102)
local Behavior = host.require("Behavior")
local Threat = host.require("Threat")
loaded.Perception = {}
local Aiming = host.require("Aiming")
local WeaponArcs = host.require("WeaponArcs")
local Defensive = host.require("Defensive")

check(#Behavior.Keys == 20, "combat tuning must keep the existing launcher key contract")
local profile = Behavior.For(1)
check(profile.noticeScale and profile.threatMemory and profile.targetCommit, "derived combat profile fields exist")
check(profile.attackBias > 0.2 and profile.attackBias < 0.8, "attack bias is bounded")

local state = Threat.NewState(2, 10.0)
Threat.Touch(state, 11, 4.0, { x = 1, y = 0, z = 2 }, 0.0, "damage")
Threat.Touch(state, 12, 2.0, { x = 4, y = 0, z = 5 }, 0.0, "visual")
check(Threat.Count(state) == 2, "threat ledger stores multiple targets")
check(Threat.Value(state, 11, 0.0) > Threat.Value(state, 12, 0.0), "damage evidence outranks visual evidence")
local atFive = Threat.Value(state, 11, 5.0)
check(atFive < 4.0 and atFive > 2.0, "threat value decays continuously")
Threat.Touch(state, 13, 8.0, nil, 5.0, "damage")
check(Threat.Count(state) == 2 and Threat.Value(state, 13, 5.0) > Threat.Value(state, 12, 5.0),
    "new strong evidence evicts the weakest threat")
local visual = Threat.NewState(2, 10.0)
Threat.TouchVisual(visual, 21, 1.2, { x = 0, y = 0, z = 0 }, 0.0, true)
local firstVisual = Threat.Value(visual, 21, 0.0)
Threat.TouchVisual(visual, 21, 1.2, { x = 0, y = 0, z = 0 }, 0.0, false)
check(Threat.Value(visual, 21, 0.0) == firstVisual,
    "continuous visual confirmation does not accumulate threat")
Threat.TouchVisual(visual, 21, 1.2, { x = 0, y = 0, z = 0 }, 0.0, true)
check(Threat.Value(visual, 21, 0.0) > firstVisual, "reacquired visual confirmation adds threat once")
Threat.Decay(state, 100.0)
check(Threat.Count(state) == 0, "old threats are pruned")

local quick = Aiming.ReactionDelay(8.0, 0.95, profile, 1.0, 1.0)
local peripheral = Aiming.ReactionDelay(8.0, -0.5, profile, 1.0, 0.2)
check(peripheral > quick, "turning and low confidence add reaction delay")
math.randomseed(20270103)
local reactionWithoutPressure = Aiming.ReactionDelay(30.0, 0.0, profile, 1.0, 0.8)
math.randomseed(20270103)
local reactionWithLegacyArgument = Aiming.ReactionDelay(30.0, 0.0, profile, 1.0, 0.8, 1.0)
check(reactionWithoutPressure == reactionWithLegacyArgument,
    "reaction delay ignores the legacy suppression argument")

local maxYaw, minPitch, maxPitch = WeaponArcs.Limits("Live/Pacific/Vehicles/VEH_Towable_6Pounder", true)
check(maxYaw < 0.5 and minPitch < 0 and maxPitch < 0.4, "six-pounder keeps its narrow legal mount arc")
local clampedYaw, clampedPitch = WeaponArcs.Clamp(1.2, -1.0, maxYaw, minPitch, maxPitch)
check(math.abs(clampedYaw) <= maxYaw and clampedPitch >= minPitch and clampedPitch <= maxPitch,
    "fixed mount aim is clamped before input")
check(WeaponArcs.IsLegal(clampedYaw, clampedPitch, maxYaw, minPitch, maxPitch), "clamped fixed mount aim is legal")
local vehicleYaw, vehiclePitch = WeaponArcs.Clamp(4.0, 2.0, math.pi, -1.2, 1.2)
check(vehicleYaw <= math.pi and vehicleYaw >= -math.pi and vehiclePitch == 1.2,
    "mobile vehicle uses the full legal yaw envelope and bounded pitch")

local slide = {}
local alwaysTrigger = function() return 0.1 end
check(not Defensive.SlideDecision(slide, 0.9, { sprinting = true, forward = true, clear = true }, alwaysTrigger),
    "slide cannot trigger before one second of continuous sprint")
check(Defensive.SlideDecision(slide, 0.2, { sprinting = true, forward = true, clear = true }, alwaysTrigger),
    "clear sprint can trigger a slide input after one second")
check(Defensive.SlideDecision(slide, 0.1, { sprinting = true, forward = true, clear = true }, alwaysTrigger),
    "slide pulse remains active for its short duration")
check(not Defensive.SlideDecision(slide, 0.1, { sprinting = true, forward = true, clear = false }, alwaysTrigger),
    "discovering an enemy cancels the slide state")
local indoorProfile = { cover = 1.0 }
check(Defensive.IndoorChance(indoorProfile, { targetVisible = false, lastSeenTimer = 0, attackerTimer = 0 }, 30) > 0.7,
    "high-cover behavior increases indoor entry preference")
check(Defensive.IndoorChance(indoorProfile, { targetVisible = true, lastSeenTimer = 0, attackerTimer = 0 }, 30) == 0,
    "indoor entry preference is disabled during a visible fight")

-- Exercise the actual input writer and navigation/cover routines against a
-- deterministic terrain and seat, without loading TONGA or a game process.
local function noop() end
local function no() return false end
local function yes() return true end
local vec = vector.create
local origin, forward = vec(0, 0, 0), vec(0, 0, 1)
host.RayCastFlags = setmetatable({}, { __index = function() return 0 end })
host.NavMesh = { Snap = function(_, p) return p end, CanGoStraight = yes }
host.RaycastManager = { Raycast = noop, RaycastHits = no }
loaded.Clock = { now = 1 }
loaded.Log = { Limited = noop, Info = noop }
loaded.Stats = { Add = noop }
loaded.Vehicles = { List = function() return {} end }
loaded.Perception.SightFraction = function() return 2 end
loaded.Perception.Downed = function() return {} end
loaded.Perception.IsSmokeBetween = no
loaded.Perception.IsSightBlocked = no
loaded.Perception.ChestHeight = function() return 1 end
loaded.ArmourHits = {}
loaded.Water = { IsDeep = no, IsWaterAt = no, InWater = no }
loaded.Windows, loaded.LocalNav, loaded.BadGoals, loaded.Perf = {}, {}, {}, {}
loaded.Mcoms, loaded.Routes = {}, {}
loaded.Rush = { PushTo = no, StopPushing = noop }
local TankGun = host.require("TankGun")
local sent
local function seat(typeName, fixed, gunner, position, oldYaw, oldPitch)
    sent = nil
    local crew = { player = { teamId = 1, id = 1 }, name = "crew", action = {},
        input = { SetVehicleAim = function(_, yaw, pitch) sent = { yaw, pitch } end } }
    local vehicle = { type = typeName, position = origin, forward = forward, id = 7 }
    local alive = {}
    if position then
        alive[1] = { team = 2, id = 2, position = position, player = { name = "target" } }
    end
    if oldYaw then
        crew.tankGun = { yaw = oldYaw, pitch = oldPitch, attackerTimer = 0, onAim = 0, fireTimer = 0,
            fightBlocked = 0, reaction = 0, logTimer = 0 }
    end
    TankGun.Update(crew, vehicle, alive, 0.05, gunner, fixed, false)
    return crew
end
local six = "/VEH_Towable_6-Pounder"
seat(six, true, false, vec(5, 0, 30))
check(sent and sent[1] < 0 and sent[1] >= -0.35, "six-pounder signed negative yaw reaches the engine")
seat(six, true, false, nil, -2, 1.4)
check(sent and sent[1] == -0.35 and sent[2] == 0.28, "idle gun clamps stale state on both axes")
seat("/VEH_Tank_StugIV", false, false, nil, 1.7, -1)
check(sent and sent[1] == 0.2094 and sent[2] == -0.2618, "casemate keeps its narrow stops")
seat("/VEH_Stationary_MG34", true, true, vec(5, 0, 30), -1.5, 0.9)
check(sent and sent[1] == -0.90 and sent[2] == 0.45, "fixed MG clamps after tracking and wobble")
local out = seat("/VEH_Stationary_MG34", true, true, vec(30, 0, -5))
check(not sent and not out.action.fire, "MG cannot follow or fire at a target behind its stops")
local ten = "/VEH_Stationary_Type_10"
seat(ten, true, false, nil, -0.3, 1.5)
check(sent and sent[1] > 5 and sent[1] < 2 * math.pi and sent[2] == 1.25, "Type 10 output observes AA stops")
seat("/VEH_Tank_Tiger", false, false, nil, 2.4, 1.3)
check(sent and sent[1] > 2 and sent[2] == 0.3491, "mobile tank turret retains the bounded main gun elevation")
local traverse, low, high = WeaponArcs.Limits(ten, true)
check(TankGun.IsAAGun(ten) and TankGun.IsCannonEmplacement(ten) and traverse == math.pi and low == -0.18
    and high == 1.25, "Type 10 classification agrees across AA, cannon and input")
check(not TankGun.IsAAGun("Type100") and TankGun.IsCannonEmplacement("Six Pounder"), "classify resource variants")
check(WeaponArcs.Limits("unmapped", true) == 0.35, "unidentified posts use narrow stops")
check(not WeaponArcs.IsLegal(0/0, 1, math.pi, -1.2, 1.2), "non-finite aim cannot authorize fire")
check(WeaponArcs.EngineYaw(-0.1, math.pi) > 6, "unrestricted yaw uses unsigned camera convention")

local run = { sprinting = true, forward = true, clear = true }
local stateRun = {}
local active, pressed = Defensive.SlideDecision(stateRun, 1.0, run, alwaysTrigger)
check(active and pressed, "first crouch press")
active, pressed = Defensive.SlideDecision(stateRun, 0.10, run, alwaysTrigger)
check(active and not pressed, "release between presses")
active, pressed = Defensive.SlideDecision(stateRun, 0.08, run, alwaysTrigger)
check(active and pressed, "second crouch press")
check(not Defensive.SlideDecision(stateRun, 0.12, run, alwaysTrigger), "slide ends without holding prone")
check(not Defensive.SlideDecision(stateRun, 3.0, run, alwaysTrigger), "no reroll every tick")
local mid = function() return 0.5 end
check(not Defensive.SlideDecision({}, 1, run, mid), "ordinary run rejects a mid-range roll")
local dash = { sprinting = true, forward = true, clear = false, dash = true }
local gated = {}
Defensive.SlideDecision(gated, 0.9, run, alwaysTrigger)
check(not Defensive.SlideDecision(gated, 0.1, dash, alwaysTrigger), "no banking ordinary sprint time for a cover dash")
check(not Defensive.SlideDecision(stateRun, 0.2, { sprinting = false }, alwaysTrigger), "stop ends the slide opportunity")
local locked = {}
Defensive.SlideDecision(locked, 1, run, alwaysTrigger)
Defensive.SlideDecision(locked, 0.1, { sprinting = false }, alwaysTrigger)
check(not Defensive.SlideDecision(locked, 1, run, alwaysTrigger), "a second sprint cannot bypass the cooldown")
check(Defensive.SlideDecision({}, 1, dash, mid), "a committed dash can evade while a threat is visible")
local interrupted = {}
Defensive.SlideDecision(interrupted, 0.9, run, alwaysTrigger)
Defensive.SlideDecision(interrupted, 0.1, { sprinting = false }, alwaysTrigger)
check(not Defensive.SlideDecision(interrupted, 0.2, run, alwaysTrigger), "partial runs cannot be combined")

local Steering = host.require("Steering")
local runner = { steer = { water = {} }, action = {}, move = { sprint = true, forward = 1 } }
for i = 1, 40 do
    Steering.ApplySlide(runner, origin, 1 / 30)
end
check(runner.steer.sprintTime == 0, "a wall blocks sprint time even with forward held")
for i = 1, 29 do
    Steering.ApplySlide(runner, vec(0, 0, i / 5), 1 / 30)
end
check(runner.steer.sprintTime > 0.9 and not runner.move.slide, "actual forward displacement counts")
runner.move.jump = true
Steering.ApplySlide(runner, vec(0, 0, 6), 1 / 30)
check(runner.steer.sprintTime == 0, "jump interrupts the physical run")

local Cover = host.require("Cover")
local infantry = { cover = Cover.NewState(), player = { teamId = 1 }, name = "cover",
    steer = { viewYawKnown = true, viewYaw = 0, viewPitch = 0 }, move = {}, action = { fire = true, zoom = true } }
local combat = { suppression = 0, engageCover = true, defensiveRetreat = true }
local frame = { trans = origin, forward = forward, right = vec(1, 0, 0) }
host.RaycastManager.RaycastHits = function(_, flags, from)
    return vector.magnitude(from) > 9, false
end
Cover.Update(infantry, combat, frame, { position = vec(0, 0, 50) }, { distance = 50 }, 1, false, false, 0.05, 0)
check(infantry.cover.active and infantry.cover.dash and vector.magnitude(infantry.cover.spot) > 9,
    "the search can actually reach cover beyond the old 8.5 m cutoff")
frame.forward = vector.normalize(infantry.cover.spot)
Cover.MoveTo(infantry, combat, frame, 0.05, 0)
check(infantry.move.sprint and infantry.defensiveSprint and not infantry.action.fire and not infantry.action.zoom,
    "sprinting towards cover releases trigger and sights")

local Doors = host.require("Doors")
local door = { id = 4, x = 0, y = 0, z = 6, fx = 0, fz = 1, position = vec(0, 0, 6) }
local goal = vec(0, 0, 40)
Doors.NearestInfo = function() return door end
host.RaycastManager.RaycastHits = no
host.RaycastManager.Raycast = function(_, from)
    return from.z >= 7 and math.abs(from.x) < 1 and { normal = vec(0, -1, 0) } or nil
end
local candidate = Doors.FindEntry(origin, goal)
check(candidate and candidate.id == 4 and candidate.point.z > 6, "roofed point is beyond the door")
check(not Doors.FindEntry(origin, goal, 28, { [4] = 15 }), "door cooldowns apply to entrance preferences")
host.RaycastManager.RaycastHits = yes
check(not Doors.FindEntry(origin, goal), "entry behind a wall is rejected")
host.RaycastManager.RaycastHits = no
host.RaycastManager.Raycast = function(_, from)
    return math.abs(from.x) > 2 and { normal = vec(0, -1, 0) } or nil
end
local bunker = Doors.FindEntry(origin, goal)
check(bunker and not bunker.id, "open bunker with overhead protection needs no animated door")
host.NavMesh.CanGoStraight = no
check(not Doors.FindEntry(origin, goal), "unreachable open shelter is rejected")
host.NavMesh.CanGoStraight = yes

loaded.BadGoals.Near = no
host.Game.IsOutsideCombatArea = no
local Navigator = host.require("Navigator")
local nav = { request = 0, failed = 0, path = {} }
local walker = { player = { teamId = 1 }, steer = { water = {} }, combat = {} }
local function chooseEntry()
    for i = 1, 20 do
        loaded.Clock.now += 5
        local chosen = Navigator.IndoorGoal(walker, nav, origin, goal, true)
        if nav.indoorEntry then return chosen end
    end
    error("no shelter chosen")
end
local inside = chooseEntry()
check(inside ~= goal and Navigator.IndoorGoal(walker, nav, origin, goal, true) == inside, "retain the short detour")
local cancelled = nil
host.NavMesh.CancelPath = function(_, request) cancelled = request end
nav.request = 12
check(Navigator.IndoorGoal(walker, nav, inside, goal, true) == goal and not nav.indoorEntry and cancelled == 12,
    "crossing restores the original goal and cancels a late path")
chooseEntry()
walker.combat.targetVisible = true
check(Navigator.IndoorGoal(walker, nav, origin, goal, true) == goal and not nav.indoorEntry, "threat cancels the detour")
walker.combat.targetVisible = false
chooseEntry()
check(Navigator.IndoorGoal(walker, nav, origin, goal, false) == goal and not nav.indoorEntry, "urgent orders bypass shelter")
chooseEntry()
loaded.Clock.now += 13
check(Navigator.IndoorGoal(walker, nav, origin, goal, true) == goal and not nav.indoorEntry, "abandon stale detour")
chooseEntry()
nav.failed += 1
check(Navigator.IndoorGoal(walker, nav, origin, goal, true) == goal and not nav.indoorEntry, "failed path restores order")

chooseEntry()
local changed = vec(20, 0, 0)
check(Navigator.IndoorGoal(walker, nav, origin, changed, true) == changed and not nav.indoorEntry,
    "changed objective releases the entrance")
chooseEntry()
walker.nav = nav
Navigator.Reset(walker)
check(nav.indoorEntry == nil and nav.nextIndoorCheck == 0, "a new life drops indoor commitments")

print(string.format("PASS %d combat quality assertions", checks))
