-- A shared Firestorm resource index. Keep vectors and expiry times, never
-- target a player position or hold on to a gameplay entity as a destination.
local Resources = {}
local sites, scans, cursor, nextRead, count, errors
local cells, ring, writeAt, metrics
local CELL, MAX_DETAILS = 32, 2048
-- BFV LootPickupType. Some hosts expose the enum as a number, some
-- return its symbolic name. Unknown metadata is never treated as a gun.
local types = { [0]="weapon", "gadget", "health", "armor", "ammo", "sidearm",
    "melee", "throwable", "backpack", "vest", "group" }
local function optional(data,key)
    return data[key]
end

local INTERACTION_KEYS = {"interactionData","InteractionData","interaction"}
local INTERACTION_FIELDS = {
    -- BFV loot builds expose the usable radius under either name. The
    -- objective interaction data uses UseWithinRadius, while some loot
    -- wrappers expose DistanceToInteract instead.
    {"distanceToInteract","DistanceToInteract","UseWithinRadius"},
    {"maxLookAtAngle","MaxLookAtAngle"},
    {"interactionDuration","InteractionDuration"},
}

local function findInteraction(source)
    for _,key in ipairs(INTERACTION_KEYS) do
        local ok,value=pcall(optional,source,key)
        if ok and value then return value end
    end
end

local function lootInteraction(entity,raw,data)
    local interaction
    interaction=findInteraction(entity)
    if not interaction then interaction=findInteraction(raw) end
    if not interaction then interaction=findInteraction(data) end

    -- LootItemEntityData and the server interaction entity expose distinct
    -- data objects on some BFV builds. Resolve the runtime interaction wrapper
    -- only when the loot entity itself has no nested interaction field.
    if not interaction and InteractionEntity then
        local ok,wrapper=pcall(InteractionEntity,entity)
        if ok and wrapper then
            interaction=findInteraction(wrapper)
            if not interaction then
                local dataOk,value=pcall(optional,wrapper,"data")
                if dataOk then interaction=value end
            end
        end
    end

    if not interaction then return nil,nil end

    local lootData,baseData=interaction,interaction
    if LootItemInteractionData then
        local ok,value=pcall(LootItemInteractionData,interaction)
        if ok and value then lootData=value end
    end
    if InteractionData then
        local ok,value=pcall(InteractionData,interaction)
        if ok and value then baseData=value end
    end
    return lootData,baseData
end

local function readLoot(entity)
    local raw = entity.data
    if not raw then return "unknown" end
    local data = LootItemEntityData and LootItemEntityData(raw) or raw
    local metadata = {}
    local hasDuration,hold = pcall(optional,data,"OverrideInteractionDuration")
    if not hasDuration then hold=nil end
    local ok,skip = pcall(optional,data,"SuppressPickupOnInteract")
    if ok and (skip==true or skip==1) then return nil,nil,true end
    local metaOk,value = pcall(optional,data,"VisualUnlockAsset")
    if metaOk and value~=nil then
        metadata.visualAsset=value
        local isUnlockOk,isUnlock=pcall(function() return value:Is("SoldierWeaponUnlockAsset") end)
        if isUnlockOk and isUnlock and SoldierWeaponUnlockAsset then
            local castOk,weapon=pcall(SoldierWeaponUnlockAsset,value)
            if castOk then metadata.weaponAsset=weapon end
        end
    end
    metaOk,value = pcall(optional,data,"WeaponClassForAmmo")
    if metaOk and value~=nil then metadata.weaponClassForAmmo=value end
    metaOk,value = pcall(optional,data,"AmmoType")
    if metaOk and value~=nil then metadata.ammoType=value end
    metaOk,value = pcall(optional,data,"AmmoPickupAmount")
    if metaOk and type(value)=="number" then metadata.ammoAmount=value end
    local interaction,baseInteraction=lootInteraction(entity,raw,data)
    for _,field in ipairs(INTERACTION_FIELDS) do
        local preferred=field[1]=="interactionDuration" and interaction or baseInteraction
        local alternate=preferred==interaction and baseInteraction or interaction
        local fieldOk,fieldValue=pcall(optional,preferred,field[2])
        if (not fieldOk or fieldValue==nil) and field[3] then
            fieldOk,fieldValue=pcall(optional,preferred,field[3])
        end
        if (not fieldOk or fieldValue==nil) and alternate~=preferred then
            fieldOk,fieldValue=pcall(optional,alternate,field[2])
            if (not fieldOk or fieldValue==nil) and field[3] then
                fieldOk,fieldValue=pcall(optional,alternate,field[3])
            end
        end
        if (not fieldOk or fieldValue==nil) and data~=preferred and data~=alternate then
            fieldOk,fieldValue=pcall(optional,data,field[2])
            if (not fieldOk or fieldValue==nil) and field[3] then
                fieldOk,fieldValue=pcall(optional,data,field[3])
            end
        end
        if fieldOk and type(fieldValue)=="number" then metadata[field[1]]=fieldValue end
    end
    if type(metadata.interactionDuration)=="number" and metadata.interactionDuration>0 then
        hold=hold or metadata.interactionDuration
    end
    if raw:Is("ArmorVestLootItemEntityData") then return "vest",hold,nil,metadata end
    local value = data.LootType
    local kind = type(value)=="number" and types[value] or nil
    if not kind then
        local symbol = string.lower(tostring(value or "")):match("lootpickuptype_(%a+)")
        if symbol == "armorvest" then kind = "vest" end
        for _,name in pairs(types) do if name==symbol then kind=name end end
    end
    if not kind then
        local name = string.lower(tostring(data.LootGroupNameSid or ""))
        if name:find("armorvest",1,true) then kind = "vest" end
        for _,v in pairs(types) do
            if not kind and v~="group" and name:find(v,1,true) then kind=v end
        end
    end
    return kind or "unknown",hold,nil,metadata
end

-- Some map assets identify the pickup via an interaction hint. Restrict
-- this fallback to explicit loot prompts, never an arbitrary use button.
local function pickupHint(value)
    local text = string.lower(tostring(value or "")):gsub("[^a-z0-9]","")
    if not text:find("pickup",1,true) or text:find("swap",1,true) then return nil end
    if text:find("armorvest",1,true) then return "vest" end
    for _,kind in pairs(types) do
        if kind~="group" and text:find(kind,1,true) then return kind end
    end
    if text:find("loot",1,true) then return "unknown" end
    return nil
end

local function cellKey(x,z)
    return x*4096+z
end

-- Keep exact horizontal AND vertical positions for the final approach.
-- The strategic 60 m index alone loses every item behind the first one.
local function detail(at, kind, scan, now, hold, metadata)
    local cell = cellKey(math.floor(at.x/CELL),math.floor(at.z/CELL))
    local id = string.format("%s/%d/%d/%d",kind,math.floor(at.x*2),math.floor(at.y*2),math.floor(at.z*2))
    local bucket = cells[cell]
    local item = bucket and bucket[id]
    if not item then
        writeAt = writeAt%MAX_DETAILS+1
        local old = ring[writeAt]
        if old then
            local row = cells[old.cell]
            row[old.id] = nil
            if not next(row) then cells[old.cell] = nil end
            old.expires = 0
            old.owner = nil
        end
        item = {id=id,cell=cell,kind=kind,at=at,scan=scan}
        ring[writeAt] = item
        cells[cell] = cells[cell] or {}
        cells[cell][id] = item
    end
    -- A vest or hint can also appear in the general iterator. Refresh the
    -- same reservation against the iterator that actually supplied it.
    if item.waterAt and (item.at.x-at.x)^2+(item.at.y-at.y)^2+(item.at.z-at.z)^2>1 then
        item.waterAt,item.deep = nil,nil
    end
    item.at,item.scan,item.seen,item.expires = at,scan,scan.pass,now+45
    if type(hold)=="number" and hold>0 and hold<=5 then item.hold=hold end
    if metadata then
        item.visualAsset=metadata.visualAsset
        item.weaponAsset=metadata.weaponAsset
        item.weaponClassForAmmo=metadata.weaponClassForAmmo
        item.ammoType=metadata.ammoType
        item.ammoAmount=metadata.ammoAmount
        item.distanceToInteract=metadata.distanceToInteract
        item.maxLookAtAngle=metadata.maxLookAtAngle
        item.interactionDuration=metadata.interactionDuration
        if metadata.visualAsset~=nil then metrics.visualAssets+=1 end
        if metadata.weaponAsset~=nil then metrics.weaponAssets+=1 end
        if metadata.weaponClassForAmmo~=nil then metrics.ammoClasses+=1 end
        if metadata.ammoType~=nil then metrics.ammoTypes+=1 end
        if metadata.distanceToInteract~=nil then metrics.interactionDistances+=1 end
        if metadata.maxLookAtAngle~=nil then metrics.interactionAngles+=1 end
        if metadata.interactionDuration~=nil then metrics.interactionDurations+=1 end
    end
    metrics.details += 1
    if kind=="weapon" or kind=="sidearm" then metrics.gunReads += 1 end
    if kind=="ammo" then metrics.ammoReads += 1 end
    if kind == "unknown" then metrics.unknown += 1 end
end

local function isDeep(record, now, water)
    if not water then return false end
    if record.waterAt and now-record.waterAt<20 then return record.deep end
    record.deep = water.IsDeep(record.at)
    record.waterAt = now
    return record.deep
end
Resources.IsDeep = isDeep

function Resources.Available(item, now)
    return item.expires > now and item.seen >= item.scan.completed and (item.blocked or 0) <= now
end

function Resources.Nearby(s, feet, now, scoreItem, allowed, water)
    local cx,cz = math.floor(feet.x/CELL),math.floor(feet.z/CELL)
    local best,score
    local checked = 0
    for x=cx-1,cx+1 do
        for z=cz-1,cz+1 do
            local row = cells[cellKey(x,z)]
            if not row then continue end
            for _,item in pairs(row) do
                checked += 1
                if checked>192 then break end
                if not Resources.Available(item,now)
                    or (item.reserved and item.reserved > now and item.owner ~= s) then continue end
                local delta = item.at-feet
                local d = delta.x^2+delta.z^2+delta.y^2*3
                if d > CELL^2 or math.abs(delta.y)>7 then continue end
                local cost = scoreItem(s,item.kind,now)
                if cost and (not score or d+cost < score) and allowed(feet,item.at,now)
                    and not isDeep(item,now,water) then
                    best,score = item,d+cost
                end
            end
        end
    end
    if best then best.owner,best.reserved = s,now+3 end
    return best
end

function Resources.Metrics()
    return metrics
end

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
    return nil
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
        local kind = pickupHint(gameData.FriendlyTextSid) or pickupHint(gameData.EnemyTextSid)
        if kind then return it.transform, 1, kind end
    end
    return nil
end

local function dakar(entity)
    local ok,enabled = pcall(optional,entity,"isEnabled")
    if ok and enabled==false then return end
    local data = DakarInteractionEntityData and entity.data
    if data and data:Is("DakarInteractionEntityData") then
        local info = DakarInteractionEntityData(data)
        if special(info.InteractionStringId) then return entity.transform,3 end
        local kind = pickupHint(info.InteractionStringId)
        if kind then return entity.transform,1,kind end
    end
    return nil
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
    cells, ring, writeAt = {}, {}, 0
    metrics = {details=0,unknown=0,attempts=0,confirmed=0,doors=0,heal=0,plate=0,recover=0,
        gunReads=0,ammoReads=0,suppressed=0,hints=0,unplaced=0,gunTries=0,ammoTries=0,
        containerTries=0,presses=0,retries=0,timeouts=0,gunGains=0,ammoGains=0,blocked=0,
        visualAssets=0,weaponAssets=0,ammoClasses=0,ammoTypes=0,interactionDistances=0,
        interactionAngles=0,interactionDurations=0}
    sites, cursor, nextRead, count, errors = {}, 0, 0, 0, 0
    scans = {
        {kind="ServerCapturePointEntity", read=capture, at=0},
        {kind="ServerInteractionEntity", read=interaction, at=0},
        {kind="ServerDakarInteractionEntity", read=dakar, at=0},
        {kind="ServerLootGroupEntity", read=group, at=0},
        {kind="ServerLootItemEntity", read=item, at=0},
        {kind="ServerArmorVestLootItemEntity", read=item, at=0},
    }
    for _,scan in ipairs(scans) do scan.pass,scan.completed = 1,0 end
end

local function record(tf, rank, now, scan, entity, hint)
    local at = tf and tf.trans
    if not at or math.abs(at.x) > 32000 or math.abs(at.z) > 32000
        or at.y < -150 or at.y > 800 or (at.x == 0 and at.z == 0) then
        if rank==1 then metrics.unplaced += 1 end
        return
    end
    if rank == 1 then
        local kind,hold,lootMetadata
        if hint then
            kind = hint
            metrics.hints += 1
        else
            local ok,value,duration,suppress,metadata = pcall(readLoot,entity)
            if ok and suppress then
                metrics.suppressed += 1
                return
            end
            kind,hold = ok and value or "unknown",duration
            if ok then lootMetadata=metadata end
            if scan.kind == "ServerArmorVestLootItemEntity" then kind="vest" end
        end
        if kind ~= "melee" and kind ~= "group" then
            detail(at,kind,scan,now,hold,lootMetadata)
            -- Promote a cluster on the same floor without an extra
            -- entity sweep. Count each item once per iterator pass.
            local key = string.format("%d/%d/%d",math.floor(at.x/16),math.floor(at.y/3),math.floor(at.z/16))
            local bucket = scan.density
            if not bucket then
                bucket = {}
                scan.density = bucket
            end
            if (scan.densityCount or 0)<MAX_DETAILS then
                bucket[key] = (bucket[key] or 0)+1
                scan.densityCount = (scan.densityCount or 0)+1
                if bucket[key]>=3 then rank = 2 end
            end
        end
    elseif rank==3 and (scan.read==interaction or scan.read==dakar) then
        detail(at,"container",scan,now)
    end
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
        if (before.at.x-at.x)^2+(before.at.y-at.y)^2+(before.at.z-at.z)^2>1 then
            before.waterAt,before.deep = nil,nil
        end
        before.at = at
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
            scan.density,scan.densityCount = nil,0
            scan.completed,scan.pass = scan.pass,scan.pass+1
            scan.iterator, scan.at = nil, now+5
            break
        end
        if entity.isValid ~= false then
            local tf, rank, hint = scan.read(entity)
            if rank then record(tf, rank, now, scan, entity, hint) end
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
                scan.density,scan.densityCount = nil,0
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

function Resources.Pick(s, feet, now, allowed, water)
    local best, score
    local plan = s.plan
    local recent = plan.recent or {}
    plan.recent = recent
    for _, site in pairs(sites) do
        local d = distance2(feet,site.at)
        if site.expires <= now or (recent[site.key] or 0) > now or d < 14^2
            or d > (site.rank == 3 and 650^2 or 350^2) or not allowed(feet,site.at,now)
            or isDeep(site,now,water) then continue end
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
