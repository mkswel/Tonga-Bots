-- Firestorm-only ground decisions. Equipment comes from the live soldier.
-- An interaction is a request, never proof of an inventory change.
local Resources = require('FirestormResources')
local Round = require('FirestormRound')
local Doors = require('Movement/Doors')
local Steering = require('Movement/Steering')
local Water = require('Movement/Water')
local Windows = require('Movement/Windows')
local Perception = require('Combat/Perception')
local SquadLead = require('Objectives/SquadLead')
local Field = {}

local PICKUP_AIM_COS = math.cos(math.rad(1.0))

local function flat(a,b)
    return math.sqrt((a.x-b.x)^2+(a.z-b.z)^2)
end

local function rounds(w)
    if not w then return 0 end
    return math.max(0,w.primaryAmmo or 0)+math.max(0,w.secondaryAmmo or 0)
end

local function dataName(d)
    return d.Name or d.name
end

-- BFV WeaponClassEnum is exposed numerically on some hosts. Only use
-- explicit firearm categories as a fallback. Zero is the default calibre
-- on many unrelated assets. An empty magazine never makes a gun usable.
local gunClasses = {wcAssault=true,wcShotgun=true,wcSmg=true,wcLmg=true,wcSniper=true}
local function classKind(d)
    local class = d.WeaponClass
    if type(class)=="number" then
        if class==39 then return "blank" end
        if class>=16 and class<=20 then return "gun" end
    else
        local symbol = tostring(class):match("(wc%w+)$")
        if symbol=="wcUnarmed" then return "blank" end
        if gunClasses[symbol] then return "gun" end
    end
end

local function projectile(d)
    local firing = d.WeaponFiring
    local primary = firing and firing.PrimaryFire
    local shot = primary and primary.Shot
    return shot and shot.ProjectileData
end

local function isType(d,name)
    return d:Is(name)
end

local function matches(d,name)
    local ok,found = pcall(isType,d,name)
    return ok and found
end

local function weaponName(w)
    local d = w.data
    if d and matches(d,"ArmorPlateData") then return "ArmorPlate" end
    if d and matches(d,"HealingItemData") then return "HealingItem" end
    if d and SoldierWeaponData and matches(d,"SoldierWeaponData") then
        d = SoldierWeaponData(d)
        local ok,name = pcall(dataName,d)
        if not ok then name=nil end
        if name and (name:find("NoPrimaryWeapon",1,true) or name:find("NoSecondaryWeapon",1,true)) then
            return name
        end
        local readable,shot = pcall(projectile,d)
        if readable and shot and matches(shot,"MissileEntityData") then
            return "Launcher_AntiTank"
        end
        if readable and shot and matches(shot,"BulletEntityData") then
            return name or "Firearm", true
        end
        if not readable or not shot then
            local known,kind = pcall(classKind,d)
            if known and kind=="blank" then return "BlankWeaponBlueprint" end
            if known and kind=="gun" then return name or "Firearm",true end
        end
        return name
    end
    return d and (d.Name or d.name) or w.name
end

local function ammoInfo(w)
    local d=w.data
    if not d or not SoldierWeaponData or not matches(d,"SoldierWeaponData") then return end
    d=SoldierWeaponData(d)
    local ok,class=pcall(function() return d.WeaponClass end)
    local read,pool=pcall(function() return d.SharedAmmoType end)
    return ok and class or nil,read and pool or nil
end

local function checkRemoval(s,now)
    local proof = s.gunProof
    if not proof or now<proof.nextCheck then return end
    local state = Resources.GroundState(proof)
    local m = Resources.Metrics()
    if state=="gone" then
        m.gunPaired += 1
        Resources.Disable(proof.item,now,1.75)
    elseif now>=proof.deadline or not proof.source or not proof.identity then
        m.gunUnverified += 1
        local status=Resources.PayloadState(proof)
        if status==1 then m.gunLiveAfterGain+=1
        elseif status==-8 then m.gunSpentAfterGain+=1
        else m.gunUnknownAfterGain+=1 end
    else
        proof.nextCheck=now+0.25
        return
    end
    s.gunProof=nil
end

local function finishGain(s,attempt,now,gun)
    local item=attempt.item
    if gun and not item.loose then
        -- A nearby generic prompt can disappear without consuming a gun.
        Resources.Metrics().gunUnverified+=1
    elseif gun then
        s.gunProof={item=item,source=attempt.source,identity=attempt.identity,nextCheck=now,deadline=now+2}
        checkRemoval(s,now)
    elseif Resources.GroundState(attempt)=="gone" then
        Resources.Disable(item,now,1.75)
    end
    if item.owner==s then
        -- Ammo can be taken partially or from an adjacent stack. Leave the
        -- live pickup in circulation after a brief refresh interval.
        item.owner,item.reserved=nil,nil
        -- Do not dispatch on the same gun again while its removal is
        -- unverified. This is a navigation cooldown, never a receipt.
        item.blocked=math.max(item.blocked or 0,now+(gun and attempt.submitted and 60 or 2))
    end
end

-- Sample the direction the soldier published on the previous simulation
-- step. Melee weapons do not always publish shoot space. A missing read
-- must never cancel an otherwise valid attempt.
local function readDirection(weapon,feet,eyeHeight,aim)
    local origin,dir=weapon:GetShootSpace()
    if not origin or not dir then return nil,"aimMissing" end
    if not aim or not feet then return nil,"aimInvalid" end
    local eye=feet+vector.create(0,eyeHeight,0)
    local to=aim-eye
    local length=vector.magnitude(dir)*vector.magnitude(to)
    if not (length>=0.01 and vector.magnitude(origin-eye)<=1.5) then return nil,"aimInvalid" end
    return vector.dot(dir,to)/length
end

-- Only compare directly observable numeric upgrades. Some builds expose
-- neither a backpack nor a vest level on the soldier.
local function upgradeLevel(soldier,kind)
    local key=kind=="vest" and "armorVestLevel" or "backpackLevel"
    local ok,n=pcall(function() return soldier[key] end)
    if ok and type(n)=="number" and n>=0 then return n end
end

local function inspect(bot, list, now, hand,soldier)
    local s = bot.dakar
    local inv = s.inv
    inv.nextRead = now + 0.36 + bot.player.id%7*0.025
    inv.gadget, inv.throwable, inv.plate, inv.medicine = 0,0,nil,nil
    inv.plates,inv.meds=0,0
    local firstSlot
    local firearms,mask,placeholders,unknown = 0,0,0,0
    inv.rounds,inv.guns,inv.wanted = 0,0,nil
    bot.loadoutNames = bot.loadoutNames or {}
    -- Only the first two parts of the Dakar kit carry guns.
    inv.handOnly = false
    for slot=0,11 do
        local w = list and list[slot+1]
        if w then mask += 2^slot end
        -- On a switch the held weapon may be published before the array.
        -- Only a hand explicitly assigned to a firearm slot can fill the gap.
        if slot<=1 and inv.current==slot and hand then
            if not w then
                w,inv.handOnly = hand,true
            elseif w.data~=hand.data and rounds(w)==0 then
                -- Some lists retain a blank slot while the selected weapon
                -- has already changed. Require independent firearm evidence
                -- in the hand before replacing an occupied array reading.
                if inv.handData~=hand.data then
                    local ok,_,gun=pcall(weaponName,hand)
                    inv.handData,inv.handGun=hand.data,ok and gun==true
                end
                if inv.handGun then w,inv.handOnly=hand,true end
            end
        end
        if slot==7 then continue end
        local n = rounds(w)
        if w and (inv.data[slot] ~= w.data or not inv.checked[slot]) then
            local ok,name,bullet = pcall(weaponName,w)
            inv.data[slot],inv.checked[slot] = w.data,true
            inv.bullet[slot] = ok and bullet==true
            if slot<=1 then
                local read,class,pool=pcall(ammoInfo,w)
                inv.classes[slot],inv.ammoPools[slot]=nil,nil
                if read and (n>0 or inv.bullet[slot]) then
                    inv.classes[slot],inv.ammoPools[slot]=class,pool
                end
            end
            bot.loadoutNames[slot] = ok and type(name)=="string" and name or nil
            if bot.combat.weaponInfo then bot.combat.weaponInfo[slot] = nil end
            if bot.antiTank and (slot==2 or slot==5) then bot.antiTank.missile = nil end
            if bot.grenades and (slot==5 or slot==6) then
                bot.grenades.info,bot.grenades.launcherInfo = nil,nil
            end
        elseif not w and inv.checked[slot] then
            inv.data[slot], inv.checked[slot], bot.loadoutNames[slot] = nil,nil,nil
            inv.bullet[slot] = nil
            inv.classes[slot],inv.ammoPools[slot]=nil,nil
        end
        if slot<=1 and w then
            local name = bot.loadoutNames[slot] or ""
            if name=="BlankWeaponBlueprint" or name:find("NoPrimaryWeapon",1,true) or name:find("NoSecondaryWeapon",1,true) then
                placeholders += 1
            elseif n>0 or inv.bullet[slot] then
                firearms += 1
                firstSlot=firstSlot or slot
                if n>0 then
                    -- Retain the observed gun when the last round is fired
                    -- and the host omits projectile data. Cleared on a
                    -- different asset or empty slot by the checks above.
                    if w.data then inv.bullet[slot]=true end
                    inv.rounds += n
                    inv.guns += 1
                    inv.wanted = inv.wanted or slot
                end
            else
                unknown += 1
            end
        end
        if n>0 and slot>1 then
            local name = string.lower(bot.loadoutNames[slot] or ""):gsub("[^a-z0-9]","")
            if name:find("armorplate",1,true) or name:find("armourplate",1,true) then
                inv.plate,inv.plates = slot,inv.plates+n
            elseif name:find("healingitem",1,true) or name:find("dakarsyringe",1,true) then
                inv.medicine,inv.meds = slot,inv.meds+n
            elseif slot==6 then inv.throwable = n
            elseif slot==2 or slot==5 then inv.gadget += n end
        end
    end
    inv.firearms,inv.mask,inv.readable = firearms,mask,list~=nil
    inv.freeGun=list and not inv.handOnly and firearms==1 and unknown==0 and (1-firstSlot) or nil
    if list and firearms==0 then s.firstGunAsset,s.firstGunId=nil,nil end
    inv.placeholders,inv.unknown = placeholders,unknown
    inv.primary = inv.checked[0] and bot.loadoutNames[0] or nil
    inv.secondary = inv.checked[1] and bot.loadoutNames[1] or nil
    if inv.ammoAtPickup and inv.rounds<inv.ammoAtPickup then inv.ammoAtPickup=nil end
    local attempt = s.pending
    if attempt then
        local kind = attempt.item.kind
        local newGun = firearms>attempt.firearms and (not attempt.second or (list~=nil and not inv.handOnly))
        local moreAmmo = firearms==attempt.firearms and inv.rounds>attempt.rounds
        local upgrade=attempt.level and upgradeLevel(soldier,kind)
        local changedGear = (kind=="armor" and inv.plates>attempt.plates)
            or (kind=="health" and inv.meds>attempt.meds)
            or (upgrade and upgrade>attempt.level)
            or (kind=="gadget" and inv.gadget>attempt.gadget)
            or (kind=="throwable" and inv.throwable>attempt.throwable)
        local gun = kind=="weapon" or kind=="sidearm" or kind=="unknown"
        if attempt.pressed and not attempt.slotChanged and list and (mask~=attempt.mask
            or inv.primary~=attempt.primary or inv.secondary~=attempt.secondary or newGun) then
            attempt.slotChanged = true
            Resources.Metrics().slotChanges += 1
        end
        if attempt.pressed and ((gun and newGun)
            or ((kind=="ammo" or kind=="unknown") and moreAmmo) or changedGear) then
            local m = Resources.Metrics()
            m.confirmed += 1
            if gun and newGun then
                m.gunGains += 1
                if attempt.second then m.secondGains+=1
                else s.firstGunAsset,s.firstGunId=attempt.item.weaponAsset,attempt.identity end
                if attempt.retry then m.gunRetryGains+=1 end
                if inv.handOnly then m.gunHandOnly+=1 end
            end
            if changedGear then m.gear[kind].gains+=1 end
            finishGain(s,attempt,now,gun and newGun)
            if (kind=="ammo" or kind=="unknown") and moreAmmo and not newGun then m.ammoGains += 1 end
            if gun and newGun then
                s.cool.weapon,s.cool.sidearm=now+2.5,now+2.5
            elseif kind~="container" and kind~="unknown" then s.cool[kind] = now+45 end
            if kind=="armor" then s.plateUntil = now+12 end
            if kind=="ammo" and moreAmmo then inv.ammoAtPickup = inv.rounds end
            s.pending = nil
        elseif now>=attempt.untilAt then
            if attempt.pressed then
                Resources.Metrics().timeouts += 1
                if kind=="ammo" then Resources.Metrics().ammoNoChange+=1 end
                local gear=Resources.Metrics().gear[kind]
                if gear then
                    local gone=Resources.GroundState(attempt)=="gone"
                    if gone then gear.gone+=1 end
                    if (kind=="vest" or kind=="backpack") and not upgrade then gear.unreadable+=1 end
                    s.cool[kind]=now+(gone and 45 or 8)
                end
                if attempt.second then
                    -- A replacement in one slot is not a second gun. Do not
                    -- keep swapping a working primary on a full/locked kit.
                    if attempt.slotChanged and firearms==1 then Resources.Metrics().secondSwaps+=1 end
                    s.cool.weapon,s.cool.sidearm=now+20,now+20
                end
                if kind=="weapon" or kind=="sidearm" then
                    local m,state = Resources.Metrics(),Resources.GroundState(attempt)
                    m.gunNoChange += 1
                    if state=="present" then m.gunStillThere+=1
                    elseif state=="gone" then m.gunMissing+=1
                    else m.gunUntracked+=1 end
                end
                attempt.item.failedUses = (attempt.item.failedUses or 0) + 1
                -- The first timeout is followed by the built-in step-back
                -- retry. Blocking it here would cancel that retry before it
                -- can move. Only the second unanswered hold is suppressed.
                if attempt.retry and attempt.item.owner==s then attempt.item.blocked = now+60 end
            end
            s.pending = nil
        end
    elseif s.auto then
        local auto = s.auto
        if now>auto.untilAt or (s.item and s.item~=auto.item) then
            s.auto = nil
        elseif inv.firearms==auto.firearms and inv.rounds>auto.rounds then
            local m = Resources.Metrics()
            m.confirmed,m.ammoGains,m.autoGains = m.confirmed+1,m.ammoGains+1,m.autoGains+1
            inv.ammoAtPickup,s.auto = inv.rounds,nil
            finishGain(s,auto,now)
        end
    end
end

local function lootAimPoint(point,item)
    -- The loose entity already has a world-space height. A generic prompt
    -- without a use point still needs a small offset from the floor.
    return item and (item.aimAt or (item.loose and point)) or point + vector.create(0,0.15,0)
end

local function pickupDistance(item,retry)
    local distance = item.distanceToInteract
    -- The interaction radius is an upper bound, not a stopping distance.
    local desired = retry and 1.25 or 1.75
    if item.automatic then desired = retry and 0.60 or 0.90 end
    if type(distance) == "number" and distance > 0 then
        desired = math.min(desired,math.max(0.3,distance-0.35))
    end
    return desired
end

local function pickupFacing(item)
    local angle = item.maxLookAtAngle
    if type(angle) ~= "number" or angle <= 0 then return 0.975 end
    local radians = angle > math.pi and math.rad(angle) or angle
    return math.cos(math.clamp(radians,math.rad(5),math.rad(85)))
end

-- Pickup input is sent only while the complete 3D view ray is centered on
-- the loot's interaction point. The interaction angle supplied by the game
-- can be wider than this alignment gate, so no random aiming error is used.
function Field.PickupAimAligned(bot,feet,point,eyeHeight,item)
    local metrics = Resources.Metrics()
    if metrics then metrics.aimChecks = (metrics.aimChecks or 0) + 1 end
    local steer = bot and bot.steer
    if not steer or type(steer.viewYaw)~="number" or type(steer.viewPitch)~="number" then return false end
    local current = bot.dakar and bot.dakar.item
    if not item and current and current.at==point then item=current end
    local aim = lootAimPoint(point,item)
    eyeHeight = eyeHeight or (bot.dakar and bot.dakar.eyeHeight) or 1.6
    local dx,dy,dz = aim.x-feet.x,aim.y-feet.y-eyeHeight,aim.z-feet.z
    local length = math.sqrt(dx*dx+dy*dy+dz*dz)
    if length<1e-3 then return true end
    local cp = math.cos(steer.viewPitch)
    local vx,vy,vz = -math.sin(steer.viewYaw)*cp,math.sin(steer.viewPitch),math.cos(steer.viewYaw)*cp
    local aligned = (vx*dx+vy*dy+vz*dz)/length >= PICKUP_AIM_COS
    if aligned and metrics then metrics.aimPasses = (metrics.aimPasses or 0) + 1 end
    return aligned
end

function Field.FleeProbability(health,hurt,distance)
    local critical = math.clamp((0.20-health)/0.20,0,1)
    local chance = 0.015 + 0.94*critical*critical*(3-2*critical)
    if hurt and distance<10 and health>0.15 then chance += 0.035 end
    return math.clamp(chance,0.015,0.98)
end

function Field.WantsResourceSearch(armed,rounds,health,plate,medicine)
    return health>=0.65 and (not armed or rounds<18 or plate==false or medicine==false)
end

local function threatKey(target,lastSeen)
    local id = target and target.id
    if id ~= nil then return tostring(id) end
    local point = target and target.position or lastSeen
    if point then return string.format("%d:%d",math.floor(point.x/8),math.floor(point.z/8)) end
    return "nearby"
end

local function shouldEscape(s,target,lastSeen,hurt,distance,health)
    local band = health<=0.05 and 3 or health<=0.10 and 2 or health<=0.20 and 1 or 0
    local key = threatKey(target,lastSeen)..":"..band..":"..(hurt and "hit" or "seen")
    if s.fleeDecisionKey~=key then
        s.fleeDecisionKey = key
        s.fleeDecision = math.random()<Field.FleeProbability(health,hurt,distance)
    end
    return s.fleeDecision == true
end

-- The interaction and the dropped loot come from different iterators. An
-- immediate handoff must not erase the observation of a later disabled box.
local function checkBox(s,now)
    local drop=s.boxProof
    if not drop or now<drop.observeAt then return end
    drop.observeAt=now+0.3
    local box=drop.box
    if now>drop.untilAt then
        s.boxProof=nil
        return
    end
    if not drop.fresh and (now>=drop.ready or box.disabledAt) then
        drop.fresh=Resources.FreshDrop(box,drop.started,now)
    end
    if drop.fresh and not box.consumed and Resources.ContainerOpened(box,drop.started,now,true) then
        local m=Resources.Metrics()
        m.confirmed,m.containerGains=m.confirmed+1,m.containerGains+1
        Resources.Disable(box,now,1.75)
        if s.pending and s.pending.item==box then s.pending=nil end
        s.boxProof=nil
    end
end

function Field.Prepare(bot,soldier,now)
    local s = bot.dakar
    if s.receipt then
        -- An urgent order can release movement before the server publishes
        -- the new inventory. This record has no input or dispatch left.
        s.pending,s.receipt=s.receipt,nil
    end
    s.precise,s.pickupHeld = false,false
    if not s.inv then
        s.inv,s.cool = {nextRead=0,data={},checked={},bullet={},classes={},ammoPools={}},{}
        s.fieldAt = now+bot.player.id%11*0.035
    end
    local inv = s.inv
    if s.gunProof then checkRemoval(s,now) end
    if s.boxProof then checkBox(s,now) end
    inv.health = Perception.HealthFraction(soldier.health,soldier.maxHealth)
    local height=Perception.EyeHeight(soldier.pose or 0)
    if s.eyeHeight~=height then
        s.eyeHeight,s.alignedAt,s.reachAt=height,nil,nil
    end
    -- The native weapons list can allocate. Poll it slowly while searching.
    -- Recheck on firing/selection and pending pickup transitions.
    local wc = soldier.weaponsComponent
    local current = wc and wc.currentWeaponSlot
    local pending = s.pending
    if pending and pending.pressed and not pending.sampled and now>=pending.started+0.08 then
        pending.sampled = true
        if pending.aim then
            local m=Resources.Metrics()
            local hand=wc and wc.currentWeapon
            if not hand then
                m.aimNoHand+=1
            else
                local ok,cosine,reason=pcall(readDirection,hand,pending.feet,s.eyeHeight,pending.aim)
                if ok and type(cosine)=="number" then
                    m.aimRead+=1
                    if cosine>=math.cos(math.rad(20)) then m.aimInCone+=1 end
                    if cosine>=PICKUP_AIM_COS then m.aimCentered+=1 end
                else
                    m.aimUnavailable+=1
                    local key=ok and reason or "aimError"
                    m[key]+=1
                end
            end
        end
        local ok,level = pcall(function()
            local levels = bot.player:GetInputLevels()
            return levels and (levels[EntryInputActionEnum.EIAInteract] or 0)
        end)
        if ok and type(level)=="number" then
            local m = Resources.Metrics()
            m.levelChecks += 1
            if level>0 then m.levelSeen += 1 end
            if pending.item.loose then
                m.looseChecks += 1
                if level>0 then m.looseSeen += 1 end
            end
        end
    end
    if now>=inv.nextRead or current~=inv.current or (not wc and s.armed)
        or (pending and pending.nativeAt and now>=pending.nativeAt)
        or (s.pending and now>=s.pending.untilAt) or
        (s.armed and current==inv.wanted and rounds(wc and wc.currentWeapon)==0) then
        local list = wc and wc.weapons
        inv.component = wc~=nil
        inv.current = current
        inspect(bot,list,now,wc and wc.currentWeapon,soldier)
    end
    if not s.armed and inv.guns>0 then
        bot.combat.primaryCheckTimer=0
        bot.combat.onSidearm=inv.wanted==1
        s.switchAt=nil
    end
    s.armed = inv.guns>0
    bot.combat.firestormArmed = s.armed
    if not s.armed then
        bot.combat.closingIn,bot.combat.engagedId,bot.combat.burstShotsLeft = false,nil,0
        if bot.grenades then bot.grenades.timer = 0 end
    end
end

local function score(s,kind,now,item,box,feet)
    local inv = s.inv
    if (s.cool[kind] or 0)>now and not (kind=="ammo" and inv.rounds==0) then return end
    local need = Resources.Need(s)
    if need and not box and kind~="container" and s.site and s.site.need==need and Resources.Valid(s.site,now)
        and item and flat(feet,item.aimAt or item.at)>9
        and not (need=="gun" and (kind=="weapon" or kind=="sidearm"))
        and not (need=="ammo" and kind=="ammo") and inv.health>=0.65 then return end
    if kind=="weapon" or kind=="sidearm" then
        if not s.armed and inv.firearms==0 then return -3600 end
        if inv.freeGun~=nil and item and item.loose and item.source and item.identity~=s.firstGunId then
            return s.firstGunAsset and item.weaponAsset==s.firstGunAsset and -180 or -680
        end
        return
    elseif kind=="ammo" then
        if inv.firearms>0 and inv.rounds==0 then return -2800 end
        if inv.firearms>0 and not inv.ammoAtPickup and inv.rounds<60 then return inv.rounds<18 and -1200 or -400 end
    elseif kind=="health" then
        if not inv.medicine then return inv.health<0.75 and -1400 or -550 end
    elseif kind=="armor" then
        if not inv.plate then return -650 end
    elseif kind=="vest" then return -720
    elseif kind=="gadget" then
        if inv.gadget==0 then return -360 end
    elseif kind=="throwable" then
        if inv.throwable==0 then return -340 end
    elseif kind=="container" then
        if need and s.site and s.site.need==need and Resources.Valid(s.site,now) then
            -- A distant reservation may be stale. Allow a real crate at
            -- arm's reach, but never divert for a static spawn point.
            if item.scan.kind=="ServerLootPoint" or flat(feet,item.aimAt or item.at)>4 then return end
        end
        return need and -200 or 0
    elseif kind=="backpack" then return -480
    elseif kind=="unknown" and not s.armed then return 100 end
    return nil
end

local function release(s,now,delay)
    local item = s.item
    if item and item.owner==s then
        item.reserved,item.owner = nil,nil
        if delay then item.blocked = math.max(item.blocked or 0,now+delay) end
    end
    s.item,s.door,s.usingAt,s.approach,s.best,s.approachAt,s.sent = nil,nil,nil,nil,nil,nil,nil
    s.doorInfo,s.doorAt,s.needCheckAt = nil,nil,nil
    s.windowEntry,s.windowRoute,s.windowCrossed,s.windowFailed = nil,nil,nil,nil
    s.reachAt,s.obstructed,s.alignedAt,s.backOut,s.retryApproach,s.entry = nil,nil,nil,nil,nil,nil
    s.precise,s.nearDeadline,s.holdUntil,s.checkedFeet,s.pickupHeld = nil,nil,nil,nil,nil
    s.alignedRay,s.crouchAt=nil,nil
    s.selectEmptyAt=nil
    s.sideGoal,s.sideTries,s.sideUntil,s.sideAt,s.sideDone=nil,nil,nil,nil,nil
    -- Despawning the object can precede the weapon component update.
    -- Keep only an input actually sent, until its original deadline.
    if s.pending and not s.pending.pressed then s.pending=nil end
    if s.pending then s.pending.nativeAt=nil end
    if s.inv and (s.pending or s.auto) then
        s.inv.nextRead = math.min(s.inv.nextRead,now+0.12)
    end
    s.fieldAt = now+0.35
    s.resetNavigation = true
end

local function updateWindowRoute(s,feet,p,now)
    if s.windowCrossed then return true end
    local entry = s.windowEntry
    if entry then
        local crossed = (feet.x-entry.wall.x)*entry.dx + (feet.z-entry.wall.z)*entry.dz
        if crossed > 0.75 then
            s.windowEntry,s.windowCrossed = nil,true
            return true
        end
        if now >= entry.untilAt then
            s.windowEntry,s.windowFailed = nil,true
            return false
        end
        return true
    end
    if s.windowFailed or not Windows.Across then return false end
    local wall,dx,dz,key,info = Windows.Across(feet,p)
    if not wall then return false end
    local toWindow,beyond = flat(feet,wall),flat(wall,p)
    if toWindow < 1.1 or toWindow > 18 or beyond < 1.5 or math.abs(p.y-feet.y) > 1.8 then return false end
    s.windowEntry = {wall=wall,dx=dx,dz=dz,key=key,info=info,untilAt=now+10}
    return true
end

Field.UpdateWindowRoute = updateWindowRoute

local function canGo(bot,feet,point,now)
    return Round.CanRoam(feet,point,now)
        and not Game:IsOutsideCombatArea(point,bot.player.teamId) and not Water.IsDeep(point)
end

-- The input bridge caches held levels. Count a real rising edge only
-- after SetLevel, separately from the decision and inventory observation.
function Field.Pressed(bot)
    local s = bot.dakar
    local pending = s.pending
    if pending and not pending.pressed then
        pending.pressed = true
        local m = Resources.Metrics()
        m.presses += 1
        if pending.retry and pending.item.loose and s.eyeHeight==1.0 then m.crouchUses+=1 end
        if pending.retry and s.crouchAt and s.eyeHeight~=1.0 then m.crouchMiss+=1 end
        if pending.item.kind=="weapon" or pending.item.kind=="sidearm" then
            if not s.inv.readable then m.gunNoList += 1
            elseif s.inv.mask%4==0 then m.gunNoSlots += 1 end
            if pending.item.loose then m.gunLoose+=1 end
            if s.inv.placeholders==2 then m.gunBlank+=1 end
            if s.inv.current==7 then m.gunMelee+=1 end
        end
        if pending.item.kind=="container" then
            if pending.item.scan.kind=="ServerLootPoint" then m.boxAnchors+=1 else m.boxPrompts+=1 end
            if pending.retry then m.boxRetries+=1 end
            s.drop = {at=pending.item.aimAt or pending.item.at,box=pending.item,started=pending.started,ready=s.holdUntil,
                untilAt=pending.untilAt,nextCheck=pending.started+0.2,observeAt=pending.started+0.2}
            s.boxProof=s.drop
            Resources.ExpectDrops(pending.started)
        elseif pending.item.loose then m.loosePresses += 1 end
    end
end

local function startUse(s,item,now,soldier)
    local inv,m = s.inv,Resources.Metrics()
    local minimum = s.retryApproach and 1.25 or 0.55
    -- A stock, instant loose pickup gets a short press and release first.
    -- Timed uses keep their native minimum, retries use a full hold.
    if item.loose and not item.hold and not s.retryApproach and item.kind~="container" then
        minimum = 0.20
        m.taps += 1
    end
    local duration = math.max(minimum,(item.hold or (item.kind=="container" and 3.5 or 0))+0.18)
    s.sent,s.holdUntil = true,now+duration
    s.auto = nil
    s.pending = {item=item,source=item.source,identity=item.identity,firearms=inv.firearms,rounds=inv.rounds,
        primary=inv.primary,secondary=inv.secondary,mask=inv.mask,plates=inv.plates,meds=inv.meds,
        gadget=inv.gadget,throwable=inv.throwable,started=now,
        retry=s.retryApproach == true,
        untilAt=math.max(now+1.3,s.holdUntil+(item.kind=="container" and 8 or 0.75))}
    if m.gear[item.kind] then
        m.gear[item.kind].tries+=1
        if item.kind=="vest" or item.kind=="backpack" then s.pending.level=upgradeLevel(soldier,item.kind) end
    end
    if item.loose and item.source and item.identity and item.kind~="unknown" and item.kind~="container" then
        s.pending.nativeAt=s.holdUntil+0.10
    end
    m.attempts += 1
    m.inputReady += 1
    if item.kind=="weapon" or item.kind=="sidearm" then
        m.gunTries += 1
        if inv.freeGun~=nil then
            s.pending.second=true
            m.secondTries+=1
        end
        if s.retryApproach then m.gunRetry+=1 end
    elseif item.kind=="ammo" then
        m.ammoTries += 1
        local fit=Resources.AmmoFit(inv,item)
        if fit>0 then m.ammoMatched+=1 elseif fit<0 then m.ammoOther+=1 else m.ammoUnknown+=1 end
    elseif item.kind=="container" then m.containerTries += 1 end
    inv.nextRead = now+0.15
    -- An unanswered request only cools down this entity, never every
    -- weapon or ammo pack of the same kind.
end

-- Airborne's fetchers finish on foot and step off after a miss. Dakar
-- also needs an aligned interact edge. Approach from the clear side,
-- release the button between attempts and never assume touching grants loot.
local function obstructed(s,feet,p,now)
    s.reachAt,s.checkedFeet = now+0.35,feet
    -- The loot model is itself collidable. End the diagnostic ray short of
    -- the interaction volume, as the native objective interactions do, or a
    -- clear pickup is classified as a wall by the model's own collision.
    local eye = feet+vector.create(0,s.eyeHeight or 1.6,0)
    local aim = lootAimPoint(p,s.item)
    local ray = aim-eye
    local length = vector.magnitude(ray)
    local endPoint = length>0.55 and eye+ray*((length-0.55)/length) or eye
    s.obstructed = Perception.IsSightBlocked(eye,endPoint)
    if s.obstructed and s.item.loose then
        -- Only spend a second ray on a low hit near a loose model. Keep
        -- the same horizontal path so a wall still rejects the pickup.
        s.obstructed = Perception.IsSightBlocked(eye,endPoint+vector.create(0,0.35,0))
        if s.obstructed then Resources.Metrics().looseBlocked += 1 end
    end
    if s.obstructed then Resources.Metrics().blocked += 1 end
    return s.obstructed
end

local nativeFailures={[-1]="mismatch",[-2]="phaseDenied",[-3]="actorDenied",[-4]="itemGone",
    [-5]="tooFar",[-6]="occluded",[-7]="unsupportedLoot",[-8]="spent"}

local function nativePickup(soldier,source)
    return PlayerManager:TryFirestormPickup(soldier,source)
end

-- A server bot has no local loot selection UI. Allow a normal input and
-- automatic ammo first. After release, submit the exact selected entity at
-- most once if the last inventory read, owner, ray and body are still valid.
local function requestNative(bot,soldier,feet,now,aligned)
    local s,m=bot.dakar,Resources.Metrics()
    local a=s.pending
    if not a or not a.nativeAt or now<a.nativeAt then return end
    a.nativeAt=nil
    local item=a.item
    local reason
    if not a.pressed or a.interrupted or not aligned or not a.aim or not a.feet then
        reason="lostAim"
    elseif s.state~="Alive" or bot.player.inVehicle or s.inv.health<=0 then
        reason="notOnFoot"
    elseif not s.inv.readable or a.slotChanged or s.inv.firearms~=a.firearms or s.inv.rounds~=a.rounds then
        reason="inventoryChanged"
    elseif s.item~=item or item.owner~=s or item.identity~=a.identity or not Resources.Refresh(item,now,true)
        or Resources.GroundState(a)~="present" then
        reason="lostItem"
    elseif vector.magnitude(feet-a.feet)>0.10 or vector.magnitude(lootAimPoint(item.at,item)-a.aim)>0.01 then
        reason="shifted"
    elseif obstructed(s,feet,item.at,now) then
        reason="blockedAgain"
    end
    if reason then
        m.nativeSkipped+=1
        m[reason]+=1
        return
    end
    if m.readMissing then m.legacy+=1 return end
    local ok,status=pcall(nativePickup,soldier,a.source)
    if not ok or type(status)~="number" then
        m.nativeErrors+=1
        return
    end
    if status~=1 then
        local key=nativeFailures[status] or "nativeErrors"
        m[key]+=1
        if status==-4 or status==-7 or status==-8 then item.blocked=now+5 end
        return
    end
    m.submitted+=1
    if a.second then m.secondSubmitted+=1 end
    if m.gear[item.kind] then m.gear[item.kind].submitted+=1 end
    if item.kind=="weapon" or item.kind=="sidearm" then m.gunSubmitted+=1 end
    a.submitted=true
    a.untilAt=math.max(a.untilAt,now+1.5)
    s.inv.nextRead=now+0.08
end

local function useNearby(bot,soldier,tf,now,dt,item,d)
    local s,p,feet = bot.dakar,item.at,tf.trans
    local container = item.kind=="container"
    s.precise = true
    s.nearDeadline = s.nearDeadline or now+4
    bot.move.sprint,bot.move.prone,bot.wantCrouch = false,false,false
    local aim = lootAimPoint(p,item)
    local eyeHeight = s.eyeHeight or 1.6
    -- On the closer retry use the normal crouch controller for floor loot.
    -- Wait for the measured pose to settle before sending another edge.
    local lower=s.retryApproach and item.loose and aim.y<=feet.y+0.45
    if lower then
        bot.wantCrouch=true
        if not s.crouchAt then
            s.crouchAt=now
            Resources.Metrics().crouchRequested+=1
        end
    end
    local ax,az = aim.x-feet.x,aim.z-feet.z
    local horizontal = math.sqrt(ax*ax+az*az)
    local forward = tf.forward
    local facing = 0
    if forward and horizontal>0.04 then
        local length = math.sqrt(forward.x^2+forward.z^2)
        facing = (ax*forward.x+az*forward.z)/(horizontal*math.max(0.001,length))
    end
    if forward then Steering.Face(bot,tf,ax,az,dt) end
    -- Commit the exact ray without the combat controller's dispersion.
    bot.steer.viewYaw = (-math.atan2(ax,az))%(2*math.pi)
    bot.steer.viewPitch = math.clamp(math.atan2(aim.y-feet.y-eyeHeight,math.max(0.02,horizontal)),-1.5,1.5)
    bot.steer.viewYawKnown = true
    local aimed = Field.PickupAimAligned(bot,feet,p,eyeHeight,item)
    local desired = pickupDistance(item,s.retryApproach)
    if container then desired=math.min(desired,1.35) end
    local threshold = math.max((item.loose or container) and math.cos(math.rad(3)) or 0.90,pickupFacing(item))
    if not s.sent and (d>desired or horizontal<0.28 or facing<threshold or not aimed) then
        s.alignedAt = nil
        if horizontal<0.28 then
            bot.move.forward = -0.35
        elseif facing>0.82 and d>desired then
            bot.move.forward = d>1.5 and 0.65 or 0.35
        end
        if now>=s.nearDeadline then release(s,now,8) end
        return "owned","Firestorm walk to loot"
    end
    -- Direction can change while the soldier decelerates or the drop rolls.
    -- Compare with the start of this interval, since a ray computed from
    -- the current aim command alone cannot establish stability over time.
    if (item.loose or container) and not s.sent then
        local ray=vector.normalize(aim-feet-vector.create(0,eyeHeight,0))
        if not s.alignedAt or not s.alignedRay or vector.dot(ray,s.alignedRay)<PICKUP_AIM_COS then
            if s.alignedAt then Resources.Metrics().settleResets+=1 end
            s.alignedAt,s.alignedRay=now,ray
        end
        if now>=s.nearDeadline then
            release(s,now,8)
            return "owned","Firestorm release moving loot"
        end
    end
    s.alignedAt = s.alignedAt or now
    s.usingAt = now
    if lower and not s.sent and eyeHeight>1.0 and now-s.crouchAt<0.45 then
        return "owned","Firestorm wait for crouch"
    end
    if not s.sent and now-s.alignedAt>=(lower and 0.35 or 0.15) then
        if bot.sentLevels and EntryInputActionEnum and bot.sentLevels[EntryInputActionEnum.EIAInteract]==1 then
            bot.action.interact = false
            return "owned","Firestorm release interaction"
        end
        if item.loose or container then
            if not Resources.Refresh(item,now,true) then
                release(s,now)
                return "owned","Firestorm release missing loot"
            end
            if vector.magnitude(item.at-p)>0.01 or vector.magnitude(lootAimPoint(item.at,item)-aim)>0.01 then
                Resources.Metrics().movedBeforeUse+=1
                s.alignedAt,s.reachAt=nil,nil
                return "owned","Firestorm track rolling loot"
            end
        end
        -- A door or another object may have moved during alignment.
        if obstructed(s,feet,p,now) then
            s.usingAt,s.alignedAt = nil,nil
            return "owned","Firestorm loot blocked"
        end
        if item.kind=="weapon" or item.kind=="sidearm" then
            local inv=s.inv
            if inv.firearms>0 and (inv.freeGun==nil or (s.firstGunId and s.firstGunId==item.identity)) then
                release(s,now)
                return "owned","Firestorm keep equipped guns"
            end
            if inv.freeGun~=nil and inv.current~=inv.freeGun then
                if not s.selectEmptyAt then
                    s.selectEmptyAt=now
                    bot.action.selectWeapon=inv.freeGun+1
                    Resources.Metrics().secondSelect+=1
                    inv.nextRead=now+0.12
                end
                if now-s.selectEmptyAt<0.30 then return "owned","Firestorm select empty slot" end
            end
        end
        startUse(s,item,now,soldier)
        if item.loose then s.pending.aim,s.pending.feet=aim,feet end
    end
    if s.pending and now<s.holdUntil then
        if facing>=threshold and aimed and d<=desired+0.25 then
            bot.action.interact,s.pickupHeld = true,true
        else
            -- Never re-press on the spot after losing the aim lock.
            s.pending.interrupted=true
            s.holdUntil = now
            if container and s.drop then
                s.drop.ready=now
                Resources.Metrics().boxInterrupted+=1
            end
        end
    elseif s.sent then
        bot.action.interact = false
        requestNative(bot,soldier,feet,now,aimed and facing>=threshold and d<=desired+0.1)
    end
    return "owned","Firestorm pickup"
end

-- The opened crate can retain its interaction entity. Wait for the hold
-- to finish or the prompt to disappear, then release before the next use.
local function takeDrop(bot,feet,now)
    local s = bot.dakar
    local drop = s.drop
    if not drop then return false end
    if now>=drop.untilAt or (s.item and s.item~=drop.box) or flat(feet,drop.at)>9 then
        s.drop = nil
        return false
    end
    if now<drop.nextCheck or (now<drop.ready and Resources.Available(drop.box,now)) then return false end
    drop.nextCheck = now+0.3
    if not drop.scanning then
        drop.scanning = true
        Resources.ExpectDrops(now)
    end
    local item = Resources.Nearby(s,feet,now,score,Round.CanRoam,Water,drop)
    if not item then
        if now>=drop.ready+1.5 then
            local retry=s.item==drop.box and not s.retryApproach and not drop.fresh
                and drop.box.scan.kind~="ServerLootPoint" and Resources.Refresh(drop.box,now,true)
            if not drop.fresh and not drop.missed then
                drop.missed=true
                Resources.Metrics().boxNoDrop+=1
            end
            if s.pending and s.pending.item==drop.box then s.pending=nil end
            if retry then
                -- Keep watching for delayed loot during the change of side.
                drop.retrying=true
            elseif s.item==drop.box and not drop.retrying then
                release(s,now,45)
            end
        end
        return false
    end
    drop.fresh=true
    if s.item then release(s,now,25) end
    s.drop,s.pending = nil,nil
    s.item,s.itemAt,s.stallAt,s.resetNavigation = item,now,now,true
    bot.action.interact,s.pickupHeld,s.precise = false,false,true
    Resources.Metrics().handoffs += 1
    return true
end

local function neededItem(s,kind,now)
    local need=Resources.Need(s)
    if (need=="gun" and (kind=="weapon" or kind=="sidearm")) or (need=="ammo" and kind=="ammo") then
        return score(s,kind,now)
    end
end

local function preferLoose(bot,feet,now)
    local s=bot.dakar
    if s.pending or s.sent or s.drop or s.auto or s.usingAt or s.backOut
        or now<(s.needCheckAt or 0) or not Resources.Need(s) or s.inv.health<0.65 then return end
    if s.item and neededItem(s,s.item.kind,now) then return end
    s.needCheckAt=now+1.1+bot.player.id%5*0.08
    local item=Resources.Nearby(s,feet,now,neededItem,Round.CanRoam,Water)
    if item then
        if s.item then release(s,now,2) end
        s.item,s.itemAt,s.stallAt,s.resetNavigation=item,now,now,true
    end
end

-- A path to the model centre often stops behind its own lid or a shelf.
-- Probe at most one alternative per shared navigation turn. Require both
-- a clear walk on this floor and a clear view from the new position.
local function changeSide(bot,tf,p,now,dt,retry)
    local s,feet=bot.dakar,tf.trans
    local goal=s.sideGoal
    if goal and (flat(feet,goal)<0.38 or now>=s.sideUntil or not Round.CanRoam(feet,goal,now)) then
        s.sideGoal,s.reachAt,s.alignedAt,s.approachAt=nil,nil,nil,nil
        if flat(feet,goal)<0.38 then
            s.sideDone=true
            return false
        end
        goal=nil
    end
    if not goal then
        local n=(s.sideTries or 0)+1
        if n>3 or now<(s.sideAt or 0) or not Round.LocalSlot(s,now) then return false end
        s.sideTries,s.sideAt=n,now+0.35
        if not NavMesh:IsAvailable() then return false end
        local dir=s.item.front
        if not dir or n>1 or vector.magnitude(dir)<0.5 then
            local sign=bot.player.id%2==0 and 1 or -1
            local angle=math.atan2(feet.z-p.z,feet.x-p.x)+(n==2 and -1 or 1)*sign*(n==3 and 1.45 or 0.85)
            dir=vector.create(math.cos(angle),0,math.sin(angle))
        end
        local stand=p+vector.normalize(dir)*math.min(1.2,pickupDistance(s.item,retry))
        goal=NavMesh:Snap(vector.create(stand.x,feet.y,stand.z))
        if not goal or flat(goal,stand)>0.55 or flat(goal,feet)<0.50 or math.abs(goal.y-feet.y)>0.65
            or not canGo(bot,feet,goal,now) then return false end
        local up=vector.create(0,1,0)
        local eye=goal+up*(s.eyeHeight or 1.6)
        local ray=lootAimPoint(p,s.item)-eye
        if vector.magnitude(ray)<0.55 or Perception.IsSightBlocked(feet+up,goal+up)
            or Perception.IsSightBlocked(eye,eye+ray-vector.normalize(ray)*0.55) then return false end
        s.sideGoal,s.sideUntil,s.alignedAt,s.usingAt=goal,now+2.2,nil,nil
        Resources.Metrics().sideSteps+=1
    end
    local dx,dz=goal.x-feet.x,goal.z-feet.z
    Steering.Face(bot,tf,dx,dz,dt)
    bot.move.forward,bot.move.strafe,bot.move.sprint=0,0,false
    if tf.forward and tf.forward.x*dx+tf.forward.z*dz>0.8*flat(goal,feet) then bot.move.forward=0.48 end
    s.precise=true
    return true
end

local function pickup(bot,soldier,tf,now,dt)
    local s,feet = bot.dakar,tf.trans
    if takeDrop(bot,feet,now) then return "owned","Firestorm release crate" end
    if s.item then preferLoose(bot,feet,now) end
    if not s.item and now>=s.fieldAt and not s.pending and not s.auto then
        s.fieldAt = now+0.55+bot.player.id%5*0.05
        s.item = Resources.Nearby(s,feet,now,score,Round.CanRoam,Water)
        if s.item then
            s.resetNavigation, s.stallAt, s.itemAt = true,now,now
        end
    end
    local item = s.item
    if not item then return end
    if item.owner~=s or not Resources.Refresh(item,now) or (not s.pending and now-s.itemAt>math.max(16,(item.hold or 0)+12))
        or not Round.CanRoam(feet,item.at,now) then
        release(s,now,8)
        return
    end
    local p = item.aimAt or item.at
    item.reserved = now+2
    local d = flat(feet,p)
    local dy = p.y-feet.y
    if s.sent and not s.pending then
        local retryable = ((item.kind=="weapon" or item.kind=="sidearm") and s.inv.firearms==0) or item.kind=="ammo"
            or (item.kind=="container" and s.drop and s.drop.retrying)
            or (item.kind=="unknown" and not s.armed)
        if not retryable or s.retryApproach or d>2.5 then
            release(s,now,25)
            return
        end
        s.sent,s.usingAt,s.pending,s.alignedAt,s.nearDeadline = nil,nil,nil,nil,nil
        s.backOut,s.stallAt,s.alignedRay = now+1.7,now,nil
        s.sideGoal,s.sideTries,s.sideAt,s.sideDone=nil,nil,nil,nil
        if item.kind=="container" then
            s.backOut,s.retryApproach,s.itemAt,s.reachAt=nil,true,now,nil
            Resources.Metrics().retries+=1
        end
    end
    if s.backOut then
        if d<1.95 and now<s.backOut then
            s.precise = true
            -- Retrace the clear approach if there is one. Do not back
            -- through unknown geometry or off a ledge.
            if not s.entry then
                if not Round.LocalSlot(s,now) then return "owned","Firestorm release" end
                local dir = (feet-p)/math.max(0.1,d)
                local probe = p+vector.create(dir.x*2.4,0,dir.z*2.4)
                local back = NavMesh:IsAvailable() and NavMesh:Snap(probe)
                if not back or flat(back,p)<2 or flat(back,p)>3 or math.abs(back.y-feet.y)>0.8
                    or not canGo(bot,feet,back,now)
                    or Perception.IsSightBlocked(feet+vector.create(0,1,0),back+vector.create(0,1,0)) then
                    release(s,now,12)
                    return
                end
                s.entry = back
            end
            -- A mesh waypoint this close can already count as reached.
            -- Face away from the safe return point and back up directly.
            local dx,dz = feet.x-s.entry.x,feet.z-s.entry.z
            Steering.Face(bot,tf,dx,dz,dt)
            if tf.forward.x*dx+tf.forward.z*dz>0.85*flat(feet,s.entry) then
                bot.move.forward = -0.7
            end
            return "owned","Firestorm step back"
        elseif d<1.95 then
            release(s,now,12)
            return
        end
        Resources.Metrics().retries += 1
        s.retryApproach = true
        s.backOut,s.reachAt,s.approachAt,s.stallAt = nil,nil,nil,now
        s.resetNavigation = true
    end
    local interactRange = type(item.distanceToInteract)=="number" and item.distanceToInteract>0
        and math.clamp(item.distanceToInteract+0.35,3.25,5.0) or 3.25
    local close = d<=interactRange and math.abs(dy)<1.45
    if close and (now>=(s.reachAt or 0) or (s.checkedFeet and flat(feet,s.checkedFeet)>0.65)) then
        obstructed(s,feet,p,now)
        if s.obstructed then s.entry = nil end
        if d>=2.15 and not s.obstructed and canGo(bot,feet,feet,now) then s.entry=feet end
    end
    if not s.sent and close and (s.sideGoal or s.obstructed or (item.kind=="container" and s.retryApproach and not s.sideDone)) then
        if changeSide(bot,tf,p,now,dt,s.retryApproach) then return "owned","Firestorm change loot angle" end
        if s.sideDone and not s.reachAt then obstructed(s,feet,p,now) end
        if item.kind=="container" and s.retryApproach and not s.sideDone then
            if (s.sideTries or 0)>=3 then
                release(s,now,25)
                return "owned","Firestorm no safe crate approach"
            end
            s.precise=true
            return "owned","Firestorm check crate approach"
        end
    end
    if close and not s.obstructed then
        s.door,s.doorInfo,s.doorAt=nil,nil,nil
        if item.automatic and item.kind=="ammo" and d<=2.5 and not s.sent and s.inv.readable then
            if not s.auto then
                s.auto = {item=item,source=item.source,identity=item.identity,rounds=s.inv.rounds,firearms=s.inv.firearms}
                s.inv.nextRead = math.min(s.inv.nextRead,now+0.12)
            end
            s.auto.untilAt = now+0.75
        end
        return useNearby(bot,soldier,tf,now,dt,item,d)
    end
    s.auto = nil
    s.alignedAt = nil
    if s.doorInfo and s.door and flat(feet,s.door)<2.75 and math.abs(feet.y-s.door.y)<1.8 then
        local entity=s.doorInfo.entity
        s.doorAt=s.doorAt or now
        if entity and entity.isValid and not entity.isMoving and entity.state==0 and now-s.doorAt<1.25 then
            -- DoorStep runs after movement. Keep the door selected until
            -- the native barrier moves, including at zero throttle.
            local dx,dz=s.door.x-feet.x,s.door.z-feet.z
            Steering.Face(bot,tf,dx,dz,dt)
            bot.steer.viewPitch=math.atan2(s.door.y+1.05-feet.y-(s.eyeHeight or 1.6),math.max(0.4,flat(feet,s.door)))
            -- DoorStep normally opens a barrier after movement. A loot route
            -- can hold zero throttle at the threshold, so perform the same
            -- native edge transition here while the view is already centred
            -- on the door. The precise flag is set only after this call so
            -- the generic door step remains available on the next tick.
            if Doors.OpenAhead(bot,feet,dx,dz) then
                s.doorAt = now + 0.25
                s.precise = false
                return "owned","Firestorm door opened"
            end
            if tf.forward and dx*tf.forward.x+dz*tf.forward.z>1.2 then bot.move.forward=0.4 end
            return "owned","Firestorm entry door"
        end
        s.door,s.doorInfo,s.doorAt,s.approachAt,s.reachAt=false,nil,nil,nil,nil
    end
    if not s.best or d<s.best-0.8 then s.best,s.stallAt = d,now end
    if now-s.stallAt>5 then
        release(s,now,16)
        return
    end
    if (not s.approachAt or now>=s.approachAt) and Round.LocalSlot(s,now) then
        s.approachAt = now+1.2
        local waypoint = p
        local windowRoute = updateWindowRoute(s,feet,p,now)
        s.windowRoute = windowRoute
        -- Approach an indoor target through a nearby door on its floor.
        -- A clear, recognized window toward the target is tried first. The Navigator keeps the loot as the final goal
        -- while the normal vault input crosses it. If that vault times out, the stored door route is used next.
        -- The normal path follower opens a selected door as it crosses the sill.
        if not windowRoute and s.door==nil and (d>3 or s.obstructed) and Doors.NearestInfo then
            local door = Doors.NearestInfo(p,12,feet)
            if door then
                local side = (feet.x-door.x)*door.fx + (feet.z-door.z)*door.fz
                local inside = (p.x-door.x)*door.fx + (p.z-door.z)*door.fz
                if side*inside<0 or s.obstructed then
                    s.door,s.doorInfo = door.position,door.entity and door or nil
                    Resources.Metrics().doors += 1
                end
            end
        end
        if s.door and not s.doorInfo and flat(feet,s.door)<1.65 and math.abs(s.door.y-feet.y)<1.7 then s.door = false end
        if windowRoute then
            s.door,s.doorInfo,s.doorAt=nil,nil,nil
            waypoint = p
        elseif s.door then
            waypoint = s.door
        end
        local snap = waypoint
        if NavMesh:IsAvailable() then snap = NavMesh:Snap(waypoint) end
        if not snap or math.abs(snap.y-waypoint.y)>1.65 or flat(snap,waypoint)>2.5
            or not canGo(bot,feet,snap,now) then
            release(s,now,15)
            return
        end
        s.approach = snap
    end
    if s.approach then return "navigate",s.approach,d>5 end
    return nil
end

local function sustain(bot, soldier, now)
    local s,a = bot.dakar,bot.action
    local inv = s.inv
    if not s.use then
        if inv.health<0.79 and now>=(s.healAt or 0) then
            s.use = {kind="heal",slot=inv.medicine,untilAt=now+2.6}
            s.healAt = now+16
        elseif (inv.plate or now<(s.plateUntil or 0)) and now>=(s.armorAt or 0) then
            s.use = {kind="plate",slot=inv.plate,untilAt=now+2.2}
            s.armorAt,s.plateUntil = now+20,nil
        else return false end
        Resources.Metrics()[s.use.kind] += 1
    end
    local use = s.use
    if now>=use.untilAt or (use.kind=="heal" and inv.health>=0.98) then
        s.use = nil
        return false
    end
    if use.slot and (use.slot<=6 or use.slot==8) then
        local wc = soldier.weaponsComponent
        local current = inv.plate
        if use.kind=="heal" then current = inv.medicine end
        local list = wc and wc.weapons
        local tool = list and list[use.slot+1]
        if current~=use.slot or rounds(tool)<=0 or tool.data~=inv.data[use.slot] then
            s.use = nil
            return false
        end
        if wc.currentWeaponSlot==use.slot then
            a.fire = true
        else a.selectWeapon = use.slot+1 end
    elseif use.kind=="heal" then
        a.medPouch = true
    else
        a.plate = true
    end
    return true
end

-- A stable leader prevents two separated members chasing each other.
-- Only a grounded living member from our native Firestorm team can lead.
local function formation(bot,alive,feet,now)
    local s,player = bot.dakar,bot.player
    if now>=(s.followAt or 0) then
        s.followAt = now+0.65+player.id%5*0.07
        local best,score = nil,player.id
        for _,entry in ipairs(alive) do
            if entry.team~=player.teamId or entry.id==player.id or entry.inVehicle or entry.manDown
                or not entry.position or math.abs(entry.position.y-feet.y)>50 then continue end
            local p = entry.player
            local rank = entry.id
            if p and p.onlineId and p.onlineId~=0 then rank -= 10000 end
            if rank<score then best,score = entry.position,rank end
        end
        if best and flat(feet,best)>(s.follow and 22 or 48) and canGo(bot,feet,best,now) then
            s.follow = best
        else s.follow = nil end
    end
    if s.follow and flat(feet,s.follow)<19 then s.follow = nil end
    return s.follow
end

local function escape(bot,feet,from,now)
    local s = bot.dakar
    if now>=(s.evadeAt or 0) then
        s.evadeAt,s.retreat = now+1.25,nil
        local angle = math.atan2(feet.z-from.z,feet.x-from.x)
        local sign = bot.player.id%2==0 and 1 or -1
        for i=0,2 do
            local a = angle + (i==0 and 0 or (i==1 and 1.1 or -1.1)*sign)
            local p = feet + vector.create(math.cos(a)*22,0,math.sin(a)*22)
            if canGo(bot,feet,p,now) then
                s.retreat = p
                break
            end
        end
    end
    return s.retreat
end

function Field.Decide(bot,soldier,tf,alive,target,now,dt,owner)
    local s,c,feet = bot.dakar,bot.combat,tf.trans
    local distance = target and flat(feet,target.position) or math.huge
    local hurt = c.attackerTimer>0
    if bot.order.kind=="stop" then
        if s.item or s.pending or s.drop or s.auto then Field.Cancel(bot,now) end
        return "order"
    end
    if target and bot.revive and owner.abortRevive then
        owner.abortRevive("enemy nearby")
    end
    if not target and bot.revive and (bot.revive.started or Round.CanRoam(feet,bot.revive.position,now)) then
        if owner.revive() then
            if s.item or s.pending or s.drop or s.auto then Field.Cancel(bot,now) end
            return "owned","Firestorm revive"
        end
    end
    local weak = s.inv.health<0.3
    if (not s.armed or weak) and (distance<24 or hurt) then
        local threat = target and target.position or c.lastSeen
        if threat and shouldEscape(s,target,c.lastSeen,hurt,distance,s.inv.health) then
            local retreat = escape(bot,feet,threat,now)
            if retreat then return "navigate",retreat,true end
        end
    elseif not target and not hurt then
        s.fleeDecisionKey,s.fleeDecision = nil,nil
    end
    -- A Firestorm supply point remains a live objective until the native
    -- capture state reports completion. Hold the bot in the zone while calm
    -- and healthy, while combat and critical retreat still take precedence.
    if s.item and s.sent and s.pending and not weak and not hurt and (not s.armed or distance>35) then
        local mode,p,sprint=pickup(bot,soldier,tf,now,dt)
        if mode then return mode,p,sprint end
    end
    if s.captureHold and not target and not hurt and s.inv.health>=0.3 then
        bot.move.forward,bot.move.strafe,bot.move.sprint = 0,0,false
        Steering.LookAround(bot,tf,0.18,dt)
        return "owned","Firestorm capture hold"
    end
    if (target or hurt) and s.use then s.use = nil end
    if not target and not hurt and not s.usingAt and sustain(bot,soldier,now) then
        return "owned","Firestorm treatment"
    end
    local mustSearch = Field.WantsResourceSearch(s.armed,s.inv.rounds,s.inv.health,s.inv.plate,s.inv.medicine)
    local suppliesLow = s.inv.plate==nil or s.inv.medicine==nil
    local resourcePreferred = mustSearch and s.inv.health>=0.65 and distance>35

    -- A prepared Firestorm bot finishes its weapon selection and lets the
    -- normal combat controller fire whenever an enemy is visible. This must
    -- precede all resource and formation decisions, otherwise a healthy bot
    -- with a rifle keeps walking toward loot while an enemy is present.
    if s.armed and s.inv.rounds>0 and target and not resourcePreferred then
        local wc = soldier.weaponsComponent
        if not wc then return "order" end
        if wc.currentWeaponSlot~=s.inv.wanted then
            if not s.pending and now>=(s.switchAt or 0) then
                bot.action.selectWeapon = s.inv.wanted+1
                s.switchAt=now+0.5
            end
            return "order"
        end
        if now<(s.breakUntil or 0) then return "order" end
        if distance>55 and canGo(bot,feet,target.position,now) then
            s.hunt = target.position
            return "navigate",target.position,true
        end
        return nil
    end

    -- A clear 50 m Firestorm search result is a movement hint while the
    -- ordinary noticing delay is running. It prevents resource navigation
    -- from completely masking an enemy that is already in a firing lane.
    local searchEnemy = c.firestormSearchTarget
    local searchPoint = searchEnemy and searchEnemy.position or nil
    if s.armed and s.inv.rounds>0 and not target and searchPoint and not hurt and not resourcePreferred
        and flat(feet,searchPoint)<=55 and Round.CanRoam(feet,searchPoint,now)
        and canGo(bot,feet,searchPoint,now) then
        s.hunt = searchPoint
        return "navigate",searchPoint,true
    end

    local anchor = formation(bot,alive,feet,now)
    if anchor and not s.item and not s.drop then preferLoose(bot,feet,now) end
    if mustSearch then
        local mode,p,sprint = pickup(bot,soldier,tf,now,dt)
        if mode then return mode,p,sprint end
        return "order"
    end
    if s.inv.health>=0.65 and suppliesLow and not hurt and (not target or distance>35) then
        local mode,p,sprint = pickup(bot,soldier,tf,now,dt)
        if mode then return mode,p,sprint end
        return "order"
    end

    -- Formation follows resource acquisition. A healthy unarmed or
    -- under-equipped bot must keep searching instead of being pulled back to
    -- a squad anchor every tick.
    if anchor and not s.item and not s.drop and (not s.armed or distance>25) then
        return "navigate",anchor,true
    end
    -- A human squad order is a useful strategic goal once immediate supply
    -- needs have been met. It is stored by SquadLead for every mode, while
    -- this branch is reached only by Dakar bots.
    local ordered = SquadLead.OrderedPosition and SquadLead.OrderedPosition(bot)
    if ordered and not target and not hurt and flat(feet,ordered)>5
        and Round.CanRoam(feet,ordered,now) and canGo(bot,feet,ordered,now) then
        s.hunt = nil
        return "navigate",ordered,true
    end
    if bot.order.kind=="objective" or bot.order.kind=="roam" then
        local mode,p,sprint = pickup(bot,soldier,tf,now,dt)
        if mode then return mode,p,sprint end
    end
    if not s.armed then return "order" end
    if now>=(s.huntAt or 0) then
        s.huntAt = now+0.8
        local p = c.lastSeenTimer>0 and c.lastSeen or Perception.NearestSpotted(bot.player.teamId,feet,4,100)
        s.hunt = nil
        if p and flat(feet,p)<105 and canGo(bot,feet,p,now) then s.hunt=p end
    end
    -- Combat checks throws and anti-vehicle targets before using s.hunt.
    if s.hunt and not Round.CanRoam(feet,s.hunt,now) then s.hunt = nil end
    if s.hunt and flat(feet,s.hunt)>7 then
        return "navigate",s.hunt,true
    end
    return nil
end

function Field.Cancel(bot,now)
    local s = bot.dakar
    if s.item then release(s,now) end
    if s.pending and s.pending.submitted then s.receipt=s.pending end
    s.pending,s.drop,s.auto = nil,nil,nil
    s.precise,s.pickupHeld=false,false
    s.use,s.hunt,s.follow,s.still,s.idleAt = nil,nil,nil,nil,nil
    s.captureHold,s.captureSiteKey,s.captureStrength,s.captureAt = nil,nil,nil,nil
end

-- Distinguish actual movement, combat stalls and legitimate use/revive
-- holds. Recovery is tied to displacement, independent of target changes.
function Field.Progress(bot,feet,now,mode,branch)
    local s,a,m = bot.dakar,bot.action,bot.move
    if s.item and not s.precise then
        s.alignedAt,s.usingAt = nil,nil
        if s.pending and s.pending.item.kind=="container" and not s.pending.interrupted and now<s.holdUntil then
            Resources.Metrics().boxInterrupted+=1
            s.pending.interrupted=true
        end
        if s.sent or s.backOut then release(s,now,8) end
    end
    s.branch, s.walking = branch, math.abs(m.forward)+math.abs(m.strafe)>0.1
    -- Round.Search owns progress and recovery for its resource route. Running
    -- the generic stationary recovery here as well caused two planners to
    -- reset the same route on overlapping timers.
    if branch == "Firestorm resource" then
        s.still,s.idleAt,s.recovery = nil,nil,0
        return
    end
    if s.rotating or mode=="owned" or a.fire or a.reload or a.throwGrenade
        or a.gadget1 or a.gadget2 or bot.passive or bot.order.kind=="stop" then
        s.still,s.idleAt = nil,nil
        return
    end
    if not s.still or flat(feet,s.still)>2.5 or math.abs(feet.y-s.still.y)>1.8 then
        s.still,s.idleAt,s.recovery = feet,now,0
        return
    end
    local elapsed = now-s.idleAt
    if elapsed>=2 and mode=="hold" then s.breakUntil = now+1.4 end
    if elapsed>=4 and elapsed>=(s.recovery or 0)+2 then
        s.recovery = elapsed
        Resources.Metrics().recover += 1
        if s.item then release(s,now,15) end
        s.resetNavigation,s.search,s.searchAt = true,nil,now
        s.retry = math.min(2,(s.retry or 0)+1)
        s.heading = (s.heading or 0)+1.35
        s.breakUntil = now+1.5
        if elapsed>=8 then
            if s.site and s.plan.recent then s.plan.recent[s.site.key] = now+30 end
            s.site,s.seeking,s.retry,s.idleAt = nil,false,0,now
            s.recovery = 0
        end
    end
end

return Field
