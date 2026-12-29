-- Read the applied BFV equipment rules and GUID dependencies as the native loadout validator does.
-- Only plain Lua data survives a level change. No launcher files or network bridge are involved.

local Log = require('Log')

local ServerRules = {}
local CATEGORY_FIELDS = {
    'EnableMeleeWeapons', 'EnableShotguns', 'EnableHandguns', 'EnableExplosives',
    'EnableLightMachineGun', 'EnableSubMachineGun', 'EnableSemiAutoRifle', 'EnableSingleActionRifle',
    'EnableGadgets', 'EnableWeaponsForAll', 'EnableBoltActionCarbines', 'EnablePistolCarbines',
    'EnableMediumMachineGuns', 'EnableAntiMaterielRifles', 'EnableAssaultRifles', 'EnableSelfLoadingRifles',
    'EnableAntiVehicleLaunchers', 'EnableAntiInfantryLaunchers', 'EnableAmmoSupplyGadgets',
    'EnableHealingSupplyGadgets', 'EnableSelfHealGadgets', 'EnableHandGrenades', 'EnableBuildTools',
    'EnableReinforcementGadget',
}
local KIT_FIELDS = { Assault = 'Kit1Enabled', Medic = 'Kit2Enabled', Support = 'Kit3Enabled', Recon = 'Kit4Enabled',
    Tanker = 'Kit5Enabled', Pilot = 'Kit6Enabled' }
local PRIMARY_FIELDS = {
    'EnableAssaultRifles', 'EnableSemiAutoRifle', 'EnableBoltActionCarbines', 'EnableSubMachineGun',
    'EnableLightMachineGun', 'EnableMediumMachineGuns', 'EnableShotguns', 'EnableAntiMaterielRifles',
    'EnableSingleActionRifle', 'EnablePistolCarbines', 'EnableSelfLoadingRifles', 'EnableWeaponsForAll',
}
local GADGET_FIELDS = {
    'EnableGadgets', 'EnableExplosives', 'EnableAntiVehicleLaunchers', 'EnableAntiInfantryLaunchers',
    'EnableAmmoSupplyGadgets', 'EnableHealingSupplyGadgets', 'EnableSelfHealGadgets', 'EnableHandGrenades',
    'EnableBuildTools', 'EnableReinforcementGadget',
}
local dependencies, incompatible, current = nil, nil, nil
local revision, warned = 0, false
local lastAppliedLogRevision = 0

local function property(object, ...)
    if object == nil then
        return nil
    end
    for _, name in ipairs({ ... }) do
        local ok, value = pcall(function()
            return object[name]
        end)
        if ok and value ~= nil then
            return value
        end
    end
    return nil
end

local function guid(value)
    if value == nil then
        return nil
    end
    local text = tostring(value):lower()
    -- Reflected Guid values are not consistent across TONGA builds. Some stringify as
    -- a plain UUID, while others include a type prefix. Keep the final 32 hex digits.
    local hex = text:gsub('[^0-9a-f]', '')
    if #hex >= 32 then
        return hex:sub(-32)
    end
    return text:gsub('[{}%-]', '')
end

local function assetGuid(asset)
    local value = property(asset, 'instanceGuid', 'InstanceGuid', 'guid', 'Guid', 'unlockGuid', 'UnlockGuid')
    return guid(value)
end

local function assetName(asset)
    return tostring(property(asset, 'Name', 'name') or '')
end

local function eachGuid(value, callback)
    if value == nil then
        return
    end
    local valueType = type(value)
    if valueType == 'string' or valueType == 'number' then
        callback(value)
        return
    end
    local count = 0
    local ok = pcall(function()
        for _, id in ipairs(value) do
            count += 1
            callback(id)
        end
    end)
    if not ok or count == 0 and valueType ~= 'table' then
        callback(value)
    end
end

local function booleanSetting(value)
    -- SyncedBFSettings can be a sparse override map, and the native/TONGA bridge may expose
    -- bools as numeric or serialized flags. Unset kit and weapon switches use their enabled default.
    if value == nil or value == true or value == 1 or value == '1' then
        return true
    end
    if value == false or value == 0 or value == '0' then
        return false
    end
    return nil
end

local function errorDetail(stage, reason)
    local detail = tostring(reason):gsub('[\r\n]+', ' ')
    -- Luau often prefixes a runtime exception with the script's absolute path.
    -- Keep the actionable message without copying a user's directory into logs.
    detail = detail:match(':%d+:%s*(.+)$') or detail
    if #detail > 180 then
        detail = detail:sub(1, 177) .. '...'
    end
    return stage .. ' failed (' .. detail .. ')'
end

local function readSetting(field)
    if not Settings then
        return nil, 'Settings.Get is unavailable'
    end
    local getterOk, getter = pcall(function()
        return Settings.Get
    end)
    if not getterOk then
        return nil, errorDetail('Settings.Get lookup', getter)
    end
    if type(getter) ~= 'function' then
        return nil, 'Settings.Get is unavailable'
    end

    -- TONGA's native API uses the SyncedBFSettings group and one field name.
    -- Passing a dotted key as the first argument makes it search for a group
    -- named "SyncedBFSettings.EnableShotguns". Some builds also expose the
    -- one-argument group object, so keep that fallback for sparse settings.
    local function scalar(value)
        local valueType = type(value)
        return value == nil or valueType == 'boolean' or valueType == 'number' or valueType == 'string'
    end
    local group, name = 'SyncedBFSettings', field
    local function fromGroup(groupValue)
        if groupValue == nil then
            return nil, false
        end
        local ok, value = pcall(function()
            return groupValue[name]
        end)
        if ok and value ~= nil and scalar(value) then
            return value, true
        end
        ok, value = pcall(function()
            return groupValue[field]
        end)
        if ok and value ~= nil and scalar(value) then
            return value, true
        end
        return nil, false
    end

    local staticOk, staticValue = pcall(getter, group, name)
    if staticOk and scalar(staticValue) and staticValue ~= nil then
        return staticValue
    end
    local methodOk, methodValue = pcall(getter, Settings, group, name)
    if methodOk and scalar(methodValue) and methodValue ~= nil then
        return methodValue
    end

    -- Older TONGA builds expose the same API as Get(group), returning a settings
    -- object. Keep this fallback for those builds and for an unset field, where
    -- the two-argument form legitimately returns nil.
    local groupStaticOk, groupStatic = pcall(getter, group)
    if groupStaticOk then
        local value, found = fromGroup(groupStatic)
        if found then
            return value
        end
        if groupStatic ~= nil and not scalar(groupStatic) then
            return nil
        end
    end
    local groupMethodOk, groupMethod = pcall(getter, Settings, group)
    if groupMethodOk then
        local value, found = fromGroup(groupMethod)
        if found then
            return value
        end
        if groupMethod ~= nil and not scalar(groupMethod) then
            return nil
        end
    end
    if methodOk and scalar(methodValue) then
        return methodValue
    end
    if staticOk and scalar(staticValue) then
        return staticValue
    end
    local reason = not staticOk and staticValue or not methodOk and methodValue or groupStatic
    return nil, errorDetail('Settings:Get ' .. group .. '/' .. name, reason or 'setting is unavailable')
end

local function readDatabase()
    local container = ResourceManager:SearchForDataContainer('GameConfigurations/CustomGamesWeaponSettings')
    if not container or not container:Is('CustomGamesWeaponSettingsAsset') then
        return false, 'weapon dependency asset is unavailable'
    end
    local database = CustomGamesWeaponSettingsAsset(container)
    local rules = property(database, 'WeaponSettings', 'weaponSettings')
    if not rules or #rules == 0 then
        return false, 'weapon dependency list is empty'
    end
    local byGuid, conflicts = {}, {}
    for _, raw in ipairs(rules) do
        local rule = CustomGamesWeaponSetting(raw)
        local entry = {
            category = property(rule, 'Dependency', 'dependency'),
            inverted = property(rule, 'InvertedDependency', 'invertedDependency'),
            additional = {}
        }
        for _, rawExtra in ipairs(property(rule, 'AdditionalDependencies', 'additionalDependencies') or {}) do
            local extra = UnlockDependency(rawExtra)
            local any = {}
            for _, category in ipairs(property(extra, 'DependsOnAnyOfThese', 'dependsOnAnyOfThese') or {}) do
                table.insert(any, category)
            end
            local extraGuids = property(extra, 'WeaponUnlockGuids', 'weaponUnlockGuids')
            eachGuid(extraGuids, function(id)
                local key = guid(id)
                if key then
                    entry.additional[key] = entry.additional[key] or {}
                    table.insert(entry.additional[key], any)
                end
            end)
        end
        eachGuid(property(rule, 'WeaponUnlockGuids', 'weaponUnlockGuids'), function(id)
            local key = guid(id)
            if key then
                byGuid[key] = byGuid[key] or entry
            end
        end)
        eachGuid(property(rule, 'IncompatibleWeaponUnlockGuids', 'incompatibleWeaponUnlockGuids'), function(id)
            local key = guid(id)
            if key then
                conflicts[key] = conflicts[key] or {}
                table.insert(conflicts[key], entry.category)
            end
        end)
    end
    local count = 0
    for _ in pairs(byGuid) do
        count += 1
    end
    if count == 0 then
        return false, 'weapon dependency list contains no GUIDs'
    end
    dependencies, incompatible = byGuid, conflicts
    return true
end

local function categoryEnabled(snapshot, category)
    if category == 25 then -- WeaponCategorySetting_AlwaysAvailable
        return true
    end
    local field = CATEGORY_FIELDS[category]
    return field ~= nil and snapshot[field] == true
end

local function allEnabled(snapshot, fields)
    for _, field in ipairs(fields) do
        if snapshot[field] ~= true then
            return false
        end
    end
    return true
end

-- A GUID missing from the dependency asset must not become a bypass when the host has
-- changed equipment rules. Known GUIDs still use the native dependency semantics above.
-- For an unknown slot, only the fully unrestricted default is safe. Empty placeholders
-- are selected separately by Loadout and do not enter this fallback.
local function unknownWeaponAllowed(snapshot, slot)
    if slot == nil then
        return true
    end
    if slot == 7 then
        return snapshot.EnableMeleeWeapons == true
    end
    if slot == 1 then
        return snapshot.EnableHandguns == true
    end
    if slot == 0 then
        return allEnabled(snapshot, PRIMARY_FIELDS)
    end
    if slot == 2 or slot == 3 or slot == 4 or slot == 5 or slot == 6 then
        return allEnabled(snapshot, GADGET_FIELDS)
    end
    return false
end

function ServerRules.Reset()
    dependencies, incompatible, current = nil, nil, nil
    warned = false
    lastAppliedLogRevision = 0
    revision += 1
end

local function disabledSummary(snapshot)
    local disabled = {}
    for _, field in ipairs(CATEGORY_FIELDS) do
        if snapshot[field] == false then
            table.insert(disabled, field)
        end
    end
    for class, field in pairs(KIT_FIELDS) do
        if snapshot[field] == false then
            table.insert(disabled, class .. ':' .. field)
        end
    end
    table.sort(disabled)
    return #disabled > 0 and table.concat(disabled, ',') or 'none'
end

-- Read only the engine's applied settings at deployment. Launcher drafts take effect on the next round.
-- Never replace a living bot's equipment just because a saved setting changed.
function ServerRules.Get()
    local failure = nil
    local ok, snapshot = pcall(function()
        if not dependencies then
            local loadedOk, loaded, reason = pcall(readDatabase)
            if not loadedOk then
                failure = errorDetail('weapon dependency asset lookup', loaded)
                return nil
            end
            if not loaded then
                failure = reason
                return nil
            end
        end
        local values = {}
        for _, field in ipairs(CATEGORY_FIELDS) do
            local rawValue, settingsFailure = readSetting(field)
            if settingsFailure then
                failure = settingsFailure
                return nil
            end
            local value = booleanSetting(rawValue)
            if value == nil then
                failure = 'unsupported server setting value for ' .. field
                return nil
            end
            values[field] = value
        end
        for _, field in pairs(KIT_FIELDS) do
            local rawValue, settingsFailure = readSetting(field)
            if settingsFailure then
                failure = settingsFailure
                return nil
            end
            local value = booleanSetting(rawValue)
            if value == nil then
                failure = 'unsupported server setting value for ' .. field
                return nil
            end
            values[field] = value
        end
        return values
    end)
    if not ok then
        snapshot = nil
        failure = 'reading server equipment settings or weapon dependencies failed'
    end
    if not snapshot then
        current = nil
        if not warned then
            warned = true
            Log.Warn('Server equipment rules unavailable (' .. (failure or 'unknown reason') .. '). Bot deployment waits for valid settings and weapon dependencies.')
        end
        return nil
    end
    local changed = current == nil
    for field, value in pairs(snapshot) do
        changed = changed or current[field] ~= value
    end
    if changed then
        revision += 1
        snapshot.revision, snapshot.allowed = revision, {}
        current = snapshot
        if lastAppliedLogRevision ~= revision then
            lastAppliedLogRevision = revision
            Log.Notice(string.format('Applied server equipment rules revision %d (disabled: %s)', revision, disabledSummary(snapshot)))
        end
    end
    warned = false
    return current
end

function ServerRules.KitAllowed(snapshot, class)
    local field = KIT_FIELDS[class]
    return snapshot ~= nil and (field == nil or snapshot[field] == true)
end

function ServerRules.WeaponAllowed(snapshot, weapon, slot)
    if not snapshot or not weapon or not dependencies then
        return false
    end
    local key = assetGuid(weapon)
    if not key then
        return false
    end
    local rule = dependencies[key]
    if rule then
        local cached = snapshot.allowed[key]
        if cached ~= nil then
            return cached
        end
    elseif incompatible[key] == nil then
        return unknownWeaponAllowed(snapshot, slot)
    end
    -- Native validator 0x1409E71C0 uses the first matching group, then checks every incompatible group.
    local allowed = true
    if rule and rule.category ~= 25 then
        allowed = categoryEnabled(snapshot, rule.category)
            and not (rule.inverted ~= 0 and categoryEnabled(snapshot, rule.inverted))
        for _, any in ipairs(rule.additional[key] or {}) do
            local enabled = false
            for _, category in ipairs(any) do
                enabled = enabled or categoryEnabled(snapshot, category)
            end
            allowed = allowed and enabled
        end
    end
    if allowed then
        for _, category in ipairs(incompatible[key] or {}) do
            if category ~= 25 and categoryEnabled(snapshot, category) then
                allowed = false
                break
            end
        end
    end
    if rule then
        snapshot.allowed[key] = allowed
    end
    return allowed
end

function ServerRules.AssetName(asset)
    return assetName(asset)
end

return ServerRules
