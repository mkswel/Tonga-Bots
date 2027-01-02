-- Native Dakar combat teams. BFV damage and the soldier snapshot both use
-- teamId. Squad numbers are local to that team, never a global friend key.
local Firestorm = {}
local sizes = { DakarSolo0 = 1, DakarDuo0 = 2, DakarSquad0 = 4 }
local MAX_TEAM = 64

function Firestorm.Size()
    return sizes[tostring(Game:GetGameMode())]
end

local function active(player)
    return player.isValid ~= false and player.teamId >= 1 and player.teamId <= MAX_TEAM
end

local function squad(player)
    return player.squadId >= 1 and player.squadId <= 32 and player.squadId or nil
end

-- Preserve separate human parties. Reserve their current teams first, then
-- place overflow into unused teams and displace Bots before moving a human.
local function layout(players, limit)
    local order, teams, pending = {}, {}, {}
    for _, p in ipairs(players) do
        if active(p) then table.insert(order, p) end
    end
    table.sort(order, function(a, b)
        if (a.onlineId == 0) ~= (b.onlineId == 0) then return a.onlineId ~= 0 end
        if (a.isSquadLeader == true) ~= (b.isSquadLeader == true) then return a.isSquadLeader == true end
        return a.id < b.id
    end)
    local function place(p, id)
        local t = teams[id]
        if not t then
            t = { members = {}, squad = squad(p) or 1 }
            teams[id] = t
        end
        table.insert(t.members, p)
    end
    for _, p in ipairs(order) do
        local t = teams[p.teamId]
        if t and (#t.members >= limit or (squad(p) and squad(p) ~= t.squad)) then
            table.insert(pending, p)
        else
            place(p, p.teamId)
        end
    end
    local splits = {}
    for _, p in ipairs(pending) do
        local key = p.teamId * 64 + (squad(p) or 0)
        local id = splits[key]
        if not id or #teams[id].members >= limit then
            id = nil
            for candidate = 1, MAX_TEAM do
                if not teams[candidate] then id = candidate; break end
            end
            if not id then return nil end
            splits[key] = id
        end
        place(p, id)
    end
    return teams
end

function Firestorm.Reconcile()
    local limit = Firestorm.Size()
    if not limit then return true end
    local teams = layout(PlayerManager:GetPlayers(), limit)
    if not teams then return false end
    local ok, count, largest = true, 0, 0
    for id, t in pairs(teams) do
        count += 1
        largest = math.max(largest, #t.members)
        for index, p in ipairs(t.members) do
            if p.teamId ~= id then p:SetTeam(id) end
            if p.teamId == id and p.squadId ~= t.squad then p:SetSquad(t.squad) end
            if p.teamId ~= id or p.squadId ~= t.squad then
                ok = false
            elseif (p.isSquadLeader == true) ~= (index == 1) then
                p:SetSquadLeader(index == 1)
            end
        end
    end
    return ok, count, largest
end

-- Fill existing human squads first, then incomplete Bot squads. Pass the
-- selected IDs directly to CreatePlayer so no temporary faction is needed.
function Firestorm.NextSlot()
    local size = Firestorm.Size()
    local teams = layout(PlayerManager:GetPlayers(), size)
    if not teams then return nil end
    local partial, empty
    for id = 1, MAX_TEAM do
        local t = teams[id]
        if not t then
            empty = empty or id
        elseif #t.members < size then
            if t.members[1].onlineId ~= 0 then return id, t.squad end
            partial = partial or id
        end
    end
    if partial then return partial, teams[partial].squad end
    return empty, 1
end

-- The native warmup entity owns the phase, independent of Bot eligibility.
-- All timers are per level. A missing legacy API cannot stall deployment.
local warm, readyAt, nextSpawn, window, attempts, slowest, worstTick
function Firestorm.Reset()
    warm, readyAt, nextSpawn = false, nil, 0
    window, attempts, slowest, worstTick = 0, 0, 0, 0
end
Firestorm.Reset()

function Firestorm.SetWarmup(activeNow)
    if activeNow ~= warm then
        Firestorm.Reset()
        warm = activeNow
    end
end

function Firestorm.Warmup()
    return warm
end

-- In a room with DisablePreRound, the native runtime can accept a Bot-only
-- warmup roster. Give that already-created roster its own hangar anchor so
-- deployment does not still depend on a real player having a live soldier.
-- The caller controls this flag from the room policy. Automatic Bot creation
-- keeps its separate human gate in BotManager.
function Firestorm.CanDeploy(now, botCount, allowBotAnchor)
    if not warm then return true end
    if not readyAt then
        for _, p in ipairs(PlayerManager:GetPlayers()) do
            if p.onlineId ~= 0 and p.soldier and p.soldier.isAlive then
                readyAt = now + 1.5
                window = now
                break
            end
        end
        if not readyAt and allowBotAnchor and (botCount or 0) > 0 then
            readyAt = now + 1.5
            window = now
        end
    end
    return readyAt ~= nil and now >= readyAt and now >= nextSpawn
end

function Firestorm.NoteSpawn(now, cost, load)
    if not warm then return end
    -- Limit attempts as well as successful spawns. Never catch up in a burst.
    nextSpawn = now + math.max((1 + load) / 3, math.min(1, cost * 40))
    attempts += 1
    slowest = math.max(slowest, cost)
end

function Firestorm.NoteTick(now, cost, log)
    if not warm or not readyAt then return end
    worstTick = math.max(worstTick, cost)
    if now - window >= 1 then
        if attempts > 0 then
            log(string.format("Firestorm hangar: %.2fs, attempts=%d, worst spawn=%.1f ms, worst update=%.1f ms",
                now - window, attempts, slowest * 1000, worstTick * 1000))
        end
        window, attempts, slowest, worstTick = now, 0, 0, 0
    end
end

return Firestorm
