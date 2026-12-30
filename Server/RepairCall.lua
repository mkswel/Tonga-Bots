-- Pro player-tank repair calls: pressing the spot / commo key (Q), "!bots repair" or chatting 修车/修理 asks
-- up to three nearby Support bots to repair the caller's own ground vehicle. The repair itself lives in the
-- existing RepairVehicles job/claim/Build.StepVehicle system; this module only records requests and detects Q.
-- All Pro behavior is disabled in Firestorm.

local Behavior = require('Behavior')
local Clock = require('Clock')
local Log = require('Log')
local Stats = require('Stats')
local VehicleRepair = require('Movement/VehicleRepair')
local BotManager = require('BotManager')
local RepairVehicles = require('Objectives/RepairVehicles')

local RepairCall = {}

local REPAIRERS = 3
local JOB_TIME = 45.0
local CALL_COOLDOWN = 15.0
local LAST_TANK_TIME = 90.0
local POLL_PERIOD = 0.1       -- Q read interval, only while damaged player tanks exist
local SCAN_PERIOD = 0.5       -- cheap player.vehicle/health scan; never reads input
local AUTO_COOLDOWN = 5.0
local AUTO_MIN_DAMAGE = 0.90
local MONITOR_PERIOD = 2.0

local spotActions = nil
local pollTimer = 0.0
local scanTimer = 0.0
local monitorTimer = 0.0
local pressed = {}
local lastCallAt = {}
local lastTank = {}
local lastAutoAt = {}
local candidates = {} -- player id -> { player, entity }: only these can read GetInputLevels
local active = false

local function isGroundVehicle(entity)
    local t = tostring(entity.controllableType or "")
    return not t:find("Airplane", 1, true) and not t:find("Boat", 1, true) and not t:find("Ship", 1, true)
end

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

local function callerTank(player, from, now)
    local pv = player.vehicle
    if pv and pv.isValid then
        lastTank[player.id] = { entity = pv, at = now, teamId = player.teamId, inVehicle = true }
        return pv
    end
    local remember = lastTank[player.id]
    if remember and remember.entity and remember.entity.isValid and now - remember.at < LAST_TANK_TIME then
        local p = remember.entity.transform.trans
        local dx, dz = p.x - from.x, p.z - from.z
        if math.sqrt(dx * dx + dz * dz) < 60 then
            return remember.entity
        end
    end
    return nil
end

-- Top up the unified RepairVehicles requests to three support bots. CountRepairers includes ordinary repair jobs,
-- so a player tank cannot get three Pro repairers plus a fourth ordinary repairer.
function RepairCall.Dispatch(teamId, entity)
    if not Behavior.ProEnabled() or not entity or not entity.isValid or not entity.uniqueId then
        return 0
    end
    if not RepairVehicles.CanRepairEntity(entity) then
        return 0
    end
    local vehicleId = entity.uniqueId
    local want = REPAIRERS - RepairVehicles.CountRepairers(vehicleId)
    if want <= 0 then
        return 0
    end
    local pos = entity.transform and entity.transform.trans
    if not pos then
        return 0
    end
    local choices = {}
    for _, bot in ipairs(BotManager.GetBots()) do
        if bot.kitClass == "Support" and bot.player.teamId == teamId and RepairVehicles.CanAssign(bot) then
            local soldier = bot.player.soldier
            if soldier and soldier.isAlive and soldier.worldTransform then
                local p = soldier.worldTransform.trans
                local dx, dz = p.x - pos.x, p.z - pos.z
                table.insert(choices, { bot = bot, d = dx * dx + dz * dz })
            end
        end
    end
    table.sort(choices, function(a, b)
        return a.d < b.d
    end)
    local sent = 0
    for i = 1, math.min(want, #choices) do
        if RepairVehicles.AssignRequest(choices[i].bot, teamId, entity, JOB_TIME) then
            sent += 1
        end
    end
    return sent
end

function RepairCall.Call(player)
    if not Behavior.ProEnabled() then
        return "火线风暴模式中不可呼叫修车"
    end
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
    if not RepairVehicles.CanRepairEntity(tank) then
        return "支援兵只能修理坦克、装甲车、半履带和陆上运输车；这种载具修不了"
    end
    local frac = VehicleRepair.HealthFraction(tank)
    if frac and frac >= 0.995 then
        return "你的坦克血量是满的，不需要修理"
    end
    local before = RepairVehicles.CountRepairers(tank.uniqueId)
    local sent = RepairCall.Dispatch(player.teamId, tank)
    if sent == 0 then
        if before > 0 then
            return string.format("%d 名支援兵已在赶往修理你的载具", before)
        end
        return "没有能修车的支援兵（阵亡、没有修理工具或在载具里）"
    end
    lastCallAt[player.id] = now
    Stats.Add("repairCalls")
    return string.format("%d 名支援兵正赶往修理你的坦克", sent)
end

-- A human-driven ground tank took damage: seed the Q candidate before the 6 s Vehicles.List discovery, then
-- automatically request repair once below 90%. This path is event-driven; it does not read any player input.
function RepairCall.OnVehicleDamage(vehicle, damage, _giver, _isBullet, _position)
    if not Behavior.ProEnabled() or not vehicle or not vehicle.isValid or damage < 1 then
        return
    end
    if not vehicle.uniqueId or not isGroundVehicle(vehicle) or not RepairVehicles.CanRepairEntity(vehicle) then
        return
    end
    local ok, driver = pcall(function()
        return vehicle:GetPlayerInEntry(0)
    end)
    if not ok or not driver or driver.onlineId == 0 then
        return
    end
    local now = Clock.now
    lastTank[driver.id] = { entity = vehicle, at = now, teamId = driver.teamId, inVehicle = true }
    candidates[driver.id] = { player = driver, entity = vehicle }
    local id = vehicle.uniqueId
    if lastAutoAt[id] and now - lastAutoAt[id] < AUTO_COOLDOWN then
        return
    end
    local frac = VehicleRepair.HealthFraction(vehicle)
    if frac and frac >= AUTO_MIN_DAMAGE then
        return
    end
    local sent = RepairCall.Dispatch(driver.teamId, vehicle)
    if sent > 0 then
        lastAutoAt[id] = now
        Stats.Add("repairAutoDispatches")
        Log.Notice(string.format("repair auto: %s's tank hit - %d support bot(s) requested", tostring(driver.name), sent))
        pcall(function()
            driver:SendMessage(string.format("[Tonga-Bots] 你的坦克受损，%d 名支援兵赶来修理", sent))
        end)
    end
end

local function clearProState()
    pressed, lastCallAt, lastTank, lastAutoAt, candidates = {}, {}, {}, {}, {}
    RepairVehicles.ClearPlayerRequests()
    pollTimer, scanTimer, monitorTimer = 0.0, 0.0, 0.0
end

-- Cheap 2 Hz scan of human-owned ground vehicles. It records the last tank and marks only damaged candidates;
-- it never calls GetInputLevels, so an empty candidate set has no input-polling cost.
local function scanCandidates(now)
    for _, player in ipairs(PlayerManager:GetPlayers()) do
        if player.onlineId ~= 0 then
            local id = player.id
            local pv = player.vehicle
            local entry = lastTank[id]
            if pv and pv.isValid and isGroundVehicle(pv) then
                lastTank[id] = { entity = pv, at = now, teamId = player.teamId, inVehicle = true }
            elseif entry and entry.entity ~= pv then
                entry.inVehicle = false
            end
            local remember = lastTank[id]
            if remember and remember.entity and remember.entity.isValid and now - remember.at < LAST_TANK_TIME then
                local frac = VehicleRepair.HealthFraction(remember.entity)
                if frac and frac < 0.995 then
                    candidates[id] = { player = player, entity = remember.entity }
                else
                    candidates[id], pressed[id] = nil, nil
                end
            else
                candidates[id], pressed[id] = nil, nil
                if remember and (now - remember.at >= LAST_TANK_TIME or not remember.entity.isValid) then
                    lastTank[id] = nil
                end
            end
        end
    end
end

function RepairCall.Update(deltaTime)
    if not Behavior.ProEnabled() then
        if active then
            clearProState()
            active = false
        end
        return
    end
    active = true
    if not spotActions then
        discover()
    end
    scanTimer -= deltaTime
    if scanTimer <= 0 then
        scanTimer = SCAN_PERIOD
        scanCandidates(Clock.now)
    end
    monitorTimer -= deltaTime
    if monitorTimer <= 0 then
        monitorTimer = MONITOR_PERIOD
        local now = Clock.now
        for _, entry in pairs(lastTank) do
            local entity = entry.entity
            if entry.inVehicle and entity and entity.isValid and now - entry.at < LAST_TANK_TIME + 60
                and RepairVehicles.CanRepairEntity(entity) then
                local frac = VehicleRepair.HealthFraction(entity)
                if not frac or frac < 0.995 then
                    local id = entity.uniqueId
                    if RepairVehicles.CountRepairers(id) < REPAIRERS
                        and (not lastAutoAt[id] or now - lastAutoAt[id] >= AUTO_COOLDOWN) then
                        local sent = RepairCall.Dispatch(entry.teamId or 0, entity)
                        if sent > 0 then
                            lastAutoAt[id] = now
                            Log.Notice(string.format("repair monitor: %d support bot(s) requested for a damaged tank", sent))
                        end
                    end
                end
            end
        end
    end
    -- No damaged player tank: skip both timers and, most importantly, every GetInputLevels call.
    if #spotActions == 0 or not next(candidates) then
        return
    end
    pollTimer -= deltaTime
    if pollTimer > 0 then
        return
    end
    pollTimer = POLL_PERIOD
    for id, candidate in pairs(candidates) do
        local player, entity = candidate.player, candidate.entity
        local frac = entity and entity.isValid and VehicleRepair.HealthFraction(entity) or nil
        if not player or player.onlineId == 0 or not frac or frac >= 0.995 then
            candidates[id], pressed[id] = nil, nil
        else
            local ok, levels = pcall(function()
                return player:GetInputLevels()
            end)
            local isPressed = false
            if ok and levels then
                for _, action in ipairs(spotActions) do
                    if (levels[action] or 0) > 0.5 then
                        isPressed = true
                        break
                    end
                end
            end
            local wasPressed = pressed[id] == true
            if isPressed and not wasPressed then
                local message = RepairCall.Call(player)
                if message then
                    player:SendMessage("[Tonga-Bots] " .. message)
                end
            end
            pressed[id] = isPressed
        end
    end
end

function RepairCall.OnPlayerLeft(player)
    if not player then
        return
    end
    local id = player.id
    pressed[id], lastCallAt[id], lastTank[id], candidates[id] = nil, nil, nil, nil
end

function RepairCall.Reset()
    clearProState()
    active = false
end

return RepairCall
