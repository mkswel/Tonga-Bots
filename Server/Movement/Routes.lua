-- Following a recorded route (RoutePoints) to a goal where the navmesh has no way. Only taken for WANT_SECONDS after
-- paths to that goal failed (Routes.Want); a bot near the route walks it forward only, from where it joins to the
-- first point that passes its goal (within END_MATCH). Off it by LEAVE_RANGE, or at the goal: back to the Navigator.

local Clock = require('../Clock')
local Log = require('../Log')
local Stats = require('../Stats')
local Steering = require('Steering')
local RoutePoints = require('RoutePoints')
local Config = require('../../Shared/Config')

local Routes = {}

-- Flat metres from the nearest route point to take the route up (in sight), and to drop it again.
local PICKUP_RANGE = 12.0
local LEAVE_RANGE = 14.0
local POINT_REACH = 1.5   -- a point within this (flat) counts as reached
local END_MATCH = 15.0    -- a route point within this (flat, and 2.5 m up or down) of a goal leads to it
local WANT_SECONDS = 30.0 -- a route may be taken this long after the navmesh failed toward the goal
local PICKUP_INTERVAL = 0.5
local SIDE_OFFSET = 0.8   -- each bot walks a route up to this far to one side of it (its own line, not single file)
local LOOKAHEAD = 1.2     -- steer at the route's line this far ahead of the feet
local PASS_REACH = 0.75   -- a route point within this (flat) is passed (POINT_REACH: the goal)
local STALL_SECONDS = 6.0 -- walking it with no point reached this long: stuck on it
local BAN_SECONDS = 15.0  -- ... and that bot doesn't take that route again for this long
local JOIN_STEER = 3.0    -- the route's point further than this (same floor): a navmesh path to it, not straight at it
-- A route fills the navmesh's gap near the goal, it doesn't carry a bot across the map: joined at most this many metres
-- (along it) from the goal.
local MAX_WALK = 60.0
local CLIMB_GRADE = 0.15 -- ... but on it where it climbs (rise over flat run) or turns sharply: ramps and stairs are narrow

-- The random advance (Routes.RandomFollow, before every navigation): with Config.RandomRouteChance a bot heading to
-- a goal RANDOM_MIN_GOAL+ away may take a random recorded route whose end lands near the goal. Its own state
-- (nav.routeRandom) - the fallback's nav.route / Routes.Want path is unchanged.
-- (Forced mode - RandomRouteChance 1, the trained routes are taken aggressively: any route that heads toward the
-- goal acts as a rail even when its end isn't the goal itself.)
local RANDOM_CHECK = 1.0         -- s between its rolls
local RANDOM_MIN_GOAL = 10.0     -- m: only toward a goal at least this far
local RANDOM_PICKUP = 50.0       -- m: a route point within this (flat, at the bot's level) can be joined
local RANDOM_MIN_PROGRESS = 5.0  -- m: the route must carry the bot at least this far along
local RANDOM_MIN_GAIN = 3.0      -- m: (rail) the route's closest point must be this much nearer the goal than the join
local FORCE_ARRIVAL_MAX = 120.0  -- m: (rail) the route's closest approach must be within this of the goal at all

local OBSTACLE_FLAGS = bit32.bor(RayCastFlags.CheckDetailMesh, RayCastFlags.DontCheckWater, RayCastFlags.DontCheckRagdoll,
    RayCastFlags.DontCheckCharacter, RayCastFlags.DontCheckPhantoms)

local function flat(a, b)
    return math.sqrt((a.x - b.x) ^ 2 + (a.z - b.z) ^ 2)
end

local levelRoutes = RoutePoints.Level

-- At most MAX_ON_ROUTE bots on one route at a time: routes are single-file, and crowds jam on them.
-- walkers[route name][bot name] = Clock.now last seen.
local MAX_ON_ROUTE = 8
local walkers = {}

function Routes.Reset()
    walkers = {}
end

local function clearWalker(bot, state)
    if state and state.route then
        local byRoute = walkers[state.route.name]
        if byRoute then
            byRoute[bot.name] = nil
        end
    end
end

local function onRoute(name)
    local count = 0
    for botName, at in pairs(walkers[name] or {}) do
        -- (10 s: a fighting bot doesn't run the route code, and must not drop out of the count.)
        if Clock.now - at > 10.0 then
            walkers[name][botName] = nil -- (off it, dead, or on another goal)
        else
            count += 1
        end
    end
    return count
end

-- The navmesh couldn't get the bot to goal (why: for the log): a route to it may be taken for WANT_SECONDS.
function Routes.Want(bot, goal, why)
    local nav = bot.nav
    if not nav.routeWant or Clock.now > nav.routeWant.untilTime or flat(nav.routeWant.goal, goal) > 1 then
        Stats.Add("routeWants")
        Log.Limited("route want", string.format("%s: the navmesh can't get it to [%.1f, %.1f, %.1f] (%s) - a recorded route may be taken",
            bot.name, goal.x, goal.y, goal.z, why))
    end
    nav.routeWant = { goal = goal, untilTime = Clock.now + WANT_SECONDS }
end

-- The route point nearest feet (flat, within 3.5 m of its height) from first to last: its index and distance.
local function nearestPoint(route, feet, first, last)
    local best, bestDistance = nil, math.huge
    for i = first, last do
        local p = route.points[i]
        local d = flat(p, feet)
        if d < bestDistance and math.abs(p.y - feet.y) < 3.5 then
            best, bestDistance = i, d
        end
    end
    return best, bestDistance
end

-- For each point of route, the index of the first point from it on that reaches goal (nil: it never does after it).
local function arrivals(route, goal)
    local points = route.points
    local nextArrival, arrival = {}, nil
    for i = #points, 1, -1 do
        local p = points[i]
        if flat(p, goal) < END_MATCH and math.abs(p.y - goal.y) < 2.5 then
            arrival = i
        end
        nextArrival[i] = arrival
    end
    return nextArrival
end

-- Route point i shifted state.side m sideways, except at the ends, climbs, sharp turns, behind a wall or off the floor.
-- Cached per point.
local function walkPoint(state, i)
    local cached = state.offsets[i]
    if cached then
        return cached
    end
    local points = state.route.points
    local p = points[i]
    local result = p
    if math.abs(state.side) > 0.1 and i > 1 and i < state.last - 1 then
        local before, after = points[i - 1], points[i + 1]
        local dx, dz = after.x - before.x, after.z - before.z
        local run = math.sqrt(dx * dx + dz * dz)
        local inX, inZ = p.x - before.x, p.z - before.z
        local outX, outZ = after.x - p.x, after.z - p.z
        local inLength, outLength = math.sqrt(inX * inX + inZ * inZ), math.sqrt(outX * outX + outZ * outZ)
        local straight = inLength > 0.01 and outLength > 0.01 and (inX * outX + inZ * outZ) / (inLength * outLength) > 0.7
        if run > 0.5 and straight and math.abs(after.y - before.y) / run < CLIMB_GRADE then
            local candidate = p + vector.create(-dz / run * state.side, 0, dx / run * state.side)
            local up = vector.create(0, 1.0, 0)
            if not RaycastManager:Raycast(p + up, candidate + up, OBSTACLE_FLAGS)
                and RaycastManager:Raycast(candidate + vector.create(0, 0.5, 0), candidate - up, OBSTACLE_FLAGS) then
                result = candidate
            end
        end
    end
    state.offsets[i] = result
    return result
end

-- The feet are past walkPoint state.index along its stretch from the point before it.
local function pastPoint(state, feet)
    local i = state.index
    if i <= 1 then
        return false
    end
    local a, b = walkPoint(state, i - 1), walkPoint(state, i)
    local abx, abz = b.x - a.x, b.z - a.z
    return (feet.x - b.x) * abx + (feet.z - b.z) * abz > 0
end

-- The spot LOOKAHEAD m along the route past the feet's place on its current stretch, so the bot keeps to the line
-- between points instead of cutting corners (and missing narrow slopes).
local function aheadPoint(state, feet)
    local i = state.index
    local b = walkPoint(state, i)
    if i <= 1 then
        return b
    end
    local a = walkPoint(state, i - 1)
    local abx, abz = b.x - a.x, b.z - a.z
    local length = math.sqrt(abx * abx + abz * abz)
    local along = LOOKAHEAD
    if length > 0.01 then
        along += math.clamp(((feet.x - a.x) * abx + (feet.z - a.z) * abz) / length, 0, length)
    end
    while along > length and i < state.last do
        along -= length
        i += 1
        a, b = b, walkPoint(state, i)
        length = flat(a, b)
    end
    if along >= length or length < 0.01 then
        return b
    end
    return a + (b - a) * (along / length)
end

-- Walks `state` (a picked route + its progress) toward goal this tick: the point to steer at, or nil (there, off the
-- route, or stalled). On the way out of any nil the state is cleared (clearState) and its walker released.
local function walk(bot, transform, goal, state, clearState)
    local feet = transform.trans
    local nav = bot.nav
    if flat(feet, goal) < POINT_REACH and math.abs(feet.y - goal.y) < 2.5 then
        clearWalker(bot, state)
        clearState()
        return nil -- there
    end
    walkers[state.route.name] = walkers[state.route.name] or {}
    walkers[state.route.name][bot.name] = Clock.now
    -- Time away from the route (a fight took the bot's movement) doesn't count toward a stall.
    if Clock.now - state.tickAt > 1.0 then
        state.progressAt = Clock.now
    end
    state.tickAt = Clock.now
    -- Forward only: the nearest point ahead of where it is on the route, up to the goal's pass.
    local index, distance = nearestPoint(state.route, feet, state.index, state.last)
    if not index or distance > LEAVE_RANGE then
        Stats.Add("routeLeft")
        Log.Limited("route left", index
            and string.format("%s: %.1f m off the route \"%s\" - back to the navmesh", bot.name, distance, state.route.name)
            or string.format("%s: no point of the route \"%s\" ahead at its level (y %.1f) - back to the navmesh", bot.name, state.route.name, feet.y))
        clearWalker(bot, state)
        clearState()
        return nil
    end
    local before = state.index
    state.index = math.max(state.index, index)
    -- A point is passed within PASS_REACH of it or once the feet are past it along its stretch - only at its level
    -- (not from the floor under a balcony).
    while state.index < state.last and math.abs(walkPoint(state, state.index).y - feet.y) < 2.0
        and (flat(walkPoint(state, state.index), feet) < PASS_REACH or pastPoint(state, feet)) do
        state.index += 1
    end
    if state.index > before then
        state.progressAt = Clock.now
    end
    local target = aheadPoint(state, feet)
    if state.index == state.last and flat(walkPoint(state, state.index), feet) < POINT_REACH
        and math.abs(walkPoint(state, state.index).y - feet.y) < 2.0 then
        if state.exact == false then
            -- A rail (its end isn't the goal): back to the navmesh for the rest of the way.
            clearWalker(bot, state)
            clearState()
            return nil
        end
        target = goal -- the route's end: the last step to the goal itself
        if not state.arrived then
            state.arrived = true
            Stats.Add("routeArrivals")
            Log.Limited("route end", string.format("%s: at the end of the route \"%s\" (point %d), [%.1f, %.1f, %.1f], %.1f m from the goal (%.1f up)",
                bot.name, state.route.name, state.index, feet.x, feet.y, feet.z, flat(feet, goal), goal.y - feet.y))
        end
    end
    -- No point reached for STALL_SECONDS of walking it: the way is blocked for this bot - back to the navmesh.
    if Clock.now - state.progressAt > STALL_SECONDS then
        Stats.Add("routeStalls")
        Log.Limited("route stall", string.format("%s: stuck on the route \"%s\" for %.0f s at point %d of %d, at [%.1f, %.1f, %.1f], heading for [%.1f, %.1f, %.1f] (%.1f m, %.1f up) - back to the navmesh",
            bot.name, state.route.name, STALL_SECONDS, state.index, state.last, feet.x, feet.y, feet.z, target.x, target.y, target.z,
            flat(feet, target), target.y - feet.y))
        nav.routeBans = nav.routeBans or {}
        nav.routeBans[state.route.name] = Clock.now + BAN_SECONDS -- (rejoined at once, it walked into the same spot again)
        clearWalker(bot, state)
        clearState()
        return nil
    end
    return target
end

-- The point to walk at this tick on a route to goal, or nil (no route, or off it). Moves nothing: callers steer at it.
-- The fallback: the navmesh failed toward goal (Routes.Want) - a recorded route may be taken.
local function routeTarget(bot, transform, goal)
    local routes = levelRoutes()
    if #routes == 0 then
        return nil
    end
    local feet = transform.trans
    local nav = bot.nav
    if flat(feet, goal) < POINT_REACH and math.abs(feet.y - goal.y) < 2.5 then
        if nav.route then
            clearWalker(bot, nav.route)
            nav.route = nil
        end
        return nil -- there
    end
    local state = nav.route
    if state and (flat(state.goal, goal) > 1 or math.abs(state.goal.y - goal.y) > 1) then
        clearWalker(bot, state)
        nav.route = nil
        state = nil -- another goal
    end
    if not state then
        -- Navmesh first: only once it failed toward this goal, and a pickup check every PICKUP_INTERVAL s.
        local want = nav.routeWant
        if not want or Clock.now > want.untilTime or flat(want.goal, goal) > 1 or Clock.now < (nav.routeCheckAt or 0) then
            return nil
        end
        nav.routeCheckAt = Clock.now + PICKUP_INTERVAL
        -- The shortest walk: a joining point in PICKUP_RANGE at the feet's level, in sight, fewest metres to the goal.
        local best, bestScore = nil, math.huge
        for _, route in ipairs(routes) do
            if onRoute(route.name) >= MAX_ON_ROUTE then
                Stats.Add("routeFull")
                continue
            end
            local nextArrival = arrivals(route, goal)
            for i, p in ipairs(route.points) do
                local arrival = nextArrival[i]
                local distance = flat(p, feet)
                if arrival and distance < PICKUP_RANGE and math.abs(p.y - feet.y) < 2.5 and Clock.now >= ((nav.routeBans or {})[route.name] or 0)
                    and route.along[arrival] - route.along[i] < MAX_WALK then
                    local score = distance + route.along[arrival] - route.along[i]
                    -- In sight at chest height only: a knee ray is cut by floor rubble. A low wall that does block
                    -- becomes a stall, and BAN_SECONDS keeps the bot off it.
                    if score < bestScore
                        and not RaycastManager:Raycast(feet + vector.create(0, 1.2, 0), p + vector.create(0, 1.2, 0), OBSTACLE_FLAGS) then
                        best, bestScore = { route = route, index = i, arrival = arrival, distance = distance }, score
                    end
                end
            end
        end
        if not best then
            Stats.Add("routeNoneInReach")
            return nil
        end
        state = { route = best.route, index = best.index, last = best.arrival, goal = goal, exact = true,
            side = (math.random() * 2 - 1) * SIDE_OFFSET, offsets = {}, progressAt = Clock.now, tickAt = Clock.now }
        nav.route = state
        Stats.Add("routePickups")
        Log.Limited("route", string.format("%s: on the recorded route \"%s\" at point %d (%.1f m from it), to its point %d of %d at [%.1f, %.1f, %.1f], %.1f m to its side",
            bot.name, best.route.name, best.index, best.distance, best.arrival, #best.route.points, goal.x, goal.y, goal.z, state.side))
    end
    return walk(bot, transform, goal, state, function()
        nav.route = nil
    end)
end

-- The route's point is JOIN_STEER m+ away on the bot's own floor: the navmesh takes it there, not a straight line
-- (obstacles in between stall a straight walk).
local function needsPathTo(transform, target)
    local feet = transform.trans
    return flat(feet, target) > JOIN_STEER and math.abs(target.y - feet.y) < 1.5
end

-- The random advance, tried before every navigation (Navigator wraps NavigateTo): with Config.RandomRouteChance a
-- bot heading to a goal RANDOM_MIN_GOAL+ away rolls once every RANDOM_CHECK s; a pass picks a RANDOM recorded route
-- whose end lands near the goal and makes real progress. True while it walks the route; false, and the route's
-- join point when the navmesh should take it there first.
function Routes.RandomFollow(bot, transform, goal, deltaTime, allowSprint)
    if not (Config.RandomRouteChance and Config.RandomRouteChance > 0) then
        return false
    end
    -- Never interfere where no trained routes exist for this level (e.g. Pacific Storm: the official's water /
    -- pathfinding fix owns it), nor while the bot is swimming or crossing water - the routes are land paths.
    if #levelRoutes() == 0 then
        return false
    end
    if bot.steer and bot.steer.water and (bot.steer.water.swimming or bot.steer.water.crossing) then
        return false
    end
    local nav = bot.nav
    local feet = transform.trans
    if flat(feet, goal) < POINT_REACH and math.abs(feet.y - goal.y) < 2.5 then
        if nav.routeRandom then
            clearWalker(bot, nav.routeRandom)
            nav.routeRandom = nil
        end
        return false -- there
    end
    local state = nav.routeRandom
    if state and (flat(state.goal, goal) > 1 or math.abs(state.goal.y - goal.y) > 1) then
        clearWalker(bot, state)
        nav.routeRandom = nil
        state = nil -- another goal
    end
    if not state then
        -- (A bot right under / over its goal - flat near, another floor - still tries the routes: the cave case.)
        if (flat(feet, goal) < RANDOM_MIN_GOAL and math.abs(goal.y - feet.y) < 3.0) or Clock.now < (nav.routeRandomAt or 0) then
            return false
        end
        nav.routeRandomAt = Clock.now + RANDOM_CHECK
        if math.random() >= Config.RandomRouteChance then
            return false
        end
        local routes = levelRoutes()
        -- A stuck bot may join a route even without a clear line of sight (a cave's rocks block the ray).
        local stuck = (bot.steer.stuckStreak or 0) >= 3
        local exact, near = {}, {} -- end-matches first; in forced mode also routes that just head toward the goal
        for _, route in ipairs(routes) do
            if onRoute(route.name) >= MAX_ON_ROUTE then
                continue
            end
            -- The route's closest approach on the goal's own level: a point directly under the goal (in a cave) is
            -- no arrival - the walk must carry on to where the route reaches the goal's level (the cave's exit above).
            local points = route.points
            local closest, closestDistance = nil, math.huge
            for i = 2, #points do
                if math.abs(points[i].y - goal.y) < 3.0 then
                    local d = flat(points[i], goal)
                    if d < closestDistance then
                        closest, closestDistance = i, d
                    end
                end
            end
            if closest and closestDistance < FORCE_ARRIVAL_MAX then
                for i = 1, closest - 1 do
                    local p = points[i]
                    local distance = flat(p, feet)
                    -- (No MAX_WALK cap here: the trained routes are walked whole, from spawn to the goal area.)
                    local alongEnd = route.along[closest] - route.along[i]
                    if distance < RANDOM_PICKUP and math.abs(p.y - feet.y) < 2.5
                        and Clock.now >= ((nav.routeBans or {})[route.name] or 0)
                        and alongEnd >= RANDOM_MIN_PROGRESS
                        and (stuck or not RaycastManager:Raycast(feet + vector.create(0, 1.2, 0), p + vector.create(0, 1.2, 0), OBSTACLE_FLAGS)) then
                        local candidate = { route = route, index = i, arrival = closest, distance = distance, exact = true }
                        if closestDistance < END_MATCH then
                            table.insert(exact, candidate)
                        elseif flat(p, goal) - closestDistance >= RANDOM_MIN_GAIN then
                            -- Forced: a rail - it doesn't reach the goal, but it carries the bot toward it.
                            candidate.exact = false
                            table.insert(near, candidate)
                        end
                    end
                end
            end
        end
        if #exact == 0 and #near == 0 then
            Stats.Add("routeRandomNone")
            return false
        end
        local pool = #exact > 0 and exact or near
        local best = pool[math.random(#pool)]
        state = { route = best.route, index = best.index, last = best.arrival, goal = goal, exact = best.exact,
            side = (math.random() * 2 - 1) * SIDE_OFFSET, offsets = {}, progressAt = Clock.now, tickAt = Clock.now }
        nav.routeRandom = state
        Stats.Add("routeRandomPickups")
        Log.Limited("route random", string.format("%s: random recorded route \"%s\" at point %d (%.1f m from it), to its point %d of %d at [%.1f, %.1f, %.1f]%s",
            bot.name, best.route.name, best.index, best.distance, best.arrival, #best.route.points, goal.x, goal.y, goal.z,
            best.exact and "" or ", rail toward it"))
    end
    local target = walk(bot, transform, goal, state, function()
        nav.routeRandom = nil
    end)
    if not target then
        return false
    end
    if needsPathTo(transform, target) then
        Stats.Add("routeRandomJoinPathTicks")
        return false, target
    end
    bot.steer.steerGoalY = target.y
    Steering.Steer(bot, transform, target, deltaTime, allowSprint, false)
    Stats.Add("routeRandomFollowTicks")
    return true
end

-- Steers the bot along a route to goal this tick. True while it does (the caller leaves the movement alone); false
-- and the route's point when the navmesh should take it there first (needsPathTo).
function Routes.Follow(bot, transform, goal, deltaTime, allowSprint)
    local target = routeTarget(bot, transform, goal)
    if not target then
        return false
    end
    if needsPathTo(transform, target) then
        Stats.Add("routeJoinPathTicks")
        return false, target
    end
    bot.steer.steerGoalY = target.y
    Steering.Steer(bot, transform, target, deltaTime, allowSprint, false)
    Stats.Add("routeFollowTicks")
    return true
end

return Routes
