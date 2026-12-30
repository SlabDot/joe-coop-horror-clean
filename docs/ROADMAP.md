# Roadmap

Joe is a co-op horror game: 2-4 players enter one house together, collect materials, craft, complete
objectives and escape while a single server-authoritative AI antagonist named **Joe** hunts them.
Matches are round-based; between rounds players sit in a Lobby where currency, classes, cosmetics and
stats persist.

The design authority is the design brief (not in this repo). It is the original
brief and it is never edited. This roadmap implements it. Where the brief is silent, the decision is
recorded in [Open questions](#open-questions) so it can be overruled.

The brief gives *behaviour and intent*. It gives almost no numbers — no sight range, no chase speed,
no round length, no prices. Every one of those is designed in [BALANCE.md](BALANCE.md) before the
lane that consumes it. See [Design gaps](#design-gaps).

## Contents

1. [Session shape](#session-shape)
2. [How to read this roadmap](#how-to-read-this-roadmap)
3. [Milestone map](#milestone-map)
4. [Parallel-work rules](#parallel-work-rules)
5. [Systems → docs](#systems--docs)
6. [M0 Foundation](#m0-foundation)
7. [M1 Joe core](#m1-joe-core)
8. [M2 House and interaction](#m2-house-and-interaction)
9. [M3 Player systems](#m3-player-systems)
10. [M4 Progression](#m4-progression)
11. [M5 Feel](#m5-feel)
12. [M6 Release](#m6-release)
13. [Design gaps](#design-gaps)
14. [Docs status](#docs-status)
15. [Suggested staffing](#suggested-staffing)
16. [Open questions](#open-questions)

---

## Session shape

These are fixed; everything else builds on them.

| Decision | Value |
|---|---|
| Structure | Round-based co-op matches, lobby between rounds |
| Players per house | 2-4, one shared house instance |
| Joe | One server-authoritative AI per match, shared by all players |
| Round ends when | All players escaped, all players caught, or the round timer expires |
| Persists across matches | Currency, classes, cosmetics, class XP, rank, stats, quests |
| Does **not** persist | Materials, crafted items, objectives, door states, Joe — everything inside the house |

The lobby/match boundary is the most important line in the codebase. Anything that touches the
player's profile lives on the lobby side. Anything that lives and dies with a round is held in a
per-match server table owned by
`RoundService` (`src/ServerScriptService/Server/Services/RoundService.luau`) and is never written
to a profile. `QuestKit` boards are lobby-side only — see rule 6.

---

## How to read this roadmap

- **Milestones** (M0-M6) each end in something playable or shippable.
- Each milestone is split into **waves**. Everything inside a wave can run at the same time.
- Each wave is split into **lanes**. A lane has one owner, owns named files, and has a checklist.
- `needs:` names what must land first. No `needs:` inside an open wave means start now.
- **Done when** is the milestone's acceptance test. Don't start a dependent lane until it passes.
- A lane that changes a tunable updates [BALANCE.md](BALANCE.md) in the same change.

---

## Milestone map

```mermaid
flowchart LR
  M0A[M0.A Strip] --> M0B[M0.B Contracts]
  M0B --> M0C[M0.C Round skeleton]
  M0C --> M1[M1 Joe core]
  M0C --> M2[M2 House + interaction]
  M1 --> M2
  M1 --> M3[M3 Player systems]
  M2 --> M3
  M0B --> M4[M4 Progression]
  M3 --> M4
  M2 --> M5[M5 Feel]
  M3 --> M5
  M4 --> M6[M6 Release]
  M5 --> M6
```

| Milestone | Playable result | Widest parallel point |
|---|---|---|
| M0 | Clean boot, contracts frozen, 2-4 players queue into a house, Joe walks to a point | 3 lanes, then 1 (contracts), then 3 |
| M1 | Joe sees you, chases you, loses you, searches, gives up, catches you | 4 lanes |
| M2 | A house that reacts: doors, noise, hiding, Joe's routine, the Power Plant trip | 5 lanes |
| M3 | **Playtest 1.** Full round: materials → craft → objectives → escape, with sabotage | 6 lanes |
| M4 | **Playtest 2.** Lobby, currency, classes, shop, leaderboards, saves | 6 lanes (runs alongside M5 art) |
| M5 | Animation, audio, chase music, lighting, Joe's tells | 5 lanes |
| M6 | Published | checklist |

M4 depends on M3 only for the events it counts (`PlayerEscaped`, `ObjectiveCompleted`,
`SecretFound`). Its persistence, lobby UI and shop work can start the moment M0.B freezes
`ProfileTemplate` and `PacketSync`.

---

## Parallel-work rules

These rules are what make lanes safe to run at once. Break one and lanes overwrite each other.

1. **One owner per file.** Every lane lists the files it owns. Needing a change in someone else's
   file means asking that owner, not editing it.
2. **`PacketSync` is renumbered exactly once, in M0.B.** Packet ids are positional — the client reads
   them off attributes written in declaration order, so inserting or reordering a line shifts every
   packet below it. M0.B rewrites
   [`src/ReplicatedStorage/Shared/PacketSync.luau`](../src/ReplicatedStorage/Shared/PacketSync.luau)
   in one ordered pass covering M1-M4. After that it is **append-only, at the end, by one owner**.
   Nothing else compiles until that file lands.
3. **The save schema is frozen in M0.B.**
   [`src/ServerScriptService/Modules/ProfileTemplate.luau`](../src/ServerScriptService/Modules/ProfileTemplate.luau)
   gets every key for every milestone up front; empty tables are fine. Containers must exist because
   `DataManager:SetValue` refuses an unknown intermediate path segment. `LastTimeJoined`,
   `LastTimeLeaved`, `Playtime` and `Visits` are written by `DataManager` itself and must survive.
   Schema edits go through the schema owner.
4. **Config shapes are frozen in M0.B.** Each file in `Shared/Config` ships with its Luau type and
   2-3 sample rows. Content lanes fill rows; system lanes read them. Neither changes a shape alone.
5. **`GameEvents` is the decoupling bus.** Systems *emit* into
   [`src/ReplicatedStorage/Shared/GameEvents.luau`](../src/ReplicatedStorage/Shared/GameEvents.luau).
   Quests, class XP, rank, stats and analytics *subscribe*. No system calls `QuestService`,
   `SkillService` or `RankService` directly, so those lanes never touch each other's files.
6. **Round state never enters a profile.** In-match objectives, carried materials and crafted items
   are per-match, shared by 2-4 players, and die with the round. They live in `RoundService`'s match
   table. `QuestKit` writes into the player's save and is therefore for persistent challenges only.
7. **Studio work is its own lane.** The house, the lobby, the Power Plant, Joe's rig and every
   ScreenGui live in the place file. Code lanes build against the names in [WORLD.md](WORLD.md) and
   placeholder parts, never hard-coded Workspace paths — resolve through
   `src/ReplicatedStorage/Shared/Util/Maps.luau` (the Joe one, written in M0.C).
8. **Server is authoritative and the client is hostile.** Joe's state, perception, positions,
   pickups, crafts, objective completion, escapes and currency are all decided on the server.
   Clients render hints and send *intents*. Every client→server read endpoint goes through
   `PacketGuard.connect`; every action endpoint validates reach, ownership, cost and cooldown on the
   server rather than relying on the rate limit.
9. **Numbers live in config.** No lane hard-codes a speed, radius, duration or price. Tunables go in
   `Shared/Config` (Joe's in `JoeConfig.luau`, everything else in `GameConfig.luau`) and every one of
   them gets a row in [BALANCE.md](BALANCE.md) in the same change.
10. **Joe has exactly one public face.**
    `JoeService` (`src/ServerScriptService/Server/Services/JoeService.luau`) is the only module
    other services talk to (`GetState`, `Stun`, `Distract`, `RaiseStimulus`). The internals under
    `src/ServerScriptService/Modules/JoeAI/` are private to the Joe lane.

---

## Systems → docs

| System | Spec | Owner doc for its numbers |
|---|---|---|
| Joe's perception, state machine, routine, search, trip | [JOE_AI.md](JOE_AI.md) | [BALANCE.md](BALANCE.md) |
| House layout, room graph, lobby, Power Plant, tags and attachment names | [WORLD.md](WORLD.md) | [BALANCE.md](BALANCE.md) |
| Currency, classes, rank, quests, leaderboards, persistence | [PROGRESSION.md](PROGRESSION.md) | [BALANCE.md](BALANCE.md) |
| Every tunable, with unit and rationale | [BALANCE.md](BALANCE.md) | — |
| Joe, player and prop animation clips and publishing | [ANIMATIONS.md](ANIMATIONS.md) | — |
| Stimulus sounds, chase music, ambience, mix | [AUDIO.md](AUDIO.md) | [BALANCE.md](BALANCE.md) |
| Gamepasses, dev products, boosts, store copy | [MONETIZATION.md](MONETIZATION.md) | [BALANCE.md](BALANCE.md) |

---

## M0 Foundation

**Goal:** the FoodTruck game is gone, every contract the parallel lanes need exists, and 2-4 players
can queue in a lobby, land in a house together and watch Joe walk to a point. Nothing else.

### Wave M0.A: Strip

Three lanes, run together, boot-test before merging. The full keep/reseed/delete decision per file is
the manifest that produced this roadmap; this is the summary.

#### Lane A1: Server strip

Owns `src/ServerScriptService/`.

- [x] Delete the feature services: `CustomerService`, `RestaurantService`, `KitchenService`,
      `DishService`, `FarmService`, `RanchService`, `ProcessingService`, `StaffService`,
      `PlotService`, `PlotSignService`, `PlotUpgradeService`, `LandService`, `PlacementService`,
      `DecorService`, `DismantleService`, `LikeService`, `TipJarService`, `ShopStockService`,
      `OfflineGainsService`, `DayService`, `ItemService`.
- [x] Delete `Modules/CrewKit.luau`, `Modules/StockKit.luau`, `Modules/Stations.luau`.
- [x] Keep untouched: `ModuleLoader`, `DataManager`, `PlayerProfile`, `PacketGuard`, `Badges`,
      `WalletKit`, `QuestKit/`, `ProgressionKit/`, `Packages/ProfileService`, `ServerLoader`, and the
      live-ops services (`MonetizationService`, `PlaytimeRewardService`,
      `FriendBoostService`, `VipPerksService`,
      `SettingsService`, `EffectService`, `AdminHighlightService`, `CommandService`).
- [x] Boot the server with the deletions in place; zero `ModuleLoader` warnings.

#### Lane A2: Client and shared strip

Owns `src/StarterPlayerScripts/`, `src/ReplicatedStorage/Shared/Util/`, `src/ReplicatedFirst/`.

- [x] Delete the feature controllers: `CustomerController`, `KitchenController`,
      `OrderTicketsController`, `FarmController`, `RanchController`, `ProcessingController`,
      `StaffController`, `StaffPanelController`, `PlacementController`, `PlacementGhost`,
      `PlacementHudController`, `ToolPlacementController`, `GridController`, `BuildFXController`,
      `DecorController`, `DismantleController`, `PlotPromptVisibilityController`,
      `PlotUnlockEffectController`, `OfflineController`.
- [x] Delete the feature utils: `Economy`, `Catalog`, `BuildZones`, `Footprints`, `ItemTemplates`,
      `DecorTemplates`, `PlacementKit`, `PlotStars`, `MoneyProp`,
      `Shared/Constants/CharacterAttributes.luau`.
- [x] `CashFly` and `Maps` were deleted in the 2026-09-18 cleanup rather than reseeded. `Maps` must
      be **rewritten from scratch** against [WORLD.md](WORLD.md) §2 by M0.C's World lane; there is no
      world resolver until it lands. `ShopCard` was deleted too — it was a FoodTruck ItemShop/Sell card
      renderer with no requirers, and M4's Shop lane writes the Joe one. `Wallet` survives, retargeted
      at `Currency`.
- [x] Keep `UIKit`, `Format`, `Abbreviate`, `PullRetry`, `TimerKit` (+ its `.meta.json`), `Sfx`,
      `WorldLabel`, `AnimVariant`, `StepAssist` (Joe and fleeing players both need stair traversal).
- [x] `ClientReady.luau`: `WaitForPlotIndex` and `WaitForPlotModel` deleted. The readiness milestones
      are `DataLoaded` and the `PlayerData` folder; the `LobbyReady` attribute arrives with
      `RoundService` in M0.C.
- [x] `LoadingHandler.client.luau`: the `PlotIndex` and plot-model milestones are gone — they hung
      every join until the 90s failsafe. It waits on `LobbyReady` once M0.C sets it.

#### Lane A3: Repo and tools

Owns `default.project.json`, `tools/`, `README.md`.

- [x] `default.project.json`: `"name"` is `JoeGame`; `CharacterWalkSpeed` is `16` and
      `CharacterJumpHeight` is `6.2`, matching [BALANCE.md](BALANCE.md) and `GameConfig.Movement`;
      `StreamingEnabled` stays on but the house must be confirmed to stream correctly with it.
- [x] Delete `tools/plugins/AttractionPreviewer/` (including its own `plugin.project.json`) and
      `tools/commandbar/TagBuildZones.luau`.
- [x] `scripts/check-clean` passes with no stray files.

### Wave M0.B: Contracts

**One person.** These four files have to agree with each other and everything else waits on them.
needs: M0.A.

- [x] **`Shared/PacketSync.luau`** — full ordered rewrite (see rule 2). Declaration order, all
      `Packet(name, Packet.Any)` with a direction + payload comment:
      `Notify`, `AdminCommand`, `JoinTelemetry`, `PlayEffect`, `ToggleSetting`,
      `QueueState`, `RequestQueue`, `JoinQueue`, `LeaveQueue`,
      `RoundState`, `RequestRoundState`,
      `JoeHint`, `NoiseEmitted`,
      `MaterialSnapshot`, `RequestMaterials`, `CollectMaterial`,
      `CraftSnapshot`, `RequestCrafting`, `CraftItem`, `UseItem`,
      `ObjectiveSnapshot`, `RequestObjectives`, `InteractObjective`,
      `EscapeAttempt`, `HideEnter`, `HideExit`, `HideState`, `Sabotage`,
      `ClassSnapshot`, `RequestClasses`, `EquipClass`, `UnlockClass`,
      `ShopSnapshot`, `RequestShop`, `BuyShopItem`,
      `CurrencyUpdate`, `LeaderboardSnapshot`, `RequestLeaderboard`,
      `QuestSnapshot`, `RequestQuestData`, `ClaimQuest`,
      then the surviving live-ops packets (`PromptProduct`, `PromptGamepass`, `OpenCashStore`, ...).
      Shared match state uses the server's broadcast `:Fire(data)`; per-player state uses
      `:FireClient(player, data)`. (built as a superset in a different order; see the file for the live list)
- [x] **`Modules/ProfileTemplate.luau`** — full reschema, every key through M4:

| Key | Shape | Used from |
|---|---|---|
| `Currency`, `TotalCurrency` | number (the `Total` pairing drives `AdjustValue` auto-totalling) | M4 |
| `OwnedClasses`, `EquippedClass` | `{ Scavenger = true }`, `"Scavenger"` | M4 |
| `ClassXp` | `{ [classId] = totalXp }` for `ProgressionKit.Tracks` | M4 |
| `OwnedCosmetics`, `EquippedCosmetics` | `{ [id] = true }`, `{ [slot] = id }` | M4 |
| `RankPoints` | number (cached; `Ladder` recomputes from sources) | M4 |
| `Stats` | `Matches`, `Escapes`, `Caught`, `Objectives`, `Materials`, `Crafts`, `Secrets` | M3 |
| `SecretsFound` | `{ [secretId] = true }` — first-discovery is per account | M3 |
| `Quests`, `DailyQuests` | `{ Index = 1, Progress = {}, Claimed = {}, Pending = {} }` per board | M4 |
| `Settings` | `{ Music = true, SFX = true }` (mirrored) | M0 |
| `Tutorial` | `{ Step = 0, Completed = false }` | M4 |
| `DailyRewards`, `PlaytimeRewards`, `Boosts`, `StarterPack`, `GroupRewardClaimed`, `FunnelStep` | kept live-ops shapes | M4 |
| `GamePasses`, `RobuxSpent` | kept | M4 |
| `LastTimeJoined`, `LastTimeLeaved`, `Playtime`, `Visits` | written by `DataManager`; must exist | M0 |

- [x] `DataManager.MIRROR_KEYS` is `{ Currency, Settings }`. Every mirrored key replicates to
      every client on every change, so nothing else goes in there.
- [x] **`Shared/GameEvents.luau`** — rewrite the event set and exported types. Types: `JoeState`
      (`"Idle" | "Routine" | "Suspicious" | "Chase" | "Search" | "Away" | "Stunned"`), `NoiseKind`,
      `MaterialRarity`, `ClassId`. Events:

| Event | Args | Emitted by |
|---|---|---|
| `RoundStarted` / `RoundEnded` | matchId, players / matchId, outcome | `RoundService` |
| `PlayerEscaped` | player, secondsTaken | `EscapeService` |
| `PlayerCaught` | player, joePosition | `JoeService` |
| `ObjectiveCompleted` | player, objectiveId | `ObjectiveService` |
| `MaterialCollected` | player, materialId, rarity | `MaterialService` |
| `ObjectCrafted` / `ObjectUsed` | player, itemId | `CraftingService` / `CraftedItemService` |
| `JoeStateChanged` | previous, next, reason | `JoeService` |
| `JoeStunned` | player, seconds | `JoeSabotageService` |
| `JoeDeparted` / `JoeReturned` | seconds away / — | `JoeTripService` |
| `NoiseEmitted` | kind, position, loudness, player? | `StimulusService` |
| `SecretFound` | player, secretId | `SecretService` |
| `ClassEquipped` | player, classId | `ClassService` |

- [x] **`Shared/Config/`** shapes with types and sample rows: `GameConfig` (reseeded: `Round`,
      `Currency`, `Crafting`, `Materials`, plus the `Data` and `Monetization` blocks `DataManager`
      requires — `Data.StoreName` becomes `JoeGame_v1`, which is a deliberate clean wipe),
      `JoeConfig`, `CraftingConfig` (materials + recipes), `ClassesConfig`, `RoundConfig`
      (phases, party, objectives, exits), `ShopConfig`, the still-missing `RoomGraph`, and the
      reseeded `TutorialSteps`, `OnboardingFunnel`,
      `ImagesConfig`, `BoostConfig`, `EffectRegistry`.
- [x] **Docs:** first pass of [WORLD.md](WORLD.md) (house, lobby, Power Plant, tag and attachment
      names) and [JOE_AI.md](JOE_AI.md) (state contract), so M1 and M2 can start from a spec.

### Wave M0.C: Round skeleton

needs: M0.B. Three lanes.

#### Lane Round

Owns `RoundService.luau`, `MatchmakingService.luau`, `HouseService.luau`,
`Controllers/RoundController.luau`, `Controllers/QueueController.luau`.

- [x] `MatchmakingService`: lobby queue, party of 2-4, countdown when the minimum is met.
- [x] `RoundService`: the state machine `Lobby → Countdown → Active → Ending → Lobby`, the match
      table (players, their state, the clock), and resolution on all-escaped / all-caught / timeout.
- [x] `HouseService`: build one house instance per round from a Workspace template, hand out spawn
      points, tear it down cleanly with a `Janitor` on `RoundEnded`. (the house lives in Workspace; the janitor resets match props rather than cloning a template)
- [x] `RoundState` broadcasts phase + `TimerKit` timer (start + duration, so the client computes the
      countdown itself instead of receiving a tick every second).
- [x] Lobby teleport in and out; `LobbyReady` attribute set for the loading screen.

#### Lane Joe skeleton

Owns `JoeService.luau`, `Modules/JoeAI/init.luau`, `Modules/JoeAI/Locomotion.luau`.

- [x] Joe spawns as a `Model` with a `Humanoid` at the house's Joe node on `RoundStarted`, despawns
      on `RoundEnded`.
- [x] `Locomotion`: `PathfindingService:CreatePath` with agent parameters sized to Joe's rig,
      `ComputeAsync` in a `pcall`, waypoint following with `Humanoid:MoveTo`, a jump on
      `Enum.PathWaypointAction.Jump`, and recovery when `Blocked` fires or a compute fails. (built as `Modules/JoeAI/Navigation/`, not `Locomotion`)
- [x] `JoeService:GetState()` returns `"Idle"`; Joe walks to a commanded point and stops. (no `GetState`; state goes out through the `JoeStateChanged` packet and `IsHunting()`)

#### Lane World (Studio)

Owns the place file. Runs continuously from here to M6.

- [x] Lobby area with the six UI anchors from the brief (Play, Classes, Shop, Currency,
      Leaderboards, Game Information).
- [x] Greybox house: named rooms, doorways, stairs, at least two floors, an exterior loop.
- [x] Write `Shared/Util/Maps.luau` from scratch against [WORLD.md](WORLD.md) §2 — the FoodTruck
      one was deleted. Its targets exist: `Workspace.Lobby`, `Workspace.House` (`Rooms`, `Doors`,
      `MaterialSpawns`, `Exits`, `HidingSpots`), `Workspace.PowerPlant`, Joe's spawn node.
- [x] Joe placeholder R15 rig with a `Humanoid` and a `PrimaryPart`.

**Done when:** four players in Studio queue, get moved into one house together, see a synchronised
round timer, watch Joe walk a commanded route through two floors without getting stuck, and get
returned to the lobby when the timer expires.

---

## M1 Joe core

**Goal:** the brief's state flow — Normal → Suspicious → Chase → Search → Normal — working end to
end, with the chase actually threatening. No crafting, no objectives; use an admin command to place
the player and a test button to raise a stimulus.

needs: M0.C. Four lanes.

#### Lane Perception

Owns `Modules/JoeAI/Perception.luau`, `Shared/Util/VisionCone.luau`.

- [x] FOV cone test on Joe's head `CFrame`, plus a distance falloff and a peripheral falloff.
- [x] Line of sight: `WorldRoot:Raycast` from Joe's head to the target's HRP and torso with a
      `RaycastParams` blocklist of characters and Joe himself; a `GetPartsObscuringTarget` pass for
      the cheaper multi-point check. (raycast only; no `GetPartsObscuringTarget` pass)
- [x] Output is a 0-1 suspicion **contribution** per player per tick, not a boolean. Crouching,
      darkness and distance reduce it; sprinting and proximity raise it.
- [x] Suspicion accumulates with a rise rate and decays with a separate, slower decay rate; crossing
      the chase threshold is what confirms a player's location.
- [x] `VisionCone.luau` is shared so the client's suspicion meter uses the same math — display only,
      the server value is authoritative.
- [x] Tick budget: perception runs on a fixed cadence, not every `Heartbeat`, and only against
      players in the same or adjacent room per `RoomGraph`.

#### Lane Brain

Owns `Modules/JoeAI/Brain.luau`, `Modules/JoeAI/Search.luau`.

- [x] The seven states with explicit entry/exit conditions, documented in [JOE_AI.md](JOE_AI.md).
- [x] `Suspicious`: stop the current activity, turn toward the stimulus or the suspicion source,
      approach cautiously. Falls back to `Routine` when suspicion decays below the threshold.
- [x] `Chase`: entered when suspicion crosses the chase threshold or Joe is at grab range. Joe knows
      the player's *last seen* position, refreshed while he has sight — never the live position.
- [x] `Search`: entered when sight is lost. `Search.luau` produces the ordered waypoint list — last
      known position, then hiding spots, room exits and adjacent rooms in the room graph — and Joe
      works it until the search timeout expires or he re-acquires.
- [x] Give-up returns Joe to `Routine`, with a raised suspicion floor for a short window so an
      immediate second noise re-escalates faster than a cold one. (on edge for `OnEdgeSeconds`: sight ×`OnEdgeSightMul`, noise ×`OnEdgeHearingMul`)
- [x] Every transition fires `GameEvents.JoeStateChanged` with a reason string; nothing else needs to
      inspect Joe's internals.

#### Lane Chase

Owns `Modules/JoeAI/Locomotion.luau` (extends M0.C), the catch path inside `JoeService.luau`.

- [x] Repath on a cadence during chase rather than every frame, plus an immediate repath when the
      target's room changes or the path is blocked.
- [x] Per-state speeds driven from `JoeConfig`; chase speed is set so a sprinting player can open a
      gap on a straight but loses it on corners.
- [x] Stair and furniture recovery: `StepAssist` on Joe's rig, plus a stuck detector — if Joe's
      displacement stays under a threshold for a few seconds, drop the path and recompute from his
      current position.
- [x] Catch: a grab reach check at the server tick, not a touch event. Fires `PlayerCaught`.
- [x] Catch resolution for M1 is "the player is out for the round and becomes a spectator". See
      [Open questions](#open-questions) — respawn is the alternative. (superseded: catches drop materials and send the player to the yard; the stage sets how many catches a player survives)

#### Lane Awareness UI

Owns `Controllers/JoeAwarenessController.luau`, `Controllers/HUDController.luau`.

- [x] Suspicion meter fed by `JoeHint` (server-sent, per player, throttled).
- [x] Chase vignette, heartbeat and a directional cue for Joe's bearing; all display-only.
- [x] HUD arbitration: round timer, suspicion meter, later the objective list and carried stack.

**Done when:** a player can be spotted across a lit room but not through a wall, Joe closes a
two-room gap through a doorway and up a staircase without snagging, loses the player behind a corner,
searches the last known area and two adjacent rooms, gives up, and returns to walking. A player who
stands still in the open is caught.

---

## M2 House and interaction

**Goal:** Joe belongs in the house. He opens doors, uses furniture, reacts to noise he did not see,
runs an unpredictable routine, and occasionally drives to the Power Plant.

needs: M1 (Brain and Perception). Five lanes.

#### Lane Stimulus

Owns `StimulusService.luau`, `Shared/Util/StimulusKit.luau`.

- [x] The single place a disturbance is raised: door opened or slammed, object dropped or thrown,
      glass broken, sprinting footsteps, a crafting station running, a scripted trigger.
- [x] Each stimulus carries kind, world position, loudness and a decay; `StimulusKit` owns the
      loudness-over-distance falloff so the client's audio cue and Joe's perception agree.
- [x] Walls attenuate: a stimulus in a room not adjacent in `RoomGraph` loses a configured amount. (`HearingPerWallMul` per extra room, in JoeService)
- [x] Fires `GameEvents.NoiseEmitted`. `Perception` consumes it as a suspicion contribution with a
      known position, which is what lets Joe investigate something he never saw.
- [x] Rate-limit per source so a player spamming a door cannot flood the tick.

#### Lane Routine

Owns `Modules/JoeAI/Routine.luau`.

- [x] Weighted-random next activity: a destination room, a dwell time, and an activity to perform.
- [x] Weights decay for recently visited rooms and recover over time, so Joe covers the house without
      ever repeating a memorisable loop.
- [x] A chance each cycle to abandon the current activity early and pick another, per the brief.
- [x] Outdoor legs: the exterior loop is in the weight table like any other area.
- [x] Guarantee: no room goes unvisited longer than a configured ceiling, so players cannot camp one
      room forever. (`Routine.MaxRoomUnvisitedSeconds`, in RoomPlans `pickRoom`)

#### Lane Interaction

Owns `Modules/JoeAI/Interaction.luau`, the door system inside `HouseService.luau`.

- [x] Doors as a server-owned state per match: open/closed/locked, with an animated swing and a
      `DoorSlam` stimulus when Joe shuts one behind him.
- [x] Joe opens a closed door on his path instead of pathing around it; a locked door is a real
      obstacle for him too.
- [x] Furniture use: sit, open a cupboard, work at a prop — each an authored animation with a
      duration, chosen by `Routine`.
- [x] Car enter/exit, driven by `JoeTripService`.
- [x] Joe notices a moved or missing important object and escalates to `Suspicious` at its position.

#### Lane Hiding

Owns `HidingService.luau`, `Controllers/HidingController.luau`.

- [x] Tagged hiding spots resolved through `Maps`; server authorises enter and leave with a reach
      check and holds occupancy in the match table.
- [x] Perception is suppressed while hidden **unless Joe saw the entry** — in that case he walks to
      the spot and opens it, which is the whole tension of the mechanic.
- [x] Client handles the camera, the peek control, and the enter/leave prompts. It never decides
      whether Joe can see you.
- [x] `ZonePlus` for the spot volumes; a `Janitor` per occupancy so a player leaving mid-round always
      cleans up.

#### Lane Power Plant trip

Owns `JoeTripService.luau`.

- [x] Eligibility: only from `Routine`, never from `Chase`, `Suspicious` or `Search`, and not within
      a cooldown of the last trip or of round start.
- [x] Sequence: decide → walk to the car → enter (animation) → the car drives off the property → Joe
      is `Away` for a bounded window → the car returns → Joe exits → back to `Routine`.
- [x] Fires `JoeDeparted` with the away duration and `JoeReturned`. Clients get an unmistakable tell
      (the car engine, the gate) so the window is *earned by observation*, not by a UI banner.
- [x] Return is announced by audio before Joe is back inside, so the window has a clear closing edge. (`CarReturn` effect when the car starts back; not playtested)

**Done when:** a player who watches Joe for five minutes can describe his habits but cannot predict
his next room; a dropped object two rooms away brings him to investigate; hiding works and is beaten
by being seen entering; the Power Plant trip fires, leaves the house genuinely calmer, and ends with
Joe back on routine.

---

## M3 Player systems

**Goal:** the actual round. Explore → find materials → craft → complete objectives → escape, with
sabotage as the pressure valve. This is **Playtest 1**.

needs: M1, M2. Six lanes.

#### Lane Materials

Owns `MaterialService.luau`, `Controllers/MaterialController.luau`, `Config/Materials.luau`.

- [x] Spawn materials into the house's `MaterialSpawns` nodes at round start by rarity weight, with
      rare materials biased toward hard-to-reach nodes per the brief.
- [x] Pickup is server-authorised: reach check, node not already taken, carry capacity respected.
- [x] The carried stack is match-local and shared visibility with the team; never saved.
- [x] Pickup raises a small stimulus; containers raise a larger one.
- [x] Write the overhead carried-thing label over `Shared/Util/WorldLabel`. The FoodTruck
      `CarryController` was deleted; its `CarryUpdate` packet is gone and Joe's `CarrySnapshot`
      carries `{ materials, items }`, a different payload.

#### Lane Crafting

Owns `CraftingService.luau`, `CraftedItemService.luau`, `Controllers/CraftingController.luau`,
`Config/CraftingRecipes.luau`.

- [x] Craft validates recipe, material costs and craft time server-side, consumes on start, grants on
      completion, and cancels cleanly if the crafter is caught mid-craft.
- [x] `CraftedItemService` resolves what an item *does*: unlock a door, disable a trap, distract Joe,
      reach a high area — with per-item charges and cooldowns.
- [ ] Recipes span areas so a full craft requires exploring more than one part of the house, per the
      brief's progression loop. (not verified against the recipe spread)
- [x] Crafting emits a stimulus while it runs; crafting near Joe is a real risk.

#### Lane Objectives and escape

Owns `ObjectiveService.luau`, `EscapeService.luau`, `Controllers/ObjectiveController.luau`,
`Controllers/EscapeController.luau`, `RoundConfig.Objectives`.

The win condition is the game plan's gate chain ([PROGRESSION.md](PROGRESSION.md#the-game-plan)),
built 2026-10-01. It replaced the four-stage chain decided on 2026-09-18.

- [x] **Stages.** `RoundConfig.Stages` (floors, clock, padlocks, catch tier, Joe's difficulty, pay,
      material rarities, exits); `StageService` seals unused floors and saves `HighestStage` on a
      first escape; one lobby queue pad per stage.
- [x] **Gates.** `RoundConfig.Objectives` is the chain, each row with a `stage`, a `needs` line and
      a currency value. Gates are shared and fire `ObjectiveCompleted`; non-door gates raise a
      `Scripted` stimulus.
- [x] **The hatch.** `HatchService`: boards plus one padlock per stage, opened by the coloured keys
      or a Master Key.
- [x] **Joe's secret.** `JoeSecretService`: carried, droppable, never consumed; in a vault in
      stage 3. Exits do nothing until someone carries it; escaping is a hold in the exit zone.
- [x] **Ladders** (`LadderService`) and **Joe learns** (`JoeLearningService`).
- [x] **Catches** drop half the carried materials and send the player back to the yard; the stage
      sets how many catches a player survives.
- [x] An escaped player becomes a spectator and the round continues for the rest.
- [ ] `InteractController` is the single proximity layer routing doors, containers, sabotage points,
      objectives and exits to the right intent packet. (not built as one controller; prompts are handled per system through `PromptKit`)

#### Lane Sabotage

Owns `JoeSabotageService.luau`.

- [x] Sabotage points are authored props Joe uses; sabotaging one arms a trap that triggers when he
      does.
- [ ] Effects: knockdown (`RagdollModule`), stun, distract, delay, forced animation — each with its
      own duration. (not verified: only the trap spring/stun path was found)
- [x] Hard limits per the brief: per-point cooldown, per-player cooldown, and a global cap on how
      much of a round Joe can spend disabled. Joe can never be permanently neutralised. (`SabotagePointCooldown`, `SabotagePlayerCooldown`, `MaxDisabledSecondsPerRound`)
- [x] Fires `JoeStunned`; `Brain` handles the `Stunned` state and what he does on recovery (he
      investigates the sabotage site rather than resuming blindly).

#### Lane Secrets

Owns `SecretService.luau`.

- [x] First-time discovery per account of hidden locations and lore items; fires `SecretFound`.
- [x] Pays a one-off currency bonus and feeds the Secrets leaderboard. Re-finding pays nothing.

#### Lane Round resolution

Owns `RewardService.luau`, the outcome path in `RoundService.luau`.

- [x] Outcome cases: all escaped, all caught, timer expired with survivors, mixed.
- [x] Payout computed from objectives completed, personal escape, secrets found and survival time,
      then granted through `CurrencyService`.
- [x] End-of-round screen with the breakdown, itemised per gate, escape, secrets and
      survival. The FoodTruck `CashFly` was deleted; the payout animation is written here. (`RoundResult.lines`, drawn beside the Respawn card; objectives are one line, not one per gate)

**Done when:** four players start in a house with nothing, find materials, craft the tools the gates need,
open the hatch, take Joe's secret from the basement and get at least one player out through
an exit under pressure from Joe — and the same round is losable at every stage.

---

## M4 Progression

**Goal:** everything between rounds. The lobby from the brief, currency, classes, the shop,
leaderboards, quests and persistence. This is **Playtest 2**.

needs: M0.B for the schema and packets; M3 for the events it counts. Six lanes.

#### Lane Currency

Owns `CurrencyService.luau`, `Shared/Util/Wallet.luau`. `CashService` was deleted in the 2026-09-18
cleanup and `CurrencyService` is already the single grant path — most of this lane is done.

- [x] One currency over `WalletKit` with an adapter on `DataManager:AdjustValue` / `GetValue`.
- [x] Sources tagged: `Objective`, `Escape`, `Secret`, `Quest`, `DailyReward`, `Product`.
- [x] `Spend` is all-or-nothing with refund; its failure reasons (`CantAfford`, `NotLoaded`, ...)
      drive the shop UI's states directly.
- [x] `Wallet.luau` is the join-safe client mirror reader; `PlayerData.Currency` may not exist on the
      first frame.

#### Lane Classes

Owns `ClassService.luau`, `SkillService.luau`, `Controllers/ClassSelectController.luau`,
`ClassesConfig.luau`. The FoodTruck `SkillService` and `Config/Skills.luau` were deleted; class XP
replaces them over `ProgressionKit.Tracks`.

- [x] Ownership, unlock and equip persist; the equipped class's perks are applied to the character at
      round start by `ClassService`, never by the client.
- [ ] Perk axes from the brief: exploration, movement, stealth, crafting, escaping Joe, finding
      materials, puzzles, supporting others. No class dominant on more than one axis. (design review, not code)
- [x] Class XP through `ProgressionKit.Tracks`, one track per class, level derived from the cost
      curve so re-balancing needs no migration.
- [x] Unlock paths: currency, rank, or a specific achievement — the brief allows all three. (unlock kinds are Free/Currency/Stat/Gamepass; no rank unlock)

#### Lane Shop

Owns `ShopService.luau`, `Controllers/ShopController.luau`, a new `Shared/Util/ShopCard.luau`
(the FoodTruck one was deleted),
`ShopConfig.luau`. The FoodTruck `ShopService`, `ShopController` and `Config/Shop.luau` were deleted.

- [x] Static catalogue in the categories `Classes`, `Cosmetics`, `Effects`. Nothing rotates; there is
      no restock timer and no `StockKit`.
- [x] Every card shows name, price, ownership, unlock requirement and a preview, per the brief.
- [x] Purchase is validated server-side: already-owned check, price check, spend through
      `CurrencyService`, then grant.

#### Lane Lobby UI

Owns `Controllers/LobbyController.luau`, `Controllers/CashController.luau`,
`Controllers/TutorialController.luau`, `Config/TutorialSteps.luau`.

- [x] The six lobby elements from the brief, with Play always visible and never more than one click
      from the queue.
- [x] Game Information panel for updates and instructions. (`GameInfoController` from the topbar "i"; text in `GameInfoConfig`)
- [x] Tutorial: the game plan's eight-step solo tutorial, server-run by `TutorialService` in a
      practice house per player, replayable from the topbar.

#### Lane Stats and leaderboards

Owns `StatsService.luau`, `LeaderboardService.luau`, `LeaderstatsService.luau`, `RankService.luau`,
`Controllers/RankController.luau`. `StatsService`, `RankService`, `RankController` and `Config/Ranks.luau`
were deleted in the cleanup and are rebuilt here; `Modules/Badges`, the `Stats` schema block and the
`StatsSnapshot` packets survived.

- [x] Lifetime counters from `GameEvents` only; badges hang off the same subscriptions.
- [x] `OrderedDataStore` boards for the brief's categories: Wins, Escapes, Objectives, Currency
      Earned, Secrets, Games Played.
- [x] Rank via `ProgressionKit.Ladder` with sources escapes + objectives + secrets; points are
      recomputed, never saved, so the formula stays tunable. `Ladder:Forget(player)` on
      `PlayerRemoving` — nothing clears that cache internally.

#### Lane Quests and live-ops

Owns `QuestService.luau`, `Controllers/QuestController.luau`, a new quest config (the FoodTruck
`QuestService`, `QuestController`, `QuestTracker` and `Config/Quests.luau` were deleted; `QuestKit` survived),
`BoostService.luau`, `Config/BoostConfig.luau`.

- [x] Two `QuestKit` boards in `Set` mode: Daily and Weekly. Persistent challenges only — never
      in-match objectives (rule 6). (built as Main + Daily boards, not Daily + Weekly)
- [x] Kinds: `Escape`, `ObjectiveComplete`, `MaterialsCollected`, `ItemsCrafted`, `JoeStunned`,
      `JoeEvaded`, `SecretFound`, `MatchesPlayed`. Rewards in currency and class tokens. (kind list differs; see `QuestsConfig`)
- [x] `RetryPending` on join and after each claim so a grant is never lost.
- [x] Boosts become a currency multiplier and a class-XP multiplier; see
      [MONETIZATION.md](MONETIZATION.md).

**Done when:** a fresh account plays three rounds, earns currency, unlocks and equips a second class,
buys a cosmetic, appears on a leaderboard, claims a daily quest, rejoins, and finds all of it intact.

---

## M5 Feel

**Goal:** the game is frightening. Nothing new is added; everything already there gets its
presentation.

needs: M2, M3. Five lanes. Runs alongside M4.

#### Lane Joe animation

Owns `Config/CharacterAnims.luau`, the clip registry, [ANIMATIONS.md](ANIMATIONS.md).

- [ ] Per-state locomotion: an unhurried routine walk, a stiff suspicious walk, a full chase run.
- [ ] Interaction clips: open door, slam door, sit, use prop, enter car, exit car, grab, recover from
      knockdown.
- [ ] The **tells** — Joe pausing and turning his head when suspicion rises is the player's only
      honest warning that he has noticed something. It must read from across a room.
- [ ] `AnimVariant` for the mobile clip set.

#### Lane Audio

Owns `SFXController.luau`, `EffectService.luau`, `EffectRegistry.luau`, [AUDIO.md](AUDIO.md).

- [ ] Stimulus sounds matched to `StimulusKit` falloff, so what a player hears is what Joe hears.
- [ ] Joe's footsteps with an audible surface and distance cue, and a distinct chase cadence.
- [ ] Chase music: a stinger on the transition into `Chase`, a loop, and a tail that resolves on
      give-up — so the music tells the player the search ended.
- [ ] House ambience, the car engine for the Power Plant trip, and the return cue.
- [ ] `Sfx.luau` routes through `SFXController`; it is a silent no-op until this lane lands.

#### Lane Lighting and VFX

Owns the place file's lighting, `Controllers/EffectController.luau`.

- [ ] Dark enough to hide in, readable enough to navigate. Flashlights or lamp props as the fallback.
- [ ] Chase vignette, catch jumpscare via `Moonlite`, escape flash.

#### Lane UI polish

Owns `UIAnim.luau`, `UITweenController.luau`, `UiCurtain.luau`, `Controllers/NotificationController.luau`.

- [x] Round start/end wipes (`TransitionController` over `UiCurtain`, driven by existing packets; no new packet). The inherited `GlobalEvent` transition was deleted in the 2026-09-18
      cleanup — it declared a packet outside `PacketSync` and nothing fired it — so this lane writes
      the wipe over `UiCurtain` with a packet appended to `PacketSync`.
- [ ] Panel motion, toasts, and a mobile pass on every lobby and in-match panel.

#### Lane Tuning

Owns [BALANCE.md](BALANCE.md) and every `Shared/Config` value.

- [ ] Replace every first-pass number with a playtested one, keeping the rationale column current.
- [ ] Difficulty check at 2 players and at 4 — see [Open questions](#open-questions) on scaling.

---

## M6 Release

- [ ] `GameConfig.Debug` off, `Monetization.FakePurchases = false`, `Admins.AllowInStudio` reviewed.
- [ ] Admin UserIds and group id set for this universe.
- [ ] Every gamepass and product created under this universe; [MONETIZATION.md](MONETIZATION.md)
      checklist complete.
- [ ] All audio and animation assets re-uploaded under the owning group; console clean of
      `not authorized`.
- [ ] `GameConfig.Data.StoreName` final; `StudioSaveDisabled` reviewed.
- [ ] **Exploit pass:** every packet handler re-read against rule 8. Specifically — pickups, crafts,
      objective interactions, escapes and sabotage must each re-check reach and round phase on the
      server; no client sends a position, a price or an amount.
- [ ] **Perf pass:** Joe's tick under budget with 4 players; perception and pathfinding profiled; no
      per-frame raycast loops; house teardown leaks nothing across 20 consecutive rounds.
- [ ] Analytics: onboarding funnel (`Joined` → `LobbyShown` → `QueueEntered` → `MatchStarted` →
      `FirstMaterialPicked` → `FirstCraft` → `FirstEscape`) reporting, plus per-round outcome and
      catch-location telemetry.
- [ ] Soft launch: small player cap, watch escape rate and round length, tune before opening up.
- [ ] Game page: icon, thumbnails, description.

---

## Design gaps

The brief gives behaviour, not numbers. Each row is designed in [BALANCE.md](BALANCE.md) **before**
the lane that needs it.

| Missing | Needed by | Where it goes |
|---|---|---|
| Joe's per-state speeds, FOV degrees, sight range, peripheral falloff | M1 | `JoeConfig` |
| Suspicion rise and decay rates, chase threshold, give-up timeout | M1 | `JoeConfig` |
| Grab reach, catch resolution timing | M1 | `JoeConfig` |
| Search waypoint count and search duration | M1 | `JoeConfig` |
| Hearing radius and wall attenuation per stimulus kind | M2 | `JoeConfig` |
| Routine dwell times, room weight decay, abandon chance | M2 | `JoeConfig` |
| Trip probability, cooldown and away duration | M2 | `JoeConfig` |
| Round length, lobby countdown, min/max players, escape hold | M0/M3 | `GameConfig.Round` |
| Material rarity weights, spawn counts, carry capacity | M3 | `GameConfig.Materials`, `Materials` |
| Recipe material costs and craft seconds | M3 | `CraftingRecipes` |
| ~~Currency value for each objective~~ Done: a `currency` per gate | M3 | `RoundConfig.Objectives` |
| Stun, knockdown and distract durations; sabotage cooldowns and the global disabled cap | M3 | `JoeConfig` |
| Currency payouts per objective, escape, secret and survival minute | M3/M4 | `GameConfig.Currency` |
| Class perk magnitudes, XP curve, unlock prices | M4 | `Classes`, `Skills` |
| Shop prices for cosmetics and effects | M4 | `Shop` |
| Rank thresholds and point weights | M4 | `Ranks` |
| Player walk and sprint speed (the inherited `48` is a tycoon number) | M0 | `default.project.json`, `GameConfig` |

---

## Docs status

| Doc | State | Needs | When |
|---|---|---|---|
| [JOE_AI.md](JOE_AI.md) | New in M0.B | State contract and thresholds first; perception and search detail as M1 lands; routine and trip as M2 lands | M0.B → M2 |
| [WORLD.md](WORLD.md) | Rewritten in M0.B | Room graph, tags, attachment names, spawn-node contract; Power Plant and car route | M0.B → M2 |
| [PROGRESSION.md](PROGRESSION.md) | New, written alongside M0.B's schema | Class list and perks, rank table, quest kinds, shop categories | M0.B → M4 |
| [BALANCE.md](BALANCE.md) | Rewritten for Joe with first-pass values | Every row in [Design gaps](#design-gaps); replace first-pass values with playtested ones | M1 → M5 |
| [ANIMATIONS.md](ANIMATIONS.md) | Generic template | Joe's per-state and interaction clip list, publishing steps, registry | M5 |
| [AUDIO.md](AUDIO.md) | Generic template | Stimulus sound table, chase music structure, mix targets | M5 |
| [MONETIZATION.md](MONETIZATION.md) | File list points at `Shared/Config`; all ids are 0 | Gamepasses and products for a round-based game; boost tracks | M4 |

---

## Suggested staffing

| People | Plan |
|---|---|
| 1 | Strictly in order M0 → M6. Inside M1 do Perception → Brain → Chase; inside M3 do Materials → Crafting → Objectives → Escape → Sabotage. |
| 2 | M0.A split server / client+repo, one person does M0.B alone. Then: one owns Joe (M1, M2 routine/interaction/trip), the other owns the round, the house and M3. M4 and M5 split the same way. |
| 3-4 | M1: Perception · Brain+Search · Chase+catch · Awareness UI. M2: Stimulus+Routine · Interaction · Hiding+Trip · World. M3: Materials+Crafting · Objectives+Escape · Sabotage+Secrets · Rewards. M4 runs alongside M3's tail. |
| 5+ | Every lane gets an owner. Keep M0.B to one person, and keep `PacketSync` and `ProfileTemplate` to that same person for the whole project. |

The **World (Studio)** lane runs continuously from M0.C to M6 and is never blocked by code.

---

## Open questions

The brief is genuinely silent on each of these. A default is given so work is not blocked; each is a
decision that can still be changed.

- **Round length.** Not specified. Settled in [BALANCE.md](BALANCE.md) as a 15-minute (900 s) active
  round with a 30-second lobby countdown collapsing to 10 once the party is full — two to three
  objectives plus one Power Plant window. Drives `RoundConfig.Phases`.
- **Player count beyond 2-4.** Fixed at 2-4. Is 1 allowed (solo practice), and does the queue
  ever start with fewer than 2 after a wait? Default: solo is allowed after a 60-second queue
  timeout, because an empty queue that never starts is worse than an easy round.
- ~~**What the win objective actually is.**~~ **Decided 2026-09-18.** A four-stage objective chain,
  each stage gating the next: restore power at the fuse box → the basement door becomes openable →
  retrieve the objective item → reach the escape point. Specified in
  [PROGRESSION.md](PROGRESSION.md#the-game-plan), built in [M3](#m3-player-systems). M3 is no
  longer blocked. **Superseded 2026-09-30** by the three-stage house and gate chain in that section,
  **built 2026-10-01**.
- **How many houses/maps.** One house is assumed everywhere in this roadmap. If there will be
  several, `HouseService` and `RoomGraph` must be map-keyed from the start rather than retrofitted.
- **Does Joe scale with player count?** Not mentioned. Default: he does not scale — one Joe with
  fixed stats, and the extra pressure of more players comes from more noise. Revisit in M5 tuning if
  4-player rounds prove trivial.
- **Permadeath vs respawn within a round.** Not mentioned. Default: caught means out for the round
  and spectating, because respawn removes the reason to fear Joe. The alternative — a downed state
  revivable by a teammate — would make the brief's "supporting other players" class axis much
  stronger, and is the first thing to try if losses feel dead-ended.
- **Voice / proximity chat.** Not mentioned. Default: off at launch. Proximity voice changes the
  hiding and coordination design substantially and is a decision, not a feature toggle.
- **Do escaped players keep helping?** Default: no, they spectate. A "call out Joe's position from
  outside" mechanic is a real design option if rounds feel dead after the first escape.
- **Is the Power Plant a place players can reach**, or only a destination Joe drives to offscreen?
  Default: offscreen — the trip's purpose in the brief is the window it opens back at the house.
