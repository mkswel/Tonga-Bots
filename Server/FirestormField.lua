-- Firestorm-only ground decisions. Equipment comes from the live soldier.
-- An interaction is a request, never proof of an inventory change.
local Resources = require('FirestormResources')
local Round = require('FirestormRound')
local Doors = require('Movement/Doors')
local Steering = require('Movement/Steering')
local Water = require('Movement/Water')
local Perception = require('Combat/Perception')
local Field = {}

local function flat(a,b)
    return math.sqrt((a.x-b.x)^2+(a.z-b.z)^2)
end

local function rounds(w)
    if not w or type(w.primaryAmmo) ~= "number" then return 0 end
    return math.max(0,w.primaryAmmo)+math.max(0,w.secondaryAmmo or 0)
end

local function weaponName(w)
    local d = w.data
    if d and d:Is("ArmorPlateData") then return "ArmorPlate" end
    if d and d:Is("HealingItemData") then return "HealingItem" end
    if d and SoldierWeaponData and d:Is("SoldierWeaponData") then
        d = SoldierWeaponData(d)
        local firing = d.WeaponFiring
        local primary = firing and firing.PrimaryFire
        local shot = primary and primary.Shot
        if shot and shot.ProjectileData and shot.ProjectileData:Is("MissileEntityData") then
            return "Launcher_AntiTank"
        end
    end
    return d and (d.Name or d.name) or w.name
end

local function inspect(bot, list, now)
    local s = bot.dakar
    local inv = s.inv
    inv.nextRead = now + 0.36 + bot.player.id%7*0.025
    inv.gadget, inv.throwable, inv.plate, inv.medicine = 0,0,nil,nil
    local total = 0
    bot.loadoutNames = bot.loadoutNames or {}
    for slot=0,8 do
        if slot==7 then continue end
        local w = list and list[slot+1]
        local n = rounds(w)
        total += n
        if w and (inv.data[slot] ~= w.data or not inv.checked[slot]) then
            local ok,name = pcall(weaponName,w)
            inv.data[slot],inv.checked[slot] = w.data,true
            bot.loadoutNames[slot] = ok and type(name)=="string" and name or nil
            if bot.combat.weaponInfo then bot.combat.weaponInfo[slot] = nil end
            if bot.antiTank and (slot==2 or slot==5) then bot.antiTank.missile = nil end
            if bot.grenades and (slot==5 or slot==6) then
                bot.grenades.info,bot.grenades.launcherInfo = nil,nil
            end
        elseif not w and inv.checked[slot] then
            inv.data[slot], inv.checked[slot], bot.loadoutNames[slot] = nil,nil,nil
        end
        if n>0 and slot>1 then
            local name = string.lower(bot.loadoutNames[slot] or ""):gsub("[^a-z0-9]","")
            if name:find("armorplate",1,true) or name:find("armourplate",1,true) then
                inv.plate = slot
            elseif name:find("healingitem",1,true) or name:find("dakarsyringe",1,true) then
                inv.medicine = slot
            elseif slot==6 then inv.throwable = n
            elseif slot==2 or slot==5 then inv.gadget += n end
        end
    end
    inv.total = total
    if inv.ammoAtPickup and inv.rounds<inv.ammoAtPickup then inv.ammoAtPickup=nil end
    local attempt = s.pending
    if attempt then
        if total>attempt.total or inv.guns>attempt.guns then
            Resources.Metrics().confirmed += 1
            local kind = attempt.item.kind
            attempt.item.blocked = now+65
            s.cool[kind] = now+45
            if kind=="armor" then s.plateUntil = now+12 end
            if kind=="ammo" then inv.ammoAtPickup = inv.rounds end
            if kind=="vest" or kind=="backpack" then s.cool[kind] = math.huge end
            s.pending = nil
        elseif now>=attempt.untilAt then
            s.pending = nil
        end
    end
end

function Field.Prepare(bot,soldier,now)
    local s = bot.dakar
    if not s.inv then
        s.inv,s.cool = {nextRead=0,data={},checked={}},{}
        s.fieldAt = now+bot.player.id%11*0.035
    end
    local inv = s.inv
    inv.health = Perception.HealthFraction(soldier.health,soldier.maxHealth)
    -- The native weapons list can allocate. Poll it slowly while searching.
    -- Recheck on firing/selection and pending pickup transitions.
    local wc = soldier.weaponsComponent
    local current = wc and wc.currentWeaponSlot
    if now>=inv.nextRead or current~=inv.current or (not wc and s.armed) or
        (s.armed and current==inv.wanted and rounds(wc and wc.currentWeapon)==0) then
        local list = wc and wc.weapons
        local a,b = rounds(list and list[1]),rounds(list and list[2])
        inv.current = current
        inv.guns = (a>0 and 1 or 0)+(b>0 and 1 or 0)
        inv.rounds = a+b
        inv.wanted = a>0 and 0 or (b>0 and 1 or nil)
        inspect(bot,list,now)
    end
    s.armed = inv.guns>0
    bot.combat.firestormArmed = s.armed
    if not s.armed then
        bot.combat.closingIn,bot.combat.engagedId,bot.combat.burstShotsLeft = false,nil,0
        if bot.grenades then bot.grenades.timer = 0 end
    end
end

local function score(s,kind,now)
    local inv = s.inv
    if (s.cool[kind] or 0)>now then return end
    if kind=="weapon" or kind=="sidearm" then
        if not s.armed then return -2400 end
        return
    elseif kind=="ammo" then
        if not inv.ammoAtPickup and inv.rounds<60 then return -400 end
    elseif kind=="health" then
        if not inv.medicine then return inv.health<0.75 and -1400 or -100 end
    elseif kind=="armor" then
        if not inv.plate then return -300 end
    elseif kind=="vest" then return -500
    elseif kind=="gadget" then
        if inv.gadget==0 then return -80 end
    elseif kind=="throwable" then
        if inv.throwable==0 then return -80 end
    elseif kind=="backpack" or kind=="container" then return 0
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
    s.reachAt,s.obstructed = nil,nil
    s.fieldAt = now+0.35
    s.resetNavigation = true
end

local function canGo(bot,feet,point,now)
    return Round.CanRoam(feet,point,now)
        and not Game:IsOutsideCombatArea(point,bot.player.teamId) and not Water.IsDeep(point)
end

local function pickup(bot,tf,now,dt)
    local s,feet = bot.dakar,tf.trans
    if not s.item and now>=s.fieldAt and not s.pending then
        s.fieldAt = now+0.55+bot.player.id%5*0.05
        s.item = Resources.Nearby(s,feet,now,score,Round.CanRoam)
        if s.item then
            s.resetNavigation, s.stallAt, s.itemAt = true,now,now
        end
    end
    local item = s.item
    if not item then return end
    local p = item.at
    if item.owner~=s or not Resources.Available(item,now) or now-s.itemAt>16
        or not Round.CanRoam(feet,p,now) then
        release(s,now,8)
        return
    end
    item.reserved = now+2
    local d = flat(feet,p)
    local dy = p.y-feet.y
    local close = d<1.65 and math.abs(dy)<1.45
    if close and not s.usingAt and now>=(s.reachAt or 0) then
        s.reachAt = now+0.6
        s.obstructed = Perception.IsSightBlocked(feet+vector.create(0,1.3,0),p+vector.create(0,0.35,0))
    end
    if close and not s.obstructed then
        local dx,dz = p.x-feet.x,p.z-feet.z
        Steering.Face(bot,tf,dx,dz,dt)
        bot.steer.viewPitch = math.clamp(math.atan2(dy-1.3,math.max(0.2,d)),-1.35,0.75)
        s.usingAt = s.usingAt or now
        local elapsed = now-s.usingAt
        if elapsed < (item.kind=="container" and 3.5 or 1.05) then
            if elapsed>=0.18 then
                if not s.sent then
                    s.sent = true
                    s.pending = {item=item,total=s.inv.total,guns=s.inv.guns,untilAt=now+(item.kind=="container" and 4 or 2)}
                    Resources.Metrics().attempts += 1
                    s.inv.nextRead = now+0.25
                    s.cool[item.kind] = now+12
                end
                bot.action.interact = true
            end
            return "owned","Firestorm pickup"
        end
        -- Allow time for the server to remove a consumed entity. Never
        -- keep exchanging the two weapons dropped at the same location.
        local kind = item.kind
        s.cool[kind] = math.max(s.cool[kind] or 0, now+(kind=="unknown" and 4 or 12))
        if kind=="armor" then s.plateUntil = now+12 end
        release(s,now,35)
        return
    end
    if not s.best or d<s.best-0.8 then s.best,s.stallAt = d,now end
    if now-s.stallAt>5 then
        release(s,now,16)
        return
    end
    if (not s.approachAt or now>=s.approachAt) and Round.LocalSlot(s,now) then
        s.approachAt = now+1.2
        local waypoint = p
        -- Approach an indoor target through a nearby door on its floor.
        -- The normal path follower opens the leaf as it crosses the sill.
        if s.door==nil and (d>3 or s.obstructed) and Doors.NearestInfo then
            local door = Doors.NearestInfo(p,12)
            if door then
                local side = (feet.x-door.x)*door.fx + (feet.z-door.z)*door.fz
                local inside = (p.x-door.x)*door.fx + (p.z-door.z)*door.fz
                if side*inside<0 and flat(feet,door.position)<d+6 then
                    s.door = door.position
                    Resources.Metrics().doors += 1
                end
            end
        end
        if s.door and flat(feet,s.door)<1.65 and math.abs(s.door.y-feet.y)<1.7 then s.door = false end
        if s.door then waypoint = s.door end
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
    if use.slot then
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
    if bot.order.kind=="stop" then return "order" end
    if bot.revive and (bot.revive.started or Round.CanRoam(feet,bot.revive.position,now)) then
        if (not target and owner.revive()) or (target and owner.reviveUnderFire()) then
            return "owned","Firestorm revive"
        end
    end
    local weak = s.inv.health<0.3
    if (not s.armed or weak) and (distance<24 or hurt) then
        local threat = target and target.position or c.lastSeen
        if threat then
            local retreat = escape(bot,feet,threat,now)
            if retreat then return "navigate",retreat,true end
        end
    end
    if (target or hurt) and s.use then s.use = nil end
    if not target and not hurt and not s.usingAt and sustain(bot,soldier,now) then
        return "owned","Firestorm treatment"
    end
    local anchor = formation(bot,alive,feet,now)
    if anchor and (not s.armed or distance>25) then
        return "navigate",anchor,true
    end
    if s.armed and target then
        local wc = soldier.weaponsComponent
        if not wc then return "order" end
        if wc.currentWeaponSlot~=s.inv.wanted then
            bot.action.selectWeapon = s.inv.wanted+1
            return "order"
        end
        -- Do not leave a working path for an indefinite aim/cover hold.
        if now<(s.breakUntil or 0) then return "order" end
        if distance>55 and canGo(bot,feet,target.position,now) then
            return "navigate",target.position,true
        end
        return nil -- normal calibrated aiming, firing and gadget decisions
    end
    if bot.order.kind=="objective" or bot.order.kind=="roam" then
        local mode,p,sprint = pickup(bot,tf,now,dt)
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
    return nil
end

function Field.Cancel(bot,now)
    local s = bot.dakar
    if s.item then release(s,now) end
    s.use,s.hunt,s.follow,s.still,s.idleAt = nil,nil,nil,nil,nil
end

-- Distinguish actual movement, combat stalls and legitimate use/revive
-- holds. Recovery is tied to displacement, independent of target changes.
function Field.Progress(bot,feet,now,mode,branch)
    local s,a,m = bot.dakar,bot.action,bot.move
    s.branch, s.walking = branch, math.abs(m.forward)+math.abs(m.strafe)>0.1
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
