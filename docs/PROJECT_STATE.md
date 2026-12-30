# Project State

Where the project stands: what is built, decided and open. This file is a status snapshot: update it when the picture changes (last updated 2026-10-14).

## Read first

1. [README.md](../README.md): setup, tech and layout.
2. the design brief: the original design brief.
3. [GAME_PLAN.md](GAME_PLAN.md): the decided match shape (stages, gate chain, basement finale, tutorial).
4. [CHANGELOG.md](CHANGELOG.md): newest decisions first.
5. [ROADMAP.md](ROADMAP.md), [PROGRESSION.md](PROGRESSION.md), [JOE_AI.md](JOE_AI.md), [WORLD.md](WORLD.md), [BALANCE.md](BALANCE.md): per-area detail.

## Where work happens

| Kind | Where |
|---|---|
| Luau code | `src/`, synced by Argon. Studio edits to these files get overwritten. |
| House, lobby, Power Plant, ScreenGuis, models | The place file, edited in Studio. Names are in WORLD.md. |
| Docs | `docs/`. Prefer extending an existing doc to adding a new one. |
| Repo tooling | `scripts/` (hygiene check, hooks), `tools/scripts/` |
| Scratch | A temp directory outside the repo |

## What is built

- **Framework**: `ModuleLoader` (Init then Start), `PacketSync` packets, `GameEvents` bus, `EffectRegistry`.
- **Round**: `RoundService`, `MatchmakingService` (one queue per stage), `StageService`, `HouseService`, `ObjectiveService` (the gate chain), `EscapeService`, `RewardService`, `SpawnService`.
- **The game plan**: three stages, the gate chain, `HatchService` (boards and padlocks), `JoeSecretService` (the secret, the vault, the exits), `BoardsService`, `LadderService`, `JoeLearningService`, and the server-run `TutorialService` with its practice house.
- **Joe**: `JoeService` on the `JoeAI` kit (state machine, perception, pursuit, navigation, strategy, activity planner, events), plus `JoeTripService`, `JoeSabotageService`, `CatchService`, `BasementService`, `JoeDebugService`.
- **House systems**: materials, item spawns, food, crafting, crafted items, doors, security doors, puzzles, secrets, hiding, hunger, sprint, inventory.
- **Progression and economy**: `DataManager`, `CurrencyService`, `ClassService`, `ShopService`, `RankService`, quests, leaderboard, leaderstats, settings, playtime rewards, boosts, friend boosts, VIP perks, monetization, analytics.
- **Client**: one controller per feature (HUD, hotbar, inventory, crafting, objectives, hiding, spectate, tutorial, progression menu, SFX, music, effects, topbar, and others).
- **Kits**: JoeAI, WalletKit, QuestKit, ProgressionKit, TimerKit.

Joe's senses follow JOE_AI.md §4-5: stance (crouch toggle) and light change how fast he spots you, noises go through a scored queue with cooldowns, and `JoeAwarenessController` draws the meter, chase vignette and direction arrow. Rooms need `LightLevel` attributes or tagged `JoeLight`s in Studio for light to matter.

## What is open

The game plan is built (2026-10-01 changelog entry) but **not playtested**. Before shipping, play
each stage once and the tutorial once. Known gaps:

- No real stairs to the upper floor; Joe reaches it by ladder (`LadderService`).
- The tutorial's Joe animations are played on the server; whether they look right needs a playtest.
- The Ladder recipe unlocks after escaping stage 2, so the stage 2 ladder shortcut is only usable
  on replays of stage 2 (as GAME_PLAN.md's unlock table says).
- Still unbuilt from ROADMAP.md M1-M4 (the rest is ticked as of 2026-10-19):
  - no single `InteractController`; prompts are per system through `PromptKit`;
  - sabotage only stuns; there is no distract, delay or ragdoll effect (`JoeConfig.Stun.DistractSeconds` is unused).
- Built 2026-10-19 and not playtested: wall-muffled hearing, on-edge hearing after a lost search, the
  unvisited-room ceiling, sabotage cooldowns and the per-round stun-time cap, the car-return cue, the
  itemised end-of-round payout, the Game Info panel, gamepad sprint (L3) with crouch moved to R3.
- World (checked room by room 2026-10-19): Joe's navmesh reaches every ground and middle room from his
  spawn; the upper floor only by ladder. Open issues in the map:
  - ten lockers sit 1-5 studs outside their room bounds, so Joe's search never checks them; the middle
    floor has no hiding spot inside any room bounds;
  - `Workspace.Wardrope1` is a hiding spot far from the house at the Workspace root;
  - every room has `light = 0.8` and there are no `JoeLight`s, so darkness never helps a player hide;
  - 25 indoor rooms have no `JoeActivity` node; Empty Room 3 and Ground Hall_3 hold nothing at all;
  - door models have no `Hinge` PrimaryPart, which no code reads (WORLD.md's rule is stale).
- The tutorial is off (`GameConfig.TutorialEnabled = false`). It has no Replay button in Studio yet, and a
  Noise Maker's 45 s cooldown survives a tutorial catch.

Studio work is saved in the place file, not the repo: save the place after pulling these changes.
How to change a stage's contents is in WORLD.md, "Stages".

## Decisions

- Every run starts at Night 1; there is no Continue. A 4-night starter mode comes later.

## Before committing

- Run `scripts/check-clean.ps1`.
- A new tunable number goes in `Shared/Config` and gets a row in BALANCE.md.
- Add a CHANGELOG entry for notable changes, including what is left unfinished.
