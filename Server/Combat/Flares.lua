-- Recon bots fire the flare gun (gadget slot 2 or 5, its loadout name contains "Flare") at a visible enemy to spot
-- it for the team. The game's flare mechanic does the marking; this aims, draws the gun and pulls the trigger.
-- Pro additions are disabled in Firestorm.

local Behavior = require('../Behavior')
local Clock = require('../Clock')
local Log = require('../Log')
local Stats = require('../Stats')
local Aiming = require('Aiming')
local Weapon = require('Weapon')
local Perception = require('Perception')

local Flares = {}

local WINDOW = 6.0      -- s max for one shot (draw, deploy, fire, back)
local FIRE_UNTIL = 5.0  -- s to get the shot off
local COOLDOWN = 40.0   -- s between flare shots (the flare burns ~20 s)
local RETRY_CD = 15.0   -- s when the shot never left the tube
local RANGE_MIN = 12.0
local RANGE_MAX = 80.0
local PITCH_UP = 0.32   -- rad above the line to the target (the flare arcs up and floats down)

-- Which of the bot's gadget slots holds the flare gun (its loadout names).
local function flareSlot(bot)
    for _, slot in ipairs({ 2, 5 }) do
        local name = bot.loadoutNames and bot.loadoutNames[slot]
        if name and name:find("Flare", 1, true) then
            return slot
        end
    end
    return nil
end

-- Fires one flare at a visible enemy this tick. True while the shot runs (the view is the flare's).
function Flares.Update(bot, soldier, me, alive, deltaTime)
    if not Behavior.ProEnabled() then
        bot.flare = nil
        return false
    end
    if bot.meleeOnly then
        return false
    end
    local state = bot.flare
    if not state then
        state = { cooldown = 0, timer = 0, slot = nil, point = nil, inHandAt = nil, firedAt = nil, countBefore = -1 }
        bot.flare = state
    end
    state.cooldown = math.max(0, state.cooldown - deltaTime)
    if state.timer <= 0 then
        if bot.kitClass ~= "Recon" or bot.player.inVehicle or state.cooldown > 0 then
            return false
        end
        local slot = flareSlot(bot)
        if not slot or Weapon.SlotRounds(soldier, slot) <= 0 then
            return false
        end
        local combat = bot.combat
        local target = combat and combat.targetVisible and Perception.Find(alive, combat.targetId)
        if not target then
            return false
        end
        local dx, dz = target.position.x - me.feet.x, target.position.z - me.feet.z
        local d = math.sqrt(dx * dx + dz * dz)
        if d < RANGE_MIN or d > RANGE_MAX then
            return false
        end
        state.slot = slot
        state.point = target.position + vector.create(0, Perception.ChestHeight(target.pose), 0)
        state.timer = WINDOW
        state.inHandAt, state.firedAt = nil, nil
        state.countBefore = Weapon.SlotRounds(soldier, slot)
        Stats.Add("flaresStarted")
        Log.Limited("flare", string.format("%s firing a flare at %s (%.0f m)", bot.name, tostring(target.player.name), d))
    end
    state.timer -= deltaTime
    local elapsed = WINDOW - state.timer
    local action = bot.action
    local tx, tz = state.point.x - me.feet.x, state.point.z - me.feet.z
    local th = math.max(math.sqrt(tx * tx + tz * tz), 0.5)
    local facing = (me.fwdX * tx + me.fwdZ * tz) / th
    local cross = (me.fwdX * tz - me.fwdZ * tx) / th
    local steer = bot.steer
    local step = Aiming.TURN_RATE * 1.5 * deltaTime
    steer.viewYaw = Aiming.Wrap(steer.viewYaw + math.clamp(math.atan2(cross, facing), -step, step))
    local pitch = Aiming.PITCH_SIGN * (math.atan2(state.point.y - (me.feet.y + 1.6), th) + PITCH_UP)
    steer.viewPitch += math.clamp(pitch - steer.viewPitch, -step, step)
    bot.move.forward, bot.move.strafe, bot.move.sprint = 0, 0, false

    local weapons = soldier.weaponsComponent
    local inHand = weapons ~= nil and weapons.currentWeaponSlot == state.slot
    if inHand and not state.inHandAt then
        state.inHandAt = elapsed
    end
    local tap, first = math.fmod(elapsed, 0.5) < 0.15, state.slot <= 2
    if not inHand and not state.firedAt and elapsed < FIRE_UNTIL - 1 then
        action.gadget1, action.gadget2 = tap and first, tap and not first
    end
    local weapon = weapons and weapons.weapons and weapons.weapons[state.slot + 1]
    local loadedNow = weapon and weapon.primaryAmmo or 0
    local reloading = weapon and weapon.isReloading == true
    local drawn = weapon and weapon.weaponState and weapon.weaponState > Weapon.STATE_ALT_DEPLOY
    local heldRead = inHand and state.inHandAt and elapsed > state.inHandAt + 0.3
    local loaded = heldRead and drawn and loadedNow > 0 and not reloading
    if not state.firedAt and elapsed > 1.2 and elapsed < FIRE_UNTIL and facing > 0.98 and loaded then
        state.firedAt = elapsed
    end
    action.fire = state.firedAt ~= nil and elapsed < state.firedAt + 0.15
    local endAt = state.firedAt and state.firedAt + 0.8 or FIRE_UNTIL
    if elapsed >= endAt then
        action.selectWeapon = bot.combat.onSidearm and 2 or 1
    end
    if elapsed >= endAt + 0.15 or elapsed >= WINDOW then
        local after = Weapon.SlotRounds(soldier, state.slot)
        local left = after >= 0 and state.countBefore >= 0 and after < state.countBefore
        state.cooldown = left and COOLDOWN or RETRY_CD
        Stats.Add(left and "flaresFired" or "flaresNotFired")
        state.timer = 0
        return false
    end
    return true
end

return Flares
