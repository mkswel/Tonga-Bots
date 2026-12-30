-- Records the server owner's own walk into data\routes.txt. Controlled from the BFV路径训练 desktop app (or chat):
-- the app writes data\route_control.txt ("start <name>" / "stop" / "delete <map>|<mode>|<name>"); this file polls it
-- every CONTROL_POLL s and answers with data\route_status.txt (key=value lines, rewritten every STATUS_PERIOD s as a
-- heartbeat the app times out on). One route per line in routes.txt: map|mode|name|x,y,z;x,y,z;... - sampled every
-- RECORD_STEP s, a point kept every MIN_STEP_DIST m of movement. The recording ends and saves by itself when the
-- walker breaks off (dead, downed, or in a vehicle).

local Log = require('Log')
local Behavior = require('Behavior')
local RoutePoints = require('Movement/RoutePoints')

local RouteRecorder = {}

local ROUTES_FILE = "routes.txt"         -- data\routes.txt (the File API's own folder)
local CONTROL_FILE = "route_control.txt" -- app -> plugin
local STATUS_FILE = "route_status.txt"   -- plugin -> app

local RECORD_STEP = 0.2    -- s between samples
local MIN_STEP_DIST = 1.5  -- m moved (flat) since the last kept point to keep another
local MIN_POINTS = 10      -- shorter walks are dropped
local CONTROL_POLL = 0.25  -- s between control-file polls
local STATUS_PERIOD = 1.0  -- s between status writes (the app's heartbeat)

local timer = 0.0
local pollTimer = 0.0
local statusTimer = 0.0
local recording = nil      -- { player, name, map, mode, points = { {x,y,z}, ... }, elapsed }
local loaded = nil         -- data\routes.txt parsed, or nil (not read yet)
local lastMessage = ""     -- the latest result message, shown by the app

-- The one recorded: the first real human on the server (bots have onlineId 0).
local function findHuman()
    for _, player in ipairs(PlayerManager:GetPlayers()) do
        if player.onlineId ~= 0 then
            return player
        end
    end
    return nil
end

-- Parses data\routes.txt into { map, mode, name, points = { {x,y,z}, ... } } entries.
local function load()
    loaded = {}
    local text = File:Read(ROUTES_FILE)
    if not text then
        return
    end
    for line in text:gmatch("[^\r\n]+") do
        local map, mode, name, raw = line:match("^([^|]*)|([^|]*)|([^|]*)|(.*)$")
        if map and map ~= "" and raw then
            local points = {}
            for x, y, z in raw:gmatch("([^,;]*),([^,;]*),([^,;]*);?") do
                local px, py, pz = tonumber(x), tonumber(y), tonumber(z)
                if px and py and pz then
                    table.insert(points, { x = px, y = py, z = pz })
                end
            end
            if #points >= 2 then
                table.insert(loaded, { map = map, mode = mode, name = name, points = points })
            end
        end
    end
end

local function save()
    if not loaded then
        load()
    end
    local lines = {}
    for _, route in ipairs(loaded) do
        local parts = {}
        for _, p in ipairs(route.points) do
            table.insert(parts, string.format("%.2f,%.2f,%.2f", p.x, p.y, p.z))
        end
        table.insert(lines, string.format("%s|%s|%s|%s", route.map, route.mode, route.name, table.concat(parts, ";")))
    end
    if #lines == 0 then
        File:Delete(ROUTES_FILE)
    else
        File:Write(ROUTES_FILE, table.concat(lines, "\n") .. "\n")
    end
end

-- The recording player's living on-foot soldier, or nil (dead, downed, in a vehicle, or gone).
local function walker(player)
    local soldier = player and player.isValid and player.soldier
    if not soldier or not soldier.isAlive or player.inVehicle or (player.vehicle and player.vehicle.isValid) then
        return nil
    end
    return soldier
end

function RouteRecorder.Start(player, name)
    if not Behavior.ProEnabled() then
        return "火线风暴模式中不可录制路线"
    end
    local clean = tostring(name or ""):gsub("[|;,\r\n]", ""):match("^%s*(.-)%s*$")
    if clean == "" then
        return "用法: start <名字> - 名字不能为空，不能包含 | ; ,"
    end
    if recording then
        if recording.player == player then
            return "你已经在录制了 - 再按一次停止热键保存"
        end
        return string.format("%s 正在录制路线，等 TA 录完", tostring(recording.player and recording.player.name or "有人"))
    end
    if not walker(player) then
        return "你需要活着、步行才能开始录制"
    end
    recording = { player = player, name = clean, map = Game:GetMapName(), mode = Game:GetGameMode(),
        points = {}, elapsed = 0 }
    Log.Notice(string.format("%s started recording the route \"%s\" on %s / %s", tostring(player.name), clean,
        tostring(recording.map), tostring(recording.mode)))
    return string.format("开始录制 \"%s\" - 跑到目标点附近再按停止热键（阵亡也会自动保存）", clean)
end

function RouteRecorder.Stop(player, reason)
    local rec = recording
    if not rec or rec.player ~= player then
        return "没有在录制"
    end
    recording = nil
    if tostring(Game:GetMapName()) ~= tostring(rec.map) or tostring(Game:GetGameMode()) ~= tostring(rec.mode) then
        return "录制期间换了地图或模式，这条路线已丢弃"
    end
    if #rec.points < MIN_POINTS then
        return string.format("路线太短（%d 个点，至少 %d 个），已丢弃", #rec.points, MIN_POINTS)
    end
    local length = 0
    for i = 2, #rec.points do
        local a, b = rec.points[i - 1], rec.points[i]
        length += math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 + (a.z - b.z) ^ 2)
    end
    load()
    table.insert(loaded, { map = rec.map, mode = rec.mode, name = rec.name, points = rec.points })
    save()
    RoutePoints.Invalidate() -- the bots walk it right away, no restart
    Log.Notice(string.format("%s saved the route \"%s\": %d points, %.0f m on %s / %s", tostring(player.name),
        rec.name, #rec.points, length, tostring(rec.map), tostring(rec.mode)))
    return string.format("%s已保存 \"%s\"（%d 点，%.0f m）", reason == "break" and "中途中断，", rec.name, #rec.points, length)
end

-- "delete <map>|<mode>|<name>": removes one recorded route (map and mode guard the pick).
function RouteRecorder.Delete(spec)
    local map, mode, name = tostring(spec or ""):match("^([^|]*)|([^|]*)|(.*)$")
    if not map or name == nil or name == "" then
        return "用法: delete 地图|模式|名字"
    end
    load()
    local removed = 0
    for i = #loaded, 1, -1 do
        local route = loaded[i]
        if route.map == map and route.mode == mode and route.name == name then
            table.remove(loaded, i)
            removed += 1
        end
    end
    if removed == 0 then
        return string.format("没有找到 \"%s\"（地图 %s / 模式 %s）", name, map, mode)
    end
    save()
    RoutePoints.Invalidate()
    Log.Notice(string.format("deleted the route \"%s\" on %s / %s", name, map, mode))
    return string.format("已删除 \"%s\"", name)
end

-- "rename <map>|<mode>|<old>|<new>": renames one recorded route (map and mode guard the pick).
function RouteRecorder.Rename(spec)
    local map, mode, oldName, newName = tostring(spec or ""):match("^([^|]*)|([^|]*)|([^|]*)|(.*)$")
    if not map or newName == nil or newName == "" then
        return "用法: rename 地图|模式|旧名字|新名字"
    end
    local clean = newName:gsub("[|;,\r\n]", ""):match("^%s*(.-)%s*$")
    if clean == "" then
        return "新名字不能为空，不能包含 | ; ,"
    end
    load()
    local renamed = 0
    for _, route in ipairs(loaded) do
        if route.map == map and route.mode == mode and route.name == oldName then
            route.name = clean
            renamed += 1
        end
    end
    if renamed == 0 then
        return string.format("没有找到 \"%s\"（地图 %s / 模式 %s）", oldName, map, mode)
    end
    save()
    RoutePoints.Invalidate()
    Log.Notice(string.format("renamed the route \"%s\" to \"%s\" on %s / %s", oldName, clean, map, mode))
    return string.format("已改名 \"%s\" -> \"%s\"", oldName, clean)
end

-- Chat fallback (!bots route list): the routes of the current map and mode.
function RouteRecorder.List()
    load()
    local map, mode = Game:GetMapName(), Game:GetGameMode()
    local names, count = {}, 0
    for _, route in ipairs(loaded) do
        if tostring(route.map) == tostring(map) and tostring(route.mode) == tostring(mode) then
            count += 1
            if count <= 8 then
                table.insert(names, string.format("%s（%d 点）", route.name, #route.points))
            end
        end
    end
    if count == 0 then
        return "这张地图/模式还没有你录的路线"
    end
    return string.format("%s 的路线 %d 条: %s%s", tostring(map):match("[^/]+$") or tostring(map), count,
        table.concat(names, ", "), count > 8 and " ..." or "")
end

function RouteRecorder.Reload()
    loaded = nil
    load()
    RoutePoints.Invalidate()
    return "已重新读取 data\\routes.txt"
end

-- The next automatic name for the current map and mode: "路线 1", "路线 2", ...
local function autoName()
    load()
    local map, mode = Game:GetMapName(), Game:GetGameMode()
    local n = 0
    for _, route in ipairs(loaded) do
        if tostring(route.map) == tostring(map) and tostring(route.mode) == tostring(mode) then
            n += 1
        end
    end
    return string.format("路线 %d", n + 1)
end

-- The app's live display: map, mode, recording state, and the latest message. Key=value lines, rewritten every
-- STATUS_PERIOD s (a heartbeat the app times out on).
local function writeStatus()
    local rec = recording
    local lines = {
        "map=" .. tostring(Game:GetMapName() or ""),
        "mode=" .. tostring(Game:GetGameMode() or ""),
        "rec=" .. tostring(rec and 1 or 0),
        "name=" .. (rec and rec.name or ""),
        "points=" .. tostring(rec and #rec.points or 0),
        "elapsed=" .. string.format("%.0f", rec and rec.elapsed or 0),
        "msg=" .. lastMessage,
    }
    File:Write(STATUS_FILE, table.concat(lines, "\n"))
end

-- The app's commands from data\route_control.txt: "start <name>" / "stop" / "delete <map>|<mode>|<name>".
local function pollControl()
    local text = File:Read(CONTROL_FILE)
    if not text or text == "" then
        return
    end
    File:Delete(CONTROL_FILE) -- consumed; a new command writes it again
    local command = (text:match("^%s*(%S+)") or ""):lower()
    local rest = text:match("^%S+%s*(.-)%s*$") or ""
    if command == "start" then
        local human = findHuman()
        lastMessage = human and RouteRecorder.Start(human, rest ~= "" and rest or autoName()) or "没有找到真人玩家（请先进入游戏）"
    elseif command == "stop" then
        lastMessage = recording and RouteRecorder.Stop(recording.player) or "没有在录制"
    elseif command == "delete" then
        lastMessage = RouteRecorder.Delete(rest)
    elseif command == "rename" then
        lastMessage = RouteRecorder.Rename(rest)
    else
        lastMessage = "未知命令: " .. command
    end
    writeStatus()
end

function RouteRecorder.Update(deltaTime)
    if not Behavior.ProEnabled() then
        if recording then
            recording = nil
            lastMessage = "火线风暴模式开始，未保存正在录制的路线"
            writeStatus()
        end
        return
    end
    timer -= deltaTime
    if recording and timer <= 0 then
        timer = RECORD_STEP
        local soldier = walker(recording.player)
        if not soldier then
            lastMessage = RouteRecorder.Stop(recording.player, "break")
            writeStatus() -- (let the app show it at once)
        else
            recording.elapsed += deltaTime
            local p = soldier.worldTransform.trans
            local points = recording.points
            local last = points[#points]
            if not last or math.sqrt((p.x - last.x) ^ 2 + (p.z - last.z) ^ 2) >= MIN_STEP_DIST then
                table.insert(points, { x = p.x, y = p.y, z = p.z })
            end
        end
    end
    pollTimer -= deltaTime
    if pollTimer <= 0 then
        pollTimer = CONTROL_POLL
        pollControl()
    end
    statusTimer -= deltaTime
    if statusTimer <= 0 then
        statusTimer = STATUS_PERIOD
        writeStatus()
    end
end

-- A new level: an unfinished recording belongs to the old one.
function RouteRecorder.Reset()
    recording = nil
    timer, pollTimer, statusTimer = 0.0, 0.0, 0.0
end

return RouteRecorder
