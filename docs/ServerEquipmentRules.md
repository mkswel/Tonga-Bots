# Server equipment rules

## Rule source and application timing

[ServerRules.lua](../Server/ServerRules.lua) reads each applied field through TONGA's native settings API, for example
`Settings:Get('SyncedBFSettings', 'EnableShotguns')` and `Settings:Get('SyncedBFSettings', 'Kit1Enabled')`, when a bot
deploys. A dotted key such as `SyncedBFSettings.EnableShotguns` is not a group name and produces an unknown-group
warning. The plugin keeps the native BFV category and kit field names, accepts sparse settings and boolean values as
booleans or `0` / `1` flags. If the settings API or dependency asset lookup fails, deployment stays paused and the plugin
logs the failing field or operation with the exception message, without retaining an absolute script path. When the
asset is present but a TONGA build hides some or all GUID collections, the plugin fills gaps in primary weapon
membership from the stock categories and applies conservative slot rules to unidentified items.
The existing TONGA reflection interface supplies the applied BFV settings. Equipment groups come from the loaded
`GameConfigurations/CustomGamesWeaponSettings` asset. The plugin resolves each weapon's reflected GUID, accepting the
field casing, UUID string forms and normal, zero-based or keyed reflected collections exposed by different TONGA builds.
It preserves the native database's classification
of firearms, explosives, grenades, supplies, tools and other gadgets.

Tonga-Pilot saves edits locally, then submits the server settings with its **Start next round** request.
The plugin reads the engine's applied values at deployment. It has no access to the launcher's saved drafts.
Living bots retain their equipment. Level loading and `Server:RoundReset` invalidate the cached dependency database
and rule snapshot. A vehicle deployment checks the current applied snapshot again after its bundle finishes loading.

The independent bot behavior controls retain their existing immediate-application behavior.
Native game systems continue to own damage, health, tickets, vehicle generation and other gameplay effects.
This integration adds the checks needed by the plugin's own class selection and soldier equipment customization.

## Equipment validation

- Infantry classes use `Kit1Enabled` through `Kit4Enabled` for Assault, Medic, Support and Recon.
  Tanker and Pilot use `Kit5Enabled` and `Kit6Enabled`.
- The 24 `WeaponCategorySetting` values map to the corresponding reflected `Enable...` fields.
  `None` is disabled and `AlwaysAvailable` is enabled.
- The first GUID dependency group determines the base category and inverted dependency. Every matching additional
  dependency requires at least one enabled alternative. Additional dependencies also require an enabled base category.
  Enabled incompatible groups reject the weapon. This follows the native validator at `0x1409E71C0`.
- For slot 0 only, `PRIMARY_UNLOCKS` covers the 71 primary weapon instance GUIDs across 11 categories in
  `GameConfigurations/CustomGamesWeaponSettings` (asset instance `5b6c05d0-deb3-3a76-b704-7615e8412748`).
  Entries are the normalized `WeaponUnlockGuids` grouped by `Dependency`. An explicit runtime mapping always wins.
  A missing mapping uses the matching runtime category row when available, including its inverted and additional
  dependencies. Visible conflicts still apply. The plugin logs counts for native mappings, missing primary mappings
  and conflicts each time it rebuilds the index.
- The index contains no enabled flags. Each deployment checks the current server snapshot, so enabling a single
  category after a melee-only round restores eligible primaries even if handguns remain disabled. A class with
  no eligible primary keeps an empty primary slot. The plugin never expands a kit's candidate list.
- Unidentified primaries require all primary switches, including `EnableWeaponsForAll`, to be enabled.
  Sidearm and melee slots use their own switches. Unidentified gadgets require every gadget switch.
  Direct queries without a slot retain native behavior for unlisted GUIDs.
- [Loadout.lua](../Server/Loadout.lua) filters all weapon-table parts, including fixed equipment and melee.
  Existing random choice preferences apply within the remaining legal candidates.
- Empty choices use the kit's own `No...` entry or the common `NoPrimaryWeapon`, `NoSecondaryWeapon`, `NoGadget1`,
  `NoGadget2`, `NoGrenadeWeapon` and `NoMeleeWeapon` assets. Fixed equipment slots without a dedicated empty asset
  use `NoGadget1`. The six common empty assets share the game's inert weapon blueprint. Empty choices are always
  accepted as structural slot-clearing entries even if their GUID metadata points at a disabled category, because
  they do not grant a usable weapon.
- V9 `ApplyCustomization` only replaces supplied slots. Its `removeAllExistingWeapons` and `activeSlot` fields
  do not clear defaults. Explicit empty entries prevent a banned default from surviving soldier creation.
- The selected melee slot also controls melee input. Empty firearm slots are excluded from automatic gun selection.
- Solo, Duo and Squad filter for enabled `_Dakar` kits before applying the class preference. Deployment waits
  if no matching kit has loaded. The builder keeps the kit's original empty entries for slots 0, 1, 2, 5 and 6
  and the permitted melee default in slot 7. It leaves the remaining entries, including objective, squad and
  medical slots, under game control. Only conflicting defaults receive replacements. If all defaults match,
  the plugin skips `ApplyCustomization` and leaves active slot selection to the game.
- Before hangar deployment is allowed, at most one ready bot selects a kit every 0.35 seconds. This does
  not create a soldier. Deployment reuses the plan only for the same team, selected kit and rules snapshot.
  If the game assigns a seat directly, the controller discards a mismatched preselection and rebuilds an
  eligible plan after a rules change without switching the seated player's kit.
- The class kit and soldier blueprint serve different purposes. `MP_Soldier_Dakar` contains the expanded
  inventory, shared ammo and loot drop components. The hangar and replacement deployment paths request this
  loaded soldier blueprint through `CreateSoldier`. A missing or incompatible asset leaves selection to the
  native team spawn. A rejected request ends that attempt and uses team selection on subsequent attempts
  until the next level. Normal infantry, tanker and pilot deployment keep their original spawn paths.

Infantry, native transport deployment, Firestorm, tanker and pilot paths share the same loadout builder.
A missing settings API, incomplete settings, missing dependency asset or missing required safe replacement prevents
deployment. The warning is limited until the settings recover.

## Firestorm loot

[FirestormResources.lua](../Server/FirestormResources.lua) reserves 768 of its 4096 records for static loot
points. Crate interactions give the shared loose-item iterator priority within its existing twelve-entity
batch. On approach the controller checks selected live entities at most five times a second, with one extra
check before a loose-item press. A consumed weapon drops out of local and strategic navigation without hiding
a different gun beside it.
The 192 strategic destinations include up to 32 gun locations, 16 ammunition locations and 144 other sites.
An unarmed bot prioritizes a gun. A bot with an empty firearm prioritizes ammunition. Equipped bots retain
the preference for special sites. Landing probes share a queue so a skipped probe preserves earlier contact
observations. A stable bot can use a local roof or hillside hit even when the planned landing elevation differs.
Replacement soldiers using ground samples check the water surface and play area at the snapped point,
the sampled landing and the ground under the transport. A mesh snap must stay within 1.5 m vertically.
If none is usable, that ground attempt is skipped. A body still at its spawn point waits for contact
without gliding. Both the first parachute request and a retry must fall within 8–18 seconds of exit.

The glide controller checks terrain at the resource position and projects horizontal drift during descent.
It can turn back to a recent dry sample or the ground sampled at exit. A separate shared queue grants
one turn every 35 ms or longer under load, with at most two ground rays per turn. Stationary soldiers
use the landing confirmation queue. The schedule report includes terrain reads, wet readings and course
corrections. Multiple corrections can belong to one soldier.

[FirestormField.lua](../Server/FirestormField.lua) checks for newly observed drops within eight metres of a
crate and two metres vertically. A handoff releases the old interaction before aiming at the new target.
Confirmation of an opening requires both a disabled crate interaction and a new drop. The observation
survives the handoff. Dedicated interactions take priority over static loot points. Stock crate profiles
can also be recognized by the standard action, two-metre radius, 75-degree usage angle, 30- or 60-degree
interactor angle and disable-on-use flag. A live prompt without a fresh drop can receive one retry
from another safe position. Both the walk and the line of sight are checked. The shared local navigation
queue limits alternative approaches to three probes per attempt. The `Firestorm crates` report separates
prompt presses, fallback anchors, retries, interrupted holds, missed drops, handoffs and confirmed openings.
A bot keeps facing a selected door for up to 1.25 seconds while the native interaction runs.
Loose items require the body heading to be within three degrees and the commanded view within one degree.
The direction to the target must also stay within one degree of the start of the settling interval. A final
live check before the press cancels a missing target and restarts aim if the pickup has moved over 1 cm.
An instant loose pickup gets a 0.20 second press after 0.15 seconds of steady aim. A closer retry holds
for at least 1.25 seconds. On that retry, a low target prompts a crouch request and a 0.35 second settling
interval. The controller allows up to 0.45 seconds for the crouch to take effect before continuing
with the observed eye height. Timed interactions honor their own duration.
Automatic weapon switching pauses during precise interactions and pending reads.

On a compatible server, `ReadFirestormLoot` rechecks the selected entity, including the live
weapon entry. The shared map scan does not call it for each observation. A short delay after
release lets automatic pickup or ordinary interaction update the inventory first. The bot then
rechecks the original reference, reservation, location, facing, line of sight, pose and inventory.
Only an uninterrupted hold can reach `TryFirestormPickup(soldier, source)`, once per attempt.
The game owns the transfer and the ground item. A submitted request keeps a readback window of
at least 1.5 seconds, even if an urgent move takes over. Older runtimes retain ordinary input.

`Firestorm native loot` reports selected entity inspections, empty weapon models (`spent`),
requests passed to the game (`submitted`, including `gunSubmitted`), local cancellations
(`skipped`), older hosts (`legacy`), code mismatch and refusals for phase, actor, item,
distance, occlusion and unsupported loot. When a local check cancels a request, `Firestorm skipped`
separates interrupted aim, actor state, inventory change, lost target, motion and new obstructions.
Dispatch alone never increments inventory counters.
`Firestorm alignment` separates failed direction calls, missing vectors, invalid geometry,
requests to crouch and retries sent without observing the crouch.

The controller samples slots 0 through 11 and counts ammunition only on guns in slots 0 and 1. The Medic
kit's additional empty table entry is unused. An empty firearm can be recognized from its projectile data.
If projectile data is missing, the explicit assault, shotgun, SMG, LMG and sniper classes in slots 0 and 1
identify a gun. The numeric or symbolic unarmed class identifies a placeholder. A default calibre alone
does not establish that a gun is present. A gun with no rounds triggers ammunition search and cannot fire.
If the array entry is missing, a held weapon with an explicit primary or secondary slot can supply that reading.
If a zero-round entry still exists, a different held weapon must also have firearm data to take precedence.
The occupancy mask still describes the original array. Proximity ammo gains require an increase in ammunition.
A stack that may have ammunition left becomes available again after a short cooldown. All loot comes through
native interaction or automatic pickup. The controller never installs a weapon from a ground asset.

A readable array with one gun and one empty or placeholder slot permits a second gun request.
The bot sends the normal slot selection before interacting. Only a two-gun array confirms the gain.
A replacement in a single occupied slot starts a cooldown. A gun that previously held ammunition
retains its classification until the asset changes or the slot clears. Ammo scoring prefers a matching
shared pool and falls back to the weapon class. Missing metadata leaves the stack eligible.
Nearby supplies within nine metres remain eligible while a distant gun or ammo site is selected.

`Firestorm supply` separates second-gun requests, observed second guns, slot changes without growth,
retry outcomes and ammo matches. A server-submitted gun gain puts the exact indexed pickup on a 60-second
navigation cooldown. The original entity is checked independently. For unverified gains the payload
sample distinguishes a live entry, an empty weapon model and an unknown state. None proves removal.

`Firestorm gear` lists health, armor plates, vests, backpacks, gadgets and throwables separately.
Each entry reports attempts, native submissions, confirmed inventory gains, ground removals without
confirmed gains at timeout and unreadable upgrade levels at timeout, in that order. These counters
can overlap. A vest or backpack upgrade requires an increase in a readable soldier level. Other
equipment requires an increase in the corresponding slot quantities.

The eight-second `Firestorm inventory` summary counts living bots with sampled components and lists.
`primary` and `secondary` include occupied placeholders. `placeholders` and `unknownSlots` count slot entries.
`levels` and `looseLevels` report positive input samples over readable samples for all uses and loose items
respectively. `gunNoList` and `gunNoSlots` count firearm presses without a readable weapon list or without
either slot object in a readable list. `gunNoChange` counts expired firearm attempts. These event counters,
`handoffs`, `slotChanges` and `autoGains` accumulate over the round.

`Firestorm kit` reports living bots with a selected Dakar kit (`dakar`), unchanged defaults (`untouched`),
slot 7 in hand (`meleeHand`), melee pursuit enabled (`meleeLocked`), empty readable arrays (`emptyLists`)
and objective or squad entries (`utility`). `doorOpens` counts actual door state changes and `taps` counts
short requests. `gunGains` counts observed increases in firearm count, including `gunHandOnly` readings.
`gunPaired` also requires the original loose item to become invalid or explicitly consumed. A generic prompt
alone cannot supply that evidence. The check allows
two seconds for removal after inventory gain. `gunUnverified` records gains without that evidence. A temporary
interaction lock or an index eviction cannot prove removal. On timeouts with unchanged inventory,
`gunStillThere`, `gunMissing` and `gunUntracked` distinguish a present, removed or uncertain original entity.

`Firestorm body` separates living bots created with an explicit soldier blueprint, team selection or a spawner.
It also counts the published soldier entity data for all players, including humans. An unsupported entity
iterator reports -1 and unrecognized assets count as unknown. On each loose interaction, the controller samples
the held weapon's shoot direction at most once. `aimRead` counts usable directions, `aimInCone` counts those
within the soldier loot interaction's 20 degree cone and `aimCentered` counts those within one degree.
This direction is independent of the commanded view. It does not report the game's selected interaction target.
`preselected` counts living bots whose plan came from warmup. `crouchUses` counts loose-item retries
with a confirmed crouching eye height. The `Firestorm focus` summary counts firearm presses targeting loose
entities (`gunLoose`), showing two placeholders (`gunBlank`) or showing slot 7 in hand (`gunMelee`).
These counts can overlap. `settleResets` and `movedBeforeUse` count direction and position changes.
`aimNoHand` and `aimUnavailable` distinguish a missing held weapon from an unusable direction sample.

## Melee-only combat

[Loadout.lua](../Server/Loadout.lua) records which slots received real items before adding empty placeholders.
Outside Firestorm, a real melee weapon with neither a primary nor a sidearm enables melee pursuit for that life.
Reloads, empty magazines and missing ammo readings do not change this decision.

[Combat.lua](../Server/Combat/Combat.lua) uses the existing moving-target navigator for visible infantry within
20 m horizontally. Objective interactions and revives keep their priority. Distant, unreachable, out-of-bounds
or lost targets leave movement to the current order. Within 2.2 m and a vertical offset of at most 1.4 m,
the bot turns toward the target and [Melee.lua](../Server/Combat/Melee.lua) can trigger the normal attack
without a firearm. The swing still locks movement during its animation. The bot can move again during cooldown.

## Completed offline verification

[The regression runner](../Tests/run_server_rules.py) compiles 76 plugin modules and executes 535 assertions against
the actual modules. Coverage includes every reflected category, six classes, both teams, native dependency semantics,
fixed items, all six empty assets, Firestorm, native infantry spawning, crew spawning, bundle-loading rule changes,
unavailable APIs, delayed assets, saved-draft versus next-round behavior, melee pursuit, attack timing,
objective priority and switching back to a firearm on redeployment.
The synthetic customization host deliberately retains omitted slots to reproduce V9's default-equipment behavior.
The round tests enable each primary category independently with sidearms disabled, then disable primaries again.
Separate offline comparisons against the stock data covered all 2,048 combinations of the 11 primary switches
for 71 unlocks with full, partial and hidden GUID lists. The US Assault kit's primary, sidearm and melee candidates
also passed six consecutive simulated rounds in each of these three cases.
