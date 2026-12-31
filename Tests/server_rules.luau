-- Synthetic assets and host APIs. The rules, loadout, infantry selection and crew deployment modules are real.
math.randomseed(20261228)
local count = 0
local function check(value, message)
    assert(value, message)
    count += 1
end
local function noop() end
local function yes() return true end
local function no() return false end
local function identity(value) return value end
local fields = {
    'EnableMeleeWeapons', 'EnableShotguns', 'EnableHandguns', 'EnableExplosives',
    'EnableLightMachineGun', 'EnableSubMachineGun', 'EnableSemiAutoRifle', 'EnableSingleActionRifle',
    'EnableGadgets', 'EnableWeaponsForAll', 'EnableBoltActionCarbines', 'EnablePistolCarbines',
    'EnableMediumMachineGuns', 'EnableAntiMaterielRifles', 'EnableAssaultRifles', 'EnableSelfLoadingRifles',
    'EnableAntiVehicleLaunchers', 'EnableAntiInfantryLaunchers', 'EnableAmmoSupplyGadgets',
    'EnableHealingSupplyGadgets', 'EnableSelfHealGadgets', 'EnableHandGrenades', 'EnableBuildTools',
    'EnableReinforcementGadget',
}
local classes = { Assault = 1, Medic = 2, Support = 3, Recon = 4, Tanker = 5, Pilot = 6 }
local settings, assets, groups, modules, players, spawners, host
local warnings, lastWarning, applied, calls, mode = 0, nil, 0, 0, ''
local serial = 0
local function container(kind, values)
    values = values or {}
    values.Is = function(_, name) return name == kind end
    return values
end
local function weapon(name, category)
    serial += 1
    local result = container('SoldierWeaponUnlockAsset', {
        Name = name, instanceGuid = string.format('00000000-0000-0000-0000-%012d', serial),
    })
    assets[name] = result
    if category then
        table.insert(groups, { Dependency = category, InvertedDependency = 0,
            WeaponUnlockGuids = { result.instanceGuid }, AdditionalDependencies = {}, IncompatibleWeaponUnlockGuids = {} })
    end
    return result
end
local function reflectedWeapon(name, category)
    serial += 1
    local result = container('SoldierWeaponUnlockAsset', {
        name = name, guid = string.format('Guid{%08x-%04x-%04x-%04x-%012x}', serial, serial, serial, serial, serial),
    })
    assets[name] = result
    if category then
        table.insert(groups, { dependency = category, invertedDependency = 0,
            weaponUnlockGuids = { result.guid }, additionalDependencies = {}, incompatibleWeaponUnlockGuids = {} })
    end
    return result
end
local emptyNames = { [0] = 'NoPrimaryWeapon', [1] = 'NoSecondaryWeapon', [2] = 'NoGadget1',
    [5] = 'NoGadget2', [6] = 'NoGrenadeWeapon', [7] = 'NoMeleeWeapon' }
local function defaults()
    settings = {}
    for _, field in ipairs(fields) do settings[field] = true end
    for i = 1, 6 do settings['Kit' .. i .. 'Enabled'] = true end
end
local function boot()
    defaults()
    assets, groups, players, spawners = {}, {}, {}, {}
    warnings, lastWarning, applied, calls, mode = 0, nil, 0, 0, ''
    modules = {
        Config = { LoadoutSlots = { 0, 1, 2, 5, 6 } }, Clock = { now = 100 },
        Log = { Warn = function(message) warnings += 1 lastWarning = message end, Limited = noop, Notice = noop, Info = noop },
        Stats = { Add = noop }, Perf = { Stop = noop }, Behavior = { For = function() return { antitank = 0, vehicle = 0 } end },
        GameMode = { HasSectors = no }, Vehicles = { List = function() return {} end, Track = noop },
        Driving = { Walled = no, Adopt = noop }, Flying = { LostOnSpawn = no, Adopt = noop },
    }
    host = setmetatable({
        Settings = { Get = function(first, second, third)
            local group, name
            if first == host.Settings then
                group, name = second, third
            else
                group, name = first, second
            end
            assert(group == 'SyncedBFSettings', 'Settings:Get expects SyncedBFSettings group')
            if name == nil then
                return settings
            end
            assert(type(name) == 'string', 'Settings:Get expects a field name')
            return settings[name]
        end },
        ResourceManager = { SearchForDataContainer = function(_, name)
            if name == 'GameConfigurations/CustomGamesWeaponSettings' then
                return container('CustomGamesWeaponSettingsAsset', { WeaponSettings = groups })
            end
            return assets[name]
        end },
        CustomGamesWeaponSettingsAsset = identity, CustomGamesWeaponSetting = identity, UnlockDependency = identity,
        SoldierWeaponUnlockAsset = identity, VeniceSoldierCustomizationAsset = identity,
        VehicleSpawnerEntity = identity, SpawnEntity = identity,
        CustomizeSoldierData = function()
            local weapons = {}
            weapons.add = function(self, value) table.insert(self, value) end
            return { weapons = weapons }
        end,
        UnlockWeaponAndSlot = function() return {} end,
        WeaponSlot = { WeaponSlot_0 = 0, WeaponSlot_7 = 7 },
        RayCastFlags = setmetatable({}, { __index = function() return 0 end }),
        Game = { GetGameMode = function() return mode end, IsOutsideCombatArea = no },
        PlayerManager = { GetPlayers = function() return players end },
        EntityManager = { GetIterator = function()
            local i = 0
            return { Next = function() i += 1 return spawners[i] end }
        end },
    }, { __index = getfenv() })
    host.require = function(path)
        local name = path:match('([^/]+)$')
        if not modules[name] then
            modules[name] = sources[name] and setfenv(assert(loadstring(sources[name], name)), host)() or {}
        end
        return modules[name]
    end
    for _, name in pairs(emptyNames) do weapon('Gameplay/Weapons/Common/' .. name, 25) end
    return host.require('ServerRules'), host.require('Loadout')
end
local function kit(name, slots)
    local parts = {}
    local last = 0
    for slot in pairs(slots) do last = math.max(last, slot) end
    for slot = 0, last do parts[slot + 1] = { SelectableUnlocks = slots[slot] or {} } end
    local result = container('VeniceSoldierCustomizationAsset', { Name = name, WeaponTable = { UnlockParts = parts } })
    assets[name] = result
    return result
end
local function equipped(plan, slot)
    for _, item in ipairs(plan.customization.weapons) do
        if item.slot == slot then return item.weapon end
    end
    return nil
end
local function bot(team)
    local player = { id = team, teamId = team, isValid = true, isPersistenceReady = true, onlineId = 0 }
    player.SelectUnlockAssets = function(_, selected)
        calls += 1
        if selected.Name:find('Axis', 1, true) and team == 1 then return false end
        if selected.Name:find('Allied', 1, true) and team == 2 then return false end
        player.selectedKit = selected
        return true
    end
    player.SelectVehicleSpawn = function(_, spawner) spawner.reservedBy = player return true end
    player.CancelVehicleSpawn = function(_, spawner) spawner.reservedBy = nil end
    player.SpawnInVehicle = function()
        player.soldier = { ApplyCustomization = function(_, customization) applied += 1 player.customization = customization end }
        player.vehicle = { uniqueId = 10, isValid = true, controllableType = 'Vehicle_Tank_Test' }
        player.controlledEntryId = 0
        return 0, 0
    end
    return { player = player, name = 'rules-test', spawnedOnLevel = true, ResetLife = noop }
end

-- Every native SyncedBFSettings category independently disables its GUID members.
for category, field in ipairs(fields) do
    local rules = boot()
    local member = weapon('misleading/opaque', category)
    local unrelated = weapon('looks/like/' .. field, nil)
    local before = rules.Get()
    check(rules.WeaponAllowed(before, member), field .. ' enabled')
    settings[field] = false
    local after = rules.Get()
    check(not rules.WeaponAllowed(after, member), field .. ' disabled')
    check(rules.WeaponAllowed(after, unrelated), 'unlisted GUID follows native behavior')
    check(rules.WeaponAllowed(before, member), 'captured deployment snapshot stays immutable')
end
print('PASS SyncedBFSettings category mappings and immutable applied snapshots')

do
    local rules, loadout = boot()
    local banned = reflectedWeapon('weapons/U_SjogrenShotgun', 2)
    local melee = reflectedWeapon('weapons/U_Knife', 1)
    local k = kit('kit/reflected', { [0] = { banned }, [7] = { melee } })
    settings.EnableShotguns = false
    local plan = loadout.Build(k, 'Assault', false, rules.Get())
    check(equipped(plan, 0).Name:find('NoPrimaryWeapon'), 'lowercase reflected shotgun GUID is filtered')
    check(equipped(plan, 7) == melee, 'lowercase reflected melee asset remains legal')
end
print('PASS lowercase reflected asset names and GUIDs')

do
    local rules, loadout = boot()
    local banned = reflectedWeapon('weapons/U_ZeroBasedShotgun', 2)
    local group = groups[1]
    group.weaponUnlockGuids = { [0] = { Value = banned.guid } }
    groups = { [0] = group }
    settings.EnableShotguns = false
    local k = kit('kit/zero-based', { [0] = { banned } })
    local plan = loadout.Build(k, 'Assault', false, rules.Get())
    check(plan ~= nil and equipped(plan, 0).Name:find('NoPrimaryWeapon'),
        'zero-based reflected dependency arrays and boxed GUIDs are read')
end
print('PASS reflected dependency array compatibility')

do
    local rules, loadout = boot()
    local unknown = weapon('weapons/U_UnknownPrimary', nil)
    local k = kit('kit/unknown', { [0] = { unknown } })
    for _, field in ipairs(fields) do
        settings[field] = true
    end
    settings.EnableShotguns = false
    local plan = loadout.Build(k, 'Assault', false, rules.Get())
    check(equipped(plan, 0).Name:find('NoPrimaryWeapon'), 'unknown primary cannot bypass a changed weapon rule')
end
print('PASS fail-closed fallback for unknown equipment GUIDs')

do
    local rules, loadout = boot()
    -- Keep the real dependency rows but omit their GUID collections. This is
    -- the reflected TONGA shape that previously paused every bot deployment.
    groups = { { Dependency = 1, InvertedDependency = 0, AdditionalDependencies = {} } }
    local melee = weapon('fallback/melee', nil)
    local primary = weapon('fallback/primary', nil)
    local k = kit('kit/dependency-fallback', { [0] = { primary }, [7] = { melee } })
    local snapshot = rules.Get()
    check(snapshot ~= nil, 'missing reflected GUID collections still produce a snapshot')
    check(loadout.Build(k, 'Assault', false, snapshot) ~= nil, 'missing reflected GUID collections keep deployment available')
    settings.EnableMeleeWeapons = false
    settings.EnableAssaultRifles = false
    local restricted = loadout.Build(k, 'Assault', false, rules.Get())
    check(restricted ~= nil and equipped(restricted, 0).Name:find('NoPrimaryWeapon')
        and equipped(restricted, 7).Name:find('NoMeleeWeapon'),
        'slot fallback fails closed when categories are disabled')
end
print('PASS deployment fallback when reflected GUID collections are unavailable')

do
    local rules, loadout = boot()
    -- One real unlock per primary category. Use identical names to rule out name matching.
    local samples = {
        [2] = '7973fbf1-8051-40a9-92a0-2a0b87d00179',
        [5] = '35b148f6-7476-425e-8b90-f7ba8c27a2ce',
        [6] = '8aaa5951-4c5d-4e5d-93a3-dddd366d3c03',
        [7] = '1635389e-95a2-4392-af67-836c0ba82f11',
        [8] = '5ffe8517-36f8-4873-bd90-aaf2b9ecbe73',
        [11] = '8555306c-2203-4fc2-b045-f9fa3108682e',
        [12] = '950a256a-8bfc-4576-ab7c-67af321849eb',
        [13] = '4342f216-3c82-424e-b9ba-dcc92cc5c81f',
        [14] = 'bffa22da-685e-4376-a11a-ed3e3e91a419',
        [15] = 'cc34214e-9e12-4ad4-ab3d-ab16239bc103',
        [16] = '1f42e46e-603b-4325-aa42-31b86210d47c',
    }
    local candidates = { weapon('weapons/U_AssaultRifle', nil) }
    local byCategory = {}
    groups = { { Dependency = 1 } }
    for category, id in pairs(samples) do
        local item = weapon('weapons/opaque', nil)
        item.instanceGuid = { Value = 'Guid{' .. id:upper() .. '}' }
        byCategory[category] = item
        table.insert(candidates, item)
        table.insert(groups, { Dependency = category })
    end
    local pistol, knife = weapon('pistol', nil), weapon('knife', nil)
    kit('Gameplay/Kits/CombatRoles/AlliedAssault_Base', { [0] = candidates, [1] = { pistol }, [7] = { knife } })
    local spawner, b = host.require('BotSpawner'), bot(1)
    local function deploy()
        spawner.OnLevelLoaded()
        check(spawner.SelectKit(b), 'next round accepts the kit')
        local plan = b.pendingLoadout
        loadout.Apply(b, { ApplyCustomization = noop }, plan)
        check(equipped(plan, 1).Name:find('NoSecondaryWeapon') and equipped(plan, 7) == knife,
            'sidearm stays disabled and melee stays equipped')
        return plan
    end
    for _, field in ipairs(fields) do settings[field] = 0 end
    settings.EnableMeleeWeapons = 1
    local first = deploy()
    check(b.meleeOnly and equipped(first, 0).Name:find('NoPrimaryWeapon'), 'first round is melee only')
    for category, expected in pairs(byCategory) do
        local field = fields[category]
        settings[field] = 1
        local nextRound = deploy()
        check(equipped(nextRound, 0) == expected and not b.meleeOnly, field .. ' restores the primary')
        for _, item in ipairs(candidates) do
            check(rules.WeaponAllowed(nextRound.snapshot, item, 0) == (item == expected),
                field .. ' permits only the matching primary')
        end
        settings[field] = 0
    end
    local last = deploy()
    check(b.meleeOnly and equipped(last, 0).Name:find('NoPrimaryWeapon'), 'disabling primaries again clears the slot')
    settings.EnableAssaultRifles, settings.EnableSemiAutoRifle = 1, 1
    local mixed = deploy()
    local pick = equipped(mixed, 0)
    check((pick == byCategory[15] or pick == byCategory[7]) and not b.meleeOnly, 'partial primary selection')
    check(not rules.WeaponAllowed(mixed.snapshot, byCategory[15], 1), 'primary fallback is limited to slot zero')
    check(not rules.WeaponAllowed(mixed.snapshot, candidates[1], 0), 'a plausible name cannot unlock an unknown GUID')
end
print('PASS partial primary re-enables over consecutive rounds with hidden GUID lists')

do
    local rules = boot()
    local item = weapon('weapons/opaque', nil)
    item.instanceGuid = 'cc34214e-9e12-4ad4-ab3d-ab16239bc103'
    settings.EnableShotguns = false
    check(rules.WeaponAllowed(rules.Get(), item, 0), 'partially visible lists still classify missing primaries')
    groups = { { Dependency = 2, WeaponUnlockGuids = { item.instanceGuid } } }
    rules.Reset()
    check(not rules.WeaponAllowed(rules.Get(), item, 0), 'explicit native classification overrides the fallback')
    groups = { { Dependency = 15, InvertedDependency = 3,
        AdditionalDependencies = { { WeaponUnlockGuids = { item.instanceGuid }, DependsOnAnyOfThese = { 2, 9 } } } } }
    rules.Reset()
    check(not rules.WeaponAllowed(rules.Get(), item, 0), 'hidden membership preserves an inverted dependency')
    settings.EnableHandguns, settings.EnableGadgets = false, false
    check(not rules.WeaponAllowed(rules.Get(), item, 0), 'hidden membership preserves additional dependencies')
    settings.EnableGadgets = true
    check(rules.WeaponAllowed(rules.Get(), item, 0), 'satisfying both dependencies restores the primary')
    local unknown = weapon('weapons/unknown', nil)
    groups = { { Dependency = 3, IncompatibleWeaponUnlockGuids = { item.instanceGuid, unknown.instanceGuid } } }
    settings.EnableHandguns = true
    rules.Reset()
    check(not rules.WeaponAllowed(rules.Get(), item, 0), 'visible conflicts still apply without direct GUID lists')
    settings.EnableHandguns = false
    check(rules.WeaponAllowed(rules.Get(), item, 0), 'clearing the conflict restores the primary')
    check(not rules.WeaponAllowed(rules.Get(), unknown, 0), 'a conflict alone cannot classify an unknown primary')
    settings.EnableAssaultRifles = false
    check(not rules.WeaponAllowed(rules.Get(), item, 0), 'an inactive conflict cannot bypass a primary ban')
end
print('PASS partial native lists, native overrides and independent conflicts')

do
    local rules = boot()
    settings = { EnableMeleeWeapons = '1', EnableShotguns = '0', Kit1Enabled = 1 }
    local allClassWeapon = weapon('all-class/opaque', 2)
    local ordinaryWeapon = weapon('ordinary/opaque', 15)
    local snapshot = rules.Get()
    check(snapshot ~= nil, 'sparse settings with serialized flags are readable')
    check(snapshot.EnableMeleeWeapons and not snapshot.EnableShotguns, 'serialized 1/0 flags are normalized')
    check(snapshot.EnableHandguns and snapshot.Kit2Enabled, 'missing overrides use enabled defaults')
    check(rules.WeaponAllowed(snapshot, ordinaryWeapon), 'omitted weapon category keeps its native default')
    check(not rules.WeaponAllowed(snapshot, allClassWeapon), 'explicit disabled category remains enforced')
end
print('PASS sparse SyncedBFSettings and numeric/string Boolean values')

do
    local rules = boot()
    local member = weapon('dependency/test', 2)
    local group = groups[#groups]
    group.InvertedDependency = 3
    check(not rules.WeaponAllowed(rules.Get(), member), 'inverted category rejects enabled')
    settings.EnableHandguns = false
    check(rules.WeaponAllowed(rules.Get(), member), 'inverted category accepts disabled')
    group.AdditionalDependencies = { { WeaponUnlockGuids = member.instanceGuid, DependsOnAnyOfThese = { 4, 9 } } }
    rules.Reset()
    settings.EnableExplosives, settings.EnableGadgets = false, false
    check(not rules.WeaponAllowed(rules.Get(), member), 'additional dependency requires any enabled')
    settings.EnableGadgets = true
    check(rules.WeaponAllowed(rules.Get(), member), 'additional dependency accepts one enabled')
    settings.EnableShotguns = false
    check(not rules.WeaponAllowed(rules.Get(), member), 'additional dependency cannot override a disabled base')
    group.AdditionalDependencies[1].DependsOnAnyOfThese = {}
    rules.Reset()
    settings.EnableShotguns = true
    check(not rules.WeaponAllowed(rules.Get(), member), 'empty additional alternatives reject')
    group.AdditionalDependencies = {}
    table.insert(groups, { Dependency = 4, InvertedDependency = 0, WeaponUnlockGuids = { member.instanceGuid },
        AdditionalDependencies = {}, IncompatibleWeaponUnlockGuids = {} })
    rules.Reset()
    check(rules.WeaponAllowed(rules.Get(), member), 'first GUID group wins like native validator')
    groups[#groups].IncompatibleWeaponUnlockGuids = { member.instanceGuid }
    rules.Reset()
    settings.EnableExplosives = true
    check(not rules.WeaponAllowed(rules.Get(), member), 'incompatible group rejects')
    settings.EnableExplosives = false
    check(rules.WeaponAllowed(rules.Get(), member), 'disabled incompatible group accepts')
    local spelling = table.clone(member)
    spelling.instanceGuid = '{' .. member.instanceGuid:upper() .. '}'
    check(rules.WeaponAllowed(rules.Get(), spelling), 'GUID normalization')
    local never = weapon('none', 0)
    rules.Reset()
    check(not rules.WeaponAllowed(rules.Get(), never), 'None category is disabled')
end
print('PASS native dependency, inverted, additional, incompatible and GUID semantics')

do
    local rules, loadout = boot()
    local rifle, pistol, melee = weapon('gun/opaque', 15), weapon('sidearm/opaque', 3), weapon('knife/opaque', 1)
    local fixed = weapon('fixed/supply', 9)
    local k = kit('kit/test', { [0] = { rifle }, [1] = { pistol }, [3] = { fixed }, [7] = { melee } })
    local enabled = loadout.Build(k, 'Assault', false, rules.Get())
    check(equipped(enabled, 0) == rifle and equipped(enabled, 3) == fixed, 'random and fixed equipment enabled')
    settings.EnableAssaultRifles, settings.EnableGadgets, settings.EnableMeleeWeapons = false, false, false
    local plan = loadout.Build(k, 'Assault', false, rules.Get())
    check(equipped(plan, 0).Name:find('NoPrimaryWeapon'), 'disabled primary explicitly emptied')
    check(equipped(plan, 1) == pistol, 'legal sidearm retained')
    check(equipped(plan, 3).Name:find('NoGadget1'), 'disabled fixed supply explicitly emptied')
    check(equipped(plan, 7).Name:find('NoMeleeWeapon'), 'disabled melee explicitly emptied')
    local b, inventory = bot(1), { [0] = rifle, [3] = fixed, [7] = melee }
    local soldier = { ApplyCustomization = function(_, customization)
        -- V9 only replaces supplied slots. Omitted defaults would survive.
        for _, entry in ipairs(customization.weapons) do inventory[entry.slot] = entry.weapon end
        applied += 1
    end }
    loadout.Apply(b, soldier, plan)
    check(inventory[0] ~= rifle and inventory[3] ~= fixed and inventory[7] ~= melee, 'native defaults cannot leak')
    check(b.rulesMelee == false and b.loadoutNames[1] == pistol.Name, 'combat sees applied equipment')
    settings.EnableHandguns = false
    check(applied == 1 and inventory[1] == pistol, 'no living loadout mutation after changing settings')
    assets['Gameplay/Weapons/Common/NoPrimaryWeapon'] = nil
    check(loadout.Build(k, 'Assault', false, rules.Get()) == nil, 'missing safe placeholder blocks deployment')
    check(loadout.Build({}, 'Assault', false, rules.Get()) == nil, 'missing kit weapon table blocks deployment')
end
print('PASS fixed items, explicit empty slots, missing placeholders and living bot inventory')

do
    local rules, loadout = boot()
    local old = weapon('Z_Obsolete/Test', 15)
    local bf1 = weapon('weapons/BF1_Test', 15)
    local legal = weapon('legal/Test', 5)
    local banned = weapon('random/Test', 2)
    local k = kit('kit/variants', { [0] = { old, bf1, banned, legal } })
    settings.EnableShotguns = false
    for i = 1, 100 do
        check(equipped(loadout.Build(k, 'Support', false, rules.Get()), 0) == legal, 'only legal random candidates')
    end
    local knife = weapon('knife/test', 1)
    local dakar = kit('kit/dakar', { [0] = { legal }, [7] = { knife } })
    rules.Reset()
    local plan = loadout.Build(dakar, 'Medic', true, rules.Get())
    check(equipped(plan, 0).Name:find('NoPrimaryWeapon') and equipped(plan, 7) == knife, 'Firestorm keeps melee-only loadout')
    settings.EnableMeleeWeapons = false
    plan = loadout.Build(dakar, 'Medic', true, rules.Get())
    check(equipped(plan, 7).Name:find('NoMeleeWeapon'), 'Firestorm honors disabled melee')
    local native = kit('Gameplay/Kits/CombatRoles/AlliedMedic_Base_Dakar', {
        [0] = { legal }, [1] = { legal }, [7] = { knife }, [8] = { legal }, [10] = { legal }
    })
    plan = loadout.Build(native, 'Medic', true, rules.Get())
    check(equipped(plan, 0).Name:find('NoPrimaryWeapon') and equipped(plan, 1).Name:find('NoSecondaryWeapon'),
        'Dakar starts with both gun slots empty')
    check(not equipped(plan, 8) and not equipped(plan, 10), 'Dakar utility defaults stay under native control')
    check(equipped(plan, 7).Name:find('NoMeleeWeapon'), 'Dakar still enforces the melee rule')
    local stock = kit('Gameplay/Kits/CombatRoles/AlliedAssault_Base_Dakar', {
        [0]={assets['Gameplay/Weapons/Common/NoPrimaryWeapon']},
        [1]={assets['Gameplay/Weapons/Common/NoSecondaryWeapon']},
        [2]={assets['Gameplay/Weapons/Common/NoGadget1']},
        [5]={assets['Gameplay/Weapons/Common/NoGadget2']},
        [6]={assets['Gameplay/Weapons/Common/NoGrenadeWeapon']},
        [7]={knife}, [8]={legal}, [10]={legal}
    })
    local actor=bot(1)
    local writes=0
    local soldier={ApplyCustomization=function(_,payload)
        writes+=1
        check(#payload.weapons==1 and payload.weapons[1].slot==7,'only restricted melee is replaced')
    end}
    plan=loadout.Build(stock,'Assault',true,rules.Get())
    loadout.Apply(actor,soldier,plan)
    check(writes==1 and not actor.meleeOnly and not actor.rulesMelee,'disabled melee never forces melee combat')
    settings.EnableMeleeWeapons=true
    rules.Reset()
    plan=loadout.Build(stock,'Assault',true,rules.Get())
    loadout.Apply(actor,soldier,plan)
    check(writes==1 and plan.overrides==0 and not plan.customization.activeSlot,'keep native inventory through spawn')
    check(actor.dakarLoadout.native and not actor.meleeOnly and actor.rulesMelee,'no permanent melee lock')
    local parts=stock.WeaponTable.UnlockParts
    parts[8]={SelectableUnlocks={weapon('knife/other',1),knife},DefaultSelectionIndex=1}
    parts[1]={SelectableUnlocks={legal,assets['Gameplay/Weapons/Common/NoPrimaryWeapon']},DefaultSelectionIndex=1}
    plan=loadout.Build(stock,'Assault',true,rules.Get())
    check(plan.overrides==0 and plan.names[7]==knife.Name,'keep allowed defaults at nonzero indices')
    parts[1].DefaultSelectionIndex=0
    parts[2]={SelectableUnlocks={assets['Gameplay/Weapons/Common/NoGadget1']}}
    plan=loadout.Build(stock,'Assault',true,rules.Get())
    check(plan.overrides==2 and equipped(plan,0).Name:find('NoPrimaryWeapon') and
        equipped(plan,1).Name:find('NoSecondaryWeapon'),'correct only nonempty or mismatched default slots')
end
do
    local rules,loadout=boot()
    local spawner=host.require('BotSpawner')
    local knife=weapon('knife/test',1)
    local ordinary=kit('Gameplay/Kits/CombatRoles/AlliedSupport_Base',{[7]={knife}})
    mode='DakarSquad0'
    local actor=bot(1)
    check(not spawner.SelectKit(actor) and calls==0,'wait for the Dakar kit during bundle loading')
    local native=kit('Gameplay/Kits/CombatRoles/AlliedMedic_Base_Dakar',{[7]={knife}})
    for _,variant in ipairs({'DakarSolo0','DakarDuo0','DakarSquad0'}) do
        mode=variant
        check(spawner.SelectKit(actor) and actor.player.selectedKit==native and actor.pendingLoadout.nativeDakar,
            'only loaded Dakar kits in '..variant)
        spawner.FinishBoarding(actor,{ApplyCustomization=function() error('unexpected override') end})
        check(actor.pendingLoadout==nil and actor.dakarLoadout.overrides==0 and not actor.meleeOnly,
            'transport publication keeps the native kit')
    end
    settings.EnableMeleeWeapons=false
    rules.Reset()
    check(spawner.SelectKit(actor) and equipped(actor.pendingLoadout,7).Name:find('NoMeleeWeapon'),
        'room restrictions survive a later Firestorm deployment')
end
print('PASS native Dakar kit selection, no general kit fallback and no persistent melee lock')
do
    boot()
    mode='DakarSolo0'
    local spawner=host.require('BotSpawner')
    kit('Gameplay/Kits/CombatRoles/AlliedMedic_Base_Dakar',{[7]={weapon('knife/test',1)}})
    local path='Gameplay/Characters/Soldiers/MP_Soldier_Dakar'
    local bp=container('SoldierBlueprint',{Name=path})
    assets[path]=bp
    local tf={trans=vector.create(101,0,0),forward=vector.create(1,0,0),up=vector.create(0,1,0),right=vector.create(0,0,1)}
    players[1]={onlineId=1,soldier={isAlive=true,worldTransform=tf}}
    host.PlayerManager.GetSoldierSnapshot=function() return {} end
    modules.Perf.Start=os.clock
    host.CharacterPoseType={CharacterPoseType_Stand=0}
    local b,created=bot(1),0
    function b.player:CreateSoldier(asset,transform)
        created+=1
        check(asset==bp,'Firestorm passes the soldier blueprint separately from the kit')
        return {worldTransform=transform}
    end
    function b.player:SpawnSoldierAt(soldier) self.soldier=soldier return true end
    check(spawner.SpawnSteps(b,true) and created==1 and b.dakarLoadout.explicitBody,
        'create the inventory-bearing body at the hangar anchor')
    b.player.soldier=nil
    b.dakar={state='Waiting'}
    check(spawner.DropFromFlight(b,{x=0,y=100,z=0,dx=1,dz=0},vector.create(50,0,0))
        and b.dakarLoadout.explicitBody and created==2,'flight replacement also requests the Dakar body')
    b.player.soldier=nil
    b.player.CreateSoldier=function() created+=1 error('unsupported blueprint') end
    check(not spawner.SpawnSteps(b,true) and created==3 and not b.player.soldier,'one creation attempt on rejection')
    b.player.CreateSoldier=function(_,asset,transform)
        created+=1
        check(asset==nil,'rejected optional argument falls back to game selection')
        return {worldTransform=transform}
    end
    check(spawner.SpawnSteps(b,true) and created==4 and b.dakarLoadout.teamBody,'team selection stays available')
    b.player.soldier=nil
    spawner.OnLevelLoaded()
    assets[path]=container('SoldierEntityData',{})
    check(spawner.SpawnSteps(b,true) and created==5 and b.dakarLoadout.teamBody,'reject an entity data object as a blueprint')
    b.player.soldier=nil
    b.dakar={state='OnPlane'}
    modules.Water.Surface=function(p) return p.x<55 and 22 or nil end
    modules.Water.IsDeep=no
    local route={x=0,y=400,z=0,dx=1,dz=0}
    check(not spawner.DropFromFlight(b,route,vector.create(50,0,0)) and created==5,
        'do not put a replacement on the seabed when shallow water heuristics report dry')
    route.ground=vector.create(60,1,0)
    check(spawner.DropFromFlight(b,route,vector.create(50,0,0)) and b.dakar.groundSpawn.x==60 and created==6,
        'use the second verified terrain sample when the first one is wet')
    b.player.soldier=nil
    host.Game.IsOutsideCombatArea=yes
    check(not spawner.DropFromFlight(b,route,vector.create(60,0,0)) and created==6,
        'never put a replacement out of bounds')
    print('PASS native Dakar soldier blueprint, flight replacement and unsupported optional argument')
end
do
    local rules=boot()
    local spawner=host.require('BotSpawner')
    mode='DakarDuo0'
    local knife=weapon('knife/ready',1)
    kit('Gameplay/Kits/CombatRoles/AlliedAssault_Base_Dakar',{[7]={knife}})
    local a,b=bot(1),bot(1)
    a.player.isInGame,b.player.isInGame=true,true
    spawner.PrepareDakarKit({a,b},0)
    spawner.PrepareDakarKit({a,b},0.1)
    check(calls==1 and a.pendingLoadout and not b.pendingLoadout and not a.player.soldier,
        'preselection is bounded and does not deploy a soldier')
    spawner.PrepareDakarKit({a,b},0.4)
    check(calls==2 and b.pendingLoadout.preparedFor==1,'prepare the second native seat')
    a.player.selectedKit=table.clone(a.player.selectedKit)
    check(spawner.SelectKit(a) and calls==2,'reuse the same selected kit while rules and team are unchanged')
    settings.EnableMeleeWeapons=false
    rules.Reset()
    local applied=0
    spawner.FinishBoarding(a,{ApplyCustomization=function() applied+=1 end})
    check(applied==1 and not a.rulesMelee and not a.pendingLoadout and calls==2,
        'automatic boarding rechecks changed melee rules without switching kit')
    check(spawner.SelectKit(b) and calls==3 and not b.pendingLoadout.hasMelee,'recheck changed rules on deployment')
    local c=bot(1)
    c.player.isInGame=true
    spawner.PrepareDakarKit({c},1.2)
    c.player.selectedKit=nil
    spawner.FinishBoarding(c,{ApplyCustomization=function() applied+=1 end})
    check(applied==1 and not c.pendingLoadout and not c.dakarLoadout,'discard preselection on a different native kit')
    print('PASS bounded Firestorm warmup kit selection and rule changes')
end
print('PASS random filtering, obsolete assets and Firestorm restrictions')

do
    local rules, loadout = boot()
    local slots = {}
    for slot in pairs(emptyNames) do
        slots[slot] = { weapon('opaque/slot' .. slot, 2) }
    end
    local k = kit('all/slots', slots)
    settings.EnableShotguns = false
    local plan = loadout.Build(k, 'Assault', false, rules.Get())
    for slot, name in pairs(emptyNames) do
        check(equipped(plan, slot).Name == 'Gameplay/Weapons/Common/' .. name, 'slot-specific empty ' .. slot)
    end
    local empty = equipped(plan, 0)
    k.WeaponTable.UnlockParts[1].SelectableUnlocks = { slots[0][1], empty }
    assets[empty.Name] = nil
    check(loadout.Build(k, 'Assault', false, rules.Get()) ~= nil, 'in-kit empty works without global search')
    check(not rules.WeaponAllowed(rules.Get(), { Name = 'missing/guid' }), 'missing instance GUID cannot bypass rules')
end
print('PASS all six empty weapon assets and in-kit placeholder fallback')

do
    local rules, loadout = boot()
    for _, field in ipairs(fields) do
        settings[field] = field == 'EnableMeleeWeapons'
    end
    -- Empty-slot entries must remain usable even when their dependency GUID is categorized
    -- under a disabled weapon category, so a restricted default can always be cleared.
    for _, name in pairs(emptyNames) do
        weapon('Gameplay/Weapons/Common/' .. name, 2)
    end
    local melee = weapon('legal/melee', 1)
    local slots = {}
    for slot in pairs(emptyNames) do
        slots[slot] = slot == 7 and { weapon('banned/melee-slot', 2), melee }
            or { weapon('banned/slot' .. slot, 2) }
    end
    local k = kit('all/melee-only', slots)
    local plan = loadout.Build(k, 'Assault', false, rules.Get())
    check(plan ~= nil, 'melee-only rules produce a loadout')
    check(equipped(plan, 7) == melee, 'the only permitted melee weapon is selected')
    for slot, name in pairs(emptyNames) do
        if slot ~= 7 then
            check(equipped(plan, slot).Name == 'Gameplay/Weapons/Common/' .. name,
                'restricted slot is cleared even when its placeholder GUID is categorized as banned ' .. slot)
        end
    end
end
print('PASS melee-only server rules keep bots deployable with empty restricted slots')

-- Follow the applied kit through the actual combat decision, aim, swing and post-movement switch check.
do
    local rules, loadout = boot()
    local k = kit('kit/infantry', { [0] = { weapon('rifle', 15) }, [1] = { weapon('pistol', 3) },
        [7] = { weapon('knife', 1) } })
    local b = bot(1)
    b.move = { forward = 0, strafe = 0 }
    b.steer = { viewYaw = 0, viewPitch = 0, water = {} }
    local transform = { trans = vector.create(0, 0, 0) }
    local soldier = { isValid = true, worldTransform = transform, ApplyCustomization = noop,
        weaponsComponent = { currentWeaponSlot = 7, weapons = {} } }
    local target = { id = 2, pose = 0, position = vector.create(10, 0, 0) }
    local visible = true
    modules.Targeting = { TakeHits = noop, Update = function(_, state)
        state.targetVisible = visible
        return visible and target or nil
    end }
    modules.Perception = { EyeHeight = function() return 1.6 end, ChestHeight = function() return 1.3 end }
    modules.Steering = { EnsureView = function() return 1, 0 end }
    modules.Cover = { NewState = function() return { active = false } end }
    modules.Grenades = { NewState = function() return { timer = 0 } end, Update = no, Consider = no }
    modules.AntiTank = { NewState = function() return {} end, Update = noop, Busy = no }
    modules.GameMode.HasPlantObjectives = no
    modules.Rush = { StopPushing = noop }
    local owner = { gear = no, revive = no, reviveUnderFire = no, commit = no }
    local combat = host.require('Combat')
    local melee = host.require('Melee')
    local function deploy(primary, sidearm, knife, firestorm)
        settings.EnableAssaultRifles, settings.EnableHandguns, settings.EnableMeleeWeapons = primary, sidearm, knife
        loadout.Apply(b, soldier, loadout.Build(k, 'Assault', firestorm, rules.Get()))
        combat.Reset(b)
    end
    local function tick()
        modules.Clock.now += 0.1
        b.action = { selectWeapon = 0 }
        local decision, goal, sprint = combat.Update(b, 0.1, soldier, transform, {}, nil, owner)
        combat.AfterMovement(b, soldier, 0.1)
        melee.ApplyInputLock(b, false)
        return decision, goal, sprint
    end

    deploy(false, false, true, false)
    local decision, goal, sprint = tick()
    check(decision == 'navigate' and goal == target.position and sprint, 'knife bot closes on visible infantry at 10 m')
    check(not b.action.fire and not b.action.melee and b.action.selectWeapon == 0, 'no gun inputs while closing')
    owner.commit = yes
    check(tick() == 'owned', 'objective interaction takes priority over a melee pursuit')
    owner.commit = no
    owner.reviveUnderFire = yes
    check(tick() == 'owned', 'reviving a teammate still has priority')
    owner.reviveUnderFire = no
    target.inVehicle = true
    check(tick() == 'order', 'ignore vehicle occupants')
    target.inVehicle = false
    b.steer.water.swimming = true
    check(tick() == 'order', 'swimming bot keeps its route')
    b.steer.water.swimming = false
    b.nav = { unreachableOther = target.position, unreachableOtherAt = modules.Clock.now }
    check(tick() == 'order', 'unreachable target leaves the objective in control')
    b.nav = nil
    host.Game.IsOutsideCombatArea = yes
    check(tick() == 'order', 'never chase outside the combat area')
    host.Game.IsOutsideCombatArea = no
    target.position = vector.create(30, 0, 0)
    check(tick() == 'order', 'distant enemy does not pull a melee bot off the objective')
    visible = false
    b.combat.lastSeen, b.combat.lastSeenTimer = target.position, 3
    check(tick() == 'order', 'losing sight resumes the order without watching an empty firing lane')
    visible = true
    target.position = vector.create(1.5, 3, 0)
    check(tick() == 'order' and not b.action.melee, 'no cross-floor melee hold')
    target.position = vector.create(0, 0, 1.5)
    check(tick() == 'hold' and not b.action.melee and b.steer.viewYaw ~= 0, 'turn before striking')
    target.position = vector.create(1.5, 0, 0)
    check(tick() == 'hold' and b.action.melee and melee.IsLocked(b), 'swing with slot 7 and no live gun')
    check(tick() == 'hold' and not b.action.melee, 'animation lock does not repeat the tap')
    modules.Clock.now += 1.2
    check(tick() == 'order' and not b.action.melee, 'keep moving during the cooldown after a swing')
    modules.Clock.now += 1.5
    check(tick() == 'order' and not b.action.melee, 'same target has a longer cooldown')
    modules.Clock.now += 3
    soldier.weaponsComponent.currentWeapon = { primaryAmmo = 0 }
    check(tick() == 'hold' and b.action.melee, 'a later swing works with a zero-ammo melee component')

    deploy(true, false, true, false)
    check(not b.meleeOnly and b.rulesMelee, 'primary restores gun combat even with no ammo reading')
    local aim = { horizontal = 1.5 }
    check(not melee.TryAttack(b, b.combat, {}, soldier, target, aim, nil), 'missing gun reading does not trigger a swing')
    deploy(false, true, true, false)
    check(not b.meleeOnly and b.rulesMelee, 'sidearm alone keeps gun combat')
    check(melee.TryAttack(b, b.combat, {}, soldier, target, aim, { slot = 1, loaded = 0 }),
        'empty sidearm still allows the ordinary emergency melee attack')
    deploy(false, false, false, false)
    check(not b.meleeOnly and not melee.TryAttack(b), 'empty melee slot never enables a swing')
    deploy(false, false, true, true)
    check(not b.meleeOnly and b.rulesMelee, 'Firestorm retains its separate melee path')
    check(melee.TryFirestormAttack(b, b.combat, {}, soldier, target, aim, nil) and b.melee.lockReason == 'firestorm',
        'Firestorm still strikes with no firearm data')
end
print('PASS melee-only pursuit, attack, objective priority and equipment changes')

do
    local rules = boot()
    for class, index in pairs(classes) do
        settings['Kit' .. index .. 'Enabled'] = false
        check(not rules.KitAllowed(rules.Get(), class), 'class disabled ' .. class)
        settings['Kit' .. index .. 'Enabled'] = true
        check(rules.KitAllowed(rules.Get(), class), 'class enabled ' .. class)
    end
    local rifle = weapon('guns/infantry', 15)
    for _, side in ipairs({ 'Allied', 'Axis' }) do
        for _, class in ipairs({ 'Assault', 'Medic', 'Support', 'Recon' }) do
            kit('Gameplay/Kits/CombatRoles/' .. side .. class .. '_Base', { [0] = { rifle } })
        end
    end
    local spawner = host.require('BotSpawner')
    rules.Reset()
    settings.Kit1Enabled, settings.Kit2Enabled, settings.Kit3Enabled = false, false, false
    for team = 1, 2 do
        local b = bot(team)
        check(spawner.SelectKit(b) and b.kitClass == 'Recon' and b.pendingLoadout ~= nil, 'legal class fallback both teams')
    end
    settings.Kit4Enabled = false
    local b, before = bot(1), calls
    check(not spawner.SelectKit(b) and calls == before and b.pendingLoadout == nil, 'all infantry disabled cannot fall back')
    -- Saving the launcher draft has no engine side effect. A same-round redeploy still uses the active rule.
    local draft = { EnableAssaultRifles = false }
    settings.Kit1Enabled = true
    check(spawner.SelectKit(b) and equipped(b.pendingLoadout, 0) == rifle, 'saved draft does not apply this round')
    check(draft.EnableAssaultRifles == false, 'draft remains saved')
    settings.EnableAssaultRifles = draft.EnableAssaultRifles
    spawner.OnLevelLoaded()
    check(spawner.SelectKit(b) and equipped(b.pendingLoadout, 0) ~= rifle, 'next round reads applied rule')
    settings.EnableAssaultRifles = true
    rules.Reset()
    check(spawner.SelectKit(b) and equipped(b.pendingLoadout, 0) == rifle, 'reenabling next round restores candidates')
end
print('PASS six classes, both teams, all-disabled case and next-round save timing')

for team = 1, 2 do
    local rules = boot()
    local gun = weapon('native/default-gun', 15)
    kit('Gameplay/Kits/CombatRoles/' .. (team == 1 and 'Allied' or 'Axis') .. 'Assault_Base', { [0] = { gun } })
    local b = bot(team)
    local spawned = 0
    modules.GameMode.IsAirborne = yes
    modules.Airborne = { SpawnAttacker = function()
        spawned += 1
        b.player.inVehicle = true
        b.player.soldier = { worldTransform = { trans = vector.create(0, 0, 0) }, ApplyCustomization = function(_, customization)
            check(spawned == 1, 'customization follows native spawn')
            check(customization.weapons[1].weapon ~= gun, 'native spawn default replaced')
            applied += 1
        end }
        return true
    end }
    b.ResetLife = function() check(applied == 1, 'combat reset follows legal loadout application') end
    settings.EnableAssaultRifles = false
    local spawner = host.require('BotSpawner')
    check(spawner.SpawnSteps(b) and b.pendingLoadout == nil and applied == 1, 'native infantry spawn integration')
    host.Settings = nil
    check(not spawner.SpawnSteps(b) and spawned == 1, 'unavailable rules block soldier creation')
end
print('PASS actual infantry spawn sequence and fail-closed deployment on both teams')

local function vehicleCase(kind, team, disableDuringWait)
    local rules = boot()
    local gun = weapon('crew/gun', 6)
    local class = kind == 'plane' and 'Pilot' or 'Tanker'
    kit('Gameplay/Kits/' .. (class == 'Pilot' and 'UKPilot' or 'UKTanker'), { [0] = { gun } })
    local b = bot(team)
    players = { b.player }
    local bundle = kind == 'plane' and 'vehicles/Vehicle_Airplane_Spitfire' or 'vehicles/Vehicle_Tank_Test'
    local spawner = { uniqueId = 1, isValid = true, offersVehicles = true, canGiveVehicle = true,
        vehicleReady = true, team = team, isEnabled = true, GetVehicleBundles = function() return { bundle } end }
    spawners = { spawner }
    local deploys = host.require('TankDeploys')
    deploys.Reset()
    deploys.Update(6)
    check(deploys.Wanted(b, yes), 'crew deploy wanted')
    check(deploys.Begin(b), 'crew deploy begins ' .. class)
    if disableDuringWait then settings['Kit' .. classes[class] .. 'Enabled'] = false
    else settings.EnableSubMachineGun = false end
    rules.Reset() -- same-map next round must invalidate a reservation's old rules too
    local success = deploys.Continue(b, 5)
    if disableDuringWait then
        check(not success and not b.tankDeploy and not b.player.soldier and not spawner.reservedBy, 'newly disabled crew cancels reservation')
    else
        check(success and b.kitClass == class and applied == 1, 'crew loadout applied after native spawn')
        check(b.loadoutNames[0]:find('NoPrimaryWeapon'), 'crew default weapon cleared after rule update')
    end
    settings['Kit' .. classes[class] .. 'Enabled'] = false
    check(not deploys.Begin(bot(team)), 'disabled crew cannot begin new deploy')
end
for _, kind in ipairs({ 'tank', 'plane' }) do
    for team = 1, 2 do
        vehicleCase(kind, team, false)
        vehicleCase(kind, team, true)
    end
end
print('PASS tanker and pilot inventory, both teams and rule changes during bundle loading')

do
    local rules = boot()
    settings.EnableShotguns = 'invalid'
    check(rules.Get() == nil and rules.Get() == nil and warnings == 1, 'invalid settings pause deployment with one warning')
    defaults()
    check(rules.Get() ~= nil, 'settings recover')
    host.Settings = nil
    check(rules.Get() == nil and warnings == 2, 'missing Settings API cannot reuse stale permissive rules')
    host.Settings = { Get = function() error('unavailable') end }
    rules.Reset()
    check(rules.Get() == nil, 'reflection errors contained')
    check(lastWarning:find('Settings:Get SyncedBFSettings/EnableMeleeWeapons failed (unavailable)', 1, true), 'settings failures include the field and error: ' .. tostring(lastWarning))
    check(not lastWarning:find('tonga%-bots%-rules%-'), 'settings diagnostics omit temporary absolute paths')
    host.Settings = setmetatable({}, { __index = function() error('getter lookup denied') end })
    rules.Reset()
    check(rules.Get() == nil and lastWarning:find('Settings.Get lookup failed'), 'settings getter lookup errors are identified')
    host.Settings = { Get = function(_, key) error('setting read denied: ' .. tostring(key)) end }
    rules.Reset()
    check(rules.Get() == nil and lastWarning:find('Settings:Get SyncedBFSettings/EnableMeleeWeapons failed', 1, true), 'field read errors identify the settings field')
    host.Settings = { Get = function(self, group, name)
        assert(self == host.Settings and group == 'SyncedBFSettings' and type(name) == 'string',
            'method-style Settings:Get receives its owner, SyncedBFSettings group and field')
        return settings.EnableMeleeWeapons
    end }
    rules.Reset()
    check(rules.Get() ~= nil, 'method-style Settings.Get is supported')
    host.Settings.Get = function(group, name)
        assert(group == 'SyncedBFSettings' and type(name) == 'string', 'static Settings.Get receives SyncedBFSettings group and field')
        return settings.EnableMeleeWeapons
    end
    rules.Reset()
    host.Settings.Get = function(group)
        assert(group == 'SyncedBFSettings', 'group-only Settings.Get receives SyncedBFSettings')
        return { EnableMeleeWeapons = false, EnableShotguns = false }
    end
    local grouped = rules.Get()
    check(grouped ~= nil and not grouped.EnableMeleeWeapons and not grouped.EnableShotguns,
        'group-returning Settings.Get is supported')
    groups = {}
    rules.Reset()
    check(rules.Get() == nil, 'missing dependency database pauses deployment')
    weapon('new/level', 15)
    check(rules.Get() ~= nil, 'database can load later')
    local melee = host.require('Melee')
    check(not melee.TryAttack({ rulesMelee = false }), 'disabled melee input suppressed')
    check(not melee.TryFirestormAttack({ rulesMelee = false }), 'disabled Firestorm melee input suppressed')
    local weaponModule = host.require('Weapon')
    local action = { selectWeapon = 0 }
    local combat = { primaryCheckTimer = 0 }
    local soldier = { isValid = true, weaponsComponent = { currentWeaponSlot = 7, weapons = {} } }
    weaponModule.EnsurePrimary({}, combat, soldier, action, 1, false)
    check(action.selectWeapon == 0, 'no switching to empty firearm slots')
end
print('PASS missing APIs, delayed assets, melee input and empty firearm handling')
print(string.format('PASS %d server equipment assertions', count))
