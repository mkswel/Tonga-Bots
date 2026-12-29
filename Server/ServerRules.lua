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
-- Stock CustomGamesWeaponSettings.WeaponSettings, grouped by Dependency.
-- Only primary unlock instance GUIDs are needed. The server still supplies all enabled flags.
local PRIMARY_UNLOCKS = {
    [2] = { -- Shotguns
        '7973fbf1805140a992a02a0b87d00179', 'e4d60c6633d5408997f85c33fee3c0c7',
        '9fbd0f47b2b04527b86015654e8023e4', '5d89166e58e146fdb85469641e9dcef7',
        '16659b4fb340415e9148b54e9cacd9e1',
    },
    [5] = { -- LightMachineGuns
        '35b148f67476425e8b90f7ba8c27a2ce', '41ce3caec3f443ecb815673b5002ed1c',
        '20bb8b941a014d8ea2c77d19ce440802', 'd72d7ad0e7044da792a6f01691f96098',
        'fe8d3960f3fa4462817c6ad380e01a64', 'b79b965ee080475da1cc2432de5f3bf5',
        'ab7503c98ffa4b96b27e1032ddcd66b1', 'e2812647a994413bb24f24caf2578551',
        'd312114cfd0848d2b098d8f46dee5147', 'e1bf52b25df14a8692e10b440ea5ff10',
        '84040a9477ec4ade890f9a973922f06d',
    },
    [6] = { -- SubMachineGuns
        '8aaa59514c5d4e5d93a3dddd366d3c03', '0aa8de1e07ab495c8d799acf2b90bca5',
        '7ca580e6c62545a88b5c2fb5a63fdf01', 'a564b340686e4510ba9461b66c13ee81',
        '591b59fbe20347c38d79ae1f9eb7c5dc', '70f9d3d559ef425c91152023d6b17353',
        '38f1a5f37ae64bd0946130d1e6672879', '3302fc96b4e24dfdb6b3df81abf82bef',
        'f78d619789104398a7d0c932c9f39cdd', 'ae414056af1d47809b093c277f6bc550',
        '19caccc4de3241ee8ba488546a269048', '73260e182a0c4a49a9c9146d9afe2bdc',
        '8e5a3801966c4f549ef23b4de15dcaf0', '3fba1ac8ced847269584ee4dafe283c1',
    },
    [7] = { -- SemiAutoRifles
        '1635389e95a24392af67836c0ba82f11', '2062c1d223874469a43d9eb191d3753d',
        'fbaa8b6ea18b4f199bc90786513e56ff', '3dca71ecebcc464cb3cd7251372fc0ad',
        '37090f79133746c5b6c2fef7665f7757', '280f18fdbb004bbead3c203ed1f9aa66',
        '9a61c686cde5488088e9905df12ecd70', 'c97cca78477e4a2aa4f85d5f2da14934',
        'bc91ecaccf654d059f116276cf52d422', 'da71fbdc83e24eb2be38dd54144f967b',
        '6d78a6c35a1f49299cf5ac421f0ba614',
    },
    [8] = { -- SingleActionRifles
        '5ffe851736f84873bd90aaf2b9ecbe73', 'f5a9b2b984fd4dcf9f114decd13f8acf',
        '040d9a07008542d087486bb46d2f081b', '149bf3d565b64876bd0f960f76805464',
        '4804b27b08604d6e856c4d9f81afb9df', '3bd4e5b1d768422ba5455e46971f8f50',
        '27f330e0eb5241bd83bebb1296ce1f2b',
    },
    [11] = { -- BoltActionCarbines
        '8555306c22034fc2b045f9fa3108682e', '3cf30d0c8af04812b90b0c12a8683c24',
        '818bebd4ac1a4d4cba16d45614de7822',
    },
    [12] = { -- PistolCarbines
        '950a256a8bfc4576ab7c67af321849eb', 'a0146980960a4628bbe8481b741ea3ae',
    },
    [13] = { -- MediumMachineGuns
        '4342f2163c82424eb9badcc92cc5c81f', '85cfc337f25a48e29efbd5fb0f75a382',
        '4cd0d7f8718e41a5b70a09878fc9ce3f', '7100489660ff4f3880b852b411e9ddb8',
        '438859c2985f4c0ea99c20f662748032', 'e066162391f849e5960155559702ae28',
    },
    [14] = { -- AntiMaterielRifles
        'bffa22da685e4376a11aed3e3e91a419', '185980ebd4674d77a15cd6d5aec40c52',
    },
    [15] = { -- AssaultRifles
        'cc34214e9e124ad4ab3dab16239bc103', 'dd36e432b1194d0f95a1541493bf7ee6',
        '19f0e9c376d3412e94a967e3ad90d132', '6b07de60556843c0b1f6d51a13a9bd3c',
        '038b2b8578244b44aad335055a8f4f86', '53415e9444cc447aad0448e517be2631',
    },
    [16] = { -- SelfLoadingRifles
        '1f42e46e603b4325aa4231b86210d47c', 'ad20f7a23dbd4085b4129dc6f651106c',
        '0051c8346cf94cfbbfbae54af000a9e5', '47beb21c2cd64ed0825333f8f980eb94',
    },
}
local PRIMARY_FIELDS = { 'EnableWeaponsForAll' } -- This setting has no unlocks of its own.
for category in pairs(PRIMARY_UNLOCKS) do
    table.insert(PRIMARY_FIELDS, CATEGORY_FIELDS[category])
end
local GADGET_FIELDS = {
    'EnableGadgets', 'EnableExplosives', 'EnableAntiVehicleLaunchers', 'EnableAntiInfantryLaunchers',
    'EnableAmmoSupplyGadgets', 'EnableHealingSupplyGadgets', 'EnableSelfHealGadgets', 'EnableHandGrenades',
    'EnableBuildTools', 'EnableReinforcementGadget',
}
local dependencies, primaryFallback, incompatible, current = nil, nil, nil, nil
local revision, warned = 0, false
local lastAppliedLogRevision = 0

local function reflectedProperty(object, name)
    if type(object) == 'table' then
        return object[name]
    end
    -- TONGA's reflected userdata exposes fields through Luau's direct-field
    -- opcode. Dynamic object[name] lookup bypasses that bridge and returns nil.
    if name == 'instanceGuid' then return object.instanceGuid end
    if name == 'InstanceGuid' then return object.InstanceGuid end
    if name == 'guid' then return object.guid end
    if name == 'Guid' then return object.Guid end
    if name == 'unlockGuid' then return object.unlockGuid end
    if name == 'UnlockGuid' then return object.UnlockGuid end
    if name == 'Name' then return object.Name end
    if name == 'name' then return object.name end
    if name == 'value' then return object.value end
    if name == 'Value' then return object.Value end
    if name == 'WeaponSettings' then return object.WeaponSettings end
    if name == 'weaponSettings' then return object.weaponSettings end
    if name == 'Dependency' then return object.Dependency end
    if name == 'dependency' then return object.dependency end
    if name == 'InvertedDependency' then return object.InvertedDependency end
    if name == 'invertedDependency' then return object.invertedDependency end
    if name == 'AdditionalDependencies' then return object.AdditionalDependencies end
    if name == 'additionalDependencies' then return object.additionalDependencies end
    if name == 'DependsOnAnyOfThese' then return object.DependsOnAnyOfThese end
    if name == 'dependsOnAnyOfThese' then return object.dependsOnAnyOfThese end
    if name == 'WeaponUnlockGuids' then return object.WeaponUnlockGuids end
    if name == 'weaponUnlockGuids' then return object.weaponUnlockGuids end
    if name == 'WeaponUnlockGuidsArray' then return object.WeaponUnlockGuidsArray end
    if name == 'weaponUnlockGuidsArray' then return object.weaponUnlockGuidsArray end
    if name == 'WeaponUnlockGuid' then return object.WeaponUnlockGuid end
    if name == 'weaponUnlockGuid' then return object.weaponUnlockGuid end
    if name == 'IncompatibleWeaponUnlockGuids' then return object.IncompatibleWeaponUnlockGuids end
    if name == 'incompatibleWeaponUnlockGuids' then return object.incompatibleWeaponUnlockGuids end
    if name == 'IncompatibleWeaponUnlockGuidsArray' then return object.IncompatibleWeaponUnlockGuidsArray end
    if name == 'incompatibleWeaponUnlockGuidsArray' then return object.incompatibleWeaponUnlockGuidsArray end
    if name == 'WeaponUnlockGuidsList' then return object.WeaponUnlockGuidsList end
    if name == 'weaponUnlockGuidsList' then return object.weaponUnlockGuidsList end
    if name == 'UnlockGuids' then return object.UnlockGuids end
    if name == 'unlockGuids' then return object.unlockGuids end
    if name == 'WeaponGuids' then return object.WeaponGuids end
    if name == 'weaponGuids' then return object.weaponGuids end
    if name == 'm_WeaponUnlockGuids' then return object.m_WeaponUnlockGuids end
    if name == 'm_IncompatibleWeaponUnlockGuids' then return object.m_IncompatibleWeaponUnlockGuids end
    if name == 'count' then return object.count end
    if name == 'Count' then return object.Count end
    if name == 'length' then return object.length end
    if name == 'Length' then return object.Length end
    if name == 'size' then return object.size end
    if name == 'Size' then return object.Size end
    if name == 'numElements' then return object.numElements end
    if name == 'NumElements' then return object.NumElements end
    if name == 'EnableMeleeWeapons' then return object.EnableMeleeWeapons end
    if name == 'EnableShotguns' then return object.EnableShotguns end
    if name == 'EnableHandguns' then return object.EnableHandguns end
    if name == 'EnableExplosives' then return object.EnableExplosives end
    if name == 'EnableLightMachineGun' then return object.EnableLightMachineGun end
    if name == 'EnableSubMachineGun' then return object.EnableSubMachineGun end
    if name == 'EnableSemiAutoRifle' then return object.EnableSemiAutoRifle end
    if name == 'EnableSingleActionRifle' then return object.EnableSingleActionRifle end
    if name == 'EnableGadgets' then return object.EnableGadgets end
    if name == 'EnableWeaponsForAll' then return object.EnableWeaponsForAll end
    if name == 'EnableBoltActionCarbines' then return object.EnableBoltActionCarbines end
    if name == 'EnablePistolCarbines' then return object.EnablePistolCarbines end
    if name == 'EnableMediumMachineGuns' then return object.EnableMediumMachineGuns end
    if name == 'EnableAntiMaterielRifles' then return object.EnableAntiMaterielRifles end
    if name == 'EnableAssaultRifles' then return object.EnableAssaultRifles end
    if name == 'EnableSelfLoadingRifles' then return object.EnableSelfLoadingRifles end
    if name == 'EnableAntiVehicleLaunchers' then return object.EnableAntiVehicleLaunchers end
    if name == 'EnableAntiInfantryLaunchers' then return object.EnableAntiInfantryLaunchers end
    if name == 'EnableAmmoSupplyGadgets' then return object.EnableAmmoSupplyGadgets end
    if name == 'EnableHealingSupplyGadgets' then return object.EnableHealingSupplyGadgets end
    if name == 'EnableSelfHealGadgets' then return object.EnableSelfHealGadgets end
    if name == 'EnableHandGrenades' then return object.EnableHandGrenades end
    if name == 'EnableBuildTools' then return object.EnableBuildTools end
    if name == 'EnableReinforcementGadget' then return object.EnableReinforcementGadget end
    if name == 'Kit1Enabled' then return object.Kit1Enabled end
    if name == 'Kit2Enabled' then return object.Kit2Enabled end
    if name == 'Kit3Enabled' then return object.Kit3Enabled end
    if name == 'Kit4Enabled' then return object.Kit4Enabled end
    if name == 'Kit5Enabled' then return object.Kit5Enabled end
    if name == 'Kit6Enabled' then return object.Kit6Enabled end
    -- Some TONGA builds expose collection fields through the userdata metatable
    -- instead of the generated direct-field table. Calling __index explicitly
    -- keeps that path available without relying on dynamic userdata indexing.
    local metaOk, meta = pcall(getmetatable, object)
    if metaOk and type(meta) == 'table' then
        local index = rawget(meta, '__index')
        if type(index) == 'function' then
            local indexOk, value = pcall(index, object, name)
            if indexOk then
                return value
            end
        elseif type(index) == 'table' then
            return rawget(index, name)
        end
    end
    return nil
end

local function property(object, ...)
    if object == nil then
        return nil
    end
    for _, name in ipairs({ ... }) do
        local ok, value = pcall(function()
            return reflectedProperty(object, name)
        end)
        if ok and value ~= nil then
            return value
        end
    end
    return nil
end

local function propertyFrom(primary, secondary, ...)
    return property(primary, ...) or property(secondary, ...)
end

local function describe(value)
    if value == nil then
        return 'nil'
    end
    local ok, text = pcall(tostring, value)
    text = ok and tostring(text) or '<tostring failed>'
    text = text:gsub('[\r\n]+', ' ')
    if #text > 72 then
        text = text:sub(1, 69) .. '...'
    end
    return type(value) .. ':' .. text
end

local function describeProperties(object, names)
    local fields = {}
    for _, name in ipairs(names) do
        local ok, value = pcall(function()
            return object and property(object, name)
        end)
        table.insert(fields, name .. '=' .. (ok and describe(value) or '<error>'))
    end
    return table.concat(fields, ',')
end

local function guid(value)
    if value == nil then
        return nil
    end
    local nested = property(value, 'value', 'Value', 'guid', 'Guid', 'instanceGuid', 'InstanceGuid')
    if nested ~= nil and nested ~= value and type(nested) ~= 'function' then
        value = nested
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

local function collectionLength(value)
    local ok, length = pcall(function()
        return #value
    end)
    if ok and type(length) == 'number' and length > 0 then
        return length
    end
    for _, name in ipairs({ 'count', 'Count', 'length', 'Length', 'size', 'Size', 'numElements', 'NumElements' }) do
        local memberOk, member = pcall(function()
            local candidate = property(value, name)
            if type(candidate) == 'function' then
                return candidate(value)
            end
            return candidate
        end)
        if memberOk and type(member) == 'number' and member > 0 then
            return member
        end
    end
    return nil
end

local function callCollectionMethod(value, names, ...)
    local argumentCount = select('#', ...)
    local argument = argumentCount > 0 and select(1, ...) or nil
    for _, name in ipairs(names) do
        local methodOk, method = pcall(function()
            return property(value, name)
        end)
        if methodOk and type(method) == 'function' then
            local callOk, result = pcall(function()
                return argumentCount > 0 and method(value, argument) or method(value)
            end)
            if callOk and result ~= nil then
                return result, true
            end
            callOk, result = pcall(function()
                return argumentCount > 0 and method(argument) or method()
            end)
            if callOk and result ~= nil then
                return result, true
            end
        end
    end
    return nil, false
end

-- Reflected Frostbite arrays have appeared as normal Lua arrays, zero-based
-- userdata arrays and keyed maps across TONGA runtime builds. Materialize the
-- values before processing them so a shape change cannot make every dependency
-- silently disappear.
local function eachValue(value, callback)
    if value == nil then
        return 0
    end
    local valueType = type(value)
    if valueType == 'string' or valueType == 'number' then
        callback(value)
        return 1
    end
    local values = {}
    pcall(function()
        for _, item in ipairs(value) do
            table.insert(values, item)
        end
    end)
    -- A zero-based reflected array can still expose indices 1..N through
    -- ipairs, which would otherwise omit its first element at index 0.
    if #values > 0 then
        local zeroOk, zero = pcall(function()
            return value[0]
        end)
        if zeroOk and zero ~= nil then
            table.insert(values, 1, zero)
        end
    end
    if #values == 0 then
        local length = collectionLength(value)
        if length then
            pcall(function()
                for index = 0, length - 1 do
                    local item = value[index]
                    if item ~= nil then
                        table.insert(values, item)
                    end
                end
            end)
            if #values == 0 then
                pcall(function()
                    for index = 1, length do
                        local item = value[index]
                        if item ~= nil then
                            table.insert(values, item)
                        end
                    end
                end)
            end
        end
    end
    if #values == 0 then
        local length, found = callCollectionMethod(value,
            { 'count', 'Count', 'length', 'Length', 'size', 'Size', 'getCount', 'GetCount' })
        if found and type(length) == 'number' and length > 0 then
            for index = 0, length - 1 do
                local item, itemFound = callCollectionMethod(value,
                    { 'get', 'Get', 'at', 'At', 'item', 'Item', 'getItem', 'GetItem' }, index)
                if itemFound and item ~= nil then
                    table.insert(values, item)
                end
            end
            if #values == 0 then
                for index = 1, length do
                    local item, itemFound = callCollectionMethod(value,
                        { 'get', 'Get', 'at', 'At', 'item', 'Item', 'getItem', 'GetItem' }, index)
                    if itemFound and item ~= nil then
                        table.insert(values, item)
                    end
                end
            end
        end
    end
    if #values == 0 then
        pcall(function()
            for _, item in pairs(value) do
                table.insert(values, item)
            end
        end)
    end
    if #values == 0 and valueType ~= 'table' then
        table.insert(values, value)
    end
    for _, item in ipairs(values) do
        callback(item)
    end
    return #values
end

local function eachGuid(value, callback)
    eachValue(value, callback)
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
            return property(groupValue, name)
        end)
        if ok and value ~= nil and scalar(value) then
            return value, true
        end
        ok, value = pcall(function()
            return property(groupValue, field)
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
    if not rules then
        return false, 'weapon dependency list is empty (' .. describeProperties(database,
            { 'WeaponSettings', 'weaponSettings' }) .. ')'
    end
    local byGuid, conflicts, byCategory = {}, {}, {}
    local ruleCount = eachValue(rules, function(raw)
        local rule = CustomGamesWeaponSetting(raw)
        local entry = {
            category = propertyFrom(rule, raw, 'Dependency', 'dependency'),
            inverted = propertyFrom(rule, raw, 'InvertedDependency', 'invertedDependency'),
            additional = {}
        }
        if PRIMARY_UNLOCKS[entry.category] and not byCategory[entry.category] then
            byCategory[entry.category] = entry
        end
        eachValue(propertyFrom(rule, raw, 'AdditionalDependencies', 'additionalDependencies'), function(rawExtra)
            local extra = UnlockDependency(rawExtra)
            local any = {}
            eachValue(propertyFrom(extra, rawExtra, 'DependsOnAnyOfThese', 'dependsOnAnyOfThese'), function(category)
                table.insert(any, category)
            end)
            local extraGuids = propertyFrom(extra, rawExtra, 'WeaponUnlockGuids', 'weaponUnlockGuids',
                'WeaponUnlockGuidsArray', 'weaponUnlockGuidsArray', 'WeaponUnlockGuid', 'weaponUnlockGuid')
            eachGuid(extraGuids, function(id)
                local key = guid(id)
                if key then
                    entry.additional[key] = entry.additional[key] or {}
                    table.insert(entry.additional[key], any)
                end
            end)
        end)
        local ruleGuids = propertyFrom(rule, raw, 'WeaponUnlockGuids', 'weaponUnlockGuids',
            'WeaponUnlockGuidsArray', 'weaponUnlockGuidsArray', 'WeaponUnlockGuid', 'weaponUnlockGuid')
        eachGuid(ruleGuids, function(id)
            local key = guid(id)
            if key then
                byGuid[key] = byGuid[key] or entry
            end
        end)
        local incompatibleGuids = propertyFrom(rule, raw, 'IncompatibleWeaponUnlockGuids', 'incompatibleWeaponUnlockGuids',
            'IncompatibleWeaponUnlockGuidsArray', 'incompatibleWeaponUnlockGuidsArray')
        eachGuid(incompatibleGuids, function(id)
            local key = guid(id)
            if key then
                conflicts[key] = conflicts[key] or {}
                table.insert(conflicts[key], entry.category)
            end
        end)
    end)
    if ruleCount == 0 then
        return false, 'weapon dependency list is empty (' .. describe(rules) .. ')'
    end
    -- A build may expose all, some or none of the membership arrays. Fill only
    -- missing primary memberships, retaining visible inverted/additional rules.
    local missing, missingCount = {}, 0
    for category, keys in pairs(PRIMARY_UNLOCKS) do
        local entry = byCategory[category] or { category = category, inverted = 0, additional = {} }
        for _, key in ipairs(keys) do
            if not byGuid[key] then
                missing[key] = entry
                missingCount += 1
            end
        end
    end
    dependencies, primaryFallback, incompatible = byGuid, missing, conflicts
    local count = 0
    for _ in pairs(byGuid) do
        count += 1
    end
    local conflictCount = 0
    for _ in pairs(conflicts) do
        conflictCount += 1
    end
    Log.Notice(string.format('Loaded server weapon dependency index (%d native GUIDs, %d stock primary fallbacks, %d incompatible)',
        count, missingCount, conflictCount))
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
    dependencies, primaryFallback, incompatible, current = nil, nil, nil, nil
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
    local rule = dependencies[key] or (slot == 0 and primaryFallback[key])
    if rule then
        local cached = snapshot.allowed[key]
        if cached ~= nil then
            return cached
        end
    elseif not unknownWeaponAllowed(snapshot, slot) then
        return false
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
