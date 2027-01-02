-- A small, decaying threat ledger shared by Targeting and the combat state.
-- BF1 kept several recent threats instead of replacing the target on every scan.
-- This module keeps that idea independent of TONGA so it can be replayed offline.

local Threat = {}

local DEFAULT_HALF_LIFE = 10.0
local DEFAULT_CAPACITY = 6
local MIN_SCORE = 0.04

local function decay(value, age, halfLife)
    if value <= 0 or age <= 0 then
        return value
    end
    return value * math.exp(-0.6931471805599453 * age / math.max(halfLife, 0.1))
end

function Threat.NewState(capacity, halfLife)
    return {
        entries = {},
        capacity = capacity or DEFAULT_CAPACITY,
        halfLife = halfLife or DEFAULT_HALF_LIFE,
        updatedAt = 0.0,
    }
end

function Threat.Reset(state)
    if not state then
        return
    end
    table.clear(state.entries)
    state.updatedAt = 0.0
end

local function find(state, id)
    for i = 1, #state.entries do
        local entry = state.entries[i]
        if entry.id == id then
            return entry, i
        end
    end
    return nil, nil
end

local function weakestIndex(state, now)
    local index, weakest = nil, math.huge
    for i = 1, #state.entries do
        local entry = state.entries[i]
        local value = decay(entry.value, now - entry.at, state.halfLife)
        if value < weakest then
            weakest, index = value, i
        end
    end
    return index
end

-- Add evidence to a threat. Repeated evidence reinforces the existing record while
-- a long gap naturally fades it before the new evidence is applied.
function Threat.Touch(state, id, amount, position, now, reason)
    if not state or id == nil or not amount or amount <= 0 then
        return nil
    end
    now = now or 0.0
    local entry = find(state, id)
    if entry then
        entry.value = decay(entry.value, now - entry.at, state.halfLife) + amount
        entry.at = now
        entry.position = position or entry.position
        entry.reason = reason or entry.reason
        entry.hits = (entry.hits or 0) + 1
        return entry
    end
    if #state.entries >= state.capacity then
        local remove = weakestIndex(state, now)
        if not remove then
            return nil
        end
        table.remove(state.entries, remove)
    end
    entry = { id = id, value = amount, at = now, position = position, reason = reason, hits = 1 }
    state.entries[#state.entries + 1] = entry
    return entry
end

-- Record visual evidence only when the caller has a new confirmation. A target
-- that remains visible across scan ticks must not gain threat indefinitely.
-- Passing `newConfirmation = true` also covers a target that was lost and then
-- reacquired.
function Threat.TouchVisual(state, id, amount, position, now, newConfirmation)
    if not state then
        return nil
    end
    if not newConfirmation then
        return find(state, id)
    end
    return Threat.Touch(state, id, amount, position, now, "visual")
end

-- Decay and prune the ledger. This is intentionally O(capacity), since the
-- capacity is small and bounded per Bot.
function Threat.Decay(state, now)
    if not state then
        return
    end
    now = now or 0.0
    local write = 1
    for i = 1, #state.entries do
        local entry = state.entries[i]
        entry.value = decay(entry.value, now - entry.at, state.halfLife)
        entry.at = now
        if entry.value >= MIN_SCORE then
            state.entries[write] = entry
            write += 1
        end
    end
    for i = write, #state.entries do
        state.entries[i] = nil
    end
    state.updatedAt = now
end

function Threat.Value(state, id, now)
    if not state or id == nil then
        return 0.0
    end
    local entry = find(state, id)
    if not entry then
        return 0.0
    end
    return decay(entry.value, (now or state.updatedAt) - entry.at, state.halfLife)
end

function Threat.Position(state, id, now)
    if not state or id == nil then
        return nil
    end
    local entry = find(state, id)
    if not entry then
        return nil
    end
    if Threat.Value(state, id, now) < MIN_SCORE then
        return nil
    end
    return entry.position
end

function Threat.Count(state)
    return state and #state.entries or 0
end

function Threat.Snapshot(state, now)
    if not state then
        return {}
    end
    local result = {}
    for i = 1, #state.entries do
        local entry = state.entries[i]
        result[#result + 1] = {
            id = entry.id,
            value = decay(entry.value, (now or state.updatedAt) - entry.at, state.halfLife),
            position = entry.position,
            reason = entry.reason,
            hits = entry.hits,
        }
    end
    table.sort(result, function(a, b)
        return a.value > b.value
    end)
    return result
end

return Threat
