-- A shared Firestorm resource index. Keep vectors and expiry times, never
-- target a player position or hold on to a gameplay entity as a destination.
local Resources = {}
local sites, scans, cursor, nextRead, count, errors
local cells, ring, writeAt, metrics, identityMap
local knownInteractions, nextBlueprintRead
local CELL, MAX_DETAILS = 32, 4096
-- Firestorm loose loot uses an interaction entity with no display SID. The
-- asset's InputAction is the normal interact action and its wide four metre
-- usage volume distinguishes it from the two metre crate interactions.
local FIRESTORM_LOOT_INPUT_ACTION = 1573615674
-- BFV LootPickupType. Some hosts expose the enum as a number, some
-- return its symbolic name. Unknown metadata is never treated as a gun.
local types = { [0]="weapon", "gadget", "health", "armor", "ammo", "sidearm",
    "melee", "throwable", "backpack", "vest", "group" }
local function optional(data,key)
    return data[key]
end
local function value(data,key)
    local ok,result = pcall(optional,data,key)
    if ok then return result end
end

local function cellKey(x,z)
    return x*4096+z
end

local function explicitUnavailable(data)
    if not data then return false end
    for _,key in ipairs({"isEnabled","Enabled","isAvailable","IsAvailable","allowPickup","AllowPickup",
        "canPickup","CanPickup","hasContent","hasAmmo"}) do
        local present = value(data,key)
        if present == false or present == 0 then return true end
    end
    for _,key in ipairs({"isEmpty","empty","isPickedUp","pickedUp","isConsumed","consumed","isDisabled","disabled"}) do
        local present = value(data,key)
        if present == true or present == 1 then return true end
    end
    return false
end

local function unavailable(entity,now)
    local id = value(entity,"uniqueId")
    local tf = value(entity,"transform")
    if not id or not tf then return end
    local at = tf.trans
    local row = cells[math.floor(at.x/CELL)*4096+math.floor(at.z/CELL)]
    local item = row and row["container/"..tostring(id)]
    if item then item.disabledAt,item.expires = now,now end
end

local function entityEnabled(entity)
    for _,key in ipairs({"isEnabled","enabled","isAvailable","available","allowPickup","AllowPickup","canPickup","CanPickup"}) do
        local present = value(entity,key)
        if present == false or present == 0 then return false end
    end
    for _,key in ipairs({"isPickedUp","pickedUp","isConsumed","consumed","isDisabled","disabled","isEmpty","empty","hasContent","hasAmmo"}) do
        local present = value(entity,key)
        if (key=="hasContent" or key=="hasAmmo") and (present == false or present == 0) then return false end
        if key~="hasContent" and key~="hasAmmo" and (present == true or present == 1) then return false end
    end
    return true
end

local function markUnavailable(entity,now)
    local id = value(entity,"uniqueId")
    if id ~= nil and identityMap then
        local item = identityMap[tostring(id)]
        if item then
            item.disabledAt,item.expires,item.reserved,item.owner = now,now,nil,nil
            return
        end
    end
    unavailable(entity,now)
end

local INTERACTION_KEYS = {"interactionData","InteractionData","interaction"}
local INTERACTION_FIELDS = {
    -- BFV loot builds expose the usable radius under either name. The
    -- objective interaction data uses UseWithinRadius, while some loot
    -- wrappers expose DistanceToInteract instead.
    {"distanceToInteract","DistanceToInteract","UseWithinRadius"},
    {"maxLookAtAngle","MaxLookAtAngle","UseWithinAngle"},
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

local function interactionConstraints(data)
    if not data then return nil end
    return value(data,"InteractionUsageConstraints") or value(data,"UsageConstraints")
        or value(data,"interactionUsageConstraints")
end

local function inputActionMatches(action)
    if action == FIRESTORM_LOOT_INPUT_ACTION then return true end
    local text = string.lower(tostring(action or ""))
    return text:find("interact",1,true) ~= nil or text:find("pickup",1,true) ~= nil
end

local function readLoot(entity)
    local raw = entity.data
    if not raw then return "unknown" end
    local data = LootItemEntityData and LootItemEntityData(raw) or raw
    local metadata = {}
    local typedOk,typedValue = pcall(function() return raw:Is("LootItemEntityData") end)
    local typedLoot = typedOk and typedValue == true
    local readField = value
    local hasDuration,hold = pcall(optional,data,"OverrideInteractionDuration")
    if not hasDuration or type(hold)~="number" then hold=nil end
    local radius = value(data,"InteractionRadius")
    if type(radius)=="number" and radius>0 then metadata.distanceToInteract=radius end
    if not metadata.distanceToInteract and typedLoot then
        -- The shipped Firestorm loose-loot blueprint uses a four metre
        -- interaction radius. Keep that radius for typed runtime loot. Test
        -- and older wrapper objects that do not expose the asset type retain
        -- the conservative close fallback below.
        metadata.distanceToInteract = 4.0
    end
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
    local constraints = interactionConstraints(data) or interactionConstraints(raw)
    if constraints then
        metadata.inputAction = value(constraints,"InputAction")
        metadata.distanceToInteract = metadata.distanceToInteract
            or value(constraints,"UseWithinRadius")
        metadata.maxLookAtAngle = metadata.maxLookAtAngle
            or value(constraints,"UseWithinAngle")
    end
    if metadata.inputAction == nil then
        metadata.inputAction = FIRESTORM_LOOT_INPUT_ACTION
    end
    -- Loot interaction assets carry a local use transform. Using its point
    -- keeps the ray on the pickup prompt instead of the world origin or the
    -- supporting floor. Prefer the explicit local-point field, then the
    -- interaction transform exposed by older builds.
    local point = readField(interaction,"UsePointLocal") or readField(baseInteraction,"UsePointLocal")
    if not point then
        local localTransform = readField(interaction,"Transform") or readField(baseInteraction,"Transform")
        point = localTransform and readField(localTransform,"trans")
    end
    if point and type(point.x)=="number" and type(point.y)=="number" and type(point.z)=="number" then
        local tf = value(entity,"transform")
        if tf and tf.right and tf.up and tf.forward and tf.trans then
            metadata.aimAt = tf.trans + tf.right*point.x + tf.up*point.y + tf.forward*point.z
        end
    end
    if type(metadata.interactionDuration)=="number" and metadata.interactionDuration>0 then
        hold=hold or metadata.interactionDuration
    end
    local armorOk, armor = pcall(function() return raw:Is("ArmorVestLootItemEntityData") end)
    if armorOk and armor then return "vest",hold,nil,metadata end
    local value = data.LootType
    local kind = type(value)=="number" and types[value] or nil
    if not kind then
        local symbol = string.lower(tostring(value or "")):match("lootpickuptype[_%.]([%a_]+)")
        if symbol then symbol = symbol:gsub("[^a-z]", "") end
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
    if text:find("swap",1,true) then return nil end
    if not text:find("pickup",1,true)
        and not text:find("crate",1,true)
        and not text:find("box",1,true)
        and not text:find("container",1,true)
        and not text:find("cache",1,true) then return nil end
    if text:find("crate",1,true) or text:find("box",1,true)
        or text:find("container",1,true) or text:find("cache",1,true) then return "container" end
    if text:find("armorvest",1,true) then return "vest" end
    for _,kind in pairs(types) do
        if kind~="group" and text:find(kind,1,true) then return kind end
    end
    if text:find("loot",1,true) then return "unknown" end
    return nil
end

-- Keep exact horizontal AND vertical positions for the final approach.
-- The strategic 60 m index alone loses every item behind the first one.
local function detail(at, kind, scan, now, hold, metadata, identity)
    local cell = cellKey(math.floor(at.x/CELL),math.floor(at.z/CELL))
    local id = identity ~= nil and string.format("%s/%s",kind,tostring(identity))
        or string.format("%s/%d/%d/%d",kind,math.floor(at.x*2),math.floor(at.y*2),math.floor(at.z*2))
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
        item = {id=id,cell=cell,kind=kind,at=at,scan=scan,born=now,
            identity=identity ~= nil and tostring(identity) or nil}
        ring[writeAt] = item
        cells[cell] = cells[cell] or {}
        cells[cell][id] = item
        if item.identity then identityMap[item.identity] = item end
    end
    -- A pickup can remain in the entity iterator for several frames after it
    -- has been consumed. Do not make a confirmed empty item available again
    -- merely because its old visual entity was observed during that delay.
    -- A respawn with a new runtime identity creates a new record.
    -- A vest or hint can also appear in the general iterator. Refresh the
    -- same reservation against the iterator that actually supplied it.
    if item.waterAt and (item.at.x-at.x)^2+(item.at.y-at.y)^2+(item.at.z-at.z)^2>1 then
        item.waterAt,item.deep = nil,nil
    end
    item.at,item.scan,item.seen,item.expires = at,scan,scan.pass,now+45
    if type(hold)=="number" and hold>0 then item.hold=math.min(hold,30) end
    if metadata then
        item.aimAt=metadata.aimAt
        item.visualAsset=metadata.visualAsset
        item.weaponAsset=metadata.weaponAsset
        item.weaponClassForAmmo=metadata.weaponClassForAmmo
        item.ammoType=metadata.ammoType
        item.ammoAmount=metadata.ammoAmount
        item.distanceToInteract=metadata.distanceToInteract
        item.maxLookAtAngle=metadata.maxLookAtAngle
        item.interactionDuration=metadata.interactionDuration
        item.inputAction=metadata.inputAction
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

local function captureProgress(point)
    for _,key in ipairs({"captureProgress","CaptureProgress","progress","Progress","captureValue"}) do
        local ok,value = pcall(optional,point,key)
        if ok and type(value)=="number" and value>=0 and value<=100 then
            return value>1 and value/100 or value
        end
    end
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
    return item.expires > now and not item.disabledAt
        and item.seen >= item.scan.completed and (item.blocked or 0) <= now
end

function Resources.Nearby(s, feet, now, scoreItem, allowed, water)
    local cx,cz = math.floor(feet.x/CELL),math.floor(feet.z/CELL)
    local best,score
    for x=cx-1,cx+1 do
        for z=cz-1,cz+1 do
            local row = cells[cellKey(x,z)]
            if not row then continue end
            for _,item in pairs(row) do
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
    if best then
        best.owner,best.reserved = s,now+3
        metrics.selected += 1
    end
    return best
end

function Resources.Metrics()
    return metrics
end

-- A pickup can disappear from the entity iterator one or two frames after
-- the inventory changes. Suppress the exact record immediately and clear
-- nearby duplicate interaction anchors so another bot cannot walk to the
-- empty visual position during that gap.
function Resources.Disable(item, now, radius)
    if not item then return end
    radius = radius or 1.5
    local cx,cz = math.floor(item.at.x/CELL),math.floor(item.at.z/CELL)
    for x=cx-1,cx+1 do
        for z=cz-1,cz+1 do
            for _,other in pairs(cells[cellKey(x,z)] or {}) do
                local sameKind = other.kind == item.kind
                    or (item.kind=="weapon" and (other.kind=="sidearm" or other.kind=="unknown"))
                    or (item.kind=="sidearm" and (other.kind=="weapon" or other.kind=="unknown"))
                local delta = other.at-item.at
                if sameKind and delta.x*delta.x+delta.y*delta.y+delta.z*delta.z <= radius*radius then
                    other.disabledAt,other.expires,other.owner,other.reserved = now,now,nil,nil
                end
            end
        end
    end
end

function Resources.ContainerOpened(item,started,now)
    if not item.disabledAt or item.disabledAt<started then return false end
    -- A completed hold alone proves nothing. Require the interaction to
    -- disappear/disable and newly observed loose loot beside it.
    local cx,cz = math.floor(item.at.x/CELL),math.floor(item.at.z/CELL)
    for x=cx-1,cx+1 do
        for z=cz-1,cz+1 do
            for _,other in pairs(cells[cellKey(x,z)] or {}) do
                if other.kind~="container" and other.born>started and Resources.Available(other,now)
                    and vector.magnitude(other.at-item.at)<8 then return true end
            end
        end
    end
    return false
end

local function special(value)
    local name = string.lower(tostring(value or "")):gsub("[^a-z0-9]", "")
    return name:find("strongbox", 1, true) or name:find("securecrate", 1, true)
        or name:find("supplydrop", 1, true) or name:find("resupply", 1, true)
        or name:find("vehiclebreakout", 1, true) or name:find("vehiclelockup", 1, true)
        or name:find("bunker", 1, true) or name:find("opensafe", 1, true)
        or name:find("supplycrate", 1, true) or name:find("lootcrate", 1, true)
        or name:find("weaponcrate", 1, true) or name:find("ammocrate", 1, true)
end

local function capture(entity)
    local point = CapturePointEntity(entity)
    if point then return point.transform, 3 end
    return nil
end

local function interaction(entity,now)
    local it = InteractionEntity(entity)
    if not it then return end
    local enabled = value(it,"isEnabled")
    if enabled == nil then enabled = value(it,"Enabled") end
    local available = value(it,"isAvailable")
    if available == nil then available = value(it,"IsAvailable") end
    if enabled == false or available == false then unavailable(it,now) return end
    local data = it.data
    if data and data:Is("GameInteractionEntityData") then
        local gameData = GameInteractionEntityData(data)
        if special(gameData.FriendlyTextSid) or special(gameData.EnemyTextSid) then
            return it.transform, 3, "container"
        end
        local kind = pickupHint(gameData.FriendlyTextSid) or pickupHint(gameData.EnemyTextSid)
        if kind then return it.transform, 1, kind end
        -- Loose weapons, ammunition and equipment intentionally have no
        -- prompt SID in Firestorm. Their interaction entity still carries a
        -- complete usage constraint. Index it as an unknown pickup so the
        -- field controller can aim at the interaction anchor and let the
        -- live inventory decide whether it is useful.
        local constraints = interactionConstraints(gameData)
        local inputAction = value(gameData,"InputAction") or value(constraints,"InputAction")
        local radius = value(gameData,"UseWithinRadius") or value(constraints,"UseWithinRadius")
        local angle = value(gameData,"UseWithinAngle") or value(constraints,"UseWithinAngle")
        if inputActionMatches(inputAction) and type(radius)=="number"
            and radius >= 3.5 and type(angle)=="number" and angle >= 180 then
            return it.transform, 1, "unknown"
        end
    end
    return nil
end

local function dakar(entity,now)
    local ok,enabled = pcall(optional,entity,"isEnabled")
    if ok and enabled==false then unavailable(entity,now) return end
    local data = DakarInteractionEntityData and entity.data
    if data and data:Is("DakarInteractionEntityData") then
        local info = DakarInteractionEntityData(data)
        if value(info,"Enabled")==false or value(info,"IsAvailable")==false then unavailable(entity,now) return end
        for _,entry in ipairs(knownInteractions) do
            if data==entry then return entity.transform,3,"container" end
        end
        if special(info.InteractionStringId) then return entity.transform,3,"container" end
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

-- LootPoint entities are the interaction anchor for stock crates whose
-- visible prompt has an empty SID. Keep them separate from loose items so a
-- consumed point can be invalidated without retaining its old location.
local function lootPoint(entity,now)
    if value(entity,"isEnabled") == false then
        markUnavailable(entity,now)
        return
    end
    local raw = value(entity,"data")
    if raw and LootPointEntityData and raw:Is("LootPointEntityData") then
        return value(entity,"transform"),1,"container"
    end
end

local function interactionMetadata(entity,at,kind)
    local data = entity.data
    if data and DakarInteractionEntityData and data:Is("DakarInteractionEntityData") then
        data = DakarInteractionEntityData(data)
    elseif data and GameInteractionEntityData and data:Is("GameInteractionEntityData") then
        data = GameInteractionEntityData(data)
    elseif data and LootPointEntityData and data:Is("LootPointEntityData") then
        data = LootPointEntityData(data)
    end
    local wrapper = value(entity,"interactionData")
    local metadata = {aimAt=at}
    local constraints = value(data,"InteractionUsageConstraints")
    local hold = value(data,"HoldInteractionTime") or value(data,"HoldToInteractTime")
        or value(data,"CompletionTime")
    metadata.distanceToInteract = value(constraints,"UseWithinRadius") or value(data,"UseWithin")
        or value(data,"UseWithinRadius")
        or value(entity,"useRadius") or value(wrapper,"DistanceToInteract")
    metadata.maxLookAtAngle = value(constraints,"UseWithinAngle") or value(data,"UseMaxFacingAngle")
        or value(data,"UseWithinAngle")
        or value(wrapper,"MaxLookAtAngle")
    local localPoint = value(data,"UsePointLocal") or value(wrapper,"UsePointLocal")
    if not localPoint then
        local localTransform = value(data,"Transform") or value(wrapper,"Transform")
        localPoint = localTransform and value(localTransform,"trans")
    end
    if localPoint and type(localPoint.x)=="number" and type(localPoint.y)=="number" and type(localPoint.z)=="number"
        and entity.transform and entity.transform.right and entity.transform.up and entity.transform.forward then
        metadata.aimAt = at + entity.transform.right*localPoint.x
            + entity.transform.up*localPoint.y + entity.transform.forward*localPoint.z
    end
    if kind~="container" then metadata.aimAt = at+vector.create(0,0.15,0) end
    return hold,metadata
end

local function item(entity)
    return entity.transform, 1
end

function Resources.Reset()
    cells, ring, identityMap, writeAt = {}, {}, {}, 0
    knownInteractions,nextBlueprintRead = {},0
    metrics = {details=0,unknown=0,attempts=0,confirmed=0,doors=0,heal=0,plate=0,recover=0,
        gunReads=0,ammoReads=0,suppressed=0,hints=0,unplaced=0,gunTries=0,ammoTries=0,
        containerTries=0,containerGains=0,presses=0,retries=0,timeouts=0,gunGains=0,ammoGains=0,blocked=0,unavailable=0,
        selected=0,aimChecks=0,aimPasses=0,inputReady=0,interactionEntities=0,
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
        -- LootPoint is a secondary crate anchor. Defer its first sweep so the
        -- primary capture, interaction and loose-loot iterators get a full
        -- early pass during deployment.
        {kind="ServerLootPoint", read=lootPoint, at=30},
    }
    for _,scan in ipairs(scans) do scan.pass,scan.completed = 1,0 end
end

local function readBlueprints(now)
    if now<nextBlueprintRead or not ResourceManager then return end
    nextBlueprintRead = now+30
    local entries = {}
    -- These stock prefab interactions have an empty prompt SID. Identify
    -- their actual data objects instead of guessing from visible text.
    for _,name in ipairs({"Dakar/Gameplay/Prefabs/Objectives/Dakar_Objective_SecureCrate",
        "Dakar/Gameplay/Prefabs/Objectives/Dakar_Objective_Strongbox"}) do
        local ok,raw = pcall(function() return ResourceManager:SearchForDataContainer(name) end)
        if ok and raw then
            if SpatialPrefabBlueprint then
                local castOk,cast = pcall(SpatialPrefabBlueprint,raw)
                if castOk then raw=cast end
            end
            local objects = value(raw,"Objects")
            if type(objects)=="table" then
                for i=1,math.min(#objects,256) do
                    local data = objects[i]
                    local typeOk,isInteraction = pcall(function() return data and data:Is("DakarInteractionEntityData") end)
                    if typeOk and isInteraction then table.insert(entries,data) end
                end
            end
        end
    end
    if #entries>0 then knownInteractions=entries end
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
            hold,lootMetadata = interactionMetadata(entity,at,kind)
            metrics.hints += 1
        else
            local ok,value,duration,suppress,metadata = pcall(readLoot,entity)
            if ok and suppress then
                metrics.suppressed += 1
                return false
            end
            kind,hold = ok and value or "unknown",duration
            if ok then lootMetadata=metadata end
            if scan.kind == "ServerArmorVestLootItemEntity" then kind="vest" end
        end
        if kind ~= "melee" and kind ~= "group" then
            detail(at,kind,scan,now,hold,lootMetadata,value(entity,"uniqueId"))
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
    elseif rank==3 and hint=="container" then
        local hold,metadata = interactionMetadata(entity,at,hint)
        detail(at,"container",scan,now,hold,metadata,value(entity,"uniqueId"))
    end
    -- Coalesce dense collections of pickups. A special site can displace
    -- ordinary loot even if all slots are occupied.
    local key = math.floor(at.x/60)*2048 + math.floor(at.z/60)
    if scan.read==interaction and hint=="unknown" then
        metrics.interactionEntities += 1
    end
    if scan.read==capture then
        key = "capture/"..tostring(value(entity,"uniqueId") or key)
    end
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
        if scan.read==capture then
            local point = CapturePointEntity(entity)
            before.capture = true
            before.captureId = point and point.uniqueId or before.captureId
            before.controlled = point and point.isControlled == true or false
            before.contested = point and point.isContested == true or false
            before.captureEnabled = point and point.isCaptureEnabled == true or false
            before.enabled = point and point.isEnabled == true or false
            before.locked = point and point.isLocked == true or false
            before.ownerTeam = point and point.team or 0
            before.radius = point and point.radius or 8
            before.inside = {}
            for _,player in ipairs(point and point.playersInside or {}) do before.inside[player.id] = true end
            before.captureProgress = point and captureProgress(point) or before.captureProgress
        end
        return
    end
    local site = {key=key, at=at, rank=rank, expires=now + (rank == 3 and 18 or 45)}
    if scan.read==capture then
        local point = CapturePointEntity(entity)
        site.capture = true
        site.captureId = point and point.uniqueId
        site.controlled = point and point.isControlled == true or false
        site.contested = point and point.isContested == true or false
        site.captureEnabled = point and point.isCaptureEnabled
        site.enabled = point and point.isEnabled == true or false
        site.locked = point and point.isLocked == true or false
        site.ownerTeam = point and point.team or 0
        site.radius = point and point.radius or 8
        site.inside = {}
        for _,player in ipairs(point and point.playersInside or {}) do site.inside[player.id] = true end
        site.captureProgress = point and captureProgress(point)
    end
    sites[key] = site
end

local function scanBatch(scan, now)
    local it = scan.iterator or EntityManager:GetIterator(scan.kind)
    scan.iterator = it
    for _=1,12 do
        local entity = it and it:Next()
        if not entity then
            for _,record in pairs(ring) do
                if record.scan==scan and record.seen<scan.pass then
                    record.disabledAt = record.disabledAt or now
                    record.owner,record.reserved = nil,nil
                    metrics.unavailable = (metrics.unavailable or 0) + 1
                end
            end
            scan.density,scan.densityCount = nil,0
            scan.completed,scan.pass = scan.pass,scan.pass+1
            scan.iterator, scan.at = nil, now+5
            break
        end
        if entity.isValid ~= false and entityEnabled(entity) then
            local tf, rank, hint = scan.read(entity,now)
            if rank then
                local accepted = record(tf, rank, now, scan, entity, hint)
                if accepted == false then markUnavailable(entity,now) end
            elseif scan.read == item then
                -- The runtime can keep an emptied LootItemEntity in the
                -- iterator for several frames. Remove its old destination
                -- immediately instead of waiting for the next full pass.
                markUnavailable(entity,now)
            end
        elseif entity.isValid ~= false then
            markUnavailable(entity,now)
        end
    end
end

function Resources.Update(now, pressure)
    if not EntityManager or now < nextRead then return end
    nextRead = now + 0.08*(1 + pressure)
    readBlueprints(now)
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
        if site.expires > now and (not site.capture or (site.enabled and not site.locked)) then
            active += 1
            if site.rank == 3 then specialCount += 1 end
        end
    end
    return active, specialCount, errors
end

function Resources.Valid(site, now)
    return sites[site.key] == site and site.expires > now
end

function Resources.CaptureComplete(site, team)
    return site and site.capture and site.controlled
        and (team == nil or site.ownerTeam == nil or site.ownerTeam == 0 or site.ownerTeam == team)
end

function Resources.CaptureInside(site,feet,id)
    if not site or not site.capture then return false end
    if site.inside and site.inside[id] then return true end
    local radius = type(site.radius)=="number" and math.max(0.5,site.radius-1) or 7
    return (feet.x-site.at.x)^2+(feet.z-site.at.z)^2<radius^2 and math.abs(feet.y-site.at.y)<2.5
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
        if site.expires <= now or (recent[site.key] or 0) > now or (d < 14^2 and not site.capture)
            or (site.capture and (site.controlled or not site.enabled or site.locked or site.captureEnabled == false))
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
