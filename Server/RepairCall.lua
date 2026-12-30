-- The player's "repair!" call: pressing the spot / commo-rose key (Q), "!bots repair" or typing 修车/修理 sends the
-- nearest support-class bots to repair THE CALLER'S OWN tank (the one they are in, or the one they last drove).
-- The bots walk over, face it and hold the repair tool (the game's own repair). Bot.lua runs the "repair" order,
-- which targets the vehicle entity directly - the player's tank may not be in the plugin's vehicle list.

local Clock = require('Clock')
local Log = require('Log')
local Stats = require('Stats')
local VehicleRepair = require('Movement/VehicleRepair')
local BotManager = require('BotManager')

local RepairCall = {}

local REPAIRERS = 3          -- support bots sent per call
local JOB_TIME = 45.0        -- s: a repairer gives up after this
local CALL_COOLDOWN = 15.0   -- s between one caller's calls
local LAST_TANK_TIME = 90.0  -- s: a tank the caller left counts as "their tank" for this long
local POLL_PERIOD = 0.1
local AUTO_COOLDOWN = 10.0   -- s between automatic dispatches per tank
local AUTO_MIN_DAMAGE = 0.90 -- auto-dispatch only below this health fraction
local MONITOR_PERIOD = 2.0   -- s between repairer-monitor sweeps

local spotActions = nil -- EntryInputActionEnum ids of the spot / commo keys (discovered once)
local pollTimer = 0.0
local monitorTimer = 0.0
local pressed = {}      -- player id -> was pressed
local lastCallAt = {}   -- player id -> Clock.now of the last call
local lastTank = {}     -- player id -> { entity, at }: the tank the player is in / last drove
local lastAutoAt = {}   -- vehicle uniqueId -> Clock.now of the last automatic dispatch

-- True for a ground tank / halftrack (not a plane or a boat - they can't be repaired on foot).
local function isGroundVehicle(entity)
    local t = tostring(entity.controllableType or "")
    return not t:find("Airplane", 1, true) and not t:find("Boat", 1, true) and not t:find("Ship", 1, true)
end

-- The input actions that fire when the player presses the spot / commo-rose key (Q). Discovered from the enum by
-- name; if the enum doesn't expose one, Q detection stays off (the chat command still works).
local function discover()
    spotActions = {}
    local ok = pcall(function()
        for name, value in pairs(EntryInputActionEnum) do
            local lower = tostring(name):lower()
            if lower:find("spot") or lower:find("commo") or lower:find("rose") or lower:find("ping")
                or lower:find("social") or lower:find("mark") or lower:find("callout")
                or lower:find("request") or lower:find("voice") then
                table.insert(spotActions, value)
            end
        end
    end)
    if not ok or #spotActions == 0 then
        -- (Fallback guesses, in case the enum is not enumerable.)
        for _, name in ipairs({ "EIASpot", "EIACommoRose", "EIAPing", "EIASocial", "EIAMarkEnemy",
            "EIACallOut", "EIARequestRepairs", "EIAVoice", "EIASpotEnemy" }) do
            local value = EntryInputActionEnum and EntryInputActionEnum[name]
            if value ~= nil then
                table.insert(spotActions, value)
            end
        end
    end
    if #spotActions == 0 then
        Log.Notice("RepairCall: no spot / commo input action found - Q detection off (use !bots repair or chat 修车)")
    else
        Log.Notice(string.format("RepairCall: %d spot / commo input action(s) found", #spotActions))
    end
    -- (Diagnostic: the enum's action names, so the right Q key can be bound if the guesses missed.)
    local names, count = {}, 0
    pcall(function()
        for name in pairs(EntryInputActionEnum) do
            count += 1
            if count <= 60 then
                table.insert(names, tostring(name))
            end
        end
    end)
    if count > 0 then
        Log.Notice(string.format("RepairCall: EntryInputActionEnum (%d names): %s", count, table.concat(names, ", ")))
    end
end

local function callerPosition(player)
    local vehicle = player.vehicle
    if vehicle and vehicle.isValid then
        return vehicle.transform.trans
    end
    local soldier = player.soldier
    if soldier and soldier.isAlive then
        return soldier.worldTransform.trans
    end
    return nil
end

-- The caller's own tank: the one they are in now, or the last one they drove (within LAST_TANK_TIME s and 60 m).
local function callerTank(player, from, now)
    local pv = player.vehicle
    if pv and pv.isValid then
        lastTank[player.id] = { entity = pv, at = now, teamId = player.teamId }
        return pv, 0
    end
    local remember = lastTank[player.id]
    if remember and remember.entity and remember.entity.isValid and now - remember.at < LAST_TANK_TIME then
        local p = remember.entity.transform.trans
        local dx, dz = p.x - from.x, p.z - from.z
        local d = math.sqrt(dx * dx + dz * dz)
        if d < 60 then
            return remember.entity, d
        end
    end
    return nil
end

-- Assigns up to REPAIRERS nearest support bots of teamId to repair the vehicle entity. Returns the count sent.
function RepairCall.Dispatch(teamId, entity)
    local now = Clock.now
    local pos = entity.isValid and entity.transform.trans or nil
    if not pos then
        return 0
    end
    -- (Never over-stack a tank: only top up to REPAIRERS repairers on it.)
    local active = 0
    for _, bot in ipairs(BotManager.GetBots()) do
        if bot.repairJob and bot.order and bot.order.kind == "repair" and bot.order.entity == entity then
            active += 1
        end
    end
    if active >= REPAIRERS then
        return 0
    end
    local want = REPAIRERS - active
    local candidates = {}
    for _, bot in ipairs(BotManager.GetBots()) do
        if bot.kitClass == "Support" and not bot.player.inVehicle and not bot.repairJob
            and bot.player.teamId == teamId then
            local soldier = bot.player.soldier
            if soldier and soldier.isAlive then
                local p = soldier.worldTransform.trans
                local dx, dz = p.x - pos.x, p.z - pos.z
                table.insert(candidates, { bot = bot, d = math.sqrt(dx * dx + dz * dz) })
            end
        end
    end
    table.sort(candidates, function(a, b)
        return a.d < b.d
    end)
    local sent = 0
    for i = 1, math.min(want, #candidates) do
        local bot = candidates[i].bot
        bot.repairJob = true
        bot.order = { kind = "repair", entity = entity, untilAt = now + JOB_TIME }
        sent += 1
    end
    return sent
end

-- Sends the nearest support bots to repair the caller's own tank. Returns a reply line (nil = nothing to say).
function RepairCall.Call(player)
    local now = Clock.now
    if lastCallAt[player.id] and now - lastCallAt[player.id] < CALL_COOLDOWN then
        return "刚刚呼叫过了，稍等再试"
    end
    local from = callerPosition(player)
    if not from then
        return "先进游戏或上车再呼叫修理"
    end
    local tank = callerTank(player, from, now)
    if not tank then
        return "你没有在载具里，最近 90 秒内也没开过坦克"
    end
    if not isGroundVehicle(tank) then
        return "只能修理地面载具（坦克等），飞机修不了"
    end
    local frac = VehicleRepair.HealthFraction(tank)
    if frac and frac >= 0.995 then
        return "你的坦克血量是满的，不需要修理"
    end
    local sent = RepairCall.Dispatch(player.teamId, tank)
    if sent == 0 then
        return "没有可用的支援兵（都阵亡或在载具里）"
    end
    lastCallAt[player.id] = now
    Stats.Add("repairCalls")
    return string.format("%d 名支援兵正赶往修理你的坦克", sent)
end

-- A human-driven tank took damage: two support bots head over on their own (no command needed).
function RepairCall.OnVehicleDamage(vehicle, damage, giver, _isBullet, _position)
    if not vehicle or not vehicle.uniqueId or not damage or damage < 1 then
        return
    end
    if not isGroundVehicle(vehicle) then
        return -- (planes and boats: nothing a support bot on foot can repair)
    end
    local id = vehicle.uniqueId
    local now = Clock.now
    if lastAutoAt[id] and now - lastAutoAt[id] < AUTO_COOLDOWN then
        return
    end
    local ok, driver = pcall(function()
        return vehicle:GetPlayerInEntry(0)
    end)
    if not ok or not driver or driver.onlineId == 0 then
        return -- (only the human player's tank)
    end
    local frac = VehicleRepair.HealthFraction(vehicle)
    if frac and frac >= AUTO_MIN_DAMAGE then
        return -- (still healthy enough)
    end
    lastAutoAt[id] = now
    local sent = RepairCall.Dispatch(driver.teamId, vehicle)
    if sent > 0 then
        Stats.Add("repairAutoDispatches")
        Log.Notice(string.format("repair auto: %s's tank hit - %d support bot(s) sent", tostring(driver.name), sent))
        pcall(function()
            driver:SendMessage(string.format("[Tonga-Bots] 你的坦克受损，%d 名支援兵赶来修理", sent))
        end)
    end
end

function RepairCall.Update(deltaTime)
    if not spotActions then
        discover()
        pollTimer = 0
    end
    pollTimer -= deltaTime
    if pollTimer > 0 then
        return
    end
    pollTimer = POLL_PERIOD
    monitorTimer -= deltaTime
    if monitorTimer <= 0 then
        monitorTimer = MONITOR_PERIOD
        -- (Keep REPAIRERS repairers attached to each damaged player tank until it is healed - they follow it.)
        local now = Clock.now
        for _, entry in pairs(lastTank) do
            local entity = entry.entity
            if entity and entity.isValid and now - entry.at < LAST_TANK_TIME + 60 then
                local frac = VehicleRepair.HealthFraction(entity)
                if not frac or frac < 0.995 then
                    local active = 0
                    for _, bot in ipairs(BotManager.GetBots()) do
                        if bot.repairJob and bot.order and bot.order.kind == "repair" and bot.order.entity == entity then
                            active += 1
                        end
                    end
                    if active < REPAIRERS then
                        local id = entity.uniqueId
                        if not lastAutoAt[id] or now - lastAutoAt[id] >= AUTO_COOLDOWN then
                            lastAutoAt[id] = now
                            local sent = RepairCall.Dispatch(entry.teamId or 0, entity)
                            if sent > 0 then
                                Log.Notice(string.format("repair monitor: %d support bot(s) (re)dispatched to a tank", sent))
                            end
                        end
                    end
                end
            end
        end
    end
    for _, player in ipairs(PlayerManager:GetPlayers()) do
        if player.onlineId ~= 0 then
            -- (Remember each player's tank continuously, so a call right after getting out still finds it.)
            local pv = player.vehicle
            if pv and pv.isValid and isGroundVehicle(pv) then
                lastTank[player.id] = { entity = pv, at = Clock.now, teamId = player.teamId }
            end
            local ok, levels = pcall(function()
                return player:GetInputLevels()
            end)
            local isPressed = false
            if ok and levels then
                for _, id in ipairs(spotActions) do
                    if (levels[id] or 0) > 0.5 then
                        isPressed = true
                        break
                    end
                end
            end
            local wasPressed = pressed[player.id] == true
            if isPressed and not wasPressed then
                local message = RepairCall.Call(player)
                if message then
                    player:SendMessage("[Tonga-Bots] " .. message)
                else
                    Log.Limited("repair call", string.format("%s pressed the repair key - nothing to repair nearby", tostring(player.name)))
                end
            end
            pressed[player.id] = isPressed
        end
    end
end

return RepairCall
