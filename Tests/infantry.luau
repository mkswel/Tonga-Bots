-- Real plugin modules with stateful stand-ins for the BFV host.
local sources = ...
local checks = 0
local function check(ok, why)
    checks += 1
    assert(ok, why)
end
local function noop() end
local function no() return false end
local function empty() return {} end
local vec = vector.create
local zero, forward = vec(0, 0, 0), vec(0, 0, 1)
local clock = { now = 10, TickRate = function() return 60 end }
clock.Advance = function(dt) clock.now += dt end
local snapshot, damageHook, blocked, rounds = {}, nil, false, 1
local host = setmetatable({
    EntryInputActionEnum = setmetatable({}, { __index = function(_, key) return key end }),
    EntryInputFlags = { AuthoritativeAiming = 1 },
    EntryInput = function()
        return { levels = {}, SetLevel = function(self, k, v) self.levels[k] = v end,
            ClearVehicleAim = function(self) self.cleared = true end }
    end,
    CharacterPoseType = { CharacterPoseType_Stand = 0, CharacterPoseType_Crouch = 1, CharacterPoseType_Prone = 2 },
    RayCastFlags = setmetatable({}, { __index = function() return 0 end }),
    NavMesh = { Snap = function(_, p) return p end, CanGoStraight = function() return true end },
    RaycastManager = { RaycastHits = no, Raycast = function() return blocked and { fraction = 0.3 } or nil end },
    PlayerManager = { GetSoldierSnapshot = function() return snapshot end, GetPlayersByTeam = empty },
    SmokeManager = { GetVolumes = empty },
    Game = { GetGameMode = function() return "Conquest0" end, GetMapName = function() return "test" end },
    Hooks = { Install = function(_, name, _, fn) if name == "Soldier:Damage" then damageHook = fn end end },
}, { __index = getfenv() })
local modules = {
    Clock = clock, Stats = { Add = noop }, Log = { Limited = noop, Info = noop }, Perf = { Start = noop, Stop = noop },
    Vehicles = { List = empty }, GameMode = { IsAirborne = no, IsFinalStand = no, HasPlantObjectives = no, IsRushLike = no },
    Steering = {
        Reset = function(b) b.steer = { water = {}, viewYaw = 0, viewPitch = 0 } end,
        CancelSlide = function(b) b.steer.slideTimer = 0 end, Face = noop, Hold = noop,
        EnsureView = function() return 0, 1 end,
    },
    Navigator = { Reset = noop, NearestMeshAtLevel = function(p) return p end, NavigateTo = noop },
    LocalNav = { UpdateAliveGrid = noop, NoteDangerSpot = noop }, Bounds = { Reset = noop },
    Water = { IsWaterAt = no, IsDeep = no }, Melee = { Clear = noop, Reset = noop, NewState = empty,
        IsLocked = function(b) return b.locked end, OnDamage = noop, UpdateLock = no },
    AntiTank = { NewState = empty, Update = noop }, TankGun = { Install = noop, NoteDamage = noop,
        Forget = function(b) if b.tankGun then b.input:ClearVehicleAim() b.tankGun = nil end end },
    RepairVehicles = { Release = noop }, Supplies = { Reset = function(b) b.supplies = {} end },
    Driving = { Forget = noop }, Flying = { Forget = noop }, Objectives = { NewState = empty, BeginTick = noop },
    Rush = { StopPushing = noop, ATTACKER_PUSH_MIN_RANGE = 10 }, ShotTracer = { Update = noop },
    NavMapExport = { Update = noop }, Heat = { Update = noop },
    Governor = { FarThinkEvery = function() return 1 end, Update = noop },
    Weapon = { SlotRounds = function() return rounds end, CheckAmmo = noop, Live = noop },
}
for _, name in ipairs({ "Airborne", "Build", "Mcoms", "Sectors", "TankDeploys", "BotSpawner",
    "BotNames", "PlaneRecorder", "Targeting", "Firing", "Flares", "BadGoals", "Points" }) do
    modules[name] = {}
end
function host.require(path)
    local key = path:match("[^/]+$")
    if not modules[key] then
        modules[key] = setfenv(assert(loadstring(assert(sources[key], key), key)), host)()
    end
    return modules[key]
end

local Bot = host.require("Bot")
local Revive, Perception, Combat = modules.Revive, modules.Perception, modules.Combat
local Grenades, Cover = modules.Grenades, modules.Cover
local function makeBot(id, pos)
    local player = { id = id, name = "test" .. id, teamId = 1, squadId = 1, isValid = true, onlineId = 0 }
    local soldier = { isValid = true, isAlive = true, health = 100, isInteractiveManDown = false, player = player,
        pose = 0, worldTransform = { trans = pos or zero, forward = forward, right = vec(1, 0, 0) } }
    player.soldier = soldier
    local b = Bot.new(player)
    b.inputReleased = false
    return b, soldier
end
local function entry(s)
    return { id = s.player.id, team = 1, player = s.player, soldier = s, position = s.worldTransform.trans, manDown = false }
end
local function fire(b)
    b.action.fire, b.action.zoom, b.action.reload, b.move.forward, b.move.sprint = true, true, true, 1, true
    b:ApplyInput()
end
local function neutral(b)
    for _, v in pairs(b.input.levels) do
        if v ~= 0 then return false end
    end
    return b.input.flags == 0 and b.input.zoomLevel == 0
end

do
    local b, s = makeBot(2)
    local manager = host.require("BotManager")
    table.insert(manager.GetBots(), b)
    snapshot = { entry(s) }
    fire(b)
    check(b:IsHoldingFire(), "living trigger held")
    b.tankGun = {}
    s.isInteractiveManDown = true
    manager.OnEngineUpdate(1/60) -- even player id skips this AI turn
    check(b.inputReleased and neutral(b) and b.input.cleared, "down releases all input before next AI turn")
    check(#Perception.Alive() == 0 and #Perception.Downed() == 1, "live down beats stale alive snapshot")
    manager.OnEngineUpdate(1/60)
    check(b.wasDown and b.deadTime == 0, "downed soldier cannot start respawn")
    table.clear(manager.GetBots())
    b.combat.burstShotsLeft, b.grenades.timer = 4, 1
    s.isInteractiveManDown = false
    check(not b:PollLife(nil), "live flicker cannot immediately rearm")
    clock.Advance(0.5)
    s.isInteractiveManDown = true
    b:PollLife(nil)
    s.isInteractiveManDown = false
    clock.Advance(0.5)
    check(not b:PollLife(nil), "second fall resets recovery")
    clock.Advance(0.8)
    check(b:PollLife(nil) == s and b.combat.burstShotsLeft == 0 and b.grenades.timer == 0,
        "stable native revive clears old burst and throw")
    b.inputReleased = false
    fire(b)
    b:OnKilled()
    clock.Advance(2)
    check(neutral(b) and not b:PollLife(nil) and not b:Soldier(), "stale live after kill never reopens by timeout")
    b.player.soldier = nil
    local _, _, transition = b:PollLife(nil)
    check(transition, "missing body during transition does not redeploy")
    snapshot = { entry(s) }
    check(#Perception.Snapshot() == 0 and #Perception.Downed() == 0, "removed soldier discarded")
end

do
    local b, s = makeBot(1)
    fire(b)
    s.health = 0
    b:ApplyInput(s)
    check(neutral(b), "final write vetoes zero health")
    s.health = 100
    b.inputReleased = false
    fire(b)
    s.isInteractiveManDown = true
    b:ApplyInput(s)
    check(neutral(b), "man-down between decision and write")
    s.isInteractiveManDown = false
    b.inputReleased = false
    fire(b)
    b.player.soldier = { isValid = true, isAlive = true }
    b:ApplyInput(s)
    check(neutral(b), "cannot write an old decision to a new soldier")
    b.player.soldier = s
    b.inputReleased, b.wantCrouch = false, true
    b:ApplyPose(s, 0.1)
    check(b.move.crouch, "native crouch pulse")
    check(b:NeedsActionTick(), "short crouch presses cannot be stretched by calm or far throttling")
    b.move.crouch = false
    b:ApplyPose(s, 0.1)
    check(not b.move.crouch, "no sustained crouch press")
    for _, key in ipairs({ "reload", "interact", "melee", "throwGrenade", "gadget2", "toolbox" }) do
        b.action[key] = true
        b:ApplyPose(s, 1)
        check(not b.move.crouch, "do not interrupt " .. key)
        b.action[key] = false
    end
    s.pose, b.wantCrouch = 2, false
    b:ApplyPose(s, 1)
    check(not b.move.crouch, "do not force prone soldier upright")
end

local function rescue(kind, human)
    local b, s = makeBot(1)
    local other, body = makeBot(2, forward)
    b.kitClass = kind == 2 and "Support" or "Medic"
    other.player.onlineId = human and 77 or 0
    body.isInteractiveManDown = true -- isAlive may overlap man-down
    snapshot = { entry(s), entry(body) }
    local alive = Perception.Snapshot()
    Revive.Assign({ b }, alive, 0.3)
    assert(b.revive and Revive.IsIncoming(other.player))
    s.Revive = function(_, patient)
        assert(patient == body)
        s.starts = (s.starts or 0) + 1
        return kind
    end
    Revive.Update(b, s, s.worldTransform, 0.05)
    if b.revive then Revive.Update(b, s, s.worldTransform, 0.05) end
    return b, s, body
end
for _, kind in ipairs({ 1, 2 }) do
    local b, s, body = rescue(kind, kind == 2)
    fire(b)
    check(b.input.levels.EIAInteract == 1 and not b:IsHoldingFire() and b.input.flags == 0
        and b.input.levels.EIAThrottle == 0 and b.input.zoomLevel == 0, "rescue owns input and camera")
    for i = 1, 26 do b:Update(0.25, s, {}) end
    check(s.starts == 1 and b.revive and b.revive.started and Revive.IsActive(body.player), "one native interaction through 6.5s")
    body.isInteractiveManDown = false
    b:Update(0.05, s, {})
    check(b.revive and Revive.IsActive(body.player), "one healthy reading cannot finish the interaction")
    body.isInteractiveManDown = true
    b:Update(0.05, s, {})
    body.isInteractiveManDown = false
    b:Update(0.05, s, {})
    b:Update(0.2, s, {})
    check(not b.revive and b.input.levels.EIAInteract == 0 and not Revive.IsIncoming(body.player), "native completion releases patient")
end
do
    local b, s, body = rescue(1)
    b:ApplyInput()
    Combat.InstallHooks(function(p) return p == b.player and b or nil end)
    local info = { damage = 17, isBulletDamage = true }
    local result = damageHook({}, s, info, { giver = { id = 90, teamId = 2 } })
    check(result == nil and info.damage == 17 and b.combat.pendingHits[1].damage == 17, "damage passes through unchanged")
    check(not b.revive and b.input.levels.EIAInteract == 0 and not Revive.IsIncoming(body.player), "damage interrupts interaction")
    b, s, body = rescue(0)
    check(not b.revive and body.isInteractiveManDown and s.starts == 1, "refusal cannot force a revive")
    b, s, body = rescue(1)
    b:Update(15.1, s, {})
    check(not b.revive and body.isInteractiveManDown, "timeout cannot force success")
    b, s, body = rescue(1)
    body.player.soldier = {}
    b:Update(0.05, s, {})
    check(not b.revive, "replacement patient cancels")
    b, s, body = rescue(2)
    body.player.squadId = 4
    b:Update(0.05, s, {})
    check(not b.revive, "squad changed")
    b, s, body = rescue(1)
    b:OnKilled()
    check(not b.revive and neutral(b) and not Revive.IsIncoming(body.player), "reviver died")
    blocked = true
    b, s, body = rescue(1)
    check(not b.revive and not s.starts, "no rescue through a wall")
    blocked = false
end

do
    local b, s = makeBot(1)
    local target = { position = vec(18, 0, 24) }
    local me = { feet = zero, eye = vec(0, 1.6, 0), fwdX = 0.6, fwdZ = 0.8 }
    local function search()
        return Cover.Update(b, b.combat, s.worldTransform, target, { distance = 30 }, 1, false, false, 0.05, 0)
    end
    local _, exposed = search()
    check(not exposed, "idle without search is not evidence of exposure")
    b.combat.engageCover = true
    _, exposed = search()
    check(exposed and not b.cover.active, "failed cover search emits an event")
    _, exposed = search()
    check(not exposed, "no reroll during cooldown")
    b.loadoutNames = { [6] = "Grenade_Smoke" }
    host.math = setmetatable({ random = function() return 0.1 end }, { __index = math })
    local function screen() return Grenades.ScreenOpenGround(b, s, me, target) end
    blocked = true
    check(not screen(), "obstructed screen")
    blocked, rounds = false, 0
    check(not screen(), "no grenade rounds")
    rounds, b.action.interact = 1, true
    check(not screen(), "objective hold protected")
    b.action.interact, b.cover.active = false, true
    check(not screen(), "leave smoke unused behind cover")
    b.cover.active, b.action.fire, b.action.zoom = false, true, true
    check(screen() and not b.action.fire and not b.action.zoom, "defensive smoke takes priority over firing")
    check(vector.magnitude(b.grenades.point - vec(4.8, 0, 6.4)) < 0.001, "target point between bot and enemy")
    b.grenades.info = false
    check(Grenades.Update(b, s, me, 0.05) and b.action.throwGrenade, "native throw key is pressed")
    b.action.throwGrenade = false
    b.grenades.timer, b.grenades.cooldown = 0, 0
    check(not screen(), "shared smoke cooldown")
    b.loadoutNames, b.grenades, rounds = { [5] = "Rifle_Smoke" }, Grenades.NewState(), -1
    check(not screen(), "unknown launcher rounds are not ammo")
    rounds = 1
    host.math.random = function() return 0.99 end
    check(not screen(), "chance is bounded")
    host.math.random = function() return 0.1 end
    check(screen() and b.grenades.launcher, "equipped smoke rifle uses the launcher")
end
-- Exercise the actual decision order, including the shot chosen before the search.
do
    local b, s = makeBot(1)
    b.kitClass = "Medic"
    b.combat.charger, b.combat.engageCover = false, true
    b.loadoutNames, b.grenades.info = { [6] = "Grenade_Smoke" }, false
    local enemy = { id = 7, position = forward * 30, pose = 0 }
    modules.Targeting.TakeHits = noop
    modules.Targeting.Update = function(_, combat)
        combat.targetVisible = true
        return enemy
    end
    modules.Flares.Update = no
    modules.Aiming.Aim = function() return { distance = 30, horizontal = 30, dx = 0, dz = 30 } end
    modules.Firing.Update = function(_, combat, action)
        action.fire, action.zoom, combat.burstShotsLeft = true, true, 5
    end
    host.math.random = function() return 0.001 end
    local owner = { gear = no, reviveUnderFire = no, commit = no }
    local mode = Combat.Update(b, 0.05, s, s.worldTransform, {}, forward * 40, owner)
    b:ApplyInput(s)
    check(mode == "hold" and b.input.levels.EIAThrowGrenade == 1, "real combat handoff to native throw")
    check(not b:IsHoldingFire() and b.input.zoomLevel == 0 and b.combat.burstShotsLeft == 0, "defensive smoke cancels planned fire")
    check(b.grenades.point == forward * 8, "defensive smoke precedes medic attack smoke")
end
print(string.format("PASS %d infantry, rescue and smoke assertions", checks))
