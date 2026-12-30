-- A shared Firestorm resource index. Keep vectors and expiry times, never
-- target a player position or hold on to a gameplay entity as a destination.
local Resources = {}
local sites, scans, cursor, nextRead, count, errors

local function special(value)
    local name = string.lower(tostring(value or "")):gsub("[^a-z0-9]", "")
    return name:find("strongbox", 1, true) or name:find("securecrate", 1, true)
        or name:find("supplydrop", 1, true) or name:find("resupply", 1, true)
        or name:find("vehiclebreakout", 1, true) or name:find("vehiclelockup", 1, true)
        or name:find("bunker", 1, true) or name:find("opensafe", 1, true)
end

local function capture(entity)
    local point = CapturePointEntity(entity)
    if point and point.isEnabled and point.isCaptureEnabled and not point.isLocked
        and not point.isControlled then return point.transform, 3 end
end

local function interaction(entity)
    local it = InteractionEntity(entity)
    if not it or not it.isEnabled then return end
    local data = it.data
    if data and data:Is("GameInteractionEntityData") then
        local gameData = GameInteractionEntityData(data)
        if special(gameData.FriendlyTextSid) or special(gameData.EnemyTextSid) then
            return it.transform, 3
        end
    end
end

local function dakar(entity)
    local data = DakarInteractionEntityData and entity.data
    if data and data:Is("DakarInteractionEntityData")
        and special(DakarInteractionEntityData(data).InteractionStringId) then
        return entity.transform, 3
    end
end

local function group(entity)
    local data = LootGroupEntityData and entity.data
    if data and data:Is("LootGroupEntityData") then
        local source = LootGroupEntityData(data).LootSourceType
        if special(source) then return entity.transform, 3 end
    end
    return entity.transform, 2
end

local function item(entity)
    return entity.transform, 1
end

function Resources.Reset()
    sites, cursor, nextRead, count, errors = {}, 0, 0, 0, 0
    scans = {
        {kind="ServerCapturePointEntity", read=capture, at=0},
        {kind="ServerInteractionEntity", read=interaction, at=0},
        {kind="ServerDakarInteractionEntity", read=dakar, at=0},
        {kind="ServerLootGroupEntity", read=group, at=0},
        {kind="ServerLootItemEntity", read=item, at=0},
    }
end

local function record(tf, rank, now)
    local at = tf and tf.trans
    if not at or math.abs(at.x) > 32000 or math.abs(at.z) > 32000
        or at.y < -150 or at.y > 800 or (at.x == 0 and at.z == 0) then return end
    -- Coalesce dense collections of pickups. A special site can displace
    -- ordinary loot even if all slots are occupied.
    local key = math.floor(at.x/60)*2048 + math.floor(at.z/60)
    local before = sites[key]
    if before and before.expires > now and before.rank > rank then return end
    if not before and count >= 192 then
        local victim, oldest
        for k, site in pairs(sites) do
            if (site.expires <= now or site.rank < rank) and (not oldest or site.expires < oldest) then
                victim, oldest = k, site.expires
            end
        end
        if not victim then return end
        sites[victim], count = nil, count-1
    end
    if not before then count += 1 end
    if before and before.rank == rank and before.expires > now then
        before.expires = now + (rank == 3 and 18 or 45)
        return
    end
    sites[key] = {key=key, at=at, rank=rank, expires=now + (rank == 3 and 18 or 45)}
end

local function scanBatch(scan, now)
    local it = scan.iterator or EntityManager:GetIterator(scan.kind)
    scan.iterator = it
    for _=1,12 do
        local entity = it and it:Next()
        if not entity then
            scan.iterator, scan.at = nil, now+5
            break
        end
        if entity.isValid ~= false then
            local tf, rank = scan.read(entity)
            if tf then record(tf, rank, now) end
        end
    end
end

function Resources.Update(now, pressure)
    if not EntityManager or now < nextRead then return end
    nextRead = now + 0.08*(1 + pressure)
    for _=1,#scans do
        cursor = cursor%#scans+1
        local scan = scans[cursor]
        if now >= scan.at then
            if not pcall(scanBatch, scan, now) then
                scan.iterator, scan.at = nil, now+30
                errors += 1
            end
            return
        end
    end
end

function Resources.Count(now)
    local active, specialCount = 0, 0
    for _, site in pairs(sites) do
        if site.expires > now then
            active += 1
            if site.rank == 3 then specialCount += 1 end
        end
    end
    return active, specialCount, errors
end

function Resources.Valid(site, now)
    return sites[site.key] == site and site.expires > now
end

local function distance2(a,b)
    return (a.x-b.x)^2 + (a.z-b.z)^2
end

function Resources.Pick(s, feet, now, allowed)
    local best, score
    local plan = s.plan
    local recent = plan.recent or {}
    plan.recent = recent
    for _, site in pairs(sites) do
        local d = distance2(feet,site.at)
        if site.expires <= now or (recent[site.key] or 0) > now or d < 14^2
            or d > (site.rank == 3 and 650^2 or 350^2) or not allowed(feet,site.at,now) then continue end
        -- Prefer special sites, then share a squad destination. Spread other
        -- squads across resources when there is more than one nearby.
        local cost = d - site.rank*1000000
        if site.claimUntil and site.claimUntil > now then
            cost += site.owner == plan and -450000 or 160000
        end
        if not score or cost < score then best, score = site, cost end
    end
    if best and (not s.site or best.rank > s.site.rank) then
        best.owner, best.claimUntil = plan, now+15
    end
    return best
end

return Resources
