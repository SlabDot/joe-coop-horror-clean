# Joe

A co-op horror game for Roblox: 2 to 4 players scavenge, craft and solve their way out of a house while Joe, an AI character, hunts them. The game is a prototype.

<!-- GIF: Joe spots a player, the meter fills up, the player hides in a locker and Joe searches the room -->

Short paths start in `src/ServerStorage/Modules` (`JoeAI/...`) or `src/ServerScriptService/Server/Services` (names that end in `Service.luau`).

## Features

- **An enemy that sees and hears.** `JoeAI/Perception/Sight.luau` fills a meter from distance, cover, stance and light instead of a yes or no. Noises compete in a queue and get quieter for every room in between (`JoeService.luau`).
- **Path finding that recovers.** `JoeAI/Navigation` checks every path from `PathfindingService` against the real geometry. When Joe gets stuck, `DetourPlanner.luau` builds a small graph around him and searches it with A*.
- **A daily routine.** `JoeAI/ActivityPlanner` picks rooms and activities by weight, so Joe never walks a fixed patrol. He can drive away in his car, which gives the players time.
- **Rounds with stages.** `RoundService.luau` and `StageService.luau` run the match. Three stages open more of the house, and each stage has its own chain of locked areas (`ObjectiveService.luau`).
- **Joe learns.** After a catch, `JoeLearningService.luau` counters what the players used most, for example with a trap at a door.
- **Studio plugin for the map.** `src/ServerStorage/Tools/RoomGraphBuilder` finds the rooms of a house by flood fill, links them through their doors and writes the room graph the game uses.
- **Crafting as data.** 12 materials and 29 recipes and foods, one module each (`src/ReplicatedStorage/Shared/Config/Crafting`).
- **Debug overlay.** `JoeAI/Overlay` draws what Joe sees, plans and remembers into the world, for admins only.
- **Also here:** hiding spots with a breath minigame, hunger and sprint, classes with perks and levels, quests, a solo tutorial house, spectating.

## Built with

| Technology | What it does here | Where |
|---|---|---|
| [Luau](https://luau.org) | everything; most of the AI is in strict mode with types | `JoeAI/Types.luau` |
| [PathfindingService](https://create.roblox.com/docs/reference/engine/classes/PathfindingService) | the first route, checked and repaired afterwards | `JoeAI/Navigation/PathPlanner.luau` |
| [Plugin](https://create.roblox.com/docs/reference/engine/classes/Plugin) API | room graph tool with its own window in Studio | `src/ServerStorage/Tools/RoomGraphBuilder` |
| [CollectionService](https://create.roblox.com/docs/reference/engine/classes/CollectionService) | tags connect the map to the code | `src/ReplicatedStorage/Shared/Util/Maps.luau` |
| [Packet](https://devforum.roblox.com/t/packet-networking-library/3573907) | network messages packed into buffers | `src/ReplicatedStorage/Shared/PacketSync.luau` |
| [ProfileService](https://github.com/MadStudioRoblox/ProfileService) | saves with a session lock | `DataManager.luau` |
| [AnalyticsService](https://create.roblox.com/docs/reference/engine/classes/AnalyticsService) | funnels for joining and the tutorial, economy events | `AnalyticsService.luau` |
| [Argon](https://argon.wiki) | syncs `src` into Roblox Studio | `default.project.json` |
| [StyLua](https://github.com/JohnnyMorganz/StyLua), [selene](https://github.com/Kampfkarren/selene), Git hook | format, lint, and a check before every commit | `scripts/check-clean.sh` |

[docs/TECHNOLOGY.md](docs/TECHNOLOGY.md) explains each part with code.

## Work shown here

67 commits from September 17 to October 22, 2026. 316 Luau files with about 60,000 lines, without the libraries in `Packages` (counted on December 31, 2026).

| Work | In the history | Open first |
|---|---|---|
| Joe's AI: senses, navigation, states | September 19 to October 7 | `JoeAI/Controller/init.luau` |
| Room graph tool for Studio | September 19 to 20 | `src/ServerStorage/Tools/RoomGraphBuilder/Corridors.luau` |
| Rounds, crafting and objectives | September 21 to 25 | `RoundService.luau` |
| Debug overlay | September 22 to 23 | `JoeAI/Overlay/init.luau` |
| Stages, tutorial house, Joe learns | October 1 | `StageService.luau` |
| Hotbar and items in the hand | October 2 to 20 | `src/StarterPlayerScripts/Client/Controllers/HotbarController.luau` |

## Documentation

- [docs/JOE_AI.md](docs/JOE_AI.md): the AI in detail. [docs/WORLD.md](docs/WORLD.md): what the map must contain.
- [docs/GAME_PLAN.md](docs/GAME_PLAN.md) and [docs/PROJECT_STATE.md](docs/PROJECT_STATE.md): the design, and what is built and still open.
- [docs/CHANGELOG.md](docs/CHANGELOG.md): decisions, newest first.

## Running it

Open the place in Roblox Studio, run `argon serve` in this folder, connect the Argon plugin and press Play. The house, the lobby, the models and the interface objects are in the place file, not in this repo.

## Credits

- Made by SlabDot: game design and scripting.
- TopbarPlus and ZonePlus by ForeverHD, Janitor by Validark and howmanysmall, Promise by evaera, GoodSignal by stravant
- ProfileService by loleris, Packet by Suphi Kaner, Moonlite by MaximumADHD, RagdollModule by jlhklmn
- [ContextActionUtility](https://devforum.roblox.com/t/easy-mobile-buttons-contextactionutility/804219) by PseudoPerson, [CC BY 4.0](https://creativecommons.org/licenses/by/4.0)
- The project started from the FoodTruck template. Joe's behaviour is inspired by Hello Neighbor.

All rights reserved for the game's own code. The libraries keep the licences of their authors.
