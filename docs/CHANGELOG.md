# Changelog

Notable changes to the project, newest first. Each entry says what changed, why, and what it
leaves unfinished.

---

## 2026-10-19 — Hotbar, bag and holding in the Hello Neighbor alpha style

- **Hotbar** is built in code. It has 5 large dark slots, uses the recipe icons, and shows key numbers or
  L1/R1 glyphs and charge pips. The held slot lifts with a cream outline, and the item name fades in on
  switch. The row hides when empty.
- **Controls.** 1-5 hold an item and the same key puts it away. The mouse wheel and L1/R1 cycle. Left
  click, R2 or touch uses the item. Drop is Backspace or D-pad left. Distract items (Noise Maker, Smoke
  Can) are hold-to-charge, release-to-throw: 1.2 s to full, 8-30 studs (`HotbarConfig`), with the power
  checked on the server. The mouse wheel no longer zooms while you carry something.
- **Bag** (`Main.Inventory`, B key) is built in code. It shows materials with counts against capacity,
  carried tools, and a details pane listing which recipes need a material.
- **Holding** (`HoldingConfig`). Items are smaller in the hand (keys and Medkit were huge), `Grip` Parts
  are honoured, and there are per-item `Grips` overrides. The first-person copy gets sway, move-speed
  bob, a crouch sink, a lower/raise on switch, and never clips the camera. It is hidden while hiding and
  in cutscenes. Throws wind up with the charge. World props are hold-to-charge too, and the server sets
  `CarryingProp` while one is carried.

Unfinished: not playtested. The authored children of `Main.Hotbar` and `Main.Inventory` are no longer
used and can be deleted in Studio. A dedicated hold pose and a throw clip still need uploading. The
first-person arm is still the R6 rig.

## 2026-10-19 — Closing the M1-M4 gaps, item icons, world check

- **Item icons.** 28 icons uploaded and registered in `ImagesConfig.Crafting`. 27 recipes and the Fuse
  material use them. Coffee Cake uses the chocolate cake art and Noise Maker uses the clock.
  `StrawberryCake` is registered but nothing uses it.
- **Hearing through walls.** A noise from a room not adjacent to Joe's is multiplied by `HearingPerWallMul`
  (0.5) for each extra room in between. `Scripted` noises skip this.
- **On edge.** After a lost search (and after a stun), noises also score ×`OnEdgeHearingMul` (1.5), not just
  sight.
- **Routine ceiling.** Joe goes to the most neglected eligible room once it has gone
  `MaxRoomUnvisitedSeconds` (150 s) without a visit.
- **Sabotage limits.** A sprung point can't be rigged again for 60 s. A player waits 20 s between rigs. All
  stuns in a round share a `MaxDisabledSecondsPerRound` budget (35 s), and stuns past it are refused
  with `DisabledCap`.
- **Car return.** When Joe's car starts back from the Power Plant, players hear `CarReturn`, get a text,
  and the "Away" music layer drops.
- **End of round.** `RoundResult` carries `lines`, which add up to `currency`. They are drawn as a
  column beside the Respawn card.
- **Game Info panel.** It has How to play, Controls and Updates tabs, opens from a topbar "i" icon, and
  takes its text from `GameInfoConfig`.
- **Gamepad.** Sprint is L3 as a toggle, and crouch moved from L3 to R3.
- **World.** `RoomGraph` was missing links for three doors added for reachability
  (`CameraRandom1 - ThirdKeyRoom`, `Middle Hall - CameraRitualica`, `HallWay Upstairs1 - Upper Hall`).
  They are added now.

Later the same day:

- **Loading screen** built in code (`ReplicatedFirst/LoadingHandler` + `LoadingConfig`): a dark "JOE" title,
  a status line for each milestone, rotating tips and a thin progress line. Before this, no loading screen
  showed at all, because the place has no `ReplicatedFirst.Loading` template.
- **Transitions.** `TransitionController` fades to black with a short line at round start, round end,
  after the catch jumpscare, and at tutorial start and end. It is driven by existing packets, with a
  black cut for any big teleport.
- **Tutorial** has 9 steps. A new Crouch step comes before Sneak. The tutorial Joe now has a simple sight
  check that fills the eye meter (a full meter restarts the step). Step text names the player's own
  controls. Gamepad and touch players can open crafting. A catch no longer logs the step again. The meter
  and match HUD show during the tutorial. It stays switched off (`TutorialEnabled = false`).
- **Gamepad.** Hotbar drop moved from R3 to D-pad left, because R3 is crouch now.
- **House check.** Every room was checked: what it holds, and whether Joe can path to it. Results are in
  PROJECT_STATE.md.

Unfinished: none of this is playtested. Argon stopped syncing mid-session, so reconnect it before
playing. Sabotage still only stuns. The world issues listed in PROJECT_STATE.md are left to the Studio
lane. The Updates tab's patch notes are hand-written and need a new entry each release.

---

## 2026-10-06 — Joe stares before he comes, stuns that wear off, less psychic chase

- **Stare.** Before Joe walks to something he glimpsed (or a moved object), he stops, turns to it and says
  "hmm" for `JoeConfig.Suspicion.StareSeconds` (1.2 s). Staying in view while he stares confirms you and
  starts the chase; ducking out is the counterplay.
- **Stuns.** Each stun in a round lasts 0.85^n of its base (floor 40%). Immunity after a stun is 10 s (was
  30). On recovery Joe gets angry, the stunner's suspicion jumps to 0.7, he stares at where they stood and
  goes there, and he is on edge for 15 s.
- **Chase.** Joe follows a player's real path for 0.35 s after losing sight (was 1.2 s); after that he goes
  on his straight-line guess, so turning at a corner can lose him.
- Fixed: the "Joe stunned" log used `%d` on a fractional duration, which errors.

Unfinished: not playtested. Still no crouch animation (needs an uploaded player clip) and no heartbeat
sound.

---

## 2026-10-06 — Joe searches properly; movement fixes

- **Shift-lock is off** (`StarterPlayer.EnableMouseLockOption = false`, in `default.project.json` and set in
  Studio). Sprint is on Shift, so every sprint toggled shift-lock and threw the camera to the shoulder.
  Save the place.
- **Joe's feet no longer slide**: his Walk/Run clips play at his real ground speed over the speed they were
  authored for (`WalkAnimationSpeed` 12, `RunAnimationSpeed` 17, clamped 0.7-1.5×).
- Crouch camera dip is softer (-1.2 studs, 0.3 s sine).
- **Search**: 1.6 s look-around at each point instead of 0.1 s; budgets 7/12/18 s (were 3/8/12), 2/4/6 points
  (were 1/3/5). `JoeConfig.Search.DwellSeconds` and `MaxSeconds` are now the real values (they were dead).
- **After losing you** Joe no longer walks to the far side of the house. He resumes his routine and is on
  edge for 25 s (sight gain ×1.5).
- **Chase**: speeds 19/22/25 (were 15/17/19, all slower than a sprint). Only a thrown distraction can pull him
  off a chase; footsteps, doors and crafting no longer can.

Unfinished: not playtested. Hard (stage 3) Joe now outruns a sprinting player, as BALANCE.md always said;
watch whether stage 3 is too punishing. Still open from the review: no "stop and stare" Suspicious state,
stuns have no diminishing returns and 30 s immunity, no post-stun routing, and the chase still reads the
player's true position for 1.2 s after losing sight.

---

## 2026-10-06 — Joe's senses: stance, light, noise queue, chase cues

- **Crouch.** LeftControl / gamepad L3 / a touch button toggles it. `SprintService` owns it (crouch speed
  `PlayerCrouchSpeed`, sprinting cancels it), mirrors it as the character's `Crouching` attribute, and the
  camera dips. Other players see no pose change yet: there is no crouch animation.
- **Stance and light in Joe's sight.** Sprinting 1.5×, walking 1×, still 0.6×, crouched 0.45×; light from a
  room part's `LightLevel` or tagged `JoeLight`s (lit radius = full light, only unlit lights = dark). The old
  flat movement bonus is gone. Confidence now holds 1.5 s after Joe loses sight before it decays.
- **Footsteps.** Walking and sprinting players make `Footstep` / `Sprint` noises every 0.5 s.
- **Noise queue.** Joe scores every noise with `StimulusKit` falloff and recency, keeps the best 16 for 8 s,
  and follows the single best. Cooldowns per source, per player and kind, and between re-aims. A louder
  noise (1.25×) re-aims an investigation after he has walked 6 studs or 1.5 s. The chased player's own
  noise never breaks a chase.
- **Chase cues.** A red pulsing vignette while Joe hunts you, and an arrow pointing at him while you are
  above `SuspiciousAt` (red when he sees you). `JoeHint` is now sent.
- New tunables: `JoeConfig.Stimulus`, and `StillSpeed`, `DefaultLight`, `UnlitLevel`, `DarkFactor` in
  `JoeConfig.Perception`. New packet `CrouchIntent` at the end of PacketSync.

Unfinished: not playtested. Footsteps make Joe noticeably more alert; tune `InterruptIdle`, `HearingFloor`
and the `Footstep`/`Sprint` loudness after a run. Light only matters once rooms have `LightLevel` or lights
are tagged `JoeLight` in Studio. No crouch animation and no heartbeat sound (no asset).

---

## 2026-10-06 — Joe's suspicion meter, VisionCone and StimulusKit

- An eye-and-bar meter at the top of the screen (`JoeAwarenessController`) shows how close Joe is to
  noticing you. The eye opens as he notices you, turns red past `JoeConfig.Suspicion.SuspiciousAt` (where he
  comes to check), and the pupil throbs while he is hunting you. The meter is built in code, because no
  ScreenGui for it exists yet in the place.
- `JoeService` sends each player their own value in `SuspicionUpdate` (0.15 s cadence, only on change).
  It is the sight confidence Joe already keeps per player, or 1 while he is after them.
- `Shared/Util/VisionCone.luau` holds the cone and distance maths; Joe's sight uses it, with no change in
  behaviour.
- `Shared/Util/StimulusKit.luau`: `Strength` replaces JoeService's private `noiseStrength`. It now honours a
  quieter-than-normal loudness from the caller (e.g. `WindowsConfig.NoiseScale` below 1), which used to be
  ignored. Louder-than-normal is capped, so no current noise carries further than before.
- Joe's investigate threshold (was `VisionInvestigationThreshold` = 0.5 in the AI config) now reads
  `JoeConfig.Suspicion.SuspiciousAt`, set to 0.5, so the meter's mark and Joe agree.

Unfinished: not playtested. The rest of JOE_AI.md §4-5 is still design only: stance and light factors,
the noise queue with falloff scoring, chase vignette and a directional cue. `JoeHint` is still unsent.

---

## 2026-10-03 — Shop and Classes panels in the lobby

- `Main.Shop` (Cosmetics/Effects tabs, a grid of item cards) and `Main.Classes` (class list plus a
  detail card with level, XP bar, blurb and Buy/Equip) are authored panels in the Quests style.
- A `Main.Lobby` button rail (Shop, Classes, Quests) shows outside a match; both panels close when
  a match starts.
- `ShopController` and `ClassesController` replace `ProgressionMenuController`, whose code-built menu
  had no opener. Its Stages tab is gone; stages are picked through the queue.
- Rail icons are emoji placeholders until real art is uploaded.
- Lobby UI moved out of `Main` into its own `Lobby` ScreenGui (Buttons rail, StartGame, Shop, Classes,
  Quests, Leave). `Main` is match UI only, and the `Lobby` ScreenGui is off for the whole match.
- The authored `StartGame` panel replaces the old `QueueSettings` ScreenGui: party size, friends only,
  and a Start button that starts the round now (`SetQueueSettings { start = true }`).
- The intro now plays at the start of every round (it has a Skip button). It used to play only on a
  player's first match ever, so anyone who had played once never saw it. The `Broken Truck` is
  Persistent so the client has it straight after the teleport.
- The lobby's Shop stall and Classes stage (`Lobby/Props/Interactible`) have E prompts that open
  their panel. Classes docks left and shows the player's avatar on the stage, on the right of the shot.

---

## 2026-10-01 — Quests and tutorial in the HUD style

- Quests are an authored `Main.Quests` panel (cloned from Inventory) with Main/Daily tabs, rows with
  a progress bar, reward and Claim button, and a reset clock. Opened from a new `Main.Left.Quests`
  button with a red dot when something can be claimed. The TopbarPlus quest icon is gone.
- The tutorial banner is an authored `Main.Tutorial` (step, text, progress bar, Skip), and the replay
  is a `Main.Left.Tutorial` button instead of a topbar icon.

---

## 2026-10-01 — Every item visible and held right

- Food that had no model now has one (Apple, Bread, Milk, WaterBottle from the map's props;
  FruitJar and Sandwich built). Every item, food and material model has its pivot at the bottom
  centre, so spawned pickups sit on surfaces instead of half inside them.
- Held items use `Shared/Util/ItemGrip`: long items are held by one end pointing forward, others at
  the centre; food and small things are capped smaller in the hand. While holding, the server plays
  Roblox's own tool-hold arm pose, so the item is out in front instead of hanging at the hip.
- `Workspace.ItemCheck` shows every item on the floor and held by R6 and R15 rigs.

---

## 2026-10-01 — Hotbar: original look, items in hand

- The hotbar and inventory panel are back to their original authored look (the restyled versions
  are in `ServerStorage.Dev.Leftovers`), with each slot showing the item's 3D model in its icon.
- Items are held before they are used: a number key takes the item into the hand (shown to everyone
  by `HeldItemService`), a click uses it. Food is eaten that way instead of on the key press.

---

## 2026-10-01 — Hiding fixes

- Getting found while hidden no longer leaves you stuck: Joe's grab restored the "anchored" state the
  player had when it started, which for a hidden player froze them after being sent to the yard.
- Joe now opens a spot he watched you climb into once he reaches it (`HidingService` reveal,
  `JoeConfig.Hiding.RevealRadius`), instead of standing outside a locker he cannot reach into.
- No black slit or edge vignette while hiding; only the Leave and Peek buttons. The camera snaps back
  to you instead of gliding across the house when you were moved out of the spot.

---

## 2026-10-01 — Perks, quests, cosmetics, audio, lobby, windows

- **Class perks** that did nothing now work: stamina (hunger drain), bonus material yield (Scavenger
  0.15 base), material pings, faster holds on every prompt (`Modules/HoldCheck` on the server),
  Joe's sight range and hiding leak (`JoeAI/Perception/TargetModifiers`, clamped 0.2-2).
- **Quests and badges**: `QuestService` on QuestKit (13-quest main chain, 3 dailies a UTC day),
  `QuestController` panel from the topbar, `BadgeAwardService` (ids are 0 until created).
- **Cosmetics** show on the character (`CosmeticService`, `Assets.Cosmetics`).
- **Audio**: SoundService has sound effects, category SoundGroups and music layers; `MusicController`
  plays them; `SoundCueService` turns game events into sounds; alarms are heard.
- **Lobby**: leaderboard boards, a stage sign, an info board and dressing.
- **Windows** open, close and (seven of them) can be climbed through; Joe notices open ones.

Unfinished: not playtested. Badge ids, ReviveSpeedMul (no revive rule), three class numbers over the
±25% ceiling (Runner StaminaRegenMul, Medic ReviveSpeedMul, Ghost HidingLeakMul), and four of six
leaderboard categories are not rendered by LeaderboardService.

---

## 2026-10-01 — Refinement pass

- **Carried kit stays in the house.** A final catch, leaving the match or disconnecting spills every
  tool and material at the player (`InventoryService:SpillAll`, which cancels a running craft first);
  objective keys go back through `ObjectiveService`. Craft refunds over capacity spill instead of
  vanishing.
- **Holds are real.** Hatch, ladder, boards, vault, trap and secret prompts check on the server that
  the hold lasted. A hotbar key at one of them now holds that prompt (`InteractResult` reason
  `HoldPrompt` with the prompt; `HotbarController` holds it until the key is released). Gate holds
  started from the hotbar are timed by `ObjectiveService` itself. A world use picks the nearest usable
  spot in reach instead of the first one found.
- **Secret escapes.** Until the secret is delivered only its carrier can escape, and the 60 s escape
  grace starts on `SecretDelivered`. A returned key no longer pays twice.
- **Climbs.** Ladder and hatch climbs re-check the round, catches, character and reach after the stream
  wait, and refuse an anchored (trapped or grabbed) player. Joe's ladder check no longer races a seated
  activity.
- **Joe and props.** Joe ignores props he shoved himself (`JoeConfig.Noticing.SelfMoveSeconds`), only
  walks to props he can reset, and waits while someone stands on a prop's home spot. Props read their
  pose from a welded part; doorway gaps use the door hitbox; shoves need line of sight; bump noise is
  measured at the root and is now 20 studs/s.
- **Reach.** `GameConfig.Interaction.ReachSlack` (4) replaces the copies in every service.
- **Gates and text.** New stage-2 gate `SecretKeyDoor` (door 'Middle Hall - SecretKeyRoom', 25
  currency). Ladder `needs` lines name the Middle Hall and the Bedroom. Vault prompts show item names.
  Medkit picks the nearest hurt teammate.
- **UI.** Hotbar number keys moved to `ContextActionService` (Medium priority), so keypad codes no
  longer use items. Gamepad: L1/R1 cycle, D-pad left uses, R3 drops; touch long-press drops. The
  progression panel and the Main panels close each other and respect the end-of-round lock. The
  respawn screen hides the HUD again. Objectives and exit highlights only show to players in the match.
  While hidden, panels stay usable, prompts are off, and the server ignores pickups.
- **Traps.** Traps skip hidden or already anchored players and release only their own hold, after a
  jumpscare ends.
- **Map (Studio).** The stage-3 ThirdKeyRoom is reachable through a new CameraRandom1 door. Upper
  Hall, CameraRitualica, Empty Room 2 (from Backroom) and the boarded HiddenRoom (Crowbar,
  `BoardsId=HiddenRoom`) now have entrances. 11 unreachable material spawns moved to reachable floors;
  `OuterRing.Outer07` moved out of the campsite tent.

Unfinished: not playtested. RoomGraph still has to be re-exported from `RoomGraphBuilder` to pick up
the four new doors and drop the false overlap links, after the stray `Workspace.Rooms.middle.Room`
part is deleted in Studio.

---

## 2026-10-01 — The house feels alive: props, hiding, Joe noticing, hotbar

- **Pushable furniture** (`PropPhysicsService`, `PropsConfig`, tag `JoePushable`, 36 props): Joe
  shoves chairs and boxes aside, a hard player bump is heard, everything resets each round.
- **Throwables**: 48 `JoeCarryable` props across every floor; they reset each round, can only be
  picked up in a round, and their landing goes through `NoiseEmitted`. The dev "test" throwable is out
  of the StarterPack.
- **Joe notices changes** he can see: doors left open, props moved or knocked over, lights. He goes
  to look, often shuts the door, and sometimes puts things back.
- **Hiding** no longer looks the wrong way: a spot faces from EnterPoint to ExitPoint; all 22 spots
  re-authored; smooth camera, a look cone, a slit view, peek on Q.
- **Prompts** all go through `PromptKit`: separate keys where several share a spot, locked prompts
  say what they need.
- **Hotbar and inventory**: 3D previews (`Shared/Util/ItemPreview`), readable names, charge badges,
  tooltips, right-click to drop (the tool lands as a pickup with its charges); a materials panel
  with a capacity bar. Models for every tool and material in `Assets/Items` and `Assets/Materials`.
- **Rooms and reachability**: room bounds no longer overlap between floors; WatchRoom1 and HallWay
  Upstairs1 no longer swallow the rooms inside them. The upper ladder was unreachable (stage 3 could
  not be won) and the ground ladder led to a cut-off room: both moved to reachable spots. The
  Bathroom and Music Room doorways were blocked by static door art and a shelf (moved to
  `ServerStorage.Dev.Leftovers`). Misplaced markers fixed.

Unfinished: not playtested. Still open from the audit: a stray "Room" bounds duplicates Backroom;
RoomGraph has cross-floor links that do not exist and should be regenerated with RoomGraphBuilder;
some loot sits on top of the CameraRitualica ceiling and on an outdoor roof ledge; windows have no
`Open` attribute yet, so Joe cannot notice them.

---

## 2026-10-01 — Built: stages, the gate chain, the basement finale, Joe learns, the tutorial

The game plan ([GAME_PLAN.md](GAME_PLAN.md)) is now the shipped round. The four-key run to the
balcony is gone.

- **Stages.** `RoundConfig.Stages` holds the three stages (floors, clock, padlocks, catch tier, Joe's
  difficulty, pay, material rarities, exits). `StageService` answers which floor a point is on and
  whether it is open, unlocks the next stage on a first escape (new save key `HighestStage`), and
  applies stage seals. The lobby has one queue pad per stage (`Lobby/StagePads`, `Stage` attribute);
  `MatchmakingService` keeps one queue per stage and a locked pad says what unlocks it.
  `/stage n` (admin) sets which stages an account has.
- **Sealed floors.** Materials, found tools and food only spawn on the stage's open floors; Joe's
  calm planner never picks a sealed point (`Controller:SetPlaceFilter`). The stairs to the middle
  floor are boarded (`House/Stairs/StairBoards`, shut in stage 1, Crowbar from stage 2). The
  basement opens a corridor at a time: door 9 and the lower-storey doors carry `OpensAtStage`, the
  pit between the storeys has a grate until stage 3. Boards and seals use the new `PlayerBarrier`
  collision group, so Joe still walks his whole house.
- **Gates.** `RoundConfig.Objectives` is the gate chain with a `stage` and a `needs` line per row.
  Door gates complete however the door is opened (Lockpick quiet, Crowbar loud). Keys are items now
  (Red, Blue, Yellow, Keycard). The blue key can be grabbed with the lasers on, which sets off the
  alarm. The Button Room door is only locked in stage 3 (`LockedFromStage`). New red key in the Gym.
- **The hatch.** `HatchService` boards and padlocks the Deposit Room hatch (one padlock per stage);
  BasementService only lets players down once it is clear. A Master Key opens any one padlock.
- **Joe's secret.** `JoeSecretService` puts it on the stage's `JoeSecretSpot`, inside a vault in
  stage 3 (Keycard, or loud Cutters). It is carried on the back, dropped on a catch or with G, and
  the exits do nothing until someone carries it. New front-gate exit at the end of the drive; the
  balcony exit is stage 3 only.
- **Ladders.** `LadderService`: a crafted Ladder set up at a ladder spot opens a climb (Empty Room
  ground→middle as the stairs shortcut, Middle Hall middle→top). Joe follows a chased player up
  or down and sometimes checks the floor above, which is how he reaches the upper floor.
- **Joe learns.** `JoeLearningService` counts door and ladder use; after each catch in stages 2-3
  he boards the favourite ladder (Crowbar reopens it) or traps the favourite door (Cutters disarm;
  stepping in holds you and is loud). At most three a round, always announced.
- **Catches.** A catch drops half the carried materials where Joe grabbed you (anyone can pick them
  up); tools and keys stay. Catches allowed come from the stage.
- **Progression.** Cutters and Fuse Coupler unlock on escaping stage 1, Ladder and Master Key on
  escaping stage 2 (recipe `Stage` field). The round pays ×1 / ×1.5 / ×2 by stage.
- **Tutorial.** `TutorialService` is now server-run: a practice house per player
  (`ServerStorage.Tutorial.PracticeHouse`), a scripted Joe, the eight steps of the plan, restart on
  catch, an idle arrow after 20 s, Skip, a topbar button to replay, and 100 Scrap the first time.
  `TutorialSteps` holds the steps; the analytics funnel keeps its own numbering in
  `OnboardingFunnel`.
- **Map.** Backup of the old Workspace in `ServerStorage.MapBackup_2026-10-01`. Stage markers live in
  `House/Markers/Stages`. Five more ground-floor lockers. Loose root objects moved (the Medkit art is
  now `Assets/Items/Medkit`), empty folders removed, `Basement/Unsorted` folded into its decoration.

Follow-up the same day:

- **Joe's routine** is now room by room: `RoomPlans` is wired into the ActivityPlanner as the calm
  behaviour, every destination respecting the stage's sealed floors.
- **Art**: `Assets/Items` has JoeSecret, JoeSecretVault, HatchPadlock, HatchBoards and JoeTrap; the
  services use them and keep the placeholders as a fallback. Every model pivots at its bottom centre.
- **Medkit** now works: it undoes one catch on a nearby teammate and gives back the health it took.
- **Tutorial**: Joe is built from his visual model with Walk and Idle animations (the server rig is
  invisible), plus fixes to catches, distraction, hiding and respawn.
- **Lobby/results**: a Stages tab with a Play button per unlocked stage; the results screen names
  the stage and any new unlock; Play Again rejoins the same stage.
- **Fixes from review**: keys can no longer be crafted from a packet or dropped; a key whose holder
  leaves, quits or is finally caught goes back where it was found; the keycard opens the vault
  quietly; sealed security doors never open (Joe walks through them); a boarded ladder still lets
  people climb down; Joe only counts as upstairs once he really climbed.
- **Spawns**: 22 more ground-floor spawn points so stage 1 meets its material guarantees.
- **Using items**: pressing a tool's hotbar key next to its target now does what holding the
  prompt would (Crowbar on boards and the hatch, keys and the Master Key on padlocks, Ladder at a
  ladder spot, Keycard or Cutters at the vault, Cutters on a trap, the Fuse Coupler and Crowbar at
  their gates; `CraftedItemService:DefineWorldUse`). A use that does nothing now says why. The
  Medkit works on yourself when nobody else is near; the Tracker names the room Joe is in.
- **Material spawning** no longer crashes round start: the spawn sort rolled a new random number per
  comparison, which `table.sort` rejects, and the error skipped every round-start handler after it.
- **Removed dead code** that targeted UI and sounds the place does not have: BoostStatusController,
  BGMusicController, the Bananas currency label, the HUD toast template lookup, and the
  `[Join]`/`[Leave]` prints. Gameplay sounds stay silent until `SoundService.SoundEffects` exists.
- **Lockers**: removed three new lockers that stood across doorways and turned Locker02 to face
  the room.

Unfinished: nothing here has been playtested; run a round per stage and the tutorial before shipping.
There are still no real stairs to the upper floor; Joe reaches it by ladder.

---

## 2026-09-30 — Decided: stages, a gate chain, the basement as finale

Three things are decided, and [PROGRESSION.md](PROGRESSION.md) "The game plan" now records them with
a proposed layout modelled on the Hello Neighbor pre-release builds:

- **The house grows in three stages** (ground floor, plus middle, plus upper and the full basement).
  Escaping a stage unlocks the next for the account.
- **A match is a gate chain with shortcuts**, not a free key hunt.
- **The basement is the finale**: open the hatch, take Joe's secret, carry it to the exit.
- **A solo tutorial of at most five minutes** in its own small scene: craft, break in, trip a trap,
  hide from Joe, take a key, open the door, win. Then the player joins others.

The same section lists what players praised in the Hello Neighbor alphas and disliked in the full
game, and adds "Joe learns": a visible change to the house after each catch.

Unfinished: nothing is built. The shipped round is still the four-key run to the balcony. The room
list per stage, the nine gates and the numbers are still a proposal, and the
older sections of PROGRESSION.md (HUD tracker, currency table) still describe the old four-step chain.

---

## 2026-09-25 — Joe's routine: rooms, not loops

The brief asks that Joe never walk a readable patrol. He did: with no players to pressure, he always
took the nearest of four authored loops and walked its next 3-5 nodes in order. 20 of the 35 nodes were
outside, only about 8 of 37 rooms had any, patrol dwell was disabled, and `JoeConfig.Routine` was read
by nothing.

- `JoeAI/ActivityPlanner/RoomPlans` makes `JoeConfig.Routine` the calm-state behaviour: a weighted
  activity roll, a room picked by weight × recency × distance, a random clear point in it, and the
  activity performed there through `ActivitySpot` (look around, stand, inspect) with its abandon
  chance. Every destination also carries a memoryless give-up deadline, so walks can end early. The
  authored loops remain as the `PatrolFloor` and `WalkOutside` activities; pressure plans toward
  players are unchanged.
- 12 more `JoeActivity` furniture spots (fridge, cabinets, TV, bath, mirror, shelves, dumbbells,
  podium, laundry, deposit boxes and so on) under `House/Markers/Activities`.

Unfinished: **Joe cannot reach the upper floor.** Its only connections are the two MeshPart
"Climbing Ladder" props, which pathfinding cannot use, and JoeAI has no ladder traversal. Upper-floor
rooms fail their path check and are skipped, so the upper floor is currently a place Joe never goes.

---

## 2026-09-25 — More to find, less dead code

- **Spawns.** 43 concealed material spawns inside drawers, cabinets and boxes, and 18 in the basement
  (the farthest two Secret, the next five Rare). `MaterialService` now counts anything below
  `Basement.DepthY` as deep, so Rare and Secret materials lean toward the basement.
- **Found items.** `ItemSpawnService` places `CraftingConfig.ItemSpawning.Count` ready-made tools
  (Lockpick, Noise Maker, Smoke Can, Medkit, Tracker) on 13 `JoeItemSpawn` points: table and shelf
  tops in the house plus two in the basement. The progression tools are never found.
- **Menu.** The Classes and Shop launchers are clones of the authored `Main.Left` Crafting button, so they
  sit in the existing menu instead of a second one.
- **Removed.** `EventController` (waited for a `PromptEventRsvp` remote nothing creates), the AdminAbuse
  event kit (config and client UI only, with no server half), and the empty `NewAssets` folder.

---

## 2026-09-25 — The basement

The basement level existed but was sealed: no stairs reached it, and its 14 doors were solid props
that cut it into islands. It is now part of the run, and a fourth key lives there.

- **Hatch.** A `JoeHatch` pair: a trapdoor on the Deposit Room floor and a ladder in the corridor behind
  the basement's east door. `BasementService` moves players between them.
- **Security doors.** `SecurityDoorService` slides the doors' leaves apart for anyone nearby on the same
  floor, Joe included; `PathfindingModifier` pass-through on the leaves lets Joe plan routes through
  closed doors. Each round arms `ArmedPerRound` doors at random (red light); a player opening one sets
  off a house-wide alarm.
- **Joe comes down.** A basement alarm, or chasing someone through the hatch, sends Joe through it after
  `JoeFollowDelay` (`JoeAI Controller.Relocate`, since no path crosses the hatch). He climbs back up
  after `JoeReturnCalmSeconds` of calm and never starts a Power Plant trip from below.
- **Key 4.** `BasementKey` in the PC room; the run is now `Keys n/4` and the texts count keys from config.

---

## 2026-09-25 — The key run: the house's own puzzles become the round

The placeholder chain (fuse box, alarm wiring, perimeter gate) ignored what the house was built
around: three keys, a laser room, a Button Room, a classroom board and an EXIT sign on the balcony.
The round is now that run.

- **Three keys, team progress.** SecondKeyRoom (on the table), ThirdKeyRoom (pry the box: Crowbar),
  SecretKeyRoom (in the case, behind the lasers). `key = true` rows in `RoundConfig.Objectives`; the
  HUD shows `Keys n/3`. All three unlock the balcony EXIT door (`KeyItem = "HouseKeys"`, which no
  item can open) and bring the escape zone behind it live.
- **Classroom code.** A new `Code` objective kind: the board shows two random sums each round
  (`JoeCodeClue`), the device opens a keypad (`KeypadController`, new `SubmitCode` packet), and the
  answer unlocks the Button Room door. A wrong code costs `CodeRetrySeconds` and makes a noise.
  Lockpicking or crowbarring the door still works.
- **Button Room.** Powering the panel (FuseCoupler) and pressing the button kills the lasers and sets
  off the alarms: a `Scripted` noise Joe now hears from anywhere (`NoiseCue.global`). Walking through
  a live laser does the same (`PuzzleService`).
- **Objective props.** `JoeObjectiveProp` + `OnComplete` hides a taken key or dead lasers and puts
  them back at round end, so objectives act on the real props instead of marker cubes.
- **Secrets.** `SecretService`: standing on the CameraRitualica pressure plate opens its wall panel,
  and finding the HiddenRoom counts too. A find adds to `Stats.SecretsFound` and XP every time and
  pays `Payouts.Secret` only the first time ever (`SecretsFound` in the profile).
- `HouseScaling.objectivesRequired` is gone: the keys are the requirement at every party size.

Unfinished: the upstairs hallway door under the second EXIT sign leads into SecondKeyRoom, so it is not
an exit; the basement level is still unused.

---

## 2026-09-24 — Joe's tools, the Power Plant trip, and progression

- **Joe hears the game.** `GameEvents.NoiseEmitted` never reached Joe's AI, so pickups, objectives and
  thrown distractions were silent to him. `JoeService` now forwards every noise to
  `JoeAI.Awareness`, with the kind's `JoeConfig.Hearing` radius scaled against
  `JoeConfig.HearingReferenceRange` and the player's `NoiseMul` perk.
- **Items target themselves.** The client never sent a target, so every door, prop and teammate item
  failed with `NoTarget`. `CraftedItemService` now picks the nearest target in reach (a locked door
  before an open one, an unrigged prop before a rigged one, the nearest living teammate), and the
  Noise Maker lands 30 studs ahead of the thrower instead of at their feet.
- **Locks.** `DoorService` owns `Locked`/`KeyItem`, restores authored locks each round, and unlocks with
  Lockpick, Crowbar (loud) or Master Key. The legacy door handler refuses a locked handle and rattles
  it. Four loot-room doors are locked in the place.
- **Stun and sabotage.** `JoeService:Stun` is the one entry point and enforces `JoeConfig.Stun` caps and
  immunity; Joe's controller gained a `stunned` state. `JoeSabotageService` lets players rig props
  (Cutters, 3 s hold) that knock Joe down when he reaches them. The four props double as Joe's first
  `JoeActivity` spots, so he actually visits them.
- **Power Plant trip.** `JoeTripService` rolls `JoeConfig.Trip` and drives the existing car event with a
  real wait at the far end; the team is told when he leaves and when the car is coming back.
- **Progression.** `RewardService` settles currency, class XP and lifetime stats once per round
  (objectives no longer pay on the spot). `ClassService` (tracks, equip, perks), `ShopService`
  (buy, equip, requirements) and `RankService` (ladder over stats, `GameConfig.Rank`) back a
  code-built Classes/Shop menu. Perks wired so far: carry, craft speed, walk/sprint speed, extra
  catch, stun duration, noise.
- **Cleanup.** Ten `*Backup_*`/`__UpdateRecovery` folders and three unreferenced JoeAI modules are
  gone; `check-clean` now catches dated `Backup_` folders.

Unfinished: quest boards (no quest content yet), cosmetics have ownership but no visuals, the Ladder's
`Reach` use, and perks that need systems that do not exist (material pings, hiding leak, revive).

---

## 2026-09-24 — The house becomes winnable

A round could only end in a wipe or a timeout: nothing implemented objectives or escape, the
client never offered a material pickup, and `HouseService` found zero rooms because it read the
WORLD.md draft layout rather than the house that was actually built.

- `RoomGraph` is now the RoomGraphBuilder export (37 rooms plus `Outside`, floors
  `basement/ground/middle/upper/outside`). `HouseService` reads `RoomId`/`Floor` off each `JoeRoom`
  part, groups multi-part rooms, and answers `RoomAt(position)`. `Maps` only requires the folders
  the place has; `Property` and `PowerPlant` wait for the car trip.
- `ObjectiveService` runs the `RoundConfig.Objectives` chain on server-owned hold prompts: the hold
  is timed on the server, reach, prerequisites and the required item are checked, the item's charge
  is spent, the team is paid, and a noise is raised. The first `HouseScaling.objectivesRequired`
  completions open the exits.
- `EscapeService` counts a living player standing in an open `JoeEscape` zone for
  `EscapeHoldSeconds` as escaped; a grab resets the hold, and the first escape starts
  `EscapeGraceSeconds` before the round is forced to end.
- `ObjectiveController` draws the objective list, the escape bar and exit highlights;
  `MaterialController` puts a pickup prompt on every live material node. Materials without a model
  in `Assets/Materials` spawn as rarity-coloured placeholder cubes.
- Studio: `House/Markers` holds the JoeSpawn, 62 material spawns, the five objective nodes and three
  exits, all script-placed as a starting layout to be dressed.

Unfinished: objective rooms are a first mapping onto the real house (`SecretKeyRoom`, `Hallway`,
`Deposit Room`, `Garage`, `Outside`); escaped players stay where they escaped and spectate; material
models, the Power Plant trip, sabotage and M4 progression are still to come.

---

## 2026-09-22 — Sprint, paid for in hunger

Sprint is in, and it has **no second resource**: running costs hunger. `HungerService` already
scaled drain by the character's real speed, so sprinting bills 2.5× without that service knowing
the sprint system exists — which is exactly why it was written that way, and what the authored hint
in the bar ("running makes you hungry faster!") has always promised.

`SprintService` is the only writer of a player's `Humanoid.WalkSpeed`. Sprinting and starving both
want that property, so they are resolved in one function (`_speedFor`): starving wins, then sprint,
then walk. `HungerService` no longer writes speed at all — it owns the starving flag and calls
`SprintService:Refresh`, which also covers respawns, where a fresh character came back at the stock
speed with no memory of the penalty it was under. Starving is what takes sprint away.

`SprintIntent` deliberately does **not** go through `PacketGuard`: a dropped release would leave a
player sprinting with no way to stop, so it is validated and rate-limited in the service. The client
half (`SprintController`) sends intent and nothing else, bound through `ContextActionService` so
touch gets a button and `Mobile.SprintIsToggle` makes it a toggle there.

**Stamina was built and then cut.** A `StaminaService` with drain, regen and an exhaustion window,
plus a `StaminaController` that cloned the hunger bar into a second bar, existed for about an hour
before the call came back: one bar, and hunger is the cost. Both are gone, along with the
`ExhaustedSpeed`/`ExhaustedSeconds` keys added for them. `GameConfig.Stamina` and the Stamina table
in [BALANCE.md](BALANCE.md) survive as the spec for a system nothing reads yet, now marked as such.
`StaminaState` and `RequestStaminaState` stay declared in `PacketSync` and unused — packet IDs are
positional, so removing them would renumber `SprintIntent` after them.

The hunger bar got the animation pass instead: the readout counts toward the real value rather than
snapping, eating flashes the fill bright and pops the panel, crossing into low or starving pulses
once, and starving keeps a slow 2.5 s heartbeat. Continuous throbbing was deliberately avoided — a
bar that always pulses stops reading as an alert.

Place-file fix in the same pass: the `InteractionHint` ("drop / throw") overlapped the hunger bar.
The hint sat at a fixed pixel offset from the bottom while the bar sits in scale, so they collided
on short windows and not on tall ones. The hint is now at scale `0.76` and the bar was raised to
`0.82` (top edge `0.77`), which holds at any window size.

Not built: class modifiers (`SprintSpeedMul` and friends in `ClassesConfig`) are M4 with no service
to read them, and sprint raises no noise stimulus because `StimulusService` does not exist.

## 2026-09-21 — Old-template UI dropped: store, daily rewards, confetti

Three FoodTruck-kit features the horror game will not ship warned on every join, because their
panels do not exist in this place file. They are gone rather than muted: `StoreController`,
`DailyRewardController`, `ConfettiController`, `DailyRewardService` and `DailyRewardsConfig` were
deleted, and `HUDController` now wires only `Settings` and `Donations` (the store scroll-to-section
helper, the `OpenCashStore` listener and the `ButtonStore` nav went with it). The confetti calls in
`CurrencyController` and `PlaytimeRewardController`, the topbar Daily icon and the `/skipdaily` and
`/resetdaily` admin commands were removed at the same time.

`GroupRewardController` and `GroupRewardService` went with them: the card the whole feature hung on
lived inside that Store panel, and the group id was still the `0` placeholder, so nothing could be
granted anyway. `GameConfig.Social` and `UIKit.StoreSections` were their last users and are gone too.

`DonationsController`, `GiftController` and `GiftService` followed for the same reason: no
`Donations` panel exists anywhere in the place file, the gift picker was only ever opened from that
panel and the store's cards, and `GiftService:ConsumePending` was never called by
`MonetizationService`, so the gift redirect had been dead all along. No donation products were
configured, so `DevProducts` and `PremiumShopConfig` needed no change.

Left standing on purpose: the `DailyRewards` and `GroupRewardClaimed` keys in `ProfileTemplate` (removing a saved key needs a
migration), the `PromptProduct`/`PromptGamepass` receivers in `MonetizationService`, the confetti
**VFX** entry in `EffectRegistry` (a 3D particle effect, unrelated to the deleted screen-space
controller).

Same pass, unrelated to the removals: the hotbar hides empty slots, tweens the selected slot bigger
and lights its shine, and the hunger bar rides above the items when the hotbar has any and drops to
the bottom when it does not.

---

## 2026-09-18 — Cleanup pass: the repo boots clean

The pivot entry below left surviving files pointing at deleted modules, deleted packets, deleted
signals and deleted profile keys. This pass resolved that breakage. **It is cleanup only — no new
gameplay system was built.** `JoeService`, `RoundService`, `ObjectiveService`, `CraftingService`,
`ClassService` and the rest of M0-M3 remain unwritten, deliberately, so the slate can be reviewed
before anything is built on it.

### The win condition is now decided

The largest open gap in this file — *what the players' win objective actually is* — is closed. It is
a **multi-stage objective chain**, each stage gating the next:

| Stage | Objective | Gates |
|---|---|---|
| 1 | Restore power at the fuse box | Stage 2 |
| 2 | The basement door becomes openable | Stage 3 |
| 3 | Retrieve the objective item | Stage 4 |
| 4 | Reach the escape point | Round win |

A player cannot skip a stage, and the escape exits do not accept anyone until stage 3 is complete.
[PROGRESSION.md](PROGRESSION.md) now specifies it and [ROADMAP.md](ROADMAP.md) slots the four stages
into M3's objectives-and-escape lane, which is no longer blocked.

Two things are still open, and both belong to lanes that own the files:

- **`RoundConfig.Objectives` disagrees with the decided order.** It ships five rows —
  `FindKeys` → `OpenBasement` → `RestorePower` → `DisableAlarm` → `UnlockGate` — which puts the
  basement *before* the fuse box, exactly inverting stage 1 and stage 2, and has no row for
  retrieving an objective item. The decision is authoritative; the config owner must reorder it.
  This is a new conflict, not one of the eight below.
- **Per-stage payouts are not settled.** [BALANCE.md](BALANCE.md) has one flat row ("per objective
  completed, 40 Scrap") while `RoundConfig` gives its five rows 40/40/60/50/60. Whichever survives,
  the four stages need their own rows. The craft-gates are only half-agreed: `RoundConfig` gates on
  `Lockpick`, `FuseCoupler`, `Cutters` and `Crowbar`, all of which exist in `CraftingConfig`, but
  `FuseCoupler` and `Cutters` are absent from the recipe table in [PROGRESSION.md](PROGRESSION.md) —
  which is open decision 2 below, not a new one.

### What was deleted, and why

The boot break was resolved by **deleting the dead FoodTruck services, not by porting them**. Each
deleted file below depended on configs, packets, events or profile keys that the pivot already
removed; making any of them load again would have meant inventing the Joe version of that feature,
which is implementation work this pass explicitly did not do. Every one has a milestone that rebuilds
it properly, and commit `cb54f94` holds the pre-pivot original if a line of it is ever wanted back.

| Deleted | Rebuilt in | Kept instead |
|---|---|---|
| `QuestService` | M4 | `QuestKit` — the kit is game-agnostic and untouched |
| `ShopService`, `Controllers/ShopController`, `Config/Shop.luau` | M4 | `ShopConfig.luau`, a static catalogue with no rotation |
| `SkillService`, `Controllers/SkillsController`, `Config/Skills.luau` | M4 | `ClassesConfig.luau` + `ProgressionKit.Tracks` |
| `RankService`, `Controllers/RankController`, `Config/Ranks.luau` | M4 | `ProgressionKit.Ladder` |
| `StatsService` | M4 | `Modules/Badges`, `GameConfig.Badges`, the `Stats` schema block and the `StatsSnapshot` packets |
| `InventoryService` | M3 | nothing — it was Backpack-Tool placement, which Joe has no use for |
| `CashService` | — | `CurrencyService`, which already owns Joe's vocabulary |
| `Controllers/QuestController`, `Controllers/QuestTracker` | M4 | — the tracker beamed to shop stalls and plot sections |
| `Controllers/CarryController` | M3 | `Shared/Util/WorldLabel` |
| `Config/Quests.luau` | M4 | — 1041 lines of cook/serve/harvest quests gated on `LandPlot1..5` |
| `Config/Monetization.luau` | — | already an empty husk once tip jars were removed |
| `Shared/Util/Maps.luau` | M0/M1 | — see *Known issues* |
| `Shared/Util/CashFly.luau` | M3 | — no requirers; the payout screen gets its own |
| `GlobalEvent/GlobalEventPackets.luau` + `GlobalEventConfig.luau` + the `ServerStorage` transition client | M5 | — the packet was declared outside `PacketSync` and nothing fired it |

### What was fixed

- **One currency service.** `CashService` is gone and `CurrencyService` is the single grant path:
  `Currency` / `TotalCurrency` through `DataManager:AdjustValue`, firing `GameEvents.CurrencyEarned`.
  The seven callers (`CommandService`, `DailyRewardService`, `PlaytimeRewardService`,
  `GroupRewardService`, `MonetizationService`, `TutorialService`, plus the admin commands) were
  rewired to it. The second currency (`Diamonds`) was dropped — Joe has one.
- **The group reward granted nothing, silently.** `GroupRewardService` tested `r.kind == "cash"`
  while `GameConfig` had already moved to `kind = "currency"`, so the grant path reported success and
  paid zero.
- **Profile keys reconciled:** `Cash` → `Currency`, `TotalCash` → `TotalCurrency`,
  `CashBoost`/`PeopleBoost` → `Boosts.CurrencyBoost`/`Boosts.XPBoost` (now a tier index, not a
  multiplier), `TutorialCompleted`/`TutorialStep` → the nested `Tutorial` block. `Diamonds`,
  `PendingCash`, `TipJarTier`, `DecorCredits`, `Inventory.Items`, `Placed`, `Day` and `ShopStock` are
  gone with the code that read them.
- **The loading screen no longer hangs every join.** Its stage-3 milestone waited on a `PlotIndex`
  attribute that no longer exists, so every join sat on the 90-second failsafe. The plot milestones
  and the FoodTruck tips are gone.
- **The tip jar family is gone** from `MonetizationService`, and with it the `OfflineData` packet it
  fired from outside `PacketSync` and the offline-earnings branch.
- `ClientReady` lost `WaitForPlotIndex` and `WaitForPlotModel`; `HUDController` lost the four
  `GoTo*` plot/stall teleport packets and kept its panel registry; `SettingsService` now accepts the
  `Screenshake` and `Heartbeat` keys a horror game needs.
- Placeholder content configs (`TutorialSteps`, `OnboardingFunnel`, `ImagesConfig`,
  `DailyRewardsConfig`, `BoostConfig`, `DevProducts`, `PremiumShopConfig`) were reseeded off their
  pet-sim and FoodTruck rows.

### What the clean slate contains

The framework (`ModuleLoader`, `DataManager`, `PlayerProfile`, `PacketGuard`, `Badges`), the four
kits that survived the pivot (`QuestKit`, `ProgressionKit`, `WalletKit`, `TimerKit`), the contracts
(`PacketSync`, `GameEvents`, `ProfileTemplate`), the seven Joe configs, `CurrencyService` as the
single currency path, the live-ops services, and the generic client plumbing — HUD panel registry,
settings, notifications, effects, audio, loading screen, admin. No Joe gameplay. M0.B's contracts are
in place, so M0.C can start.

---

## 2026-09-17 — Pivot from FoodTruck to Joe

The repository stopped being a food truck tycoon and became **Joe**, a co-op round-based horror
game. This is a full change of genre, not a reskin: the design authority, the documentation set,
the save schema, the network protocol and roughly half the source tree were replaced.

### Why

The repo previously held a complete FoodTruck tycoon — 45 services, 55 controllers, 22 configs and
a 803-line roadmap built around a 128-quest chain. That game was abandoned. The new direction is
the brief in the design brief (not in this repo): 2-4 players enter a house
together, complete objectives, craft their way past locked doors and escape before Joe catches
them. Joe is a single server-authoritative AI antagonist inspired by Hello Neighbor — he varies his
routine, investigates noise, chases, searches, and occasionally drives to the Power Plant, leaving
the house briefly safe.

the design brief is the source of truth for gameplay intent and is read-only. Everything
under `docs/` exists to serve it.

### Decisions this change locks in

These were open questions in the brief. They are now settled, and every doc is written against
them:

| Question | Decision |
|---|---|
| Session structure | Co-op round-based. 2-4 players, one shared house instance, one Joe. |
| Round end | All escaped, all caught, or the timer expires. Players return to a Lobby. |
| Persistence | Currency, classes, cosmetics and stats persist. Nothing about the house does. |
| Framework | Kept. ModuleLoader, DataManager, PacketGuard and the progression kits survive. |
| Balance | Real first-pass numbers everywhere, no placeholders, recorded in `BALANCE.md`. |

### Documentation

Written from scratch or rewritten end to end:

| Doc | What it is |
|---|---|
| [JOE_AI.md](JOE_AI.md) | **New.** The full AI spec: suspicion meter, eight-state machine, perception and raycast budget, stimulus queue, chase repathing, search rings, routine scheduler, Power Plant sequence, sabotage contract. The implementation reference. |
| [PROGRESSION.md](PROGRESSION.md) | **New.** Crafting, materials, recipes, classes, currency, leaderboards, lobby UI, in-match HUD, shop, and the persistence keys each needs. |
| [ROADMAP.md](ROADMAP.md) | Rebuilt as M0-M6 for Joe, with parallel-work rules and lane ownership. |
| [BALANCE.md](BALANCE.md) | Every tunable in the game with a real value, a unit and a rationale. The authority when two files disagree on a number. |
| [WORLD.md](WORLD.md) | The contract between the map in Studio and the code: instance names, attributes, CollectionService tags, pathfinding requirements, builder checklist. |
| [ANIMATIONS.md](ANIMATIONS.md) | Joe and player animation tables, including which animation communicates which AI state — Joe's body language is a gameplay tell, not decoration. |
| [AUDIO.md](AUDIO.md) | Sound design, SoundGroup structure, ducking rules, the proximity-driven tension system, and the diegetic rule. |
| [MONETIZATION.md](MONETIZATION.md) | Rewritten for a co-op horror game. Cosmetics and convenience only; nothing that makes Joe easier to evade. |

### Code

Removed 93 files: every FoodTruck feature service, controller, config and util — farming, kitchen,
ranch, customers, dishes, recipes, ingredients, crops, animals, staff, plots, land, placement,
decor, dismantle, tip jar, restaurant, shop stock, offline gains, day cycle — plus the
AttractionPreviewer Studio plugin.

Kept the framework: `ModuleLoader`, `DataManager`, `PlayerProfile`, `PacketGuard`, `Badges`, every
vendored package, `WalletKit`, `QuestKit`, `ProgressionKit`, `TimerKit`, `UIKit` and the generic
client plumbing. Carry and ragdoll were kept deliberately — a horror game wants both.

Reseeded for the new game:

- `Shared/PacketSync.luau` — a fresh packet list. Ids are still positional; append only.
- `Shared/GameEvents.luau` — the new signal set (`RoundStarted`, `NoiseEmitted`, `ChaseStarted`,
  `PlayerDowned`, `JoeStunned`, `PlayerEscaped`, ...).
- `Modules/ProfileTemplate.luau` — round-based schema. Currency, owned/equipped classes and
  cosmetics, discovered recipes, and match stats.
- `Shared/Config/GameConfig.luau` — global tunables retuned for horror.

Added five configs: `JoeConfig`, `CraftingConfig`, `ClassesConfig`, `RoundConfig`, `ShopConfig`.

`default.project.json` is now `JoeGame`, with `CharacterWalkSpeed` corrected from the tycoon's 48
to 16 and jump height to 6.2.

### Fixes worth calling out

- **Joe could never catch anyone.** `JoeConfig.Speeds.Chase` was 19 against a player sprint of 22,
  and the file's own header comment described this as intentional. Chase is now 25 — one stud above
  sprint. Corners and doors are the counterplay, not raw pace.
- **The currency mirror was dead.** `DataManager.MIRROR_KEYS` still listed `Cash`, `TutorialStep`
  and `TutorialCompleted`, none of which exist in the new schema, and omitted `Currency`. No client
  could have read its own balance.
- **Survival paid like an objective.** `Payouts.SurvivalPerSecond` was 0.15, worth 36 over the cap —
  enough that hiding in a closet was a viable income strategy. Now 0.05.
- Materials no longer respawn mid-match; scarcity is the design intent.
- Dozens of packet, event and instance names were reconciled across docs and code.

---

## Known issues

The boot break, the FoodTruck loading screen, the tip jar family and the out-of-`PacketSync` global
event packet are all resolved above. What remains:

### Gaps the cleanup opened deliberately

- **There is no world resolver.** `Shared/Util/Maps.luau` was deleted rather than stubbed, because
  its whole subject — multi-map dock folders, per-player plots, shop stalls — has no counterpart in
  Joe, and a stub that lies about the world is worse than an absent one. [WORLD.md](WORLD.md) §2
  fully specifies the Lobby / House / Property tree it should resolve; writing it is M0.C's World
  lane. Until it exists, nothing world-facing can be built.
- **The loading screen has no "world ready" gate.** Its third milestone used to be `PlotIndex`.
  Cleanup dropped to fewer stages; the roadmap's intended replacement is a `LobbyReady` attribute set
  by `RoundService`, which does not exist yet.

### Decisions still needed before the affected lane runs

- `OnboardingFunnel` steps beyond the first escape have no Joe equivalent in any doc. The reseeded
  file keeps only the steps existing docs imply.
- `PremiumShopConfig`'s product line-up and `DailyRewardsConfig`'s day amounts are balance decisions.
  The day amounts in particular are FoodTruck-scale against a 250 starting balance and a per-objective
  payout two orders of magnitude smaller. [MONETIZATION.md](MONETIZATION.md) and
  [BALANCE.md](BALANCE.md) need rows for both.
- `GameConfig.Leaderboards.Categories` lists the six Joe boards from [PROGRESSION.md](PROGRESSION.md)
  and `LeaderboardService` still ignores it, reading its own `BOARDS` table. Honouring the config is
  M4's stats lane.

### Survives untouched

- `CameraMaxZoomDistance` is still 128. At that distance a third-person player can see Joe around
  corners, which defeats the perception model. No lane owns `default.project.json` and no doc owns
  this value.
- `src/ServerStorage/UIEvents/AdminAbuse/` is a third-party admin GUI kit whose server half is gone
  and whose `ReplicatedStorage.AdminAbuse` dependency does not exist in `src/`. It waits forever
  rather than erroring, so it is dead but harmless. `CommandService` and `AdminPanelController`
  already cover admin. Its matching ScreenGuis may live in the place file, so deleting it is Studio-
  lane territory. Same for `src/ServerScriptService/Events/AdminAbuse/AdminConfig.luau`, which has
  zero requirers and duplicates `GameConfig.Admins`.
- The lobby currency label still resolves a place-file path named for the pre-pivot ScreenGui
  (`Currencys/Bananas/Quantity`). Renaming it is a change in the place file that must land with the code
  that reads it.

---

## Open design decisions

Documented but unresolved. Each one has files on both sides that must move together.

1. **The class roster exists in three versions.** `BALANCE.md` has five (Scavenger, Runner, Ghost,
   Tinkerer, Medic), `PROGRESSION.md` adds Locksmith, `ClassesConfig.luau` adds Scout instead.
   Scout is unpriced.
2. **Crafted items are two disjoint sets.** `PROGRESSION.md` describes twelve items over fourteen
   materials; `CraftingConfig.luau` ships eleven over twelve. Only Crowbar, Lockpick and Medkit
   appear in both, and `RoundConfig.Objectives` gates on the config names.
3. **Do class levels scale perks?** `BALANCE.md` says class XP is cosmetic prestige only.
   `PROGRESSION.md` says levels scale the numbers. `ClassesConfig.luau` implements the latter.
4. **Class perks breach the stated ceiling.** `BALANCE.md` allows at most two perks per class at
   ±25%. Every shipped class has three, and Tinkerer's craft speed is +35%.
5. **Payouts exceed the model the prices came from.** The unlock prices assume ~300 currency per
   match; `GameConfig.Payouts` adds enough sources to beat that, so the time-to-unlock table is
   optimistic.
6. **Material rarity has four tiers** in `BALANCE.md` and `CraftingConfig.luau` but three in
   `WORLD.md`, so a builder cannot place the fourth.
7. **Joe's state enum has seven values** in `GameEvents.luau` and eight in `JOE_AI.md`, which splits
   Investigate from Search.
8. **Solo rounds** are disallowed in `BALANCE.md`, allowed in `RoundConfig.luau`.

### Not yet covered by any doc

From the brief: timed or seasonal events as a class-unlock route; puzzles as a currency source
distinct from objectives; discovering a location as distinct from finding a secret; how a seventh
leaderboard category gets added; and Joe reacting to *objects moved by players*, which the brief
asks for but which has no equivalent in the shipped `NoiseKind` enum.

### Decided 2026-09-18 — the win objective

The brief never stated what the players' actual win objective **is**, and every doc was written to
accommodate all four candidates (escape alone, steal something specific, reach a location, complete a
chain). It is now a **chain**, and the docs are written against it:

1. Restore power at the fuse box.
2. The basement door becomes openable.
3. Retrieve the objective item.
4. Reach the escape point.

Each stage gates the next, and exits do not accept a player until stage 3 is done. This unblocks M3.
The specification lives in [PROGRESSION.md](PROGRESSION.md); the lane that builds it is M3's
objectives-and-escape lane in [ROADMAP.md](ROADMAP.md). Which crafted item gates which stage, and
what each stage pays, are open — see *Known issues*.

None of the eight open decisions above was resolved by this pass's deletions. Every file on both
sides of each of them survived.
