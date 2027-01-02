-- Aims the view at an enemy: lead from its measured velocity, hold-over for bullet drop from the gun's own ballistics,
-- a small human aim error that drifts to each new draw, and a damped closed-loop turn on the body's real forward.

local Perception = require('Perception')
local Behavior = require('../Behavior')

local Aiming = {}

Aiming.TURN_RATE = 4.0       -- radians per second the view may turn (closed loop on the body forward)
Aiming.PITCH_SIGN = 1.0      -- +1 = positive pitch looks up (desired pitch = atan2(dy, horizontal))
Aiming.ADS_RANGE = 4.0       -- past this a bot aims down sights; inside it, point-blank, it hip-fires
Aiming.AIM_ERROR_SIGMA = 0.015 -- radians of per-scan aim error

local SHOT_ERROR_SCALE = 0.45 -- scales DrawShotError so initial 3x spread aligns with AIM_ERROR_SIGMA
local BURST_SPREAD_PER_SHOT = 0.14 -- per-round automatic burst growth
local TWO_PI = 2 * math.pi
local PRO_AIM_ERROR = 5.0 -- Pro aim-error multiplier; applies to every target outside Firestorm

function Aiming.Wrap(angle)
    angle = math.fmod(angle, TWO_PI)
    return angle < 0 and angle + TWO_PI or angle
end

-- Pro's global aim-error weakening, composed with the launcher's Marksmanship
-- profile instead of replacing it. Firestorm is melee-only and stays at 1x.
function Aiming.ErrorScale()
    return Behavior.ProEnabled() and PRO_AIM_ERROR or 1.0
end

-- A normal draw (Box-Muller).
function Aiming.Normal(sigma)
    local u1 = math.max(math.random(), 1e-6)
    local u2 = math.random()
    return sigma * math.sqrt(-2 * math.log(u1)) * math.cos(TWO_PI * u2)
end

-- Turns the view toward the world point `point` at the turn rate, plain (no damping): the last-seen watch.
-- Returns the facing cosine of the body toward it and the flat distance, or nil when it is right here.
function Aiming.Watch(bot, me, point, deltaTime)
    local steer = bot.steer
    local feet = me.feet
    local lx, lz = point.x - feet.x, point.z - feet.z
    local lh = math.sqrt(lx * lx + lz * lz)
    if lh <= 1 then
        return nil, lh
    end
    -- (A spot, not a soldier: aimed at standing chest height.)
    local ldy = (point.y + Perception.ChestHeight(0)) - (feet.y + me.eyeHeight)
    local facing = (me.fwdX * lx + me.fwdZ * lz) / lh
    local cross = (me.fwdX * lz - me.fwdZ * lx) / lh
    local step = Aiming.TURN_RATE * deltaTime
    steer.viewYaw = Aiming.Wrap(steer.viewYaw + math.clamp(math.atan2(cross, facing), -step, step))
    steer.viewPitch += math.clamp(Aiming.PITCH_SIGN * math.atan2(ldy, lh) - steer.viewPitch, -step, step)
    return facing, lh
end

-- Aims the view at target (a snapshot entry) for this tick. Returns the aim: { distance (to the led aim point),
-- horizontal, dx, dy, dz (eye to aim point), yawError, commandedPitch }, or nil when the target is right on top of it.
function Aiming.Aim(bot, combat, me, target, deltaTime)
    local steer = bot.steer
    local profile = Behavior.For(bot.player.teamId)
    local reactionAxis = profile.reaction or 0.0
    local battleAxis = profile.battle or 0.0
    local driftScale = profile.aimDrift or 1.0
    local feet, position = me.feet, target.position
    local dx, dz = position.x - feet.x, position.z - feet.z
    -- Chest height by the target's live pose; its head when only the head shows over cover.
    local aimHeight = (combat.aimHead and combat.targetId == target.id) and Perception.EyeHeight(target.pose)
        or Perception.ChestHeight(target.pose)
    local dy = (position.y + aimHeight) - (feet.y + me.eyeHeight)
    local horizontal = math.sqrt(dx * dx + dz * dz)
    if horizontal < 1e-3 then
        return nil
    end
    -- Lead a moving target by the flight time and hold over for the drop (the gun's muzzle speed and gravity).
    local engaged = combat.engagedId == target.id
    if engaged then
        local flight = math.sqrt(horizontal * horizontal + dy * dy) / math.max(combat.bulletSpeed, 100)
        dx += combat.targetVelX * flight
        dz += combat.targetVelZ * flight
        dy += 0.5 * combat.bulletGravity * flight * flight
        horizontal = math.max(math.sqrt(dx * dx + dz * dz), 1e-3)
    end

    -- The aim error drifts to each new draw over ~0.17 s; snapping to it made the view shake with automatics.
    local ease = math.min(1, deltaTime * (5.0 + 2.0 * reactionAxis))
    combat.aimErrorYaw += (combat.aimErrorTargetYaw - combat.aimErrorYaw) * ease
    combat.aimErrorPitch += (combat.aimErrorTargetPitch - combat.aimErrorPitch) * ease
    -- A slow, continuous drift feels like a hand holding the sight. It is
    -- deliberately low frequency so automatic fire does not become frame noise.
    combat.aimDriftPhase = (combat.aimDriftPhase or 0.0) + deltaTime * (0.75 + 0.25 * battleAxis)
    local drift = 0.0035 * driftScale
    local driftYaw = math.sin(combat.aimDriftPhase) * drift
    local driftPitch = math.cos(combat.aimDriftPhase * 0.83) * drift * 0.72

    -- Closed loop on the live body forward against the target direction; positive cross(forward, dir) raises view yaw.
    local dirX, dirZ = dx / horizontal, dz / horizontal
    local facing = me.fwdX * dirX + me.fwdZ * dirZ
    local cross = me.fwdX * dirZ - me.fwdZ * dirX
    local yawError = math.atan2(cross, facing) + combat.aimErrorYaw + driftYaw
    -- Plus the learned pitch trim (the gun sits above the commanded aim) once sights are up, past ADS_RANGE.
    local distance = math.sqrt(horizontal * horizontal + dy * dy)
    local trim = distance > Aiming.ADS_RANGE and (combat.pitchTrim or 0) or 0
    local commandedPitch = math.clamp(Aiming.PITCH_SIGN * math.atan2(dy, horizontal)
        + combat.aimErrorPitch + driftPitch + trim, -1.4, 1.4)
    combat.aimPoint = vector.create(feet.x + dx, feet.y + me.eyeHeight + dy, feet.z + dz)
    local step = Aiming.TURN_RATE * deltaTime
    -- Damped (80 ms time constant; the full error per tick overshoots since the body trails a tick), plus the target's
    -- bearing rate as feed-forward so a mover isn't trailed. Capped at the turn rate.
    local gain = 1 - math.exp(-deltaTime / 0.08)
    local bearingRate = engaged and (dirX * combat.targetVelZ - dirZ * combat.targetVelX) / math.max(horizontal, 1) or 0
    local yawStep = (math.abs(yawError) > step and yawError or yawError * gain) + bearingRate * deltaTime
    steer.viewYaw = Aiming.Wrap(steer.viewYaw + math.clamp(yawStep, -step, step))
    local pitchDelta = commandedPitch - steer.viewPitch
    steer.viewPitch += math.clamp(math.abs(pitchDelta) > step and pitchDelta or pitchDelta * math.max(gain, 0.5), -step, step)

    return {
        distance = distance,
        horizontal = horizontal,
        dx = dx,
        dy = dy,
        dz = dz,
        yawError = yawError,
        commandedPitch = commandedPitch,
    }
end

-- Fire only once the aim is within about the target's size (half a torso's width, half a chest's height).
function Aiming.OnTarget(bot, aim)
    local range = math.max(aim.distance, 1)
    local yawTolerance = math.clamp(math.atan2(0.35, range), 0.012, 0.06)
    local pitchTolerance = math.clamp(math.atan2(0.45, range), 0.015, 0.07)
    return math.abs(aim.yawError) < yawTolerance and math.abs(bot.steer.viewPitch - aim.commandedPitch) < pitchTolerance
end

-- Draws a new human aim error (radians; the engine adds gun spread). Settles 3x->1x over ~0.6 s, grows with burst,
-- movement and the legacy local fire-pressure heuristic, smaller crouched/prone; x1 up to 30 m, x0.55 from 70 m.
-- Returns the sigma used. The pressure value is maintained by Tonga-Bots and is not BFV engine suppression.
function Aiming.DrawShotError(combat, automatic, distance, profile)
    local base = automatic and 0.009 or 0.007
    local burstStep = combat.burstShotsLeft > 0 and math.max(0, combat.burstShotIndex - 1) or 0
    local sigma = base
        * (1 + 2 * math.exp(-combat.settleTime / 0.6))
        * (1 + (automatic and BURST_SPREAD_PER_SHOT * burstStep * (1 - 0.5 * profile.aim) or 0))
        * (combat.movedLastTick and 1.6 or 1)
        * (1 + math.min(combat.targetSpeed, 8) * 0.08)
        * (combat.proneHold > 0 and 0.7 or combat.crouchHold > 0 and 0.85 or 1)
        * (1 + combat.suppression)
        * (0.90 + 0.12 * (profile.aimDrift or 1.0))
    local rangeSteady = 1 - 0.45 * math.clamp((distance - 30) / 40, 0, 1)
    local scaled = sigma * SHOT_ERROR_SCALE * rangeSteady * (profile.errorScale or 1.0) * Aiming.ErrorScale()
    combat.aimErrorTargetYaw = Aiming.Normal(scaled)
    combat.aimErrorTargetPitch = Aiming.Normal(scaled)
    return scaled
end

-- Shared reaction model. Targeting supplies the target's view cosine so a
-- threat already facing the Bot is confirmed faster than a peripheral target.
-- BFV has no engine suppression state, so this model uses only observable
-- target geometry and confirmation confidence.
function Aiming.ReactionDelay(distance, facingMe, profile, pace, confidence)
    local u = math.random()
    local near = math.clamp((distance - 8) / 16, 0, 1)
    local base = (0.20 + u * 0.15) * (1 - near) + (0.25 + u * 0.35 + distance * 0.004) * near
    local turnPenalty = 0.12 * math.clamp((1 - math.max(facingMe or 0.0, -1.0)) * 0.5, 0, 1)
    local confidencePenalty = 0.10 * (1 - math.clamp(confidence or 0.0, 0, 1))
    return (base + turnPenalty + confidencePenalty)
        * (pace or 1.0) * (profile.reactionScale or 1.0)
end

return Aiming
