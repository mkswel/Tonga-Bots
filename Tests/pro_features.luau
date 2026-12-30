-- Focused regressions for the Pro port. The runner embeds the real plugin modules named in `sources`.
local expected = 0
local function check(value, message)
    assert(value, message)
    expected += 1
end
local function noop() end
local function no() return false end
local enabled = true

local loaded = {}
local host = setmetatable({
    File = { Read = function() return nil end, Write = noop, Delete = noop },
    Game = { GetGameMode = function() return "" end, GetMapName = function() return "" end },
    PlayerManager = { GetPlayers = function() return {} end },
    EntryInputActionEnum = { EIASpot = 1 },
}, { __index = getfenv() })
function host.require(path)
    local name = path:match("([^/]+)$")
    if not loaded[name] then
        loaded[name] = setfenv(assert(loadstring(assert(sources[name], path), name)), host)()
    end
    return loaded[name]
end
function host:SendMessage() end

-- Current launcher settings contract stays at 20 keys, with no new Pro Config fields.
local Config = host.require("Config")
check(Config.BotAimError == nil and Config.RandomRouteChance == nil,
    "Pro must not add BotAimError/RandomRouteChance to Config")
local Behavior = host.require("Behavior")
check(#Behavior.Keys == 20, "launcher behavior contract must remain 20 keys")
check(Behavior.ProEnabled(), "ordinary mode must enable Pro behavior")
for _, mode in ipairs({ "DakarSolo0", "DakarDuo0", "DakarSquad0" }) do
    host.Game.GetGameMode = function() return mode end
    check(not Behavior.ProEnabled(), "Firestorm must disable Pro behavior: " .. mode)
end
host.Game.GetGameMode = function() return "" end
print("PASS Pro policy and unchanged 20-key Config contract")

-- Aim error is 5x outside Firestorm, composed with the launcher profile, and 1x in Firestorm.
loaded.Perception = {}
local Aiming = host.require("Aiming")
check(Aiming.ErrorScale() == 5.0, "ordinary mode must apply the Pro 5x aim error")
host.Game.GetGameMode = function() return "DakarSquad0" end
check(Aiming.ErrorScale() == 1.0, "Firestorm must leave the aim error unmodified")
host.Game.GetGameMode = function() return "" end
print("PASS Pro 5x aim error is gated by Firestorm")

-- Bundled routes live in Shared; runtime routes still load from data/routes.txt.
local Curated = host.require("CuratedRoutes")
local iwo = Curated["Live/Pacific/Levels/MP/MP_IwoJima/MP_IwoJima"]
local curated = iwo and iwo["Breakthrough0"]
check(curated and #curated == 25, "Shared curated route module must contain 25 Iwo Jima routes")
loaded.RecordedRoutes = {}
host.Game.GetMapName = function() return "Live/Pacific/Levels/MP/MP_IwoJima/MP_IwoJima" end
host.Game.GetGameMode = function() return "Breakthrough0" end
local RoutePoints = host.require("RoutePoints")
check(#RoutePoints.Level() == 50, "curated routes must expand to both directions")
host.File.Read = function(_, name)
    if name == "routes.txt" then
        return "Live/Pacific/Levels/MP/MP_IwoJima/MP_IwoJima|Breakthrough0|runtime|0,0,0;2,0,0\n"
    end
end
RoutePoints.Invalidate()
check(#RoutePoints.Level() == 52, "runtime routes must come from data/routes.txt without replacing curated routes")
host.File.Read = function() return nil end
RoutePoints.Invalidate()
check(#RoutePoints.Level() == 50, "clearing runtime data must leave curated routes intact")
print("PASS Shared curated routes, bidirectional expansion and runtime data layer")

-- The Pro repair queue attaches to the real RepairVehicles module and never overwrites its normal job/claim queue.
enabled = true
loaded = {
    Behavior = { ProEnabled = function() return enabled end, For = function() return { engineer = 0 } end },
    Clock = { now = 200 },
    Log = { Notice = noop, Limited = noop },
    Stats = { Add = noop },
    Vehicles = { List = function() return {} end, Find = function() return nil end },
    Navigator = {},
    Bounds = { IsOutside = no },
    Water = { IsWaterAt = no, IsDeep = no },
    Points = {},
    SquadLead = { HasActiveOrder = no },
    Build = { Busy = no },
}
local repairVehicles = host.require("RepairVehicles")
local entity = { isValid = true, uniqueId = 7, transform = { trans = vector.create(0, 0, 0), forward = vector.create(1, 0, 0) },
    controllableType = "Live/Test/VEH_Tank_Test" }
local function support(id)
    return { kitClass = "Support", loadoutNames = { [3] = "Gameplay/Weapons/Common/U_BuildTool_Shared" },
        player = { id = id, teamId = 1, inVehicle = false, soldier = { isAlive = true } } }
end
check(repairVehicles.AssignRequest(support(1), 1, entity, 45) and repairVehicles.HasPriority(support(1)),
    "first Pro repair request should attach to a Support bot")
check(not repairVehicles.AssignRequest(support(1), 1, entity, 45), "one bot must not hold two repair requests")
check(repairVehicles.AssignRequest(support(2), 1, entity, 45)
    and repairVehicles.AssignRequest(support(3), 1, entity, 45), "a hull may request three Support bots")
check(repairVehicles.CountRepairers(entity.uniqueId) == 3, "repairer count must de-duplicate request and job state")
enabled = false
check(not repairVehicles.AssignRequest(support(4), 1, entity, 45), "Firestorm must reject Pro repair requests")
enabled = true
repairVehicles.ClearPlayerRequests()
check(repairVehicles.CountRepairers(entity.uniqueId) == 0 and not repairVehicles.HasPriority(support(1)),
    "Firestorm/mode cleanup must drop pending Pro requests")
check(repairVehicles.CanRepairEntity(entity), "a tank target is repairable")
check(repairVehicles.CanRepairEntity({ isValid = true, controllableType = "Live/Pacific/Vehicles/VEH_Transport_Willys" }),
    "a land transport target is repairable")
check(not repairVehicles.CanRepairEntity({ isValid = true, controllableType = "Live/Pacific/Vehicles/VEH_Transport_Higgins" }),
    "a watercraft transport is not repairable on foot")
local noTool = support(5)
noTool.loadoutNames[3] = "Gameplay/Weapons/Common/NoGadget1"
check(not repairVehicles.AssignRequest(noTool, 1, entity, 45), "a Support bot without the repair tool is not assignable")
local downed = support(6)
downed.player.soldier.isInteractiveManDown = true
check(not repairVehicles.AssignRequest(downed, 1, entity, 45), "a downed Support bot is not assignable")

-- A priority repair request for a ground vehicle without hull dimensions (e.g. a transport/emplacement type that
-- vehicleDims does not cover) must be released, not pass nil dims into hullMetrics and abort the server update.
do
    local badEntity = { isValid = true, uniqueId = 8, health = 500, maxHealth = 1000,
        transform = { trans = vector.create(0, 0, 0), forward = vector.create(1, 0, 0) },
        controllableType = "VEH_Transport_Test" }
    local badBot = {
        kitClass = "Support", buildTest = false, name = "repair-test",
        loadoutNames = { [3] = "Gameplay/Weapons/Common/U_BuildTool_Shared" },
        player = { id = 11, teamId = 1, inVehicle = false, soldier = { isAlive = true } },
        Soldier = function(self) return self.player.soldier end,
    }
    check(repairVehicles.AssignRequest(badBot, 1, badEntity, 45), "unsupported hull request is queued first")
    local ok, result = pcall(repairVehicles.MovePriority, badBot, { trans = vector.create(0, 0, 0) }, 0.1)
    check(ok and result == false, "unsupported hull dims must not crash the priority repair move")
    check(not repairVehicles.HasPriority(badBot), "unsupported hull request is released")
end
print("PASS Pro repair requests attach to the unified RepairVehicles queue")

-- Q polling reads input only when a damaged player tank is a candidate, and zero times in Firestorm.
local clears, reads = 0, 0
local tank = { isValid = true, health = 100, maxHealth = 100, controllableType = "VEH_Tank", uniqueId = 7,
    transform = { trans = vector.create(0, 0, 0), forward = vector.create(1, 0, 0) } }
local player = { id = 1, onlineId = 1, teamId = 1, name = "Human", vehicle = tank, SendMessage = noop,
    GetInputLevels = function()
        reads += 1
        return {}
    end }
loaded = {
    Behavior = { ProEnabled = function() return enabled end },
    Clock = { now = 100 },
    Log = { Notice = noop, Limited = noop },
    Stats = { Add = noop },
    VehicleRepair = { HealthFraction = function(entity) return entity.health / entity.maxHealth end },
    BotManager = { GetBots = function() return {} end },
    RepairVehicles = {
        CountRepairers = function() return 3 end,
        CanAssign = no,
        AssignRequest = no,
        CanRepairEntity = function() return true end,
        ClearPlayerRequests = function() clears += 1 end,
    },
}
host.PlayerManager.GetPlayers = function() return { player } end
local RepairCall = host.require("RepairCall")
RepairCall.Update(0.1)
check(reads == 0, "no damaged tank must cause no GetInputLevels calls")
tank.health = 50
RepairCall.Update(0.6)
check(reads == 1, "a damaged candidate must be polled once after the interval")
enabled = false
host.Game.GetGameMode = function() return "DakarSquad0" end
RepairCall.Update(0.1)
check(reads == 1 and clears >= 1, "Firestorm must clear candidates and stop reading input")
print("PASS Q polling is conditional on damaged tanks and disabled in Firestorm")

print(string.format("PASS %d Pro port assertions", expected))
