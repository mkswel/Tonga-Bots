-- Offline behaviour tests for Breakthrough deploy eligibility, sector retreat goals (on foot and in vehicles) and
-- the vehicle out-of-bounds keep/exit policy.
-- Real modules under test are injected into `sources` by run_spawn_retreat.py; everything else is a small stub.

local noop = function() end
local function identity(value) return value end

local S = nil
local assertions = 0

local function check(guess, message)
    assertions += 1
    if not guess then
        error('FAILED: ' .. tostring(message), 2)
    end
end

local vecMeta = {}
local function vec(x, y, z)
    return setmetatable({ x = x or 0, y = y or 0, z = z or 0 }, vecMeta)
end
vecMeta.__add = function(a, b) return vec(a.x + b.x, a.y + b.y, a.z + b.z) end
vecMeta.__sub = function(a, b) return vec(a.x - b.x, a.y - b.y, a.z - b.z) end
vecMeta.__mul = function(a, b)
    if type(a) == 'number' then return vec(a * b.x, a * b.y, a * b.z) end
    if type(b) == 'number' then return vec(a.x * b, a.y * b, a.z * b) end
    return vec(a.x * b.x, a.y * b.y, a.z * b.z)
end

-- Globals the plugin modules read (the test host falls back to this environment).
vector = { create = function(x, y, z) return vec(x, y, z) end }
NavMesh = {
    Snap = function(_, p) return p and vec(p.x, p.y, p.z) or nil end,
    MarkBlocked = noop,
    IsAvailable = function() return true end,
}
Game = {
    GetGameMode = function() return S.mode end,
    GetMapName = function() return 'MP_Test' end,
    IsOutsideCombatArea = function(_, position, team) return S.outside(position, team) end,
}
EntityManager = {
    GetIterator = function(_, kind)
        local list = {}
        if kind == 'ServerCapturePointEntity' then
            list = S.points or {}
        elseif kind == 'ServerBFSoldierSpawnEntity' then
            list = S.vehicleSpawners or {}
        end
        local i = 0
        return { Next = function() i += 1 return list[i] end }
    end,
}
PlayerManager = {
    GetPlayers = function() return S.players or {} end,
    GetSoldierSnapshot = function() return {} end,
    GetPlayersBySquad = function() return {} end,
    GetPlayersByTeam = function() return {} end,
}
ResourceManager = { SearchForDataContainer = function() return nil end }
RayCastFlags = setmetatable({}, { __index = function() return 0 end })
CapturePointEntity = identity
VehicleSpawnerEntity = identity
SpawnEntity = identity
Settings = nil
CustomizeSoldierData = function()
    local weapons = {}
    weapons.add = function(self, value) table.insert(self, value) end
    return { weapons = weapons }
end
UnlockWeaponAndSlot = function() return {} end
CustomGamesWeaponSettingsAsset = identity
CustomGamesWeaponSetting = identity
UnlockDependency = identity
SoldierWeaponUnlockAsset = identity
VeniceSoldierCustomizationAsset = identity
WeaponSlot = { WeaponSlot_0 = 0, WeaponSlot_7 = 7 }

local function makeSpawner(uniqueId, team, position, enabled)
    return {
        uniqueId = uniqueId, isValid = true, team = team, isEnabled = enabled ~= false,
        alternateSpawns = { { enabled = true, team = 0, transform = { trans = position } } },
    }
end

local function makePoint(uniqueId, name, team, x, opts)
    opts = opts or {}
    local point = {
        name = name or '',
        flagId = opts.flagId,
        uniqueId = uniqueId,
        transform = { trans = vec(x, opts.y or 0, opts.z or 0) },
        team = team,
        isControlled = opts.controlled ~= false,
        isCaptureEnabled = opts.capturable ~= false,
        isEnabled = opts.enabled ~= false,
        isLocked = opts.locked == true,
        isContested = opts.contested == true,
        radius = opts.radius or 10,
        playersInside = {},
    }
    point.GetSpawner = function(self, teamId)
        if teamId ~= self.team or opts.noSpawner then
            return nil
        end
        if not self._spawner then
            self._spawner = makeSpawner(self.uniqueId + 1000, teamId, self.transform.trans, true)
        end
        self._spawner.team = teamId
        return self._spawner
    end
    return point
end

local function baseModules(stats)
    return {
        Log = { Limited = noop, Info = noop, Notice = noop, Warn = noop },
        Stats = { Add = function(name) stats[name] = (stats[name] or 0) + 1 end },
        Perf = { Start = function() return 0 end, Stop = noop },
        Config = { LoadoutSlots = {} },
        Behavior = { For = function()
            return { vehicle = 0, spawn = 0.2, order = 'objective', antitank = 0, defense = 0, focus = 0 }
        end, ProEnabled = function() return false end },
        Vehicles = { List = function() return {} end, Track = noop, Find = function() return nil end,
            Beacons = function() return {} end },
        Driving = { Walled = function() return false end, Adopt = noop,
            Forget = function() S.forgot = (S.forgot or 0) + 1 end, Update = function() return false end },
        Flying = { LostOnSpawn = function() return false end, Adopt = noop,
            GunnerSeatPlane = function() return nil end, GunnerSeatRefused = noop },
        TankGun = { IsAAGun = function() return false end, Forget = noop },
        ServerRules = { Get = function() return {} end, KitAllowed = function() return true end,
            Reset = noop, AssetName = function() return '' end },
        Loadout = { Build = function() return nil end, Apply = noop },
        Navigator = { NavigateTo = function(bot, transform, goal)
            S.navigations = (S.navigations or 0) + 1
            S.navigated = goal
        end },
        Steering = { Steer = noop, Face = noop },
        Water = { OnLand = function() return S.land end, Surface = function() return nil end,
            IsDeep = function() return false end, InWater = function() return false end },
        SquadLead = { Think = function() return nil end, OrderedFlag = function() return nil end,
            Move = function() return false end },
        Mcoms = { List = function() return {} end, Teams = function() return 0, 0 end,
            IsArmed = function() return false end, Update = noop },
        Airborne = { InPlane = function() return false end },
        Perception = { Alive = function() return {} end, Find = function() return nil end,
            InCombat = function() return false end },
    }
end

local function newHost(stats)
    local modules = baseModules(stats)
    local host = setmetatable({}, { __index = getfenv() })
    host.require = function(path)
        local name = path:match('([^/]+)$')
        if not modules[name] then
            local source = sources[name]
            assert(source, 'missing injected test module: ' .. tostring(name))
            local chunk = assert(loadstring(source, name))
            setfenv(chunk, host)
            modules[name] = chunk()
        end
        return modules[name]
    end
    return host
end

local function indexPoints(points)
    local byId = {}
    for _, point in ipairs(points) do
        byId[point.uniqueId] = point
    end
    return byId
end

local function newState(mode, outside)
    local state = { mode = mode, outside = outside or function() return false end, land = true,
        exited = 0, forgot = 0, navigations = 0, stats = {}, points = {}, vehicleSpawners = {} }
    return state
end

-- Breakthrough: defenders reach their active held flags; attackers only their HQ. A future-sector flag is not a
-- deploy point until its sector opens (disabled at level start, demoted out of the HQ bases once it enables).
local function testBreakthroughDeployKinds()
    local state = newState('Breakthrough0', function(position) return (position.x or 0) < 0 end)
    local points = {
        makePoint(1, '', 1, -200, { capturable = false }),
        makePoint(2, '', 2, -300, { capturable = false }),
        makePoint(10, 'A', 2, 100),
        makePoint(11, 'B', 2, 200, { capturable = false, enabled = false }),
        makePoint(12, 'OLD', 2, -50),
        makePoint(13, 'TAKEN', 2, -100),
    }
    state.points = points
    local byId = indexPoints(points)
    S = state
    local host = newHost(state.stats)
    local Points = host.require('Points')
    Points.Update(0.5)
    check(Points.DeployKind(Points.Get(1), 1) == 'hq', 'unlabelled owned HQ is an HQ deploy point')
    check(Points.DeployKind(Points.Get(1), 2) == nil, 'enemy HQ is not a deploy point')
    check(Points.DeployKind(Points.Get(2), 2) == 'hq', 'defender HQ is an HQ deploy point')
    check(Points.DeployKind(Points.Get(10), 2) == 'flag', 'defender may deploy on its active flag')
    check(Points.DeployKind(Points.Get(10), 1) == nil, 'Breakthrough attackers may not deploy on objectives')
    check(Points.DeployKind(Points.Get(11), 2) == nil, 'future-sector flag is not deployable yet')

    -- The future sector's flag switches on (it was disabled): it must leave the HQ bases and stay non-deployable
    -- until it becomes capturable.
    byId[11].isEnabled = true
    Points.Update(0.6)
    check(not Points.IsBase(Points.Get(11)), 'enabled future-sector flag is demoted from the HQ bases')
    check(Points.DeployKind(Points.Get(11), 2) == nil, 'future-sector flag is not deployable after it enables')

    -- Sector falls: OLD loses its CaptureEnabled for the defender; TAKEN is captured by the attacker and then
    -- becomes an old-sector flag. Neither may be deployed on, and neither may turn into an HQ base.
    byId[12].isCaptureEnabled = false
    byId[13].isCaptureEnabled = false
    byId[13].team = 1
    Points.Update(0.6)
    check(Points.DeployKind(Points.Get(12), 2) == nil, 'lost/old-sector flag is not deployable by defenders')
    check(Points.DeployKind(Points.Get(13), 1) == nil, 'captured old-sector flag is not deployable by attackers')
    check(Points.DeployKind(Points.Get(13), 2) == nil, 'captured old-sector flag is not deployable by its old owner')
    check(not Points.IsBase(Points.Get(13)), 'captured sector flag is not an HQ base')

    -- mid-capture: owner has flipped but the flag is not controlled yet
    byId[10].isControlled = false
    Points.Update(0.6)
    check(Points.DeployKind(Points.Get(10), 2) == nil, 'flag being captured is not a deploy point')
    byId[10].isControlled = true
    Points.Update(0.6)

    local Spawner = host.require('BotSpawner')
    Spawner.OnLevelLoaded()
    local points1 = Spawner.ReadSpawnPoints(1)
    check(#points1 == 1 and points1[1].uniqueId == 1 and points1[1].hq, 'attacker deployable points are HQ only')
    local points2, why2 = Spawner.ReadSpawnPoints(2)
    check(#points2 == 2, 'defender gets its HQ and its active flag only')
    local flagEntry = nil
    for _, entry in ipairs(points2) do
        check(entry.uniqueId ~= 11 and entry.uniqueId ~= 12, 'no future/old-sector flag in defender deploy points')
        if entry.uniqueId == 10 then
            flagEntry = entry
        end
    end
    check(flagEntry ~= nil and flagEntry.hq == false, 'active flag classified as a flag deploy point')
    check(Spawner.IsPointStillEligible(flagEntry, 2), 'cached active flag still eligible')
    byId[10].isCaptureEnabled = false
    local Clock = host.require('Clock')
    Clock.now = 1.0
    Points.Update(0.6)
    check(not Spawner.IsPointStillEligible(flagEntry, 2), 'cached flag is refused once its sector falls')
end

local function testConquestDeployKinds()
    local state = newState('Conquest0')
    local points = {
        makePoint(1, '', 1, -200, { capturable = false }),
        makePoint(2, '', 2, -300, { capturable = false }),
        makePoint(10, 'C', 1, 0),
        makePoint(11, 'D', 2, 50),
    }
    state.points = points
    S = state
    local host = newHost(state.stats)
    local Points = host.require('Points')
    Points.Update(0.5)
    check(Points.DeployKind(Points.Get(10), 1) == 'flag', 'Conquest keeps held-flag deployment')
    check(Points.DeployKind(Points.Get(10), 2) == nil, 'enemy-held Conquest flag is not deployable')
    check(Points.DeployKind(Points.Get(1), 1) == 'hq', 'Conquest HQ stays deployable')
    local Spawner = host.require('BotSpawner')
    Spawner.OnLevelLoaded()
    local own = Spawner.ReadSpawnPoints(1)
    check(#own == 2, 'Conquest own points are HQ plus held flag')
end

local function testRushDeployKinds()
    local state = newState('Rush0')
    local points = {
        makePoint(1, '', 1, -200, { capturable = false }),
        makePoint(2, '', 2, -300, { capturable = false }),
        makePoint(10, 'A', 1, 0),
    }
    state.points = points
    S = state
    local host = newHost(state.stats)
    local Points = host.require('Points')
    Points.Update(0.5)
    check(Points.DeployKind(Points.Get(10), 1) == 'hq', 'Rush points stay base spawn points (unchanged)')
    check(Points.DeployKind(Points.Get(10), 2) == nil, 'enemy Rush point is not deployable')
end

local function newRetreatBot(team)
    return {
        name = 'retreater',
        player = { teamId = team, isRetreating = true },
        objective = { retreatTimer = 0.0, retreatPickTimer = 0.0, outsideTimer = 0.0,
            retreating = false, outside = false, retreatTo = nil, why = '', activity = '' },
    }
end

local function testSectorRetreat()
    local state = newState('Breakthrough0', function(position) return (position.x or 0) < 0 end)
    state.points = {
        makePoint(2, '', 2, -300, { capturable = false }),
        makePoint(10, 'A', 2, 100),
        makePoint(12, 'OLD', 2, -50, { capturable = false }),
        makePoint(13, 'TAKEN', 1, -100, { capturable = false }),
    }
    S = state
    local host = newHost(state.stats)
    local Points = host.require('Points')
    Points.Update(0.5)
    local Sectors = host.require('Sectors')
    local Clock = host.require('Clock')
    Clock.now = 10.0
    local bot = newRetreatBot(2)
    Sectors.NoteRetreat(bot, 0.5)
    check(bot.objective.retreating == true, 'retreat order is recorded')
    local transform = { trans = vec(-50, 0, 0) }
    local goal = Sectors.RetreatGoal(bot, transform, 0.5)
    check(goal ~= nil and math.abs(goal.x - 100) < 1e-6, 'defender retreats to the next sector own flag')
    local ok = Sectors.UpdateRetreat(bot, transform, 0.5)
    check(ok and S.navigations == 1 and S.navigated and math.abs(S.navigated.x - 100) < 1e-6,
        'on-foot retreat navigates to the cached goal exactly once per think tick')

    -- A vehicle crew's soldier transform is inside the area while its hull is outside: the retreat state must use
    -- the hull position, otherwise the crew would not retreat at all.
    local crew = newRetreatBot(2)
    crew.player.isRetreating = false
    crew.drive = { vehicle = { isValid = true, transform = { trans = vec(-50, 0, 0) } } }
    Clock.now = 11.0
    local hullGoal = Sectors.RetreatGoal(crew, { trans = vec(50, 0, 0) }, 0.5)
    check(hullGoal ~= nil and math.abs(hullGoal.x - 8) < 1e-6, 'vehicle retreat state uses the hull position')
end

local function runBounds(phase, movement, inVehicle)
    local state = newState('Conquest0', function(position) return (position.x or 0) > 100 end)
    S = state
    local host = newHost(state.stats)
    local Clock = host.require('Clock')
    Clock.now = 0.0
    local Bounds = host.require('Bounds')
    local bot = {
        name = 'driver',
        player = { teamId = 1, inVehicle = true,
            ExitVehicle = function() S.exited += 1 end },
        nav = {},
        drive = { phase = phase, vehicleId = 1 },
        objective = {},
        combat = {},
    }
    Bounds.Reset(bot)
    local function tick(x, dt)
        Clock.now += dt
        Bounds.Update(bot, { trans = vec(x, 0, 0), forward = { x = 0, y = 0, z = 1 } }, dt,
            inVehicle == nil and true or inVehicle)
    end
    tick(50, 0.5) -- seed lastInside inside the old area
    check(bot.bounds.lastInside ~= nil, 'bounds seeded an inside spot')
    local x = 150
    for _ = 1, 60 do
        if state.exited > 0 then
            break
        end
        tick(x, 0.5)
        if movement == 'progress' and x > 100 then
            x -= 2
        end
    end
    return state, bot
end

local function testBoundsVehiclePolicy()
    local state = runBounds('driving', 'progress')
    check(state.exited == 0, 'a mobile crew driving back inside is not ejected')
    check((state.stats.boundsVehicleKept or 0) >= 1, 'kept crew is counted')
    check((state.stats.boundsVehicleStuckExits or 0) == 0, 'no stuck-vehicle exit while making progress')
    check((state.stats.boundsVehicleExits or 0) == 0, 'no bounds exit while making progress')

    state = runBounds('riding', 'progress')
    check(state.exited == 0, 'riders in a moving vehicle are not ejected')
    check((state.stats.boundsVehicleKept or 0) >= 1, 'riders are kept')

    state = runBounds('driving', 'stuck')
    check(state.exited == 1, 'a stationary vehicle crew is still ejected after the grace period')
    check((state.stats.boundsVehicleStuckExits or 0) == 1, 'stuck vehicle exit is counted separately')
    check((state.forgot or 0) == 1, 'stuck vehicle exit forgets the driving trip')

    state = runBounds('manning', 'stuck')
    check(state.exited == 1, 'fixed gun posts keep the old forced-exit rule')
    check((state.stats.boundsVehicleStuckExits or 0) == 0, 'fixed gun exit is not reported as a stuck vehicle exit')
    check((state.stats.boundsVehicleExits or 0) == 1, 'fixed gun exit is counted')

    state = runBounds('driving', 'stuck', 'air')
    check(state.exited == 0, 'planes are never ejected by the land vehicle rule')
end

testBreakthroughDeployKinds()
print('PASS Breakthrough deploy eligibility and live re-check')
testConquestDeployKinds()
testRushDeployKinds()
print('PASS Conquest/Rush deploy regressions')
testSectorRetreat()
print('PASS sector retreat goal shared by on-foot and vehicle crews')
testBoundsVehiclePolicy()
print('PASS vehicle out-of-bounds keep/exit policy')
print(string.format('PASS %d spawn/retreat assertions', assertions))
