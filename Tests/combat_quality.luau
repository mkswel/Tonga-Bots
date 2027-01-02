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
Threat.Decay(state, 100.0)
check(Threat.Count(state) == 0, "old threats are pruned")

local quick = Aiming.ReactionDelay(8.0, 0.95, profile, 1.0, 0.0, 1.0)
local peripheral = Aiming.ReactionDelay(8.0, -0.5, profile, 1.0, 0.8, 0.2)
check(peripheral > quick, "turning and suppression add reaction delay")

print(string.format("PASS %d combat quality assertions", checks))
