# Server equipment rules

## Rule source and application timing

[ServerRules.lua](../Server/ServerRules.lua) reads each applied field through TONGA's native settings API, for example
`Settings:Get('SyncedBFSettings', 'EnableShotguns')` and `Settings:Get('SyncedBFSettings', 'Kit1Enabled')`, when a bot
deploys. A dotted key such as `SyncedBFSettings.EnableShotguns` is not a group name and produces an unknown-group
warning. The plugin keeps the native BFV category and kit field names, accepts sparse settings and boolean values as
booleans or `0` / `1` flags. If the settings API or dependency asset lookup fails, deployment stays paused and the plugin
logs the failing field or operation with the exception message, without retaining an absolute script path. When the
asset is present but a TONGA build hides its GUID collection, the plugin keeps deployment available with a conservative
slot-level allowlist and never treats an unknown weapon as legal after a category is disabled.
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
- Unlisted GUIDs remain allowed when queried directly, following native behavior. During bot loadout construction, an
  unlisted GUID cannot bypass a changed server rule. Primary, sidearm, gadget and melee slots use a fail-closed
  fallback until the dependency asset identifies the item, so a stale or differently shaped reflection object cannot
  reintroduce a banned weapon.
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

Infantry, native transport deployment, Firestorm, tanker and pilot paths share the same loadout builder.
A missing settings API, incomplete settings, missing dependency asset or missing required safe replacement prevents
deployment. The warning is limited until the settings recover. A missing GUID collection uses the conservative
slot-level allowlist described above, rather than an unchecked loadout.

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

[The regression runner](../Tests/run_server_rules.py) compiles 76 plugin modules and executes 350 assertions against
the actual modules. Coverage includes every reflected category, six classes, both teams, native dependency semantics,
fixed items, all six empty assets, Firestorm, native infantry spawning, crew spawning, bundle-loading rule changes,
unavailable APIs, delayed assets, saved-draft versus next-round behavior, melee pursuit, attack timing,
objective priority and switching back to a firearm on redeployment.
The synthetic customization host deliberately retains omitted slots to reproduce V9's default-equipment behavior.
