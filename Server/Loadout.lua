-- Build a complete legal loadout before deployment, then replace defaults explicitly, including empty slots.
local Config = require('../Shared/Config')
local ServerRules = require('ServerRules')
local Log = require('Log')

local Loadout = {}
local EMPTY_NAMES = { [0] = 'NoPrimaryWeapon', [1] = 'NoSecondaryWeapon', [2] = 'NoGadget1',
    [5] = 'NoGadget2', [6] = 'NoGrenadeWeapon', [7] = 'NoMeleeWeapon' }
local function nameOf(weapon)
    return ServerRules.AssetName(weapon)
end
local function isEmptyChoice(weapon)
    return ((nameOf(weapon):match('[^/]+$') or ''):find('^No') ~= nil)
end

local function usable(weapon)
    local name = nameOf(weapon)
    return not name:find('Z_Obsolete', 1, true) and not name:find('/BF1_', 1, true)
end

local function emptyWeapon(slot, snapshot)
    local name = 'Gameplay/Weapons/Common/' .. (EMPTY_NAMES[slot] or 'NoGadget1')
    local raw = ResourceManager:SearchForDataContainer(name)
    local isUnlock = false
    if raw then
        pcall(function()
            isUnlock = raw:Is('SoldierWeaponUnlockAsset')
        end)
    end
    if raw and isUnlock then
        -- These canonical assets contain no usable weapon. Their GUID may still be listed in a
        -- category the server disabled, which must not make a banned slot impossible to clear.
        return SoldierWeaponUnlockAsset(raw)
    end
    -- Some runtime builds expose the same common asset through a generic
    -- DataContainer wrapper whose Is() type name is not available to plugins.
    -- The path is fixed to an inert No... asset, so a successful cast is safe.
    if raw then
        local ok, cast = pcall(SoldierWeaponUnlockAsset, raw)
        if ok and cast then
            return cast
        end
    end
    return nil
end

local function pickOption(options, class, slot, randomize)
    if not randomize then
        return options[1]
    end
    if slot == 2 then
        local notAir = {}
        for _, weapon in ipairs(options) do
            if not nameOf(weapon):find('AntiAir', 1, true) then
                table.insert(notAir, weapon)
            end
        end
        if #notAir > 0 then
            options = notAir
        end
    elseif slot == 5 then
        local roll = math.random(0, 2)
        local prefer = (class == 'Assault' or class == 'Support') and roll == 0 and 'AntiTank_Mine'
            or class == 'Assault' and roll == 1 and 'LungeMine'
            or class == 'Recon' and roll ~= 2 and 'SpawnBeacon' or nil
        local preferred = {}
        for _, weapon in ipairs(options) do
            if prefer and nameOf(weapon):find(prefer, 1, true) then
                table.insert(preferred, weapon)
            end
        end
        if #preferred > 0 then
            options = preferred
        end
    end
    return options[math.random(#options)]
end

function Loadout.Build(kit, class, firestorm, snapshot)
    if not snapshot then
        return nil
    end
    local customization = CustomizeSoldierData()
    local randomized = { [7] = true }
    for _, slot in ipairs(Config.LoadoutSlots) do
        randomized[slot] = true
    end
    local names, summary = {}, {}
    local hasFirearm, hasMelee = false, false
    local parts = kit.WeaponTable and kit.WeaponTable.UnlockParts
    if not parts or #parts == 0 then
        return nil
    end
    local nativeDakar = firestorm and nameOf(kit):lower():match("_dakar$") ~= nil
    for index, part in ipairs(parts) do
        local slot = index - 1
        -- The Dakar kit owns the objective and squad utility entries.
        -- NoGadget1 is not an empty choice for either of these slots.
        if nativeDakar and (slot == 8 or slot == 10) then continue end
        local options, empty = {}, nil
        local hasWeapon = false
        for _, raw in ipairs(part.SelectableUnlocks or {}) do
            if raw:Is('SoldierWeaponUnlockAsset') then
                hasWeapon = true
                local weapon = SoldierWeaponUnlockAsset(raw)
                if usable(weapon) and isEmptyChoice(weapon) then
                    -- Kit-provided empty choices are safe regardless of the category metadata
                    -- attached to their GUID. They do not grant a weapon to the bot.
                    empty = empty or weapon
                elseif usable(weapon) and ServerRules.WeaponAllowed(snapshot, weapon, slot) then
                    if not firestorm or slot == 7 then
                        table.insert(options, weapon)
                    end
                end
            end
        end
        if hasWeapon then
            local pick = nil
            if #options > 0 then
                pick = pickOption(options, class, slot, randomized[slot] == true)
                -- Count real choices before inserting the inert No... assets. Ammo readings
                -- can disappear during a weapon switch and must never decide the role.
                if slot == 0 or slot == 1 then
                    hasFirearm = true
                elseif slot == 7 then
                    hasMelee = true
                end
            end
            pick = pick or empty or emptyWeapon(slot, snapshot)
            if not pick then
                Log.Limited('rules empty slot', 'No legal equipment or empty placeholder for slot ' .. slot .. '. Deployment waits.')
                return nil
            end
            local entry = UnlockWeaponAndSlot()
            entry.slot, entry.weapon = slot, pick
            customization.weapons:add(entry)
            names[slot] = nameOf(pick)
            table.insert(summary, slot .. ':' .. (names[slot]:match('[^/]+$') or '?'))
        end
    end
    -- ApplyCustomization in V9 ignores removeAllExistingWeapons and activeSlot. The explicit No... entries matter.
    local meleeOnly = hasMelee and not hasFirearm and not firestorm
    customization.activeSlot = (firestorm or meleeOnly) and WeaponSlot.WeaponSlot_7 or WeaponSlot.WeaponSlot_0
    return { customization = customization, names = names, summary = table.concat(summary, ' '),
        hasMelee = hasMelee, meleeOnly = meleeOnly,
        snapshot = snapshot, kit = kit, class = class, firestorm = firestorm }
end

function Loadout.Apply(bot, soldier, plan)
    soldier:ApplyCustomization(plan.customization)
    bot.loadoutNames = plan.names
    bot.rulesMelee, bot.meleeOnly = plan.hasMelee, plan.meleeOnly
end

return Loadout
