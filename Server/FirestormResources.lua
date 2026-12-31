-- Shared Firestorm index. Navigate to positions. Recheck a valid engine
-- handle for a claimed item, since a dropped weapon can move or disappear.
local Resources = {}
local sites, scans, cursor, nextRead, count, errors
local cells, ring, writeAt, metrics, identityMap
local knownInteractions, nextBlueprintRead, pointWriteAt, lootScan, burstUntil, nextBurst
local CELL, MAX_DETAILS = 32, 4096
local MAX_POINTS = 768 -- keep the many static LootPoints from evicting live drops
local MAX_SITES = 192
local needs, generalLimit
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
    if data==nil then return nil end
    local ok,result = pcall(optional,data,key)
    if ok then return result end
    return nil
end

local function cellKey(x,z)
    return x*4096+z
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

local positiveFlags = {"isEnabled","enabled","isAvailable","available","allowPickup","AllowPickup","canPickup","CanPickup"}
local negativeFlags = {"isPickedUp","pickedUp","isConsumed","consumed","isDisabled","disabled","isEmpty","empty","hasContent"}
local consumedFlags = {"isPickedUp","pickedUp","isConsumed","consumed"}
local function entityEnabled(entity)
    for _,key in ipairs(positiveFlags) do
        local present = value(entity,key)
        if present == false or present == 0 then return false end
    end
    -- Many stock guns are deliberately empty on pickup. A lack of rounds
    -- does not invalidate the weapon itself.
    for _,key in ipairs(negativeFlags) do
        local present = value(entity,key)
        if key=="hasContent" and (present == false or present == 0) then return false end
        if key~="hasContent" and (present == true or present == 1) then return false end
    end
    return true
end

-- Verify the actual pickup independently of the index. A timeout, an
-- eviction, a reservation or a different scan pass cannot certify removal.
function Resources.GroundState(attempt)
    local source = attempt.source
    if not source or not attempt.identity then return nil end
    local valid = value(source,"isValid")
    if valid==false then return "gone" end
    if valid~=true or tostring(value(source,"uniqueId"))~=attempt.identity then return nil end
    -- A disabled prompt may only be locked for the duration of a use.
    -- Only an explicit consumption flag or a dead reference proves removal.
    for _,key in ipairs(consumedFlags) do
        local flag = value(source,key)
        if flag==true or flag==1 then return "gone" end
    end
    return entityEnabled(source) and "present" or nil
end

local function nativeState(source)
    return PlayerManager:ReadFirestormLoot(source)
end

-- A live entity can outlast its payload. Keep this diagnostic independent
-- from the stricter identity/removal proof in GroundState.
function Resources.PayloadState(proof)
    if metrics.readMissing or Resources.GroundState(proof)~="present" then return end
    local ok,status=pcall(nativeState,proof.source)
    if ok then return status end
end

-- Only check selected targets, never every entity in the map scan. A disabled
-- model or an empty weapon entry rules out another use, but neither proves
-- that this bot received the item.
local function usable(item,source)
    if not item.loose or metrics.readMissing then return true end
    local ok,status=pcall(nativeState,source)
    if not ok or type(status)~="number" or status==-1 then
        if status==-1 then metrics.mismatch+=1 end
        metrics.readMissing=true
        return true
    end
    metrics.inspected+=1
    if status==-8 then metrics.spent+=1 end
    return status~=-4 and status~=-7 and status~=-8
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

-- Some prefabs expose neither a SID nor the same object wrapper as the
-- blueprint iterator. Limit recognition to the two stock crate profiles.
local function stockCrate(data)
    local constraints=interactionConstraints(data)
    if not constraints or value(data,"DisableOnInteraction")~=true then return false end
    local facing=value(constraints,"FacingInteractorAngle")
    return inputActionMatches(value(constraints,"InputAction"))
        and value(constraints,"UseWithinRadius")==2 and value(constraints,"UseWithinAngle")==75
        and (facing==30 or facing==60)
end

local function readLoot(entity)
    local raw = entity.data
    if not raw then return "unknown" end
    local data = LootItemEntityData and LootItemEntityData(raw) or raw
    local metadata = {}
    local typedOk,typedValue = pcall(function() return raw:Is("LootItemEntityData") end)
    local typedLoot = typedOk and typedValue == true
    local hasDuration,hold = pcall(optional,data,"OverrideInteractionDuration")
    if not hasDuration or type(hold)~="number" or hold<=0 then hold=nil end
    local radius = value(data,"InteractionRadius")
    if type(radius)=="number" and radius>0 then metadata.distanceToInteract=radius end
    metadata.automatic = value(data,"HasAutomaticAmmoPickup") == true
    local ok,skip = pcall(optional,data,"SuppressPickupOnInteract")
    if ok and (skip==true or skip==1) then return nil,nil,true end
    local visual = value(data,"VisualUnlockAsset")
    if visual~=nil then
        metadata.visualAsset=visual
        local isUnlockOk,isUnlock=pcall(function() return visual:Is("SoldierWeaponUnlockAsset") end)
        if isUnlockOk and isUnlock and SoldierWeaponUnlockAsset then
            local castOk,weapon=pcall(SoldierWeaponUnlockAsset,visual)
            if castOk then metadata.weaponAsset=weapon end
        end
    end
    metadata.weaponClassForAmmo = value(data,"WeaponClassForAmmo")
    metadata.ammoType = value(data,"AmmoType")
    local amount = value(data,"AmmoPickupAmount")
    if type(amount)=="number" then metadata.ammoAmount=amount end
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
        if fieldOk and type(fieldValue)=="number" and fieldValue>0 then
            if field[1]=="distanceToInteract" and metadata.distanceToInteract then
                fieldValue=math.min(fieldValue,metadata.distanceToInteract)
            end
            metadata[field[1]]=fieldValue
        end
    end
    local constraints = interactionConstraints(interaction) or interactionConstraints(baseInteraction)
        or interactionConstraints(data) or interactionConstraints(raw)
    if constraints then
        metadata.inputAction = value(constraints,"InputAction")
        local useRadius = value(constraints,"UseWithinRadius")
        if type(useRadius)=="number" and useRadius>0 then
            metadata.distanceToInteract = math.min(metadata.distanceToInteract or useRadius,useRadius)
        end
        metadata.maxLookAtAngle = metadata.maxLookAtAngle
            or value(constraints,"UseWithinAngle")
    end
    if metadata.inputAction == nil then
        metadata.inputAction = FIRESTORM_LOOT_INPUT_ACTION
    end
    -- Only UsePointLocal is a local offset. The entity transform already
    -- includes placement of its prefab in the world.
    local point = value(interaction,"UsePointLocal") or value(baseInteraction,"UsePointLocal")
        or value(data,"UsePointLocal")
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
    local lootType = value(data,"LootType")
    local kind = type(lootType)=="number" and types[lootType] or nil
    if not kind then
        local symbol = string.lower(tostring(lootType or "")):match("lootpickuptype[_%.]([%a_]+)")
        if symbol then symbol = symbol:gsub("[^a-z]", "") end
        if symbol == "armorvest" then kind = "vest"
        elseif symbol=="armorplate" or symbol=="armourplate" then kind="armor"
        elseif symbol=="healingitem" or symbol=="medical" then kind="health" end
        for _,name in pairs(types) do if name==symbol then kind=name end end
    end
    if not kind then
        local name = string.lower(tostring(value(data,"LootGroupNameSid") or ""))
        if name:find("armorvest",1,true) then kind = "vest" end
        for _,v in pairs(types) do
            if not kind and v~="group" and name:find(v,1,true) then kind=v end
        end
    end
    if typedLoot and not metadata.distanceToInteract then
        metadata.distanceToInteract = (kind=="ammo" or kind=="backpack") and 2.5 or 4
    end
    if kind=="weapon" or kind=="sidearm" then
        -- Stock pickups can have no VisualUnlockAsset. Only inspect the
        -- unlock actually referenced by the pickup, never grant it here.
        local entry = value(value(data,"Weapons"),1)
        local unlock = value(entry,"UnlockWeaponAndSlot")
        local weapon = value(unlock,"Weapon")
        if weapon and SoldierWeaponUnlockAsset then
            local castOk,asset=pcall(SoldierWeaponUnlockAsset,weapon)
            if castOk and asset then metadata.weaponAsset=asset end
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
local function detail(at, kind, scan, now, hold, metadata, entity)
    local identity = value(entity,"uniqueId")
    local cell = cellKey(math.floor(at.x/CELL),math.floor(at.z/CELL))
    local id = identity ~= nil and string.format("%s/%s",kind,tostring(identity))
        or string.format("%s/%d/%d/%d",kind,math.floor(at.x*2),math.floor(at.y*2),math.floor(at.z*2))
    local bucket = cells[cell]
    local item = bucket and bucket[id]
    local previous = identity and identityMap[tostring(identity)]
    if previous and previous.cell~=cell and previous.kind==kind then
        previous.disabledAt,previous.expires,previous.owner,previous.reserved,previous.source = now,now,nil,nil,nil
    end
    if not item then
        local slot
        if scan.kind=="ServerLootPoint" then
            pointWriteAt = pointWriteAt%MAX_POINTS+1
            slot = MAX_DETAILS-MAX_POINTS+pointWriteAt
        else
            writeAt = writeAt%(MAX_DETAILS-MAX_POINTS)+1
            slot = writeAt
        end
        local old = ring[slot]
        if old then
            if old.identity and identityMap[old.identity]==old then identityMap[old.identity]=nil end
            local row = cells[old.cell]
            row[old.id] = nil
            if not next(row) then cells[old.cell] = nil end
            old.expires = 0
            old.owner,old.source = nil,nil
        end
        item = {id=id,cell=cell,kind=kind,at=at,scan=scan,born=now,
            identity=identity ~= nil and tostring(identity) or nil}
        ring[slot] = item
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
    if item.consumed then
        -- A later spawn may reuse a quantized position without a unique ID.
        -- Require a complete pass with no item there before reusing it.
        if item.identity or scan.completed<=item.seen then
            item.seen = scan.pass
            return item
        end
        item.consumed,item.blocked,item.born = nil,nil,now
    end
    item.disabledAt = nil
    item.at,item.scan,item.seen,item.expires = at,scan,scan.pass,now+45
    item.source = identity and value(entity,"isValid")==true and entity or nil
    if item.identity then identityMap[item.identity]=item end
    item.loose = scan.kind=="ServerLootItemEntity" or scan.kind=="ServerArmorVestLootItemEntity"
    item.hold = type(hold)=="number" and hold>0 and math.min(hold,30) or nil
    if metadata then
        item.aimAt=metadata.aimAt
        item.front=metadata.front
        item.automatic=metadata.automatic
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
    return item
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

-- Poll on approach, then revalidate once immediately before a button press.
-- A fresh scan will re-index a drop which rolled into a different cell.
function Resources.Refresh(item,now,beforeUse)
    if not Resources.Available(item,now) then return false end
    local source = item.source
    if not source or (not beforeUse and now < (item.checkAt or 0)) then return true end
    item.checkAt = now+0.2
    if value(source,"isValid")==true and tostring(value(source,"uniqueId"))==item.identity
        and entityEnabled(source) and usable(item,source) then
        local tf = value(source,"transform")
        local p = tf and tf.trans
        if p and vector.magnitude(p-item.at)<=6
            and cellKey(math.floor(p.x/CELL),math.floor(p.z/CELL))==item.cell then
            if item.aimAt then item.aimAt += p-item.at end
            item.at = p
            return true
        end
    end
    item.disabledAt,item.expires,item.owner,item.reserved,item.source = now,now,nil,nil,nil
    item.blocked = math.max(item.blocked or 0,now+2)
    metrics.unavailable += 1
    return false
end

-- BFV shares some weapon classes across different ammo pools. Prefer the
-- actual shared pool, then the class. Missing data never excludes a stack.
function Resources.AmmoFit(inv,item)
    if not inv or not item or item.kind~="ammo" then return 0 end
    local best=0
    for slot=0,1 do
        local kind=inv.ammoPools and inv.ammoPools[slot]
        local class=inv.classes and inv.classes[slot]
        if kind~=nil and type(kind)==type(item.ammoType) then
            if kind==item.ammoType then return 2 end
            if best==0 then best=-2 end
        elseif class~=nil and type(class)==type(item.weaponClassForAmmo) then
            best=math.max(best==0 and -1 or best,class==item.weaponClassForAmmo and 1 or -1)
        end
    end
    return best
end

function Resources.Nearby(s, feet, now, scoreItem, allowed, water, box)
    local cx,cz = math.floor(feet.x/CELL),math.floor(feet.z/CELL)
    local best,score
    for x=cx-1,cx+1 do
        for z=cz-1,cz+1 do
            local row = cells[cellKey(x,z)]
            if not row then continue end
            for _,item in pairs(row) do
                if not Resources.Available(item,now)
                    or (item.reserved and item.reserved > now and item.owner ~= s) then continue end
                if box and (not item.loose or item.born<=box.started or vector.magnitude(item.at-box.at)>8
                    or math.abs(item.at.y-box.at.y)>2) then continue end
                local delta = (item.aimAt or item.at)-feet
                local d = delta.x^2+delta.z^2+delta.y^2*3
                if d > CELL^2 or math.abs(delta.y)>7 then continue end
                local cost = scoreItem(s,item.kind,now,item,box,feet)
                if cost then
                    if item.kind=="ammo" then cost-=Resources.AmmoFit(s.inv,item)*1100 end
                    if item.scan.kind=="ServerLootPoint" then cost+=1100 end
                end
                if cost and (not score or d+cost < score) and allowed(feet,item.at,now)
                    and not isDeep(item,now,water) and Resources.Refresh(item,now) then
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
    item.consumed,item.disabledAt,item.expires = true,now,now
    item.owner,item.reserved,item.source = nil,nil,nil
    radius = radius or 1.5
    local cx,cz = math.floor(item.at.x/CELL),math.floor(item.at.z/CELL)
    for x=cx-1,cx+1 do
        for z=cz-1,cz+1 do
            for _,other in pairs(cells[cellKey(x,z)] or {}) do
                -- A crate commonly drops several weapons together. Do not
                -- discard independent pickups just because they are close.
                local sameEntity = item.identity and other.identity==item.identity
                local prompt = not other.loose and (other.kind==item.kind or other.kind=="unknown")
                local delta = other.at-item.at
                if (sameEntity or prompt) and vector.magnitude(delta)<=radius then
                    other.owner,other.reserved = nil,nil
                    if sameEntity then
                        other.consumed,other.disabledAt,other.expires,other.source = true,now,now,nil
                    else
                        other.blocked = math.max(other.blocked or 0,now+15)
                    end
                end
            end
        end
    end
end

function Resources.FreshDrop(item,started,now)
    local at=item.aimAt or item.at
    local cx,cz = math.floor(at.x/CELL),math.floor(at.z/CELL)
    for x=cx-1,cx+1 do
        for z=cz-1,cz+1 do
            for _,other in pairs(cells[cellKey(x,z)] or {}) do
                if other.loose and other.born>started and Resources.Available(other,now)
                    and math.abs(other.at.y-at.y)<=2 and vector.magnitude(other.at-at)<=8 then return true end
            end
        end
    end
    return false
end

function Resources.ContainerOpened(item,started,now,fresh)
    -- A reservation, cooldown, expired TTL or a finished hold is insufficient.
    -- Also check a released prompt while the iterator catches up.
    local disabled=item.disabledAt and item.disabledAt>=started
    local source=item.source
    if not disabled and source and tostring(value(source,"uniqueId"))==item.identity then
        disabled=value(source,"isValid")==false or not entityEnabled(source)
    end
    return disabled and (fresh or Resources.FreshDrop(item,started,now))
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
        if special(gameData.FriendlyTextSid) or special(gameData.EnemyTextSid) or stockCrate(gameData) then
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
        if special(info.InteractionStringId) or stockCrate(info) then return entity.transform,3,"container" end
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

local function positive(...)
    for i=1,select("#",...) do
        local n=select(i,...)
        if type(n)=="number" and n>0 then return n end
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
    local constraints = interactionConstraints(data) or interactionConstraints(wrapper)
    local hold = positive(value(data,"HoldInteractionTime"),value(data,"HoldToInteractTime"),
        value(data,"CompletionTime"),value(data,"InteractionDuration"),value(wrapper,"InteractionDuration"))
    metadata.distanceToInteract = positive(value(constraints,"UseWithinRadius"),value(data,"UseWithin"),
        value(data,"UseWithinRadius"),value(entity,"useRadius"),value(wrapper,"DistanceToInteract"))
    metadata.maxLookAtAngle = positive(value(constraints,"UseWithinAngle"),value(data,"UseMaxFacingAngle"),
        value(data,"UseWithinAngle"),value(wrapper,"MaxLookAtAngle"))
    local facing=value(constraints,"FacingInteractorAngle")
    if kind=="container" and type(facing)=="number" and facing>0 and facing<90 then
        local forward=entity.transform and entity.transform.forward
        if forward then metadata.front=vector.create(-forward.x,0,-forward.z) end
    end
    local localPoint = value(data,"UsePointLocal") or value(wrapper,"UsePointLocal")
    if localPoint and type(localPoint.x)=="number" and type(localPoint.y)=="number" and type(localPoint.z)=="number"
        and entity.transform and entity.transform.right and entity.transform.up and entity.transform.forward then
        metadata.aimAt = at + entity.transform.right*localPoint.x
            + entity.transform.up*localPoint.y + entity.transform.forward*localPoint.z
    end
    return hold,metadata
end

local function item(entity)
    return entity.transform, 1
end

function Resources.Reset()
    cells, ring, identityMap, writeAt = {}, {}, {}, 0
    pointWriteAt,burstUntil,nextBurst = 0,0,0
    knownInteractions,nextBlueprintRead = {},0
    metrics = {details=0,unknown=0,attempts=0,confirmed=0,doors=0,heal=0,plate=0,recover=0,
        boxAnchors=0,boxPrompts=0,boxRetries=0,boxInterrupted=0,boxNoDrop=0,sideSteps=0,
        ammoMatched=0,ammoUnknown=0,ammoOther=0,ammoNoChange=0,gunRetry=0,gunRetryGains=0,
        gunLiveAfterGain=0,gunSpentAfterGain=0,gunUnknownAfterGain=0,
        secondTries=0,secondSubmitted=0,secondGains=0,secondSwaps=0,secondSelect=0,
        gear={},
        gunReads=0,ammoReads=0,suppressed=0,hints=0,unplaced=0,gunTries=0,ammoTries=0,
        containerTries=0,containerGains=0,presses=0,retries=0,timeouts=0,gunGains=0,ammoGains=0,blocked=0,unavailable=0,
        selected=0,aimChecks=0,aimPasses=0,inputReady=0,interactionEntities=0,
        handoffs=0,looseBlocked=0,loosePresses=0,levelChecks=0,levelSeen=0,slotChanges=0,autoGains=0,
        looseChecks=0,looseSeen=0,gunNoList=0,gunNoSlots=0,gunNoChange=0,lootErrors=0,
        gunPaired=0,gunUnverified=0,gunStillThere=0,gunMissing=0,gunUntracked=0,gunHandOnly=0,taps=0,
        aimRead=0,aimInCone=0,aimCentered=0,crouchUses=0,aimNoHand=0,aimUnavailable=0,
        gunLoose=0,gunBlank=0,gunMelee=0,settleResets=0,movedBeforeUse=0,
        inspected=0,spent=0,submitted=0,gunSubmitted=0,nativeSkipped=0,legacy=0,
        lostAim=0,notOnFoot=0,inventoryChanged=0,lostItem=0,shifted=0,blockedAgain=0,
        mismatch=0,phaseDenied=0,actorDenied=0,itemGone=0,tooFar=0,occluded=0,unsupportedLoot=0,
        nativeErrors=0,aimError=0,aimMissing=0,aimInvalid=0,crouchRequested=0,crouchMiss=0,
        visualAssets=0,weaponAssets=0,ammoClasses=0,ammoTypes=0,interactionDistances=0,
        interactionAngles=0,interactionDurations=0}
    for _,kind in ipairs({"health","armor","vest","backpack","gadget","throwable"}) do
        metrics.gear[kind]={tries=0,submitted=0,gains=0,gone=0,unreadable=0}
    end
    sites, cursor, nextRead, count, errors = {}, 0, 0, 0, 0
    needs={gun={limit=32,keys={},cursor=0},ammo={limit=16,keys={},cursor=0}}
    generalLimit=MAX_SITES-needs.gun.limit-needs.ammo.limit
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
    lootScan = scans[5]
end

-- Share the existing twelve-entity budget across all opened crates. Do not
-- rewind a running iterator or displace every other resource type.
function Resources.ExpectDrops(now)
    burstUntil = now+3
    if not lootScan.iterator and lootScan.at<=now+5 then
        lootScan.at = math.min(lootScan.at,now+0.25)
    end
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

-- Keep precise gun and ammo destinations even if 192 special sites have
-- already been seen. Each type uses a bounded ring of coarse map cells.
local function reserveSite(pool,key,now)
    if #pool.keys<pool.limit then
        table.insert(pool.keys,key)
        return true
    end
    for _=1,pool.limit do
        pool.cursor=pool.cursor%pool.limit+1
        local old=sites[pool.keys[pool.cursor]]
        if not old or not Resources.Valid(old,now) or (old.claimUntil or 0)<=now then
            sites[pool.keys[pool.cursor]]=nil
            pool.keys[pool.cursor]=key
            return true
        end
    end
    return false
end

local function record(tf, rank, now, scan, entity, hint)
    local anchor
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
            local ok,lootKind,duration,suppress,metadata = pcall(readLoot,entity)
            if not ok then metrics.lootErrors += 1 end
            if ok and suppress then
                metrics.suppressed += 1
                return false
            end
            kind,hold = ok and lootKind or "unknown",duration
            if ok then lootMetadata=metadata end
            if scan.kind == "ServerArmorVestLootItemEntity" then kind="vest" end
        end
        if kind ~= "melee" and kind ~= "group" then
            anchor = detail(at,kind,scan,now,hold,lootMetadata,entity)
            if not Resources.Available(anchor,now) then return end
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
        anchor = detail(at,"container",scan,now,hold,metadata,entity)
        if not Resources.Available(anchor,now) then return end
    end
    -- A gun, ammunition and a crate can share the same 60 m cell.
    local key = math.floor(at.x/60)*2048 + math.floor(at.z/60)
    local need
    if anchor and anchor.loose then
        if anchor.kind=="weapon" or anchor.kind=="sidearm" then need="gun"
        elseif anchor.kind=="ammo" then need="ammo" end
        if need then key=need.."/"..key end
    end
    if scan.read==interaction and hint=="unknown" then
        metrics.interactionEntities += 1
    end
    if scan.read==capture then
        key = "capture/"..tostring(value(entity,"uniqueId") or key)
    end
    local before = sites[key]
    if need and before and before.anchor~=anchor and (before.claimUntil or 0)>now
        and Resources.Valid(before,now) then return end
    if before and Resources.Valid(before,now) and before.rank > rank then return end
    if need and not before then
        if not reserveSite(needs[need],key,now) then return end
    elseif not before and count >= generalLimit then
        local victim, oldest
        for k, site in pairs(sites) do
            if not site.need and (not Resources.Valid(site,now) or site.rank < rank)
                and (not oldest or site.expires < oldest) then
                victim, oldest = k, site.expires
            end
        end
        if not victim then return end
        sites[victim], count = nil, count-1
    end
    if not before and not need then count += 1 end
    if before and before.rank == rank and before.expires > now then
        if (before.at.x-at.x)^2+(before.at.y-at.y)^2+(before.at.z-at.z)^2>1 then
            before.waterAt,before.deep = nil,nil
        end
        before.at,before.anchor = at,anchor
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
    local site = {key=key, at=at, anchor=anchor, rank=rank,need=need, expires=now + (rank == 3 and 18 or 45)}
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
                if record.scan==scan and record.seen<scan.pass and not record.disabledAt then
                    record.disabledAt = now
                    record.owner,record.reserved,record.source = nil,nil,nil
                    metrics.unavailable = (metrics.unavailable or 0) + 1
                end
            end
            scan.density,scan.densityCount = nil,0
            scan.completed,scan.pass = scan.pass,scan.pass+1
            scan.iterator, scan.at = nil, now+((scan==lootScan and now<burstUntil) and 0.6 or 5)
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
        else
            markUnavailable(entity,now)
        end
    end
end

function Resources.Update(now, pressure)
    if not EntityManager or now < nextRead then return end
    nextRead = now + 0.08*(1 + pressure)
    readBlueprints(now)
    for _=1,#scans do
        local scan
        if now<burstUntil and now>=nextBurst and now>=lootScan.at and pressure<0.75 then
            scan,nextBurst = lootScan,now+0.2*(1+pressure)
        else
            cursor = cursor%#scans+1
            scan = scans[cursor]
        end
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
    local active, specialCount, guns, ammo = 0, 0, 0, 0
    for _, site in pairs(sites) do
        if Resources.Valid(site,now) and (not site.capture or (site.enabled and not site.locked)) then
            active += 1
            if site.rank == 3 then specialCount += 1 end
            if site.need=="gun" then guns+=1 elseif site.need=="ammo" then ammo+=1 end
        end
    end
    return active, specialCount, errors, guns, ammo
end

function Resources.Valid(site, now)
    return sites[site.key] == site and site.expires > now
        and (not site.anchor or Resources.Available(site.anchor,now))
end

function Resources.Follow(site,now)
    if not Resources.Valid(site,now) then return false end
    if not site.anchor then return true end
    if not Resources.Refresh(site.anchor,now) then return false end
    site.at = site.anchor.at
    return true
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

function Resources.Need(s)
    if not s.inv or s.armed then return nil end
    return s.inv.firearms>0 and "ammo" or "gun"
end

function Resources.WantsSite(s,site)
    if not s.inv or not site.need or Resources.Need(s)==site.need then return true end
    return site.need=="gun" and s.armed and s.inv.freeGun~=nil
        and (not s.firstGunId or s.firstGunId~=site.anchor.identity)
end

function Resources.Priority(s,site)
    if site.need and Resources.Need(s)==site.need then return 4 end
    return site.rank
end

function Resources.Pick(s, feet, now, allowed, water)
    local best, score
    local plan = s.plan
    local recent = plan.recent or {}
    plan.recent = recent
    for _, site in pairs(sites) do
        local d = distance2(feet,site.at)
        if not Resources.Valid(site,now) or (recent[site.key] or 0) > now or (d < 14^2 and not site.capture)
            or (site.need and s.inv and (not Resources.WantsSite(s,site)
                or (site.anchor.reserved and site.anchor.reserved>now and site.anchor.owner~=s)))
            or (site.capture and (site.controlled or not site.enabled or site.locked or site.captureEnabled == false))
            or d > (site.rank == 3 and 650^2 or 350^2) or not allowed(feet,site.at,now)
            or isDeep(site,now,water) then continue end
        -- Prefer special sites, then share a squad destination. Spread other
        -- squads across resources when there is more than one nearby.
        local cost = d - Resources.Priority(s,site)*1000000
        if site.need=="ammo" then cost-=Resources.AmmoFit(s.inv,site.anchor)*130000 end
        if site.claimUntil and site.claimUntil > now then
            if site.need then cost += 160000
            else cost += site.owner == plan and -450000 or 160000 end
        end
        if not score or cost < score then best, score = site, cost end
    end
    if best and (not s.site or Resources.Priority(s,best)>Resources.Priority(s,s.site)) then
        best.owner, best.claimUntil = plan, now+15
    end
    return best
end

return Resources
