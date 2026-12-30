# Balance

The record of intent for every tunable number in the Joe game. Each row names the value, its unit, the
config module that holds it, and why it is that number.

Related: [WORLD.md](WORLD.md), [ROADMAP.md](ROADMAP.md), [MONETIZATION.md](MONETIZATION.md),
[AUDIO.md](AUDIO.md), [ANIMATIONS.md](ANIMATIONS.md).

## How to tune

1. Every number below lives in a `src/ReplicatedStorage/Shared/Config/` module. Nothing here is a
   literal in a service. If you find a literal in a service, that is a bug, not a tuning lever.
2. This file is the record of *intent*; the config is the record of *fact*. Change both in the same
   commit. A config change with no row here is unreviewable six weeks later.
3. Units are explicit and never implied. Seconds are seconds, studs are studs, degrees are degrees,
   `/s` means per second of real time, `×` means a multiplier applied to a base value.
4. Joe's numbers are load-bearing for feel, not for economy. Tune them from playtests, not spreadsheets.
   The economy numbers are the reverse: check them against the [time-to-unlock](#time-to-unlock) table
   before touching them, because that table is the whole retention argument.
5. Suspicion, stamina and loudness are all normalised to a **0–100 scale**. Keeping one scale means a
   designer can read "gain 60/s, decay 12/s" and immediately know the shape of the curve.

Config ownership map:

| Config module | Holds |
|---|---|
| `Shared/Config/JoeConfig.luau` | Perception, chase, search, routine, power plant, stun/sabotage |
| `Shared/Config/GameConfig.luau` | Round, stamina, currency payouts, material spawn counts |
| `Shared/Config/Materials.luau` | Material rows and rarity weights |
| `Shared/Config/CraftingRecipes.luau` | Recipe costs, craft times |
| `Shared/Config/ClassesConfig.luau` | Class prices and perk magnitudes |
| `Shared/Config/Objectives.luau` | Objective rows and currency values |
| `Shared/Config/ShopConfig.luau` | Shop catalogue: class, cosmetic and effect prices and gates |
| `Shared/Config/RoomGraph.luau` | Room adjacency and activity weights |

---

## Joe: perception

`JoeConfig.Perception`. The server ticks perception at a fixed rate and accumulates a per-player
suspicion value on the shared Joe agent. The client never decides anything: the server sends each player
their value in `SuspicionUpdate` and `JoeAwarenessController` only draws it. The cone and falloff maths
live in `Shared/Util/VisionCone.luau`.

| Lever | Value | Unit | Rationale |
|---|---|---|---|
| `ViewConeHalfAngle` | 55 | degrees | 110° total cone. Wide enough that walking across a doorway in front of Joe is fatal, narrow enough that flanking behind him is a real, learnable tactic. |
| `SightRange` | 70 | studs | Roughly the length of the house's longest hallway, so a full-corridor sighting is possible but a cross-property one is not. |
| `AutoDetectRadius` | 12 | studs | Inside this radius the cone is ignored and detection is instant (line of sight still required). Joe brushing past you must never fail because you were 5° behind his shoulder. |
| `SuspicionMax` | 100 | points | The one normalised scale; the client meter is `suspicion / 100`. |
| `GainAtFullView` | 60 | points/s | 1.67 s from zero to chase at point-blank in the open. A player caught flat-footed in a lit room has time to react, not time to escape. |
| `FalloffNear` | 20 | studs | Inside this, distance multiplier is 1.0. Anything closer is "he is looking right at you". |
| `FalloffFar` | 70 | studs | At `SightRange` the multiplier bottoms out. |
| `FalloffMinMultiplier` | 0.35 | × | At max range gain is 21 points/s → 4.8 s to chase. Long-range spotting is a warning, not a death sentence. |
| Falloff curve | linear | — | `mult = lerp(1.0, 0.35, clamp((d − 20) / 50, 0, 1))`. Linear because a designer must be able to predict it in their head; an inverse-square curve made mid-range detection feel arbitrary in reference games. |
| `DecayGraceSeconds` | 1.5 | s | Suspicion holds flat for this long after sight is lost, so ducking behind a pillar for one frame does not reset him. |
| `DecayPerSecond` | 12 | points/s | 8.3 s from full to zero. A player who breaks line of sight must stay broken for most of a search cycle. |
| `SuspiciousThreshold` | 50 | points | `JoeConfig.Suspicion.SuspiciousAt` = 0.5. Joe goes to check where he glimpsed the player; the meter turns red and marks this point. Kept at the value the AI already used. |
| `ChaseThreshold` | 100 | points | Full bar. Chase is committal, so it needs the whole bar, never a partial one. |
| `TickRate` | 10 | Hz | 100 ms granularity. Below 8 Hz players clip through the cone unseen; above 12 Hz the raycast budget stops being free at 4 players. |
| `RaysPerPlayerPerTick` | 2 | rays | Head and torso. One ray lets a player hide their body behind a crate while their head is exposed; three was not measurably better. Budget at 4 players: 80 rays/s. |
| `SuspicionShareRadius` | 25 | studs | A second player within this radius of a confirmed sighting inherits 50% of the suspicion, so co-op groups cannot hide behind one another's detection state. |

### Stance modifiers

`JoeConfig.Perception`. Multiplies sight gain. `SprintService:StanceOf` decides the stance on the server.
Noise is separate: walking and sprinting raise footstep noises, crouching and standing still raise none.

| Stance | Key | Sight gain × | Noise | Rationale |
|---|---|---|---|---|
| Sprinting | `SprintFactor` | 1.5 | `Sprint` every 0.5 s | The loud, visible, fast option. Its cost must be legible the first time a player uses it. |
| Walking | — | 1.0 | `Footstep` every 0.5 s | The baseline everything else is expressed against. |
| Still | `StillFactor` | 0.6 | none | Below `StillSpeed` (1.5 studs/s). Not zero — freezing in Joe's cone must still lose. |
| Crouched | `CrouchFactor` | 0.45 | none | The stealth tool, paid for with `GameConfig.Movement.PlayerCrouchSpeed` (7 studs/s). |

Exposure (stance × light) and the class signal perk are each clamped to 0.2–2 by `TargetModifiers`.

### Light modifier

`JoeConfig.Perception`. `lightFactor = DarkFactor + (1 - DarkFactor) × level`.

| Lever | Value | Rationale |
|---|---|---|
| `DarkFactor` | 0.3 | Sight gain at light level 0. Darkness more than triples time-to-spot, but is never invisibility. |
| `DefaultLight` | 1 | Level where nothing says otherwise: a room part's `LightLevel` attribute overrides it. |
| `UnlitLevel` | 0.25 | Level when the only `JoeLight`s in reach are switched off. Killing the lights is a real tactic. |
| Lit `JoeLight` | 1 | Inside a lit light's `Radius` the player is fully lit, whatever the room says. |

---

## Joe: noise and stimulus

`JoeConfig.Hearing` (per kind) and `JoeConfig.Stimulus` (the queue). Systems fire `GameEvents.NoiseEmitted`;
`JoeService` scales it with `StimulusKit.Strength` and Joe queues it if its score clears the floor.
`score = loudness × (1 − d / reach)^1.5 × recency`, reach = Joe's difficulty hearing range × strength.
See JOE_AI.md §5.

| Kind | Loudness | Radius (studs) | Rationale |
|---|---|---|---|
| `Footstep` | 0.06 | 18 | Only heard close to Joe. Walking past his door draws him; walking in the next room does not. |
| `Sprint` | 0.18 | 40 | Sprinting near Joe is always a decision. |
| `Door` | 0.15 | 30 | Doors are the most common player action, so they must not be a death sentence. |
| `Drop` | 0.20 | 25 | Loud but short-ranged — fumbling a material in a far room is survivable. |
| `Throw` | 0.55 | 60 | The intentional distraction. Pulls him to the impact point. |
| `Break` | 1.00 | 80 | Glass. Heard almost house-wide. |
| `Craft` | 0.12 | 20 | Crafting near Joe is a real risk. |
| `Scripted` | 1.00 | 250 | Alarms and objective machinery; global, always lands. |

| Lever | Value | Unit | Rationale |
|---|---|---|---|
| `HearingReferenceRange` | 60 | studs | A kind's radius over this is the 0–1 strength Joe scales his own hearing range by, so a Break (80) is heard at his full range and a Door (30) at half of it. |
| `HearingPerWallMul` | 0.5 | × per room | A noise two rooms from Joe is heard at half, three rooms at a quarter; same or adjacent room is unchanged. `Scripted` noises skip it. Distance alone let a footstep carry through every wall in range. |
| `UnknownLoudness` | 0.5 | — | For noises reported without a kind (the TV, the legacy door script). |
| `HearingFloor` | 0.02 | score | Below this a noise is not queued. The original 0.12 made doors and crafts inaudible past a few studs. |
| `InterruptIdle` | 0.03 | score | Pulls Joe off his routine. |
| `InterruptAlert` | 0.10 | score | Re-aims an investigation, or (Easy, Medium out of sight) breaks a chase. |
| `OutrankFactor` | 1.25 | × | A second noise must beat the one he is walking to by this much, so a pocket of bottles cannot walk him around the house. |
| `TtlSeconds` | 8 | s | How long a heard noise stays in the queue. |
| `QueueSize` | 16 | entries | Weakest evicted first. |
| `ReactCooldown` | 4 | s | Between two accepted re-aims. |
| `SourceCooldown` | 10 | s | Per kind + 4-stud cell (`SourceGrid`). The same door twice raises once. |
| `PlayerCooldown` | 2.5 | s | Per player, per kind. A footstep loop is one noise per 2.5 s. |
| `MinTravelBeforeSwitch` | 6 | studs | Or `MinSecondsBeforeSwitch` 1.5 s. Stops Joe pivoting between two noises forever. |
| `StepSeconds` | 0.5 | s | Footstep noise cadence while moving. |

---

## Joe: chase

`JoeConfig.Chase`. `Locomotion.luau` drives this through `PathfindingService`.

| Lever | Value | Unit | Rationale |
|---|---|---|---|
| Player walk speed | 16 | studs/s | Roblox default. Everything else is sized against it. |
| Player sprint speed | 24 | studs/s | 1.5× walk, gated by stamina. |
| `JoeRoutineSpeed` | 10 | studs/s | Slower than a walking player, so shadowing him around the house is viable. |
| `JoeSuspiciousSpeed` | 13 | studs/s | A purposeful walk toward the disturbance. Visibly different from routine at a glance. |
| `JoeChaseSpeed` | 19 / 22 / 25 | studs/s | Easy / Medium / Hard (`ChaseWalkSpeed` in the JoeAI difficulty profiles; Hard reads `JoeConfig.Speeds.Chase`). Easy and Medium are above walking but below sprinting, so stage 1-2 players can outrun him. Hard is **1 stud/s faster than a sprinting player.** In a straight corridor he closes a 20-stud lead in 20 s — long enough to reach a door, short enough that running in a straight line always loses. |
| `JoeTurnRate` | 320 | degrees/s | Deliberately below a player's instant turn. Joe overshoots corners; tight-corner play is the intended counter to his straight-line speed advantage. |
| `RepathInterval` | 0.45 | s | Six frames of staleness at most. Lower made him twitch on doorway waypoints; higher let players juke him with one sidestep. |
| `EarlyRepathDistance` | 8 | studs | If the target moves this far from the current path goal, repath immediately instead of waiting out the interval. Covers the sharp-turn case the interval cannot. |
| `StuckWindow` | 1.0 | s | Detection window for no progress. |
| `StuckThreshold` | 1.5 | studs | Less than this travelled inside the window counts as stuck → jump, then full repath, then teleport-to-nearest-waypoint as the last resort. |
| `CatchRadius` | 4.5 | studs | Grab range. Slightly beyond arm's length so a catch never fails on a one-frame position mismatch, not so far it feels like a reach through a wall. |
| `LoseSightGrace` | 3.0 | s | Chase persists this long after sight breaks before dropping to Search. Without it, every doorway ends a chase. |
| `MaxChaseSeconds` | 45 | s | Hard cap. A chase that has run this long is a stalemate; drop to Search and give the round somewhere to go. |
| `ChaseUnreachableGiveUpDuration` (live `JoeAI/Config`) | 6 | s | Joe can see the player but has no path to them (roof, behind a fence). Past this he stops instead of pacing below them forever. |
| `ChaseUnreachableIgnoreDuration` (live `JoeAI/Config`) | 10 | s | After giving up on an unreachable player, Joe ignores them this long so he walks away instead of re-locking on the next frame. |
| `ChaseReacquireGraceDuration` (live `JoeAI/Config`) | 6 | s | Seeing the player he just lost again within this window resumes the chase without the 1.5 s shocked beat. |

### Joe: activity nodes (live `JoeAI/Config`)

| Lever | Value | Unit | Rationale |
|---|---|---|---|
| `ActivitySpotChance` | 0.3 | chance | Rolled at every routine pick. About one stop per three patrol legs keeps him moving between rooms without looking like a patrol loop. |
| `ActivitySpotMaxDistance` | 180 | studs | Stops are local; he never crosses the whole property just to sit down. |
| `ActivitySpotCooldown` | 60 | s | Per node. Stops him returning to the same chair twice in a row. |
| `ActivityAbandonChancePerSecond` | 0.03 | chance/s | He sometimes gets up early, so a dwell time cannot be counted down. |
| `ActivityDurations` | Seated 10–22, Inspect 4–9, LookAround 4–8, Stand 6–14 | s | Defaults when a node has no `MinDwellSeconds`/`MaxDwellSeconds`. Sitting is the long window players can use; inspecting is brief. |
| `ActivityLookAroundAngle` / `Interval` | 70 / 2.2 | degrees / s | Patrol glances sweep most of a doorway without ever turning fully around. |

**Intended chase outcome:** an average chase resolves in 15–25 s. Joe wins a pure footrace, so the
player's outs are corners (turn rate), doors (he must open them), hiding spots, stamina management, and
a teammate creating a louder stimulus elsewhere. A chase should never be survivable by holding W.

---

## Joe: search

`JoeConfig.Search` plus the JoeAI difficulty profiles. `Pursuit/Search.luau` runs it after Joe loses sight.

| Lever | Value | Unit | Rationale |
|---|---|---|---|
| `SearchDuration` | 7 / 12 / 18 | s | Easy / Medium / Hard budget, capped by `MaxSeconds`. Long enough to make hiding tense. |
| `SearchRouteCount` | 2 / 4 / 6 | points | Trail, predicted and last-seen points first, then wall flanks and route nodes. |
| `MaxSeconds` | 22 | s | Cap on any difficulty's budget, so a hidden player is never locked out of the round. |
| `DwellSeconds` | 1.6 | s | At each point he turns one way, then the other (55°-110°), sweeping his cone across the room. Without it the search reads as aimless walking. |
| `CheckHidingSpotChance` | 0.6 | chance | Per point, he opens a hiding spot near it. |
| `OnEdgeSeconds` | 25 | s | After a failed search he goes back to his routine nearby (no longer walking off to the far side of the house) but stays on edge this long. |
| `OnEdgeSightMul` | 1.5 | × | Sight gain while on edge, so a second mistake right after escaping escalates faster. |
| `OnEdgeHearingMul` | 1.5 | × loudness | Every noise is this much louder to Joe while on edge (after a failed search or a stun), so a second noise re-escalates faster. |

---|---|---|---|
| `Duration` | 35 | s | Long enough to make hiding tense, short enough that a hidden player is not locked out of the round. |
| `RingRadius` | 30 | studs | Candidate points are drawn within this radius of the last known position. Covers the room plus its immediate exits. |
| `CandidateCount` | 5 | points | Last known position first, then nearest hiding spots, then room exits, then adjacent rooms. Five keeps the whole sweep inside `Duration`. |
| `DwellPerPoint` | 3.0 | s | He stops and looks around. Without a dwell the search reads as aimless walking. |
| `GiveUpSeconds` | 35 | s | Equal to `Duration`; the search ending *is* giving up. Stated separately so a designer can make him linger without adding points. |
| `ReacquireGain` | 2.0 | × | Suspicion gain is doubled while searching. He is actively looking; being spotted during a search should be near-instant. |
| `PostSearchSuspicion` | 20 | points | He returns to routine at this value, not zero, so a second mistake in the next minute escalates faster. |

---

## Joe: hiding

`JoeConfig.Hiding`. `HidingService` owns enter/leave and reports concealment to `JoeService`, which
is what decides whether Joe's target filter can still see the player.

| Lever | Value | Unit | Rationale |
|---|---|---|---|
| `SeenRadius` | 45 | studs | How close Joe must be, with line of sight, for an entry to count as watched. Beyond this a spot is genuinely safe; inside it, climbing in while he is chasing you buys nothing. |
| `PeekExposes` | true | flag | Leaning out to look trades cover for information. Without the trade, peeking is a free camera and a hiding spot becomes a fort. |
| `ReEnterCooldown` | 1.5 | s | Stops a spot being flicked on and off in front of him to strobe his target filter. Short enough that a genuine re-hide during a chase still works. |

### Checking a spot and holding your breath

`JoeConfig.Breath`. After each search waypoint, with `Search.CheckHidingSpotChance` 0.6, Joe walks to
the nearest spot within `Search.Radius` he has not tried this search, stands `StandOffStuds` 3.5 out
from its `ExitPoint` and checks it. He does not know who is inside. Everyone inside plays the breath
minigame (`Shared/Util/BreathGame`, run by the server from the player's held/let-go inputs and drawn
by `BreathController` with the same rules).

| Lever | Value | Unit | Rationale |
|---|---|---|---|
| `CheckSeconds` | 4.5 | s | How long he stands there. Long enough to need a few corrections, short enough to stay tense. |
| `ReadySeconds` | 0.8 | s | Nothing counts against you while the bar appears. |
| `ZoneSize` | 0.3 | share of bar | The calm zone the marker must stay inside. |
| `RiseSpeed` / `FallSpeed` | 0.85 / 0.7 | bar per s | Holding pushes the marker up, letting go lets it sink. |
| `ExposureSeconds` | 0.9 | s | Total time outside the zone before he hears you; then you are pulled out in front of him, seen. |
| `DriftSlow` / `DriftFast` | 0.26 at 1.1, 0.1 at 2.9 | share, rad/s | The zone's wander. The fast wave is what makes it a skill check. |
| `MaxInputsPerSecond` | 30 | inputs | Server ignores input past this. |
| `ApproachStuds` | 12 | studs | Where Joe is placed, out in front of the spot, when he is brought to a check. He walks the rest so the hider sees him come. |
| `BringBeyondStuds` | 70 | studs | A Joe sent to a check (`/joecheck`, `JoeService:SendToCheck`) from further than this is brought to the approach point; one with no path is placed at the stand point. Search checks never bring him. |

Sent checks run in Joe's own `checkingSpot` state (calm states only; sight of a player ends it).
Search checks run inside the search, after the waypoint pause.

---

## Joe: routine

`JoeConfig.Routine`, run by `JoeAI/ActivityPlanner/RoomPlans`. Whenever Joe is calm and has nothing to do
(no pressure plan toward players, no event), he rolls one activity and does it. A room is picked by
weighted random: `RoomGraph` `baseWeight` × recency × `1 / (1 + distance / RoomDistanceFalloff)`, never
the room he is standing in. He walks to a random clear point in it and performs the activity there.

| Activity | Weight | Seconds | What Joe does |
|---|---|---|---|
| `WalkRoom` | 30 | 6–14 | Walks into a room and looks around. |
| `DwellRoom` | 20 | 8–25 | Stands in a room. The longest stays; the ambush for a returning player. |
| `UseFurniture` | 14 | spot's own | Goes to a `JoeActivity` furniture spot (falls back to `InspectObject`). |
| `InspectObject` | 12 | 4–9 | Stops somewhere in a room and inspects. |
| `PatrolFloor` | 10 | — | Walks 3–5 legs of an indoor patrol loop. |
| `WalkOutside` | 9 | — | Walks 3–5 legs of an outdoor loop around the house. |
| `Linger` | 5 | 3–6 | A short stop. |

| Lever | Value | Unit | Rationale |
|---|---|---|---|
| `RecencyPenalty` | 0.15 | × weight | A just-visited room is 85% less likely to be picked. He can double back, but rarely. |
| `RecencyRecoveryPerVisit` | 0.25 | per pick | A room is back to full weight four picks after he left it. |
| `AbandonChancePerSecond` | 0.015 | chance/s | Drawn once per destination as a memoryless deadline: he sometimes gives up on a walk halfway and picks something else. Dwells use JoeAI's own `ActivityAbandonChancePerSecond`. |
| `RoomDistanceFalloff` | 140 | studs | Nearby rooms are likelier; the far side of the house is about half as likely, never excluded. |
| `MaxRoomUnvisitedSeconds` | 150 | s | Once an eligible room (open floor, not failed, weight > 0) has gone this long without a visit, the longest-neglected one is picked outright. Weighted random alone could starve a far room for a whole round. |

---

## Joe: power plant trip

`JoeConfig.Trip`. Owned by `JoeTripService`.

| Lever | Value | Unit | Rationale |
|---|---|---|---|
| `CheckInterval` | 90 | s | Rolled once per interval, only while Joe is in Routine. Never rolled during Suspicious, Chase or Search. |
| `TriggerChance` | 0.18 | per check | ~1 trip per 8 minutes of calm play. Expected 1–2 trips in a 15-minute match: a reliable opportunity, not a schedule. |
| `MinInHouseSeconds` | 240 | s | Minimum time back in the house before another trip can roll. Stops back-to-back trips from turning the match into an empty-house walk. |
| `TravelOutSeconds` | 15 | s | Walk to the car plus the ignition and drive-off beat. Players get a clear, readable warning that the window is opening. |
| `AwaySeconds` | 150 | s | 2.5 minutes of low-risk play — enough for one full objective chain including a craft, not enough for two. |
| `TravelBackSeconds` | 12 | s | The car returning is the window's closing siren. Shorter than the trip out because the threat should arrive faster than it left. |
| Total window | ~177 | s | `TravelOut + Away + TravelBack`. Roughly 20% of a match at one trip. |
| `ReturnAlertLead` | 20 | s | Client warning fires this far before he is back in the house. Being caught by his return must be a misplay, not an ambush. |

---

## Joe: stun and sabotage

`JoeConfig.Sabotage`. Enforced by `JoeSabotageService`. The GDD's hard rule is that Joe can never be
permanently disabled; these cooldowns are what implement that rule.

| Sabotage type | Effect duration | Unit | Rationale |
|---|---|---|---|
| Knockdown (rigged furniture) | 12 | s | The strongest and rarest. Enough to fully break a chase and cross a floor. |
| Stun (crafted device) | 8 | s | The crafted panic button. Breaks a chase but not a whole escape route. |
| Distract (thrown/triggered noise) | 6 | s | He walks to the source and loses the current target. Short, cheap, repeatable. |
| Delay (jammed door, blocked stair) | 5 | s | Buys a corner, nothing more. |
| Forced animation (scripted prop) | 4 | s | The comedy beat. Deliberately the weakest so it is used for flavour, not as a tactic. |
| `SabotageItem` | Cutters | item | `JoeConfig.Stun.SabotageItem`. Rigging a prop spends one charge of it, the same item the alarm objective needs, so sabotage competes with progress. |
| `SabotageHoldSeconds` | 3 | s | Long enough that rigging next to Joe is a gamble. |
| `SabotageTriggerRadius` | 5 | studs | Joe sets a rigged prop off when he comes this close to it, i.e. when he goes to use it. |
| `SabotagePointCooldown` | 60 | s | `JoeConfig.Stun`. A sprung point stays un-riggable this long, so one chair can't be re-armed the moment Joe gets up. |
| `SabotagePlayerCooldown` | 20 | s | `JoeConfig.Stun`. Time between one player's successful rigs; a failed attempt doesn't start it. |
| `MaxDisabledSecondsPerRound` | 35 | s | `JoeConfig.Stun`. Total stun time per round across all causes; a stun past it is cut to what is left, then refused (`DisabledCap`). About 4% of a 900 s match. |

| Lever | Value | Unit | Rationale |
|---|---|---|---|
| `MaxPerRound` | 6 | uses | Team-wide hard cap. At the durations above that is at most ~49 s of a 900 s match with Joe disabled — 5.4%. |
| `ImmunitySeconds` | 10 | s | `JoeConfig.Stun`. After a stun ends Joe cannot be stunned again for this long, which would otherwise allow a two-player lock. Was 30, which made the round cap irrelevant. |
| `DiminishFactor` / `DiminishFloor` | 0.85 / 0.4 | × | The n-th stun of a round lasts 0.85^n of its base, never below 40%. |
| `SuspicionOnStun` | 0.7 | 0-1 | On recovery the stunner's suspicion jumps to this and Joe stares at, then walks to, where they stood. |
| `RageSeconds` | 15 | s | After a stun with a known stunner, Joe is on edge (sight ×`OnEdgeSightMul`) this long. Stunning him is correct play and makes the next moments worse. |
| `SabotageReach` | 8 | studs | Server-validated interaction distance, matching the proximity prompt range. |

---

## Round

`GameConfig.Round`. Owned by `RoundService`.

| Lever | Value | Unit | Rationale |
|---|---|---|---|
| `MinPlayers` | 2 | players | Co-op is the design; solo is a separate mode, not a degraded match. |
| `MaxPlayers` | 4 | players | One shared Joe against five would make his single chase target irrelevant. |
| `LobbyCountdown` | 30 | s | Long enough to pick a class, short enough that a full queue does not idle. |
| `LobbyCountdownFull` | 10 | s | Countdown collapses to this once `MaxPlayers` is reached. |
| `RoundConfig.Party.FillSeconds` | 15 | s | Wait for more players once `MinPlayers` are queued. Never longer than the solo wait. |
| `RoundConfig.Phases.Countdown` | 5 | s | From a pad's party being ready to the teleport into the house. |
| `RoundConfig.Party.SoloFallbackSeconds` | 15 | s | A lone player on a pad starts after this. 90 felt like nothing was happening. |
| `MatchSeconds` | 900 | s | 15 minutes. Two to three objectives plus one Power Plant window, with room for one full chase-and-hide cycle. |
| `DownedSeconds` | 45 | s | Time a caught player stays downed and revivable before being removed from the round. Long enough for a teammate across the house to reach them. |
| `ReviveSeconds` | 6.0 | s | A channel long enough to be a real risk with Joe nearby, short enough to attempt under pressure. |
| `SelfRecoverSeconds` | 0 | s | No self-revive. Being caught must need a teammate; that is the co-op hook. |
| `EscapeChannelSeconds` | 5.0 | s | Held interaction at an exit. The final tension beat — it must be interruptible by a chase. |
| `EscapeRequiresObjectives` | true | flag | Exits are inert until the round objective set completes. |
| `EndGraceSeconds` | 20 | s | After the last player escapes or is caught, before teleport back to lobby, for the result screen. |
| `PostEscapeSpectate` | true | flag | An escaped player spectates teammates instead of waiting on a blank screen. |
| `RespawnAfterMatch` | 3 | s | Lobby respawn delay. |

`GameConfig.Interaction`, read by every service that checks a player's reach.

| Lever | Value | Unit | Rationale |
|---|---|---|---|
| `Reach` | 12 | studs | Max distance for any interact, sabotage or pickup intent to count. |
| `ReachSlack` | 4 | studs | Extra distance the server accepts past a reach check, for latency. |

**Round ends when:** all living players have escaped, all players are caught (downed timer expired), or
`MatchSeconds` elapses. A timeout counts as a loss for everyone still inside.

### Stages

`RoundConfig.Stages`. Owned by `RoundService`; read by every house system through `StageService`.
Escaping a stage once saves `HighestStage` and unlocks the next one for good.

| Lever | Stage 1 | Stage 2 | Stage 3 | Rationale |
|---|---|---|---|---|
| `activeSeconds` | 480 | 720 | 900 | 8 / 12 / 15 minutes: the house and its gate chain grow, the clock grows with them. |
| `padlocks` | Red | Red, Blue | Red, Blue, Yellow | One more padlock per floor, each behind that floor's key. |
| `catchTier` | Easy (3) | Normal (2) | Normal (2) | Catches before you are out. Stage 1 is where people learn the house. |
| `joe` | Easy | Medium | Hard | `JoeAI/Config.Difficulties`: sight, hearing, chase speed and search length. Harder stages make Joe smarter, not only faster. |
| `payMultiplier` | 1 | 1.5 | 2 | Applied to the whole round payout, so the bigger house is always worth more. |
| `materialRarities` | Common, Uncommon | + Rare | + Secret | Rare materials (Circuit, Fuse, Gear) arrive with the stage 2 tools; the Key Blank with stage 3. |
| `joeLearns` | no | yes | yes | Stage 1 teaches the house; changing it under a new player would teach nothing. |
| `exits` | FrontGate | FrontGate | FrontGate, Balcony | The balcony is on the upper floor, only open in stage 3. |

`RoundConfig.FloorLevels` places a point outside every room's bounds by height: upper from y 56,
middle from y 30, ground below. The stairwell between ground (y 16) and middle (y 37) is the only
ambiguous band, and nothing spawns there.

### Gates and the hatch

`RoundConfig.Objectives` (per-gate `currency`, paid to the whole team through the round ledger),
`RoundConfig.Hatch`, `RoundConfig.Secret`, `RoundConfig.Boards`, `RoundConfig.Ladders`.

| Lever | Value | Unit | Rationale |
|---|---|---|---|
| Door gates (Gym, Deposit Room, SecretKeyRoom) | 25 | currency | Cheap: a Lockpick or a Crowbar and some nerve. |
| Key gates (red, blue, yellow, keycard) | 30-50 | currency | The blue and yellow keys sit behind their own tool gate and pay more. |
| Padlocks, boards, ladders | 30 | currency | Each is one tool spent on the way down. |
| `Vault` / `TakeSecret` | 60 / 60 | currency | The finale pays the most. |
| `Hatch.BoardsHoldSeconds` | 4 | s | Prying boards next to Joe's favourite room should feel long. |
| `Hatch.PadlockHoldSeconds` | 1.5 | s | A key turns fast; the work was getting it. |
| `Secret.PickupHoldSeconds` | 2 | s | Taking the secret is a deliberate act, interruptible by a grab. |
| `Secret.RegrabSeconds` | 1 | s | A dropped secret cannot be juggled by mashing the key. |
| `Secret.VaultKeycardHoldSeconds` | 2 | s | The quiet way into the vault. |
| `Secret.VaultCutHoldSeconds` | 5 | s | The loud way: longer, and the alarm brings Joe down the hatch. |
| `Boards.HoldSeconds` | 3 | s | Spends one Crowbar charge; makes a noise Joe always hears. |
| `Ladders.PlaceHoldSeconds` | 2 | s | Setting up the ladder is one Ladder item. |
| `Ladders.ClimbHoldSeconds` / `ClimbCooldownSeconds` | 1 / 2 | s | Same feel as the basement hatch. |
| `Ladders.JoeFollowRadius` / `JoeFollowDelay` | 40 / 3 | studs / s | Joe follows a ladder he saw you take, a beat later. |
| `Ladders.JoeReturnCalmSeconds` | 45 | s | A visit upstairs lasts long enough to matter. |
| `Ladders.JoeVisitChancePerSecond` | 0.004 | /s | While calm near a placed ladder: roughly one visit every four minutes he spends nearby. |

A catch drops `CraftingConfig.Carry.DropFractionOnDown` (0.5) of carried materials where Joe grabbed
the player; tools, keys and the secret's carrier status are handled separately (the secret drops too).

### Difficulty

`RoundConfig.Difficulty`. Owned by `RoundService`, enforced by `CatchService`. A tier's
`healthAfterCatch` list is the fraction of max health a player is left on after their nth catch,
so its length is how many catches they survive and the next grab ends their round. Joe stops
targeting a wounded player for `graceSeconds` from the moment they land back at their entrance.

| Tier | `healthAfterCatch` | Catches survived | `graceSeconds` | Rationale |
|---|---|---|---|---|
| `Easy` | 0.75, 0.5, 0.25 | 3 | 15 | A new player gets to learn the house from the inside. Even quarters of health make "one more grab and I am out" readable off the health bar alone. |
| `Normal` | 0.6, 0.3 | 2 | 10 | The default. The first grab costs 40% and is survivable; the second leaves you visibly finished, so the last third of the round is played scared. |
| `Hard` | *(empty)* | 0 | 0 | The brief's original stakes: one grab ends your round. No grace, because there is nothing left to protect. |

The wound is held for the rest of the round — `CatchService` caps the humanoid's health so Roblox's
default regen cannot hand a catch back. Nothing heals in a match today; a heal system would have to
lift that cap.

---

## Stamina

**Not built.** Sprinting has no second resource: its cost is hunger, which drains 2.5× at sprint
speed, and starving is what takes sprint away. `GameConfig.Stamina` and the rows below are the
spec for a stamina system if one is ever added — no code reads them today. See `SprintService`.

| Lever | Value | Unit | Rationale |
|---|---|---|---|
| `Max` | 100 | points | Same 0–100 scale as suspicion. |
| `DrainPerSecond` | 12 | points/s | 8.3 s of continuous sprint. At 24 studs/s that is ~200 studs — about two-thirds of the house's longest run. Only spent while the character is actually moving. |
| `RegenPerSecond` | 9 | points/s | 11.1 s to full. Recovery is slower than spend, so sprinting is a resource, not a movement mode. |
| `RegenDelay` | 1.5 | s | After the last sprint input. Prevents tap-sprinting from being strictly better than holding it. |
| `SprintUnlockAt` | 15 | points | Needed to *start* a sprint; an ongoing one runs to empty. You cannot kick off on fumes and stall mid-corridor. |
| `VaultCost` | 15 | points | One vault or window climb. |

---

## Hunger

`GameConfig.Hunger`. A second clock running under the round clock: the house is stocked with food,
so hunger is what keeps players moving through rooms Joe patrols instead of camping one safe corner.
Match state — every player starts a round full and nothing carries over.

| Lever | Value | Unit | Rationale |
|---|---|---|---|
| `Max` | 100 | points | Same 0–100 scale as suspicion and stamina. The authored `Main.Hunger` label reads `Hunger (0/100)`. |
| `StartAt` | 100 | points | Full at round start. The bar is never a handicap you inherit from the last match. |
| `DrainPerSecond` | 0.33 | points/s | ~5 minutes of walking from full to empty, against a round timer of the same order. A careful player eats once or twice a round, not constantly. |
| `SprintMultiplier` | 2.5 | × | ~2 minutes of sprinting. Sprinting away from Joe has a cost beyond stamina, which is the line the authored UI hint already promises. |
| `IdleMultiplier` | 0.5 | × | Standing still halves the drain but never stops it, so hiding out a whole round still costs a meal. |
| `StarvingWalkSpeedMultiplier` | 0.6 | × | 9.6 studs/s against Joe's 15-19. Starving does not kill you; it means the next chase does. |
| `SprintUnlockAt` | 10 | points | Hysteresis. Starving takes hold at zero and only lifts here, so one apple does not flicker the penalty off and on. |
| `Food.MaxPickups` | 24 | props | Of the 37 food props authored in the house. A random subset each round, so a memorised pantry route is not a guaranteed meal. |
| `Food.PickupHoldSeconds` | 0.4 | s | Matches `Interaction.PickupHoldSeconds`; a pickup is interruptible by a chase. |
| `Food.PromptDistance` | 10 | studs | Matches the house teleport prompt. Server re-checks with 4 studs of slack. |
| `Food.SpawnCount` | 10 | meals | Placed from `ReplicatedStorage.Assets.Food` on random `JoeFoodSpawn` points (38 in the house) on top of the authored props, so where the good meals are changes every round. |
| `Food.SpawnWeights` | Fries 6, CoffeeCake 5, StrawberryPie 4, SpicySoup 4, BreakfastWaffle 4, CornWrap 3, LoadedDog 2, VeggieBurger 2 | weight | Relative odds per spawned meal. The most filling meals are the rarest. |

Nutrition is per charge, on the recipe row:

| Item | Source | Nutrition | Charges | Rationale |
|---|---|---|---|---|
| Water Bottle | found | 10 | 2 | The most common top-up. Two sips, neither of them a meal. |
| Apple | found | 12 | 1 | Filler. Worth more as a Fruit Jar ingredient than eaten raw. |
| Milk | found | 12 | 2 | Two swigs; the same total as bread for twice the shelf space. |
| Bread | found | 25 | 1 | The one found item worth crossing a room for, and the Sandwich ingredient. |
| Sandwich | 2× Bread | 65 | 1 | 65 against the 50 its bread was worth: crafting food beats eating it raw, which is the whole reason to carry ingredients past a hungry moment. |
| Fruit Jar | 2× Apple + 1 Glass | 40 | 2 | 80 total against 24 raw, but it costs a material and a carry slot. The team meal. |
| Veggie Burger | spawned | 45 | 1 | The best single find, and the rarest. Still below a Sandwich, so crafting food keeps its edge. |
| Loaded Dog | spawned | 40 | 1 | Rare, nearly a full meal. |
| Corn Wrap | spawned | 35 | 1 | A solid meal in one slot. |
| Spicy Soup | spawned | 30 | 2 | 60 total; two sittings from one slot. |
| Breakfast Waffle | spawned | 30 | 1 | Mid-tier. |
| Coffee Cake | spawned | 25 | 1 | Common, worth about a Bread. |
| Strawberry Pie | spawned | 20 | 3 | 60 total over three slices: the one to share with the team. |
| Fries | spawned | 15 | 2 | The most common meal; a top-up, not a meal. |

---

## Crafting

`Materials.luau`, `CraftingRecipes.luau`, `GameConfig.Materials`. All of this is match-local and never
saved.

### Material rarity

| Rarity | Spawn count per house | Spawn weight | Placement | Rationale |
|---|---|---|---|---|
| Common | 24 | 55 | Open rooms, surfaces | Enough that no player is ever blocked on a basic craft; found without deep exploration. |
| Uncommon | 14 | 28 | Containers, drawers | Requires opening things, which raises stimuli. The exploration/risk trade begins here. |
| Rare | 7 | 13 | Locked rooms, upper floors, basement | Behind a tier-1 craft or an objective. Gates tier-3 recipes. |
| Unique | 3 | 4 | Authored hiding places, one per floor | One-per-house, fixed spawn nodes. These make repeat matches feel like knowledge pays. |

| Lever | Value | Unit | Rationale |
|---|---|---|---|
| `TotalSpawnNodes` | 70 | nodes | 48 materials over 70 nodes → ~31% of nodes are empty each round, so route memorisation degrades between matches. |
| `CarryCapacity` | 12 | items | Enough for the most expensive recipe plus a spare. Forces a trip back or a hand-off between teammates. |
| `PickupSeconds` | 0.6 | s | A brief channel so pickups can be interrupted by a chase. |
| `PickupReach` | 8 | studs | Server-validated, matches the prompt range. |
| `ContainerSearchSeconds` | 2.5 | s | Raises `ObjectDropped` on completion. Searching is committal near Joe. |
| `RespawnDelay` | 0 | s | Materials do not respawn within a match. Scarcity is the point; a respawn would make exploration optional. |

### Recipes

| Tier | Material cost | Craft time (s) | Example output | Rationale |
|---|---|---|---|---|
| 1 | 2 common | 3 | Lockpick, Distraction Can | Craftable within 90 s of round start so the verb teaches itself early. |
| 2 | 3 common + 1 uncommon | 6 | Crowbar, Bolt Cutters | Requires container searching. The first real risk/reward craft. |
| 3 | 2 uncommon + 2 rare | 10 | Stun Device, Grapple | Needs a locked area, so it is gated behind a tier-2 craft. The progression loop in one recipe. |
| 4 | 1 unique + 2 rare + 2 uncommon | 15 | Master Key, Fuse Assembly | Objective-critical. 15 s is an unmissable commitment — craft this somewhere safe. |

The tier is the `Level` field on each `CraftingConfig.Recipes` row. It is a recipe tier, not a
player level: it sets the cost and craft-time expectations above and is what the crafting panel
sorts by. Current assignments — Level 1: Lockpick. Level 2: Crowbar, Ladder, NoiseMaker, SmokeCan,
Medkit. Level 3: Taser, Cutters, Tracker. Level 4: FuseCoupler, MasterKey. Food sits alongside these —
Level 1: Sandwich. Level 2: FruitJar. Bread, Milk, Apple and WaterBottle carry `Found = true`: they
are picked up in the house rather than crafted and never appear in the craft menu.

| Lever | Value | Unit | Rationale |
|---|---|---|---|
| `CraftInterruptible` | true | flag | Taking damage or being grabbed cancels the craft and refunds the materials. Losing materials to a chase would be a double punishment. |
| Item `Cooldown` | 0-60 | s | Per-player, per-item, between *uses*. Only the items that would trivialise a chase carry one: Distract 45, Stun 30, Reveal 60. |
| `ItemCapacity` | 5 | slots | One hotbar slot each (the row is built from this number). Still short of the eleven recipes, so a full toolkit needs the team to split it. |
| `CraftStationRequired` | false | flag | Crafting happens anywhere. Requiring a bench would concentrate all four players in one room, which Joe trivially exploits. |
| `CraftNoiseLoudness` | 12 | points | Crafting is quiet but not silent — 12 points over a 20-stud radius means crafting in Joe's room is a mistake. |
| Item charges | 1 | uses | Every crafted item is single-use unless its row says otherwise, so materials stay the limiting resource. |
| `RequiredItems` | — | items | A recipe may consume carried items as well as materials (Sandwich, Fruit Jar). The cost frees its own slots, so a full pack is not what blocks the craft. |

---

## Currency

`GameConfig.Currency`, `Objectives.luau`. Single currency, key `Currency`, display name **Scrap**
(see [Open decisions](#open-decisions)). No premium currency at launch; `WalletKit` supports adding one
later with no migration.

| Source | Value | Unit | Rationale |
|---|---|---|---|
| `StartAmount` | 250 | Scrap | Not enough for any class, enough that the shop is never an empty screen on first login. |
| Match participation | 25 | Scrap | Paid even on a total loss. A wiped team must still make progress or the difficulty curve punishes new players twice. |
| Per objective completed | 40 | Scrap | The core earn. Objectives are the intended activity, so they are the biggest repeatable line item. |
| Successful escape | 150 | Scrap | Roughly four objectives' worth. Escaping is the win condition and must dominate the payout. |
| All-team escape bonus | 75 | Scrap | Paid to everyone when nobody is left behind. Buys co-op behaviour directly. |
| Secret / first-time discovery | 75 | Scrap | Per secret, **once per account, ever**. Exploration is rewarded on discovery, not on farming. |
| Repeat secret visit | 0 | Scrap | Explicitly zero. Otherwise the optimal strategy is a secrets lap, ignoring Joe. |
| Survival time | 0.05 | Scrap/s | 45 Scrap over a full 900 s match. Small on purpose — paying for survival would reward hiding in a closet. |
| Daily reward (days 1–7) | 100 / 150 / 250 / 400 / 600 / 900 / 1500 | Scrap | Day 7 ≈ five average matches, worth a streak. Total 3,900 over a week. |
| Quest reward band | 150–600 | Scrap | Daily challenges pay ~half a match; weeklies pay ~two. |

### Worked example: a typical match

A four-player team, one Power Plant window, two of three objectives completed, three players escape,
one player finds a secret they had not seen before.

| Line | Amount |
|---|---|
| Participation | 25 |
| 2 objectives × 40 | 80 |
| Escape | 150 |
| All-team escape bonus | 0 (one player caught) |
| Survival, ~700 s × 0.05 | 35 |
| Secret (the one player only) | 75 |
| **Typical escapee total** | **290** |
| **With a secret** | **365** |
| **Caught player total** | **60** (participation + survival) |

**Average payout per match across all outcomes: 300 Scrap.** Every economy check below uses that number.
A match including lobby time takes ~18 minutes, so a player earns **~1,000 Scrap/hour**.

---

## Classes

`ClassesConfig.luau`. Owned by `ClassService`; in-house effects live in `ClassPerkService`. Mechanic is
the starting class, granted to every profile, and is never purchasable. Every class has three perks:
the first comes with the class, the second and third are bought with Scrap in order from the class
screen (`ClassPerks` in the profile). Class level (XP) adds `perLevel` to each unlocked perk, up to
`MaxLevel` (10). Classes marked *Soon* are listed but cannot be bought or equipped yet.

| Class | Price (Scrap) | Perk 1 (free) | Perk 2 | Perk 3 |
|---|---|---|---|---|
| Mechanic | 0 (starter) | Handy: +25% repair & unlock speed | Workbench (400): +25% craft speed | Toolbelt (900): starts with Lockpick + Crowbar |
| Runner | 1,200 | Long Legs: +10% sprint speed | Deep Breath (600): +20% max stamina | Second Wind (1,200): +25% stamina regen |
| Ghost | 2,000 | Soft Steps: −35% noise | Still Breath (800): −50% noticed while hiding | Shadow (1,500): −10% Joe sight range |
| Trickster | 2,400 | Loud Toys: +40% throw loudness | Show-Off (900): Joe stays +50% longer at a throw | Bag of Tricks (1,600): starts with Noise Maker + Smoke Can |
| Gambler | 3,200 | Lucky Draw: 3 random items each match | Jackpot (1,000): 15% chance of a 4th item | High Roller (1,800): rare items join the roll |
| Scavenger | 800 *Soon* | Deep Pockets: +6 carry | Keen Eye (500): 25 studs material ping | Lucky Find (1,000): 15% bonus material chance |
| Tinkerer | 2,800 *Soon* | Quick Hands: +35% craft speed | Fiddler (800): +15% repair & unlock speed | Rigger (1,500): +25% stun duration |
| Medic | Escape 10 times *Soon* | Bedside: +60% revive speed | Tough (1,500): one extra catch survived | Field Kit (1,000): starts with Medkit |
| Scout | Find 15 secrets *Soon* | Far Sight: 55 studs material ping | Light Feet (800): +5% walk speed | Low Profile (1,200): −5% Joe sight range |
| Cook | 1,600 *Soon* | Hearty: +50% food restored | Full Belly (600): +15% max stamina | Packed Lunch (900): starts with Sandwich |
| Brawler | Stun Joe 5 times *Soon* | Heavy Hands: +30% stun duration | Light Step (700): +4% sprint speed | Zapper (2,000): starts with Taser |

Throw loudness above 1 lets a throw carry past Joe's normal hearing range. Kits and rolls are bounded
by the 5-item carry capacity, and the per-player stun cap still bounds a rolled Taser. Stat-gated
classes (Medic, Scout, Brawler) have no `ShopConfig` entry yet; `ClassService` reads the gate from the
shop entry, so each needs one with a `requirement` when it leaves *Soon*.

### Per-level growth

`perLevel` in `ClassesConfig`. Each class level past 1 adds the step to the perk, so level 10 adds
nine steps. Steps are sized so a level-10 perk lands roughly 20-40% past its level-1 value and the
class stays inside the power ceiling below.

| Perk | Level 1 | Step per level | Level 10 | Rationale |
|---|---|---|---|---|
| Mechanic Handy / Workbench | ×1.25 | +0.02 | ×1.43 | Interaction speed never halves a hold; Joe still gets a window. |
| Runner Long Legs | ×1.10 | +0.008 | ×1.172 | Sprint 24 × 1.172 = 28.1 still loses to Joe's chase speed over a corridor. |
| Runner Deep Breath / Second Wind | ×1.20 / ×1.25 | +0.01 / +0.02 | ×1.29 / ×1.43 | Hunger stretch, not a second resource. |
| Ghost Soft Steps | ×0.65 | −0.015 | ×0.515 | Never silent: footsteps still reach Joe in the same room. |
| Ghost Still Breath | ×0.5 | −0.03 | ×0.23 | Hiding is the Ghost's identity; a level-10 Ghost is still found by a search of the spot. |
| Ghost Shadow | ×0.9 | −0.005 | ×0.855 | Sight range is Joe's load-bearing sense, so the step is the smallest in the table. |
| Trickster Loud Toys / Show-Off | ×1.4 / ×1.5 | +0.04 / +0.06 | ×1.76 / ×2.04 | Distraction, not escape: longer linger still ends in a search. |
| Gambler Jackpot | 15% | +3 pts | 42% | A fourth item becomes likely, never guaranteed. |
| Scavenger Deep Pockets / Keen Eye / Lucky Find | +6 / 25 studs / 15% | +2 / +3 / +1 pt | +24 / 52 studs / 24% | *Soon*. |
| Tinkerer Quick Hands / Rigger | ×1.35 / ×1.25 | +0.03 / +0.02 | ×1.62 / ×1.43 | *Soon*. |
| Medic Bedside | ×1.6 | +0.05 | ×2.05 | *Soon*. 6 s revive drops to ~3 s. |
| Scout Far Sight | 55 studs | +5 | 100 studs | *Soon*. |
| Cook Hearty | ×1.5 | +0.04 | ×1.86 | *Soon*. |
| Brawler Heavy Hands | ×1.3 | +0.03 | ×1.57 | *Soon*. |

Perks without a step (`Toolbelt`, `Lucky Draw`, `High Roller`, kits, flags) are fixed by design.

### Gambler roll table

`ClassesConfig.RollTable`. Weighted draws among the rows the Gambler's level has reached. Rare rows
need High Roller.

| Item | Weight | From level | Rare |
|---|---|---|---|
| Apple / Sandwich / Water Bottle | 6 / 5 / 5 | 1 | |
| Lockpick / Noise Maker | 4 / 4 | 1 | |
| Smoke Can / Medkit | 3 / 3 | 3 | |
| Crowbar / Tracker | 2 / 2 | 1 | yes |
| Cutters | 1 | 5 | yes |
| Taser | 1 | 8 | yes |

**Power ceiling:** a class's level-1 perks stay near ±25–50% of the base value, and the per-level steps
are small enough that a level-10 class is clearly better but never makes another class pointless.

| Lever | Value | Unit | Rationale |
|---|---|---|---|
| `MaxLevel` | 10 | levels | A long-tail goal per class without an endless grind. |
| `XpBase` | 120 | XP | XP to reach level 2. |
| `XpGrowth` | 1.45 | × per level | Level 10 at ~4,600 total XP, about 25 full rounds. |
| `ExtraCatchHealthFraction` | 0.25 | of max health | Health left after the Medic's extra catch on Hard, where the difficulty has no survivable-catch value to reuse. Low enough that the next grab still ends the round. |
| `ClassService.EQUIP_GAP` | 0.3 | s | Minimum gap between equip or perk requests from one client. Faster is a script, not a finger. |
| XP per escape | 120 | XP | Level 2 in one clean match. |
| XP per objective | 30 | XP | Rewards the intended activity, matching the currency shape. |

### Time-to-unlock

**The single most important economy check.** At the 300 Scrap average payout and ~18 minutes per match
including lobby. Starting balance of 250 is not counted.

| Class | Price + perks | Matches to afford (standalone) | Cumulative | Matches to own all up to here | Hours of play |
|---|---|---|---|---|---|
| Mechanic | 0 + 1,300 | 4 | 1,300 | 4 | 1.3 |
| Runner | 1,200 + 1,800 | 10 | 4,300 | 14 | 4.3 |
| Ghost | 2,000 + 2,300 | 14 | 8,600 | 29 | 8.6 |
| Trickster | 2,400 + 2,500 | 16 | 13,500 | 45 | 13.5 |
| Gambler | 3,200 + 2,800 | 20 | 19,500 | 65 | 19.5 |

Reading of this table: a new player can buy Mechanic's second perk after about 2 matches and its third
inside the first session, which is the retention hook. Buying a class and buying a favourite's perks
compete for the same Scrap. **If the average payout moves, this table moves with it —
recompute it in the same commit or the change is not reviewed.**

---

## Shop

`ShopConfig.luau`. Static catalogue, three categories, no rotation and no stock. Ownership is permanent.
Every entry shows its name, price, Owned, and its `requirement.text` when gated; price and gate are
both checked on the server (`ShopService:Buy`), and a failed grant refunds the spend.

| Entry | Category | Price (Scrap) | Gate | Tier |
|---|---|---|---|---|
| Runner / Ghost / Trickster / Gambler | Classes | 1,200 / 2,000 / 2,400 / 3,200 | — | Mirrors the class table above; the two must match. |
| Intruder / Night Crew / Meter Reader | Cosmetics (Skin) | 800 / 1,200 / 1,600 | — | Uncommon to Rare: a skin costs about one class. |
| The Neighbour | Cosmetics (Skin) | 9,000 | Rank 6 | Legendary. Rank 6 is ~60-80 matches, so the price is never the wall. |
| Beanie / Hard Hat | Cosmetics (Hat) | 500 / 900 | — | Common: the first-session impulse buys. |
| Escape Artist Crown | Cosmetics (Hat) | 7,500 | 100 escapes | Legendary. The gate is the statement; the price keeps it from being bought the match it unlocks. |
| Dust Trail / Static Trail | Effects (Trail) | 1,000 / 1,800 | — | Uncommon to Rare. |
| Smoke Out | Effects (Death) | 1,500 | — | Rare. |
| Signal Lost | Effects (Death) | 3,500 | 50 matches | Epic, post-roster. |
| Gold Trail | Effects (Trail) | 0 | VIP gamepass | Free to claim for VIP owners so the pass shows in the house. |

`ShopService.ACTION_GAP` (0.3 s) is the minimum gap between buy or equip requests from one client.

| Tier | Price (Scrap) | Matches to afford | Content | Rationale |
|---|---|---|---|---|
| Common | 250 | 1 | Recolours, basic trails | An impulse buy after a single good match. |
| Uncommon | 600 | 2 | Accessory items, footstep effects | Sits between two class unlocks so there is always something affordable. |
| Rare | 1,500 | 5 | Full character skins | Priced against Runner, so a player must choose cosmetics or power. |
| Epic | 3,000 | 10 | Animated skins, escape effects | Above the most expensive class. Deliberately a post-roster goal. |
| Legendary | 6,000 | 20 | Signature sets | The long tail. Twenty matches is a statement, not a grind wall, because it is purely cosmetic. |

Category display order: `Classes` (1), `Cosmetics` (2), `Effects` (3). Classes lead because class
unlocks are the progression the [time-to-unlock](#time-to-unlock) table is built on.

---

## Guardrails

- **Joe's speed advantage is the balance's load-bearing wall.** `JoeChaseSpeed` (25) must stay above
  player sprint (24) and `JoeTurnRate` (320) must stay below a player's. Change one and you must change
  the other, or chases become either unlosable or unwinnable.
- **Sabotage uptime is capped at ~5% of a match** by `MaxPerRound` × the longest duration. Adding a new
  sabotage type means lowering `MaxPerRound`, not raising the cap.
- **Never pay for hiding.** `Survival time` is 0.05 Scrap/s for exactly this reason. Any new passive
  income source must be checked against "does a player earn more by doing nothing?".
- **Secrets pay once per account, ever.** A repeatable discovery reward turns the horror game into a
  collectathon with an ignorable antagonist.
- **The class power ceiling is ±25-50% at level 1 and small `perLevel` steps.** It is not a guideline;
  it is what stops the meta collapsing to one class.
- **Re-run the time-to-unlock table** whenever a payout, a class price or the match length changes.
- Raising `RaysPerPlayerPerTick` or `TickRate` multiplies against `MaxPlayers`. The current budget is
  80 rays/s at four players; treat 200 rays/s as the ceiling.
- Every currency source must be tagged for `AnalyticsService` (objective, escape, bonus, secret,
  survival, quest, daily, product) or it cannot be audited after launch.

---

## Open decisions

Places the GDD was silent and a value was chosen here. Overrule any of these and the affected rows move
together.

| Decision | Chosen | Reasoning |
|---|---|---|
| Currency display name | **Scrap** | The GDD only says "Currency". Scrap fits a scavenging/crafting horror game and reads naturally in a shop. The profile key stays the neutral `Currency`, so renaming is a UI-only change. |
| Match length | **900 s** | The GDD never states one. Fifteen minutes fits two to three objectives plus one Power Plant window without a second full trip. |
| Downed-and-revive on catch | **45 s downed, 6 s revive, no self-revive** | The GDD says Joe "catches" players but not what that means. In a 2–4 player co-op, instant elimination ends the round for a teammate in minute two; a revive window makes the co-op read. |
| Single currency, no premium currency | **One (`Currency`)** | The GDD mentions only "Currency". WalletKit makes adding a second one later free. |
| Class XP raises perks | **Small `perLevel` steps, capped at level 10** | The GDD says classes must not be "significantly better than every other option". Steps are sized in the per-level table so a level-10 class is clearly better but never makes another class pointless. |
| Stamina exists at all | **Yes** | The GDD never mentions stamina, but it demands Joe be catchable in a straight line while remaining escapable. Stamina is what makes sprinting a decision rather than a default. |
| Materials do not respawn in-match | **No respawn** | Implied by "search rooms and hidden areas", but not stated. Respawning makes exploration optional. |
| Secrets pay once per account | **Once, ever** | Not stated. The alternative is farmable and contradicts the horror loop. |

---

## Change log

| Date | Change | Reason | Measured result |
|---|---|---|---|
| 2026-09-21 | Added the Hunger section: drain, starving penalty, food pickups and nutrition per item | The authored `Main.Hunger` bar had no system behind it | none yet |
| 2026-09-17 | Replaced the entire FoodTruck economy with the Joe balance: Joe perception/chase/search/routine/trip/sabotage, round, stamina, crafting, currency, classes, shop, time-to-unlock | Project pivot from FoodTruck to the Joe horror game | none yet |

---

## Rank

`GameConfig.Rank`. Owned by `RankService` over `ProgressionKit.Ladder`; recomputed from lifetime stats,
so a weight change re-ranks everyone without a migration.

| Lever | Value | Unit | Rationale |
|---|---|---|---|
| `Thresholds` | 0, 300, 900, 2000, 4000, 7000, 11000, 17000, 25000, 36000 | points | Rank 2 inside the first evening (~6 matches with an escape or two); rank 6, which gates The Neighbour skin, around 60-80 matches. |
| `MatchesPlayed` | 10 | points each | Showing up counts, but only a little. |
| `Escapes` | 60 | points each | The headline achievement, worth six matches of attendance. |
| `ObjectivesCompleted` | 15 | points each | Rewards the player who does the work, not just the one who runs for the exit. |
| `SecretsFound` | 40 | points each | Exploration is a pillar of the brief. |
| `JoeStuns` | 20 | points each | Sabotage is risky and should read as skill. |

## Sprint and crouch

`SprintService` is the only writer of `Humanoid.WalkSpeed`. Speeds come from `GameConfig.Movement`,
class perks multiply them, and starving overrides the walk.

| Lever | Value | Unit | Rationale |
|---|---|---|---|
| `Movement.PlayerWalkSpeed` | 16 | studs/s | Roblox stock walk; duplicated in `default.project.json`. |
| `Movement.PlayerSprintSpeed` | 24 | studs/s | Below Joe's chase speed (25): a straight footrace always loses. Runner at level 10 reaches 28.1 and still has no corridor to win in. |
| `Movement.PlayerCrouchSpeed` | 7 | studs/s | The price of silence: no footstep noise and the 0.45 `CrouchFactor` to sight, slow enough that Joe closes a room in seconds. |
| `SprintService.MIN_INTENT_GAP` | 0.05 | s | Minimum gap between sprint or crouch toggles from one client. Stops a script strobing stance to dodge footsteps. |

---

## House puzzles

`RoundConfig.Puzzles`. Read by `ObjectiveService` (code) and `PuzzleService` (lasers, alarms).

| Lever | Value | Unit | Rationale |
|---|---|---|---|
| `CodeAddendMax` | 9 | per addend | Two sums of 1-9 give a 2-4 digit code: readable at a glance, not guessable. |
| `CodeRetrySeconds` | 3 | s | Per player after a wrong code. Makes brute force slower than reading the board, and every wrong code is a door-loud noise. |
| `LaserAlarmCooldown` | 6 | s | Per player. One trip is one alarm; standing in the beam is not a siren. |
| `AlarmFlashSeconds` | 8 | s | How long the Button Room alarms flash; purely visual, the alarm noise itself is house-wide. |

---

## Basement

`RoundConfig.Basement` (BasementService) and `RoundConfig.SecurityDoors` (SecurityDoorService).

| Lever | Value | Unit | Rationale |
|---|---|---|---|
| `DepthY` | -50 | studs | Well between the ground floor (~14) and the basement's upper floor (-104). |
| `HatchHoldSeconds` | 1 | s | Quick enough to flee through, slow enough that it is a commitment in a chase. |
| `HatchCooldownSeconds` | 3 | s | Per player; stops hatch-bouncing to shake Joe. |
| `JoeFollowRadius` | 40 | studs | Joe only follows a hatch he saw you take, not one across the house. |
| `JoeFollowDelay` | 4 | s | The beat between hearing the hatch creak and seeing him: time to get out of sight. |
| `JoeReturnCalmSeconds` | 12 | s | Long enough to search the landing area, short enough that the basement is not permanently occupied. |
| `OpenRadius` | 9 | studs | The doorway plus a step; doors open as you arrive, not from across the room. |
| `OpenHeight` | 8 | studs | The storeys are 19 studs apart; a door never opens for someone on the other floor. |
| `CloseDelay` | 1.5 | s | Doors close behind you fast enough to break Joe's line of sight. |
| `ArmedPerRound` | 4 | doors | Of 13 alarmed doors: most routes have a safe option, but not every route. |

---

## Props

`PropsConfig` (PropPhysicsService) for `JoePushable` furniture.

| Lever | Value | Unit | Rationale |
|---|---|---|---|
| `Density` / `MaxMass` | 0.3 / 12 | — / mass | Light enough for Joe's humanoid to shove, heavy enough not to fly. |
| `BumpNoiseSpeed` | 20 | studs/s | Measured at the root: walking (16) into a chair is quiet; sprinting (24) into it is heard. |
| `ImpactNoiseSpeed` | 14 | studs/s | A chair tipping over lands loud. |
| `BlameSeconds` / `NoiseCooldown` | 3 / 1.5 | s | A landing is blamed on whoever touched it last; one noise per prop at a time. |
| `JoePushRadius` / `JoeMinSpeed` | 3.5 / 4 | studs / studs/s | Joe shoves what is in front of him while he walks. His shoves are silent. |
| `JoePushSpeed` / `JoePushLift` | 10 / 3 | studs/s | Enough to clear his path and tip a chair. |
| `DoorBlockSeconds` | 4 | s | A prop resting in a doorway is nudged out, and sent home after twice this. |
| `FallLimit` | 12 | studs | A prop this far below its start fell through the floor and goes home. |

---

## Joe notices changes

`JoeConfig.Noticing` (JoeAI/Perception/Changes). Only changes inside his view cone with line of sight.

| Lever | Value | Unit | Rationale |
|---|---|---|---|
| `Cooldown` / `ObjectCooldown` | 25 / 60 | s | A reaction every so often, never fixated on one door. |
| `Chance` | Door 0.8, Window 0.7, Light 0.6, Prop 0.6 | chance | An open door he knew was shut is the strongest tell. |
| `PutBackChance` | 0.35 | chance | Sometimes he walks to a moved prop and puts it back. |
| `DoorCloseChance` | 0.7 | chance | He usually shuts a door he went through to check. |
| `RoomDepth` | 8 | studs | How far past a doorway he looks into the room. |
| `MoveStuds` / `TiltDegrees` | 3 / 35 | studs / degrees | What counts as a prop out of place. |
| `SelfMoveSeconds` | 3 | s | A prop Joe shoved within this window is not treated as a change he noticed. |

`JoeConfig.Hiding.RevealRadius` 6 studs: a hunting Joe opens a spot he saw someone enter once he is
this close, wider than his 3.5-stud catch range because he cannot reach into a closed locker.

`JoeConfig.Hiding` client feel: `CameraBlendSeconds` 0.35, look cone `LookYawDegrees` 80 and
`LookPitchDegrees` 40, `PeekLeanStuds` 1.75 over `PeekBlendSeconds` 0.2. `HiddenFieldOfView` 85 widens the
lens so the door gap shows more of the room; `BreathStuds` 0.04 over `BreathSeconds` 4 keeps the view moving.

`JoeConfig.Hiding` getting in and out: the camera curves through a point `DoorwayStuds` 2 in front
of the spot on the way in. On the way out it leans `ExitLeanStuds` 1.6 toward the doors while they
open, then glides past the head to the follow camera over `ExitBlendSeconds` 0.75, dipping
`ExitDipStuds` 0.3 like a step down.

`JoeConfig.Hiding` spot doors: an empty spot stands open at `DoorOpenDegrees` 100. On enter they swing
there in `DoorOpenSeconds` 0.3, then pull to `DoorAjarDegrees` 40 in `DoorCloseSeconds` 0.45, a gap to
see out of; on leave they swing back to 100. Peeking pushes them to `DoorPeekDegrees` 70 in `DoorPeekSeconds`
0.2. Leaving by choice waits `DoorOpenSeconds` for the doors before the player steps out.

`JoeConfig.Hiding` darkness while hidden: the HUD is put away, a colour correction fades in over
`DarkFadeSeconds` 0.4 (`DarkBrightness` -0.06, `DarkContrast` 0.1, `DarkSaturation` -0.3, a cold
`DarkTint`), and a black vignette covers `VignetteDepth` 0.22 of each edge, darkest at
`VignetteTransparency` 0.2. Kept light enough that the room stays readable through the gap.

---

## Joe learns

`JoeConfig.Learning`. Owned by `JoeLearningService`. Only in stages with `joeLearns`.

| Lever | Value | Unit | Rationale |
|---|---|---|---|
| `MaxChangesPerRound` | 3 | changes | Enough to be noticed every match, never enough to lock the house. |
| `DelaySeconds` | 4 | s | The change appears after the caught player is back in the yard, not in front of them. |
| `MinUses` | 2 | uses | A door used once is not a habit. |
| `BoardChance` | 0.5 | chance | Board the favourite ladder or trap the favourite door, when both exist. |
| `Trap.HoldSeconds` | 2.5 | s | Long enough for Joe to close in if he is near; short enough not to be a death sentence. |
| `Trap.DisarmHoldSeconds` | 2 | s | One Cutters charge. |
| `Trap.Radius` | 2.5 | studs | The trap's own footprint; walking around it is always possible. |

---

## Tutorial

`TutorialSteps`. Owned by `TutorialService`.

| Lever | Value | Unit | Rationale |
|---|---|---|---|
| `GameConfig.TutorialEnabled` | false | bool | Off until the practice house looks good; nobody is sent there and Replay does nothing. |
| `IdleArrowSeconds` | 20 | s | Long enough to explore, short enough that nobody stays lost. |
| `Reward` | 100 | currency | First finish only; a skip or a replay pays nothing. |
| `Joe.WalkSpeed` | 11 | studs/s | Slower than a walking player, so hiding in time is always possible. |
| `Joe.SearchSeconds` | 4 | s | He looks around the laser, then goes back to the TV. |
| `Joe.DistractedSeconds` | 7 | s | A thrown Noise Maker buys enough time to take the key. |
| `Joe.CatchRadius` / `SpotRadius` | 5 / 30 | studs | He grabs a player he touches, and spots one standing in the open when he reaches the laser. |
| `Joe.SightRadius` | 30 | studs | Sneak step: he watches the whole room around his chair, through clear line of sight only. |
| `Joe.SuspicionGain` | 0.6 | /s | Walking up to the key and taking it fills the eye (a catch); x2 right beside him. |
| `Joe.SuspicionDecay` | 0.35 | /s | Out of sight the eye empties in about 3 s. |
| `Joe.StanceMul` | 1.5 / 1 / 0.6 / 0.1 | x | Sprinting / walking / still / crouched. Crouched is far below the real game's 0.45 so the lesson is unmistakable. |
| `ExitHoldSeconds` | 3 | s | Shorter than a real escape (5): the lesson, not the tension. |
| `DoneSeconds` | 6 | s | Long enough to read the Game Info hint before the lobby. |

---

## Hotbar and throwing

`Shared/Config/HotbarConfig.luau`. Read by `HotbarController`; the `Throw` distances also by `CraftedItemService`.

| Lever | Value | Unit | Rationale |
|---|---|---|---|
| `SwitchCooldown` | 0.12 | s | Fast enough that 1-2-1 key mashing feels instant, slow enough that the `HoldItem` packet keeps up. |
| `NameShowSeconds` | 1.4 | s | The item name above the hotbar is read once on a switch, then gets out of the way. |
| `LongPressDropSeconds` | 0.6 | s | Touch drop: long enough that a normal tap never drops by accident. |
| `Throw.ChargeSeconds` | 1.2 | s | Hold time to full power. Short enough to throw under pressure, long enough to pick a distance. |
| `Throw.MinDistance` | 8 | studs | A tap lobs the Noise Maker just past the next doorway. |
| `Throw.MaxDistance` | 30 | studs | Full charge equals the old fixed throw, so the tutorial and Joe's tuning hold at full power. |

---

## Holding

`Shared/Config/HoldingConfig.luau`. Read by `Shared/Util/ItemGrip`, `JoeRuntime` (first-person view and
throw swing) and `HeldItemService`. Studs are camera space in first person.

| Lever | Value | Unit | Rationale |
|---|---|---|---|
| `ThirdPerson.MaxLongStuds` / `MaxCompactStuds` | 2.2 / 1.2 | studs | Longest side of a held item on the body. About a forearm for tools, a head's width for food; the old 3 / 1.6 dwarfed the hand. |
| `FirstPerson.MaxLongStuds` / `MaxCompactStuds` | 2 / 1.1 | studs | At ~3.2 studs from the eye this fills about a quarter of the screen height: readable, never a wall. |
| `FirstPerson.ItemTilt` | (-12, 0, -18) | degrees | Turns flat items (keys, cards) toward the eye so their face reads, not their edge. |
| `FirstPerson.Hand` / `Reach` / `RollDegrees` | (1.35, -1.3, -3.2) / (0.28, -0.32, 0.9) / -30 | studs / dir / degrees | Hand right of centre and low, arm angled in from the shoulder: the Hello Neighbor framing. |
| `FirstPerson.NearClearance` | 0.6 | studs | Nothing held comes nearer the camera than this; long props are pushed forward instead of clipping. |
| `FirstPerson.SwayGain` / `SwayMaxDegrees` / `SwaySmoothing` / `SwayShift` | 0.02 / 6 / 10 / 1.5 | s / degrees / 1/s / studs per rad | The item lags camera turns and catches up within ~0.2 s; capped so a flick never throws it off screen. |
| `FirstPerson.BobXStuds` / `BobYStuds` / `BobSpeed` / `BobReferenceSpeed` | 0.08 / 0.05 / 4 / 16 | studs / studs / rad/s / studs/s | Bob amplitude and rate follow move speed; walking speed is the reference. |
| `FirstPerson.SprintBobScale` / `SprintDrop` / `SprintPitch` | 1.5 / 0.35 / -12 | × / studs / degrees | Sprinting bobs harder and carries the item lower, so a sprint reads in the hands. |
| `FirstPerson.CrouchDrop` / `CrouchPitch` | 0.2 / -4 | studs / degrees | A small sink, so crouching reads without hiding the item. |
| `FirstPerson.BreathStuds` / `BreathSpeed` | 0.03 / 1.6 | studs / rad/s | Idle life when standing still. |
| `FirstPerson.LowerSeconds` / `RaiseSeconds` / `LowerDrop` / `LowerPitch` | 0.12 / 0.22 / 1.2 / -40 | s / s / studs / degrees | Switching dips the hand out of view and back: quick down, slower up, under the hotbar's 0.12 s switch cooldown + ping. |
| `FirstPerson.ReducedMotionScale` | 0.25 | × | Sway, bob and breath with the OS reduced-motion setting on. |
| `Throw.WindupOffset` / `WindupRotation` | (0.45, 0.4, 0.3) / (40, -18, -8) | studs / degrees | Full-charge pull-back; a partial charge pulls back proportionally (20% shows at once). |
| `Throw.ReleaseOffset` / `ReleaseRotation` / `ReleaseSeconds` / `RecoverSeconds` | (-0.6, 0.15, -0.6) / (-6, 34, 10) / 0.12 / 0.35 | studs / degrees / s / s | A fast flick across the body, then a slower settle back to rest. |
| `Throw.PropChargeSeconds` | 0.9 | s | Holding to full power with a carried prop. Slightly faster than the hotbar's 1.2: props are the improvised option. |
| `Throw.PropMinChargeShare` | 0.35 | × | A tap still throws a prop a third of its max distance; the server clamps to `ThrowPhysics.GetMaxDistance` either way. |
| `Grips.<itemId>` | Keys 0.75, Medkit 0.7 forward 0.4, Ladder 0.8 | × / studs | Per-item fixes on top of the automatic grip. |

---

## Found items

`CraftingConfig.ItemSpawning`. Owned by `ItemSpawnService`.

| Lever | Value | Unit | Rationale |
|---|---|---|---|
| `Count` | 4 | items/round | A find, not a supply: each round offers a couple of shortcuts, never a full kit. |
| `Lockpick` weight | 4 | weight | The most useful find: a quiet alternative to the Crowbar for one locked door. |
| `NoiseMaker` weight | 3 | weight | Rewards exploring with a distraction. |
| `SmokeCan`, `Medkit` weight | 2 | weight | Situational. |
| `Tracker` weight | 1 | weight | Strong information; rare. |
| Excluded | Crowbar, FuseCoupler, Cutters, Ladder | — | The progression tools gate the keys and must be crafted. |
| Placement | open floors only | — | `StageService:OpenParts`: a stage never spawns a tool where its players cannot go. |

