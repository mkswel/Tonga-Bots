# Tonga-Bots

Bots for Battlefield V servers running TONGA. They join like real players and fill up the teams, so you can play a
full round with only a few friends, or alone.

## What the bots do

- Play the objectives: capture flags, arm and defend MCOMs, push through sectors.
- Fight with real weapons, throw grenades, and fire rockets at tanks.
- Revive teammates, give out ammo and health, and build fortifications.
- Drive tanks and transports, ride along as gunners, and fly planes.
- Land on the beaches of Wake Island and Iwo Jima by boat, or swim ashore.
- Join squads, real players' squads too. If you are in a squad, you are its leader and your bots follow you.
- Leave to make room when a real player joins, and come back when they leave.

## Install

1. Copy the `Tonga-Bots` folder into your Battlefield V `plugins` folder.
2. Open `plugins\modlist.txt` and add a line that says `Tonga-Bots`.
3. Set **Max Players** in the TONGA launcher (`max_players` in `%APPDATA%\TONGA\Tonga.cfg`) to at least the mode's
   size (64 for Conquest and Breakthrough, 32 for Rush), or set `AutoBotCount` in `Shared\Config.lua` to at most
   Max Players. Adding more bots than the server's limit crashes the server.
4. Start your TONGA server and join it. The bots arrive a few seconds after the map has loaded for you.

Only the server needs the plugin. Players who join don't need to install anything.

Running the server with `-Server.InstancePath`? Then the plugin goes in the `plugins` folder inside that instance
folder instead.

Always use the latest TONGA DLL. New bot features need it.

## Maps and modes

Every map works. Pick a mode the map really has. If you pick one it doesn't have, the map loads with no flags and
nobody spawns, and the game shows no error.

| Mode | Mode name | Maps |
|---|---|---|
| Conquest | `Conquest0` | All |
| Breakthrough | `Breakthrough0` | All |
| Rush | `Rush0` | Narvik, Devastation, Twisted Steel, Rotterdam, Operation Underground, Mercury, Wake Island |
| Frontlines | `FrontlinesMedium0` | Most maps. Not on Fjell 652 or Panzerstorm |
| Frontlines (64 players) | `Frontlines0` | Arras, Devastation, Marita |
| Final Stand | `FinalStandAlone0` | Fjell 652, Arras, Devastation, Aerodrome |
| Domination, Team Deathmatch, Squad Conquest, Outpost, Airborne | as named in the game | The maps that have them |

These don't work: Mercury with `FinalStand0`, and Provence with `Conquest1`.

## Something wrong? Report it

When a bot does something odd, type this in chat right away:

```
!bots report what happened
```

For example: `!bots report tank stuck on the rocks near B`

This saves a file in `plugins\Tonga-Bots\data\`. Send that file along with your message. It tells us the map, where
you were standing and what the bots around you were doing. Nobody else sees the command in chat.

`!bots perf` shows how much work the bots are giving the server.

## Chat commands

Type these in chat. Nobody else sees them.

| Command | What it does |
|---|---|
| `!bots report what happened` | Saves a problem report (see above) |
| `!bots perf` | How much work the bots are giving the server |
| `!bots settings` | Lists every setting and its value |
| `!bots set RespawnDelay 3` | Changes a setting. It stays changed after a restart |
| `!bots set amount 20` | Sets how many bots play, right away: missing bots join one by one, extra ones leave one at a time (dead ones first). It stays set for the next maps too. `!bots set amount auto` goes back to the mode's normal size |
| `!bots reset RespawnDelay` | Puts a setting back. `!bots reset all` puts them all back |
| `!bots add 5` | Adds 5 bots now. `!bots add 5 2` adds them to team 2 |
| `!bots kickall` | Removes every bot until the next map |
| `!bots help` | Lists the commands |

At first, everyone can use every command. On a public server, open `Shared\Config.lua` in a text editor and put
your name in `Admins`, e.g. `Admins = { "YourName" },`. Then only the players listed there can change settings or
add and remove bots. Everyone can still send reports.

## Firestorm squads and warmup

Solo gives each player an independent team. Duo and Squad allow up to two and four players per team. The server keeps human parties together within those limits, fills available squad seats with bots and uses separate native teams for opposing squads. The room's friendly fire setting still applies to squadmates.

The plugin fills up to 60 player slots independently of soldier deployment. With **Disable pre-round**, an already-created Bot roster can open the hangar deployment anchor on its own after 1.5 seconds. Otherwise the hangar still waits for a real player's live soldier. Bots deploy at most three times per second. Bots move at about 6 Hz in the hangar without attacking. During Firestorm warmup the server cancels damage from player and bot attacks. After native warmup the roster locks. Eliminated bots stay out until the next round. Downed squad members can still be revived. Late arrivals can trigger the map's shorter countdown.

The server shuffles squads once and gives each a share of the 20–50 second jump window proportional to its bot count. Members leave together with small offsets when the land and combat-area checks pass. Before the first fire circle is available they steer toward sampled land. Once the circle or resource scan is available, they prefer a reachable dry resource location and keep a dry landing target while adjusting their randomized descent. If a sampled landing is water or outside the allowed area, they try a bounded set of alternate headings. Each bot schedules its first parachute request 8–18 seconds from actual seat departure. The game can also eject passengers or open a parachute on its own.

Before the hangar anchor is ready, bots select their Firestorm kits one at a time without spawning. During hangar deployment the plugin requests the Firestorm soldier with the native backpack and shared ammunition system. When that option is unavailable, the game selects the soldier for the team.

If a bot leaves a seat and the game fails to supply a soldier, the replacement can use a dry ground sample inside the play area. A bot already on the ground waits for contact confirmation without steering like a parachutist. Parachute requests and retries are limited to the 8–18 second window.

During descent bots check the ground below their projected path. When approaching water, they slow down or turn toward a closer dry landing spot. On the ground they prioritize escaping the fire, regroup with their squad and use the game's revive interaction for downed teammates. The shared resource scan reserves destinations for guns and ammunition even when the map has many special sites. For indoor loot, bots try a suitable window in calm conditions and fall back to a nearby doorway. They face the selected door and briefly wait for it to move.

Bots approach the interaction point of a crate and can try a different side when the lid or nearby cover blocks their view. After using a crate, the bot releases the button and checks for new loose items nearby, even if the crate still has a prompt. It approaches a gun to within 1.75 m, checks its body heading and waits for its aim to settle within one degree. It checks the item again before pressing interact. If the first gun or ammunition pickup fails, it can step back, approach within 1.25 m and retry once with a longer hold. For floor loot it requests a crouch on that retry and adjusts its aim to the observed pose. Only the game can transfer and remove loot. The plugin never gives a bot a copy of an item.

With the matching Tonga-Pilot runtime, a bot can submit the selected loose item to the game's server pickup logic after releasing interact. The bot checks for inventory changes and rechecks the target first. Empty weapon models are excluded from navigation. Older runtimes keep the input-only behavior.

Healthy bots without usable weapons or with very little ammunition favor supplies. A bot with an empty gun prioritizes compatible ammunition when the game exposes its type. With one gun and a free weapon slot it can try to pick up a second gun. Bots also look for nearby healing items, plates, vests, backpacks, gadgets and throwables while heading toward more distant supplies. Retreat becomes more likely at critical health. Equipped bots can pursue enemies, shoot, use recognized throwables and anti-vehicle gear, and attempt healing and armor use.

The server's `Firestorm pickup` summary separates observations, presses and inventory gains. Repeated scans can count the same item. `Firestorm inventory` reports weapon lists, slots, crate handoffs and sampled input. `Firestorm kit` reports deployment defaults and distinguishes a gun gain accompanied by removal of the original pickup (`gunPaired`) from a gain without removal evidence (`gunUnverified`). `Firestorm jump` also reports resource-targeted glides.

The compatible Tonga-Pilot runtime counts Bots toward the native warmup target only when the host selects **Disable pre-round** in Solo, Duo or Squad. The server log reports the native player count, target, enrolled Bots and countdown state under `Firestorm native warmup`.

## Settings

The settings you might want to change, with `!bots set` or in `Shared\Config.lua`:

| Setting | What it does |
|---|---|
| `AutoBotCount` | How many bots join. `auto` (the default) fills the server to the mode's normal size (Rush 32, Conquest 64). A number, like `32`, puts that many bots on every map. Keep it at or below **Max Players** in the TONGA launcher (going over crashes the server). `!bots set` applies it right away |
| `AutoBotsWaitForHuman` | `true`: bots wait for a real player. `false`: bots start on an empty server |
| `BotsMakeRoomForHumans` | `true`: a bot leaves when a real player joins its team |
| `RespawnDelay` | Seconds before a dead bot spawns again |
| `GiveUpSeconds` | Seconds a downed bot waits for a revive |
| `NamePrefix` | Text in front of new bots' names, e.g. `!bots set NamePrefix "[BOT] "` |

Settings changed in chat are saved in `plugins\Tonga-Bots\data\settings.txt`, and they win over `Config.lua`.
Delete that file, or use `!bots reset all`, to go back to `Config.lua`'s values.

### Server equipment rules

Bots choose their infantry class, weapons and fixed equipment from the server's applied equipment rules.
Disabled weapon categories also apply to tanker and pilot inventories. A restricted slot with no legal choice is
explicitly emptied, including melee weapons. Firestorm bots deploy with a native Firestorm kit, empty gun slots and
a melee weapon if allowed. They can switch to a gun once the game supplies it and it has ammunition.

In other modes, bots with a melee weapon and no primary or sidearm close in on nearby infantry and strike
at arm's length. They resume their orders when they lose sight of the enemy or cannot reach them.

In Tonga-Pilot, save the server rules and select **Start next round** to apply them. Bots read the game's active
rules when deploying. Saving a draft leaves the current round and living bots' equipment unchanged.
After a melee-only round, you can re-enable individual primary categories and leave sidearms disabled.
Bots whose class has an eligible primary equip one on deployment. Other classes can still be melee-only.
If the runtime cannot provide the settings, dependency asset or a safe empty slot, bots wait to deploy and report the
reason. If the runtime hides part of the weapon list, the plugin can still identify the game's standard primaries.
Unidentified primaries stay unavailable under partial restrictions.

## Known issues

- On Wake Island and Iwo Jima Breakthrough, about one boat crew a round gets killed for leaving the combat area near
  the beach.
- In Rush and Breakthrough, a few defenders die when their sector falls while they are still in it.
- Mercury Rush is hard for attackers: bots struggle with enemies above and below them.
- A few bot planes crash each round.
- Vehicles sometimes get stuck on rocks, and the crew gets out.

## Questions

**No bots join.** Check that `Tonga-Bots` is in `modlist.txt`, then wait a few seconds after the map has loaded. With an older TONGA, the bots come once you spawn.

**The map loads but nobody spawns.** The map doesn't have that mode. See [Maps and modes](#maps-and-modes).

**The server crashes while bots are joining.** **Max Players** in the TONGA launcher (`max_players` in
`%APPDATA%\TONGA\Tonga.cfg`) is lower than the bot count (for example, `32` on a Conquest server with
`AutoBotCount = "auto"`, which tries to fill to 64). Raise **Max Players** to at least the mode's size, or set
`AutoBotCount` in `Shared\Config.lua` to at most Max Players. (If `BotsMakeRoomForHumans` is `false`, leave room
for human players too.)

**The server feels slow.** Type `!bots perf`, then lower the bot amount, e.g. `!bots set amount 32`.

**I want to see everything the bots do.** Set `DebugLog = true`. The TONGA log, in `%APPDATA%\TONGA\logs\`, then
lists every bot decision. This is meant for developers, and the log gets very long.

## Credits

- **[xOnlyFadi](https://github.com/xOnlyFadi)**: creator and main developer.
- **[dm_tomhe](https://github.com/DmTomHL)**: contributor (spawn and navigation fixes, cover search, tank and gun-post gunners).
- **[fun-bots](https://github.com/Joe91/fun-bots)** (Venice Unleashed): the idea of server bots that play like real players.
- **[TONGA](https://marne.io)**: the server platform the bots run on.

## AI use

AI was used in making Tonga-Bots. Every change is tested on a real server before it is released.

## Offline equipment tests

With Python 3 and the standalone Luau CLI installed, run `python Tests/run_server_rules.py <path-to-luau>`.
Keep `luau-compile` beside `luau`. The runner compiles the plugin and tests the actual rules, loadout, infantry
selection, native infantry deployment and vehicle crew deployment modules against a synthetic host.
See [Server equipment rules](docs/ServerEquipmentRules.md) for the integration and timing contract.
