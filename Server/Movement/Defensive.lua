-- Timed infantry decisions shared by navigation and combat.
local Defensive = {}

function Defensive.CancelSlide(state)
    state.sprintTime, state.slideTimer, state.slideRolled = 0.0, 0.0, false
    state.sprintFeet = nil
end

-- One draw per uninterrupted run. A committed cover dash is a separate
-- opportunity, but it still has to spend a full second sprinting.
function Defensive.SlideDecision(state, deltaTime, conditions, randomValue)
    state.slideCooldown = math.max(0.0, (state.slideCooldown or 0.0) - deltaTime)
    local dash = conditions.dash == true
    if state.slideDash ~= dash or state.slideTimer == nil then
        Defensive.CancelSlide(state)
        state.slideDash = dash
    end
    if not conditions.sprinting or not conditions.forward or not (conditions.clear or dash)
        or conditions.grounded == false or conditions.blocked then
        Defensive.CancelSlide(state)
        return false
    end

    -- Two short crouch presses with a release between them. Never hold to prone.
    if state.slideTimer > 0 then
        state.slideTimer = math.max(0, state.slideTimer - deltaTime)
        return state.slideTimer > 0, state.slideTimer > 0.18 or (state.slideTimer > 0 and state.slideTimer <= 0.10)
    end
    state.sprintTime += deltaTime
    if state.slideCooldown > 0 or state.sprintTime + 1e-6 < 1.0 or state.slideRolled then
        return false
    end
    state.slideRolled = true
    local chance = dash and 0.68 or 0.26
    if (randomValue or math.random)() >= chance then
        return false
    end
    state.slideTimer, state.slideCooldown = 0.26, 2.5
    return true, true
end

function Defensive.Clear(combat)
    return not combat or (not combat.targetVisible and (combat.lastSeenTimer or 0) <= 0 and (combat.attackerTimer or 0) <= 0)
end

function Defensive.IndoorChance(profile, combat, distance)
    if distance < 10.0 or distance > 140.0 or not profile or not Defensive.Clear(combat) then
        return 0.0
    end
    return 0.58 + 0.22 * math.clamp(profile.cover or 0.0, -1.0, 1.0)
end

return Defensive
