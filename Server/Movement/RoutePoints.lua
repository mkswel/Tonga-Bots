-- The level's routes as points: upstream Shared/RecordedRoutes.lua, bundled Pro routes from Shared/CuratedRoutes.lua,
-- and the owner's runtime recordings from data/routes.txt. Routes.lua follows them.

local RecordedRouteData = require('../../Shared/RecordedRoutes')
local CuratedRouteData = require('../../Shared/CuratedRoutes')

local RoutePoints = {}

-- Runtime-recorded routes (RouteRecorder writes data\routes.txt; one line per route:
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
        local curatedModes = CuratedRouteData[level or ""]
        for _, route in ipairs(curatedModes and curatedModes[mode or ""] or {}) do
            addRoute(cached, route.name, route.points)
        end
        -- Runtime-recorded routes last, both directions, so an owner's walk can override route choice.
        for _, route in ipairs(userRoutes()) do
            if tostring(route.map) == tostring(level) and tostring(route.mode) == tostring(mode) then
                addRoute(cached, route.name, route.points)
            end
        end
    end
    return cached
end

-- Runtime routes changed (RouteRecorder saved/deleted) or a curated table reloaded: rebuild next Level().
function RoutePoints.Invalidate()
    cacheKey, cached = nil, {}
end

return RoutePoints
