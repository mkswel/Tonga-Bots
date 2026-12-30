-- The level's recorded routes as points (Shared/RecordedRoutes.lua, from RouteRecorder walks, plus the server owner's
-- own walks from data\routes.txt - Server/RouteRecorder.lua), for Routes (following them).

local RecordedRouteData = require('../../Shared/RecordedRoutes')

local RoutePoints = {}

-- The owner's own recorded routes (RouteRecorder writes data\routes.txt; one line per route:
-- map|mode|name|x,y,z;x,y,z;...). Parsed into { map, mode, name, points = { {x,y,z}, ... } } entries.
local ROUTES_FILE = "routes.txt"

local function userRoutes()
    local routes = {}
    local text = File:Read(ROUTES_FILE)
    if not text then
        return routes
    end
    for line in text:gmatch("[^\r\n]+") do
        local map, mode, name, raw = line:match("^([^|]*)|([^|]*)|([^|]*)|(.*)$")
        if map and map ~= "" and raw then
            local points = {}
            for x, y, z in raw:gmatch("([^,;]*),([^,;]*),([^,;]*);?") do
                local px, py, pz = tonumber(x), tonumber(y), tonumber(z)
                if px and py and pz then
                    table.insert(points, { px, py, pz })
                end
            end
            if #points >= 2 then
                table.insert(routes, { map = map, mode = mode, name = name, points = points })
            end
        end
    end
    return routes
end

-- Adds a route into the cached list, both directions (the engine walks a route forward only).
local function addRoute(list, name, points)
    local function build(pts, suffix)
        local along, out = {}, {}
        for i, p in ipairs(pts) do
            local point = vector.create(p[1], p[2], p[3])
            table.insert(out, point)
            along[i] = i == 1 and 0 or along[i - 1] + vector.magnitude(point - out[i - 1])
        end
        if #out >= 2 then
            table.insert(list, { name = name .. suffix, points = out, along = along })
        end
    end
    build(points, "")
    local reversed = {}
    for i = #points, 1, -1 do
        table.insert(reversed, points[i])
    end
    build(reversed, " (反)")
end

-- The level's and mode's routes - { name, points = { vector }, along = { metres from the start } } - built once a level.
local cacheKey, cached = nil, {}
function RoutePoints.Level()
    local level, mode = Game:GetMapName(), Game:GetGameMode()
    local key = tostring(level) .. "|" .. tostring(mode)
    if key ~= cacheKey then
        cacheKey, cached = key, {}
        local byMode = RecordedRouteData[level or ""]
        for _, route in ipairs(byMode and byMode[mode or ""] or {}) do
            addRoute(cached, route.name, route.points)
        end
        -- The owner's own walks for this level and mode, both directions, after the built-in ones.
        for _, route in ipairs(userRoutes()) do
            if tostring(route.map) == tostring(level) and tostring(route.mode) == tostring(mode) then
                addRoute(cached, route.name, route.points)
            end
        end
    end
    return cached
end

-- data\routes.txt changed (RouteRecorder saved or deleted a route): rebuild at the next Level() call.
function RoutePoints.Invalidate()
    cacheKey, cached = nil, {}
end

return RoutePoints
