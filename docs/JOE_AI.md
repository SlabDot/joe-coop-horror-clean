# Joe AI

Technical specification for the antagonist. Source of truth for intent is the design brief; this file
is the implementation contract that serves it. Every number named here has a row in [BALANCE.md](BALANCE.md)
and a constant in `src/ReplicatedStorage/Shared/Config/JoeConfig.luau`.

Related: [WORLD.md](WORLD.md) for instance names, [ANIMATIONS.md](ANIMATIONS.md) for clip ids,
[AUDIO.md](AUDIO.md) for sound names.

## 1. Design goals

> Joe should feel **unpredictable but understandable**. Players should gradually learn how he behaves and use
> that knowledge to outsmart him, but they should never be able to completely predict his exact movement.

The whole system is judged against that sentence. Concretely:

- **Understandable.** Every behaviour has a visible cause. Joe turns because he heard the vase break. He walks
  to the kitchen because he walks to rooms he has not been in lately. A player who watches for thirty seconds
  can name the rule, even if they cannot name the next room.
- **Unpredictable.** The *rule* is legible; the *outcome* is sampled. Joe's next room is drawn from a weighted
  distribution, not a queue. Two rounds in the same house never replay the same path.
- **Present.** He opens doors, sits in chairs, closes a door a player left open, drives his car. He is a
  resident, not a patrol node.

Anti-goals, stated so they can be caught in review:

| Anti-goal | Why it is banned | What enforces the ban |
|---|---|---|
| A fixed patrol loop | Memorised in one round; kills tension permanently | `Routine.luau` samples from weights; a room's weight collapses right after a visit ([§8](#8-routine-and-the-activity-scheduler)) |
| Omniscience | Joe knowing a hidden player's position is unfair and unreadable | Chase targets a *stale, jittered* last-known position, never the live character ([§6](#6-chase)) |
| An unwinnable chase | A Joe who is also better at corners has no counterplay | `Chase.speed` (25) edges player sprint (24), but `JoeTurnRate` (320 deg/s) is below a player's, so every corner gives ground back ([BALANCE.md](BALANCE.md)) |
| Binary detection | "Seen / not seen" gives no time to react and no tell | A 0–1 suspicion meter with an audible/visual ramp ([§4](#4-perception)) |
| Permanent disabling | Six stuns in a row makes the house safe | Per-point, per-player, global cooldowns and a round budget ([§10](#10-sabotage-and-stun)) |
| Random noise dressed as AI | Coin-flip behaviour is unpredictable *and* unreadable | Weights are stable and cause-linked; only the draw is random |

## 2. Server authority and what replicates

Joe runs **entirely on the server**. `JoeService` owns his `Model`, his `Humanoid`, the tick loop, the
suspicion table, the stimulus queue and the routine plan. No client computes any part of a decision. The client
receives only what it needs to *present* the outcome.

The one honest caveat: Joe's `Model` lives in `Workspace`, so his **position and animation replicate by
engine default whenever he is streamed in**. That is correct and intended — you are meant to be able to see
him. The secrets are not where he is; the secrets are what he knows and what he is about to do.

| Fact | Replicated? | Transport |
|---|---|---|
| Joe's CFrame, animation, held prop | Yes (engine) | Model replication + `AnimationController` |
| Joe's coarse state (`Idle`/`Routine`/`Alerted`/`Chase`/`Gone`) | Yes, to every client | `JoeHint` broadcast |
| **The receiving player's own** suspicion value (0–1) | Yes, to that player only | `JoeHint:FireClient` |
| Another player's suspicion value | **Never** | — |
| Joe's chase target identity | **Never** | — |
| Joe's last-known-position marker | **Never** | — |
| Joe's routine plan / next room | **Never** | — |
| Joe's search candidate list | **Never** | — |
| That a trip is *pending* | **Never** | — |
| That a trip has *started* | Yes, at the moment the car engine fires | `JoeHint` state `Gone` |
| Stimulus world position + kind, for the local audio cue | Yes, broadcast | `NoiseEmitted` |
| Stun applied, kind and duration | Yes, broadcast | `JoeHint` |

The coarse state deliberately collapses `Suspicious`, `Investigate` and `Search` into one client-facing value,
`Alerted`. A client that could tell "searching" from "investigating" could tell whether Joe had lost them or
had never seen them, which is exactly the read the design wants to deny.

`JoeHint` is sent per player with `:FireClient` (each payload carries that player's private suspicion),
**not** broadcast with `:Fire`. Rate-limited to `Joe.HintRate` (5 Hz) and skipped entirely for players farther
than `Joe.HintRange` (140 studs) from Joe, who have nothing to present.

## 3. The state machine

```lua
export type JoeState =
	"Idle"
	| "Routine"
	| "Suspicious"
	| "Investigate"
	| "Chase"
	| "Search"
	| "Stunned"
	| "Travel"
```

```mermaid
stateDiagram-v2
	[*] --> Idle
	Idle --> Routine: round active, dwell elapsed
	Routine --> Idle: no reachable activity
	Routine --> Suspicious: any suspicion >= SuspiciousThreshold
	Idle --> Suspicious: any suspicion >= SuspiciousThreshold
	Routine --> Investigate: stimulus score >= InterruptIdle
	Idle --> Investigate: stimulus score >= InterruptIdle
	Suspicious --> Chase: suspicion >= ChaseThreshold
	Suspicious --> Routine: suspicion < SuspiciousThreshold for ReleaseSeconds
	Suspicious --> Investigate: stimulus score >= InterruptAlert
	Investigate --> Chase: suspicion >= ChaseThreshold
	Investigate --> Suspicious: suspicion >= SuspiciousThreshold
	Investigate --> Routine: anchor reached, LookAround elapsed
	Chase --> Search: line of sight lost for LostSightGrace
	Chase --> Routine: player caught, CatchRecover elapsed
	Search --> Chase: suspicion >= ChaseThreshold
	Search --> Routine: GiveUpSeconds elapsed
	Search --> Investigate: stimulus score >= InterruptSearch
	Routine --> Travel: trip roll succeeds
	Idle --> Travel: trip roll succeeds
	Travel --> Routine: returned, exited car
	Chase --> Stunned: sabotage accepted
	Search --> Stunned: sabotage accepted
	Investigate --> Stunned: sabotage accepted
	Routine --> Stunned: sabotage accepted
	Suspicious --> Stunned: sabotage accepted
	Stunned --> Chase: recovered, attacker known and suspicion >= ChaseThreshold
	Stunned --> Search: recovered, attacker known, no sight
	Stunned --> Routine: recovered, no attacker known
```

Transitions are evaluated once per brain tick, in priority order:
`Stunned > Travel > Chase > Search > Suspicious > Investigate > Routine > Idle`. A higher-priority state's
entry condition wins over a lower one in the same tick, which is what makes `Chase` uninterruptible by a
stimulus.

### Idle

- **Entry.** Boot; `RoundStarted` before players are placed; `Routine` could not resolve a reachable activity.
- **Tick.** Stand at the current position. Play `Joe/Idle`. Look at a random point in a ±40° arc every
  `Idle.GlanceSeconds` (3.5 s). Accumulate perception normally.
- **Exit.** `Idle.MaxSeconds` (8 s) elapsed → `Routine`. Suspicion, stimulus and trip transitions as in the
  diagram.
- **Hooks.** Anim `Joe/Idle`, `Joe/Glance`. No audio.

### Routine

- **Entry.** From `Idle` after dwell; from `Investigate`/`Search` on completion; from `Travel` on return;
  from `Stunned` when no attacker is known.
- **Tick.** If no activity is held, ask `Routine.luau` for one and hand its destination to `Locomotion`. While
  walking, run perception. On arrival, run the activity (dwell + animation + any `Interaction` calls), then
  clear it. Each tick, roll `Routine.InterruptChance` (0.15 per dwell, checked once per second scaled) to
  abandon the activity early and pick another — this is the GDD's "occasionally stopping what he is doing".
- **Exit.** Suspicion, stimulus, trip, sabotage. Never exits on its own.
- **Hooks.** Anim: `Joe/Walk` in transit, then the activity's clip (`Joe/Sit`, `Joe/OpenCupboard`,
  `Joe/LookOutWindow`). Audio: `JoeFootstep` on humming loop `JoeHum` at `Routine.HumVolume`. The hum is the
  player's primary long-range tell that Joe is calm.

### Suspicious

- **Entry.** Any player's suspicion crosses `Perception.SuspiciousThreshold` (0.35).
- **Tick.** Stop moving. Turn to face the highest-suspicion player's *perceived* position (see
  [§6](#6-chase) — the perceived position, not the true one). Continue accumulating at the normal rate; the
  stop means the cone is stable, so a player who keeps moving in view is caught fast and a player who freezes
  behind cover is not.
- **Exit.** Suspicion ≥ `Perception.ChaseThreshold` (1.0) → `Chase`. Suspicion below the suspicious threshold
  continuously for `Perception.ReleaseSeconds` (2.5 s) → `Routine`. Stimulus with score ≥
  `Stimulus.InterruptAlert` (0.30) → `Investigate`. `Suspicious.MaxSeconds` (10 s) without resolution →
  `Investigate` anchored on the perceived position, so he never stares forever.
- **Hooks.** Anim `Joe/Alert`. Audio `JoeSpot` one-shot on entry (this is the fair-warning cue; it must be
  audible to the suspected player at any range, and to others only within `Stimulus.VoiceRange`, 45 studs).
  Hum stops.

### Investigate

Joe walking to a *noise*, not a *player*. Distinct from `Search`, which is Joe walking to a player he lost.

- **Entry.** A stimulus outranks the current activity ([§5](#5-stimuli-and-the-noise-queue)).
- **Tick.** Path to the stimulus position. On arrival, `Investigate.LookAroundSeconds` (4 s) of a slow scan:
  three `Joe/Scan` turns at ±60°, each holding for `Investigate.ScanHold` (1.2 s) so the cone actually rests
  and perception has a chance to fire. If the stimulus source is an interactable (an open door, a moved prop),
  call `Interaction` to reset it — closing a door a player left open is the single best "he was here" tell.
- **Exit.** Suspicion thresholds. Scan complete → `Routine`. A strictly better stimulus (score ≥ current × 1.25
  and ≥ `Stimulus.InterruptAlert`) re-anchors without leaving the state.
- **Hooks.** Anim `Joe/WalkAlert` (faster, head sweeping), `Joe/Scan`, `Joe/CloseDoor`. Audio `JoeMutter`.

### Chase

- **Entry.** Any player's suspicion reaches `Perception.ChaseThreshold`.
- **Tick.** See [§6](#6-chase) in full. Repath on cadence to the perceived target position, run the grab check
  every tick, run the stuck detector.
- **Exit.** Grab succeeds → `PlayerCaught`, hold `Chase.CatchRecoverSeconds` (4 s) playing the catch
  animation, then `Search` anchored on the catch site for `Chase.PostCatchSearch` (10 s), then `Routine`.
  Line of sight lost and not regained for `Chase.LostSightGrace` (2.5 s) → `Search`. Target escaped the house
  (`PlayerEscaped`) or disconnected → `Search` on their last known position. Sabotage → `Stunned`.
- **Hooks.** Anim `Joe/Run`, `Joe/Grab`. Audio: `JoeChaseLoop` stinger on entry, the chase music layer for
  every player within `Chase.MusicRange` (100 studs), `JoeGrab` on catch. The chase layer is the loudest
  signal in the game and must not be suppressed by distance for the target themself.

### Search

- **Entry.** `Chase` lost the target; `Stunned` recovered with a known attacker but no sight; post-catch.
- **Tick.** See [§7](#7-search). Walk the candidate ring, scan at each point, cross it off.
- **Exit.** Suspicion ≥ chase threshold → `Chase`. `Search.GiveUpSeconds` (35 s) elapsed → `Routine`, carrying
  `Search.ResidualSuspicion` (0.4) forward on that player so the next slip is punished faster. Stimulus with
  score ≥ `Stimulus.InterruptSearch` (0.35) → `Investigate`.
- **Hooks.** Anim `Joe/WalkAlert`, `Joe/Scan`, `Joe/OpenHidingSpot` at hiding-spot candidates. Audio
  `JoeSearchMutter` on a `Search.MutterInterval` (7 s) loop — the player crouched in a wardrobe hears him
  getting closer and farther, which is the whole point of the state.

### Stunned

- **Entry.** `JoeSabotageService` accepted an interaction ([§10](#10-sabotage-and-stun)).
- **Tick.** `Humanoid.WalkSpeed = 0`, locomotion path cancelled, perception **suspended** (suspicion neither
  rises nor decays — a stun is not a free reset of the meter). Countdown the effective duration.
- **Exit.** Duration elapsed → grant `Stun.IFrameSeconds` (1.5 s) of immunity, then route by the diagram.
- **Hooks.** Anim by kind: `Joe/Knockdown` + `Joe/GetUp`, `Joe/Stagger`, `Joe/Dazed`. Audio `JoeStun`,
  `JoeAngry` on recovery. Ragdoll via `ReplicatedStorage.Packages.RagdollModule` for `Knockdown` only.

### Travel

The Power Plant trip. Has its own sub-state machine, owned by `JoeTripService` ([§9](#9-environment-interaction)).

- **Entry.** The trip roll succeeds in `Routine` or `Idle` only.
- **Tick.** Delegated to `JoeTripService`. `JoeAI` stops ticking perception the moment the car doors close.
- **Exit.** Sequence completes → `Routine`. A trip is never interrupted; sabotage during the walk-to-car leg
  aborts it back to `Routine` and starts the trip cooldown anyway, so sabotaging a departing Joe costs you
  the free window.
- **Hooks.** Anim `Joe/EnterCar`, `Joe/ExitCar`. Audio `CarStart`, `CarDriveAway`, `CarReturn`. `CarReturn`
  must be audible house-wide — the players' warning that the window is closing is non-negotiable.

## 4. Perception

Detection is a **meter, not a flag**. Each player has an independent 0–1 sight confidence in Joe's mind
(`Perception/Sight.luau`, `SightRecord.confidence`). The server sends each player their own value in
`SuspicionUpdate`; `JoeAwarenessController` only draws it.

### Tick rate

Perception scans every `VisionScanInterval` (0.05 s, JoeAI `Config`) on Joe's `Heartbeat`. The scan delta is
the real elapsed time (capped at two intervals), so a hitching server does not slow detection.

### Accumulation

Per scan, per eligible player:

```
fraction = visible sample points / sample points       -- HRP, Head, torso
signal   = fraction * distanceMultiplier * classSignal * exposure
confidence += scanDelta / profile.SightConfirmationDuration * signal
```

`SightConfirmationDuration` is per difficulty (0.8 / 0.55 / 0.35 s). `classSignal` is the class perk hook
(`TargetModifiers.Signal`); `exposure` is stance × light (`TargetModifiers.Exposure`, set by `JoeService`).
Both are clamped to 0.2–2, so nothing makes a player invisible. Neither applies to the player Joe is
already locked onto.

**(a) View cone.** `VisionCone.InCone` from Joe's eye (root + 2 studs) against the target's root. The cone is
`2 * acos(profile.VisionDotThreshold)`: 140° / 150° / 160° by difficulty. Range is `profile.VisionRange`
× the class range perk.

**(b) Distance.** `distanceMultiplier` runs linearly from `VisionDistanceMultiplierNear` (1.25) at Joe's feet
to `VisionDistanceMultiplierFar` (0.65) at `VisionRange` (`VisionCone.DistanceFactor`). Inside
`VisionImmediateRange` (12 studs) any visible point confirms instantly.

**(c) Line of sight.** `WorldRoot:Raycast` from the eye to each sample point. Fully transparent parts are
pierced (up to `VisionPierceLimit`); `pathfind_barrier` parts and other players' characters block.

**(d) Stance.** `SprintService:StanceOf(player)`, server-side, from the crouch toggle, the sprint intent and
the root's real flat speed.

| Stance | Factor (`JoeConfig.Perception`) | Notes |
|---|---|---|
| `Sprinting` | `SprintFactor` 1.5 | Motion is what the eye catches |
| `Walking` | 1.0 | Baseline |
| `Still` | `StillFactor` 0.6 | Below `StillSpeed` (1.5 studs/s). Freezing helps but is not invisibility |
| `Crouched` | `CrouchFactor` 0.45 | Crouch toggle (LeftControl / L3 / touch button), `PlayerCrouchSpeed` 7 |

Hidden players are not scanned at all unless Joe saw them climb in (`HidingService:IsConcealed`).

**(e) Light.** `lightFactor = DarkFactor + (1 - DarkFactor) * level`, `DarkFactor` = 0.3. `level` is the
`LightLevel` attribute (0–1) on the room part the player stands in (default `DefaultLight` = 1). Inside the
`Radius` of a `Lit` `JoeLight` it is 1; when the only `JoeLight`s in reach are off it drops to
`UnlitLevel` = 0.25. Stance and light are cached per player for 0.25 s.

### Decay

When no sample point is visible, confidence holds for `JoeConfig.Suspicion.DecayGraceSeconds` (1.5 s) after
the last sighting, then falls at `VisionConfidenceDecay` (1.75) × the rise rate.

### Thresholds

| Constant | Value | Meaning |
|---|---|---|
| `JoeConfig.Suspicion.SuspiciousAt` | 0.5 | Joe goes to check where he glimpsed the player (a visual cue). The meter marks it and the direction arrow appears. |
| confidence 1 | 1.0 | Confirmed: `shocked`, then `chasing`. |

### Raycast budget

Cone and distance tests are pure vector math and run for **every** player every tick at no meaningful cost.
Only players who pass both become ray candidates.

Rays are then issued round-robin from a fixed budget: `Perception.RayBudgetPerTick` = **4 rays per tick**
(= 2 players' worth, since each player costs a pair), i.e. **40 rays/second, flat, regardless of player
count**. `PerceptionRecord.nextRayTick` holds each candidate's slot; the scheduler sorts candidates by
`nextRayTick` ascending, serves the budget, and pushes the served entries to the back.

With 4 players all in the cone, each is rayed at 5 Hz. `Perception.RayStaleSeconds` = 0.35 caps how long a
stale `hasLineOfSight = true` may keep accumulating before the record is forced to re-ray or stop; a candidate
who has not been rayed within that window is treated as `hasLineOfSight = false` until re-served. The
chase target is always promoted to the front of the round-robin, so the player being hunted is rayed every
tick regardless of how many others are in view.

## 5. Stimuli and the noise queue

Every system that makes a disturbance fires `GameEvents.NoiseEmitted(player, kind, position, loudness)`;
`JoeService` is the only listener that feeds Joe. The kinds and their numbers are `JoeConfig.Hearing`:

| Kind | `loudness` | `radius` (studs) | Raised by |
|---|---|---|---|
| `Scripted` | 1.00 | 250 | Objectives, the fuse box, a triggered alarm |
| `Break` | 1.00 | 80 | Glass, a smashed container |
| `Throw` | 0.55 | 60 | A thrown crafted item, on impact |
| `Drop` | 0.20 | 25 | A dropped material stack, a searched container |
| `Sprint` | 0.18 | 40 | A sprinted step (`SprintService`) — crouching is silent |
| `Door` | 0.15 | 30 | Any door state change not caused by Joe; a slam scales this up |
| `Craft` | 0.12 | 20 | A completed craft, scaled by the recipe's craft time |
| `Footstep` | 0.06 | 18 | A walked step (`SprintService`); only heard close to Joe |

### Hearing and scoring

`JoeService` turns each `GameEvents.NoiseEmitted` into a strength with `StimulusKit.Strength(kind, loudness)`
(the kind's radius over `HearingReferenceRange`, scaled down when the caller passes a quieter loudness),
times the class `NoiseMul` perk, and hands it to `Awareness.ReportNoise` with the kind. Joe's reach for it is
`profile.HearingRange × strength`. Noises reported without a kind score with `Stimulus.UnknownLoudness` (0.5).

```
recency = clamp(1 - age / Stimulus.TtlSeconds, 0, 1)
score   = loudness * StimulusKit.Falloff(distance(joe, position), reach) * recency   -- global: loudness * recency
Falloff = (1 - d / reach) ^ 1.5
```

A noise is queued when `score >= Stimulus.HearingFloor` (0.02). Entries live `TtlSeconds` (8 s); the queue
holds `QueueSize` (16) and evicts the weakest. Joe only ever weighs the single best entry. The floor is far
below the design's original 0.12 because with that floor a door or a craft could never be heard past a
few studs; the per-kind loudness still decides which noise wins.

Walking and sprinting players raise `Footstep` / `Sprint` noises every `Stimulus.StepSeconds` (0.5 s) from
`SprintService`. Crouching and standing still are silent.

### Outranking the current activity

| Current state | A heard noise wins when |
|---|---|
| `idle`, `roaming`, `activity` | `score >= Stimulus.InterruptIdle` (0.03) |
| `investigating` | `score >= Stimulus.InterruptAlert` (0.10) **and** `score >= current × OutrankFactor` (1.25); a visual cue counts as 1 |
| `chasing` | Easy always and Medium when out of sight drop to a noise with `score >= InterruptAlert`; Hard never. The chased player's own noise never counts. |
| `checkingSpot` | Never; the spot check is owned by `HidingService`. |
| `stunned`, `carEvent`, `dormant` | Never. Stun clears the queue on entry; noises heard during it are evaluated on exit. |

### Anti-spam cooldowns

Three independent gates, all required:

| Constant | Value | Effect |
|---|---|---|
| `Stimulus.ReactCooldown` | 4 s | Minimum wall-clock time between two accepted investigate re-anchors |
| `Stimulus.SourceCooldown` | 10 s | Per source: the kind plus the position snapped to `SourceGrid` (4 studs). The same door slammed twice raises once. |
| `Stimulus.PlayerCooldown` | 2.5 s | Per causing player, per kind. Stops a held-down interact key and a footstep loop. |
| `Stimulus.MinTravelBeforeSwitch` | 6 studs | Joe must have covered this much of the current investigate path, or `MinSecondsBeforeSwitch` (1.5 s) must have passed, before any re-anchor |

Without `MinTravelBeforeSwitch`, two alternating noise sources on either side of him produce a Joe who
pivots on the spot forever. It is the specific bug this clause exists to prevent.

## 6. Chase

### Pathfinding

One `Path` object per Joe instance, created once, reused. Created with:

```lua
local path = PathfindingService:CreatePath({
	AgentRadius = JoeConfig.Agent.Radius,          -- 2.5
	AgentHeight = JoeConfig.Agent.Height,          -- 6
	AgentCanJump = true,
	AgentCanClimb = false,
	AgentMaxSlope = 60,
	WaypointSpacing = JoeConfig.Agent.WaypointSpacing, -- 4
	Costs = JoeConfig.Agent.Costs,
})
```

`Agent.Costs` is the door cost table, keyed by `PathfindingModifier` label:

| Label | Cost | Meaning |
|---|---|---|
| `Door` | 1 | Free. Joe opens doors; the `Interaction` module fires when he crosses the threshold. |
| `LockedDoor` | `math.huge` | Impassable. A door the *players* unlocked drops its modifier to `Door`. |
| `Window` | 6 | He will use one, but only if the alternative is much longer |
| `Clutter` | 3 | Knocked-over furniture. Prefers around, will push through. |
| `Stairs` | 1.2 | Slight preference for level routes, enough to look natural |

`AgentCanClimb = false` is deliberate: TrussParts in the house are a player-only escape route.

### Repath cadence

`Chase.RepathSeconds` = **0.55 s** baseline. An early repath is forced by any of:

- The target's perceived position has moved more than `Chase.RepathMoveThreshold` (6 studs) from the current
  path's goal.
- `path.Blocked` fired for a waypoint index at or ahead of the current one.
- `path:ComputeAsync` returned `Enum.PathStatus.NoPath` (retry immediately once, then fall back, below).
- The last waypoint was consumed and the goal was not reached.

`ComputeAsync` is wrapped in `pcall` and runs on the tick thread; a failure increments a counter and, at
`Chase.PathFailLimit` (3) consecutive failures, Joe drops to direct steering toward the perceived position for
`Chase.DirectSteerSeconds` (1.5 s) before retrying. Direct steering is `Humanoid:MoveTo` with no path — it is
the "he is in the same room, stop being clever" fallback and it is also what saves a chase when the house
geometry has a navmesh hole.

### Perceived position and deliberate imperfection

`Chase` **never** paths to `character.HumanoidRootPart.Position`. It paths to `perceivedPosition`, which is
recomputed only at each repath:

```
if hasLineOfSight then
	perceivedPosition = truePosition + lateralJitter
elseif now - lastSeenAt <= Chase.TrackMemory then
	perceivedPosition = lastSeenPosition + velocityAtLastSeen * min(now - lastSeenAt, Chase.LeadSeconds)
else
	perceivedPosition = lastKnownPosition   -- frozen; Search is imminent
end
```

- `lateralJitter` is a random offset in the target's local X/Z plane, magnitude `Chase.AimJitter` (3 studs),
  re-rolled on each repath. It is what makes him cut a corner slightly wrong.
- `Chase.TrackMemory` = 1.2 s — how long after losing sight he still extrapolates.
- `Chase.LeadSeconds` = 0.6 — he leads your last direction by a little, which reads as anticipation and is
  beatable by a hard turn. This is the single most important "understandable" behaviour in the chase: the
  counterplay is *change direction at a blind corner*, and it works.

Combined with the 0.55 s repath, a player who turns immediately after breaking line of sight buys roughly one
full repath of wrong direction. That is the escape budget.

### Speed

| State | `WalkSpeed` |
|---|---|
| `Routine`, `Idle` | 10 |
| `Suspicious` | 13 |
| `Investigate`, `Search` | 12 |
| `Chase` | **25** |
| `Travel` (walking to the car) | 12 |

Player baseline is 16 walking, 24 sprinting (sprint is stamina-limited; see [BALANCE.md](BALANCE.md)), and
`default.project.json` pins `CharacterWalkSpeed = 16`. Joe's chase speed sits one stud above a sprint, so a
straight footrace always loses; the player's outs are corners, doors, hiding spots, stamina management and a
teammate raising a louder stimulus elsewhere.

### Per-player modifiers

`Perception/TargetModifiers.SetRangeScale` and `SetSignalScale` (each `fn(player) -> number`) let the
game scale Joe's vision range on unaware scans and how fast his sight confidence builds (never on his
locked target). Results are clamped to 0.2-2, so no hook can make a player invisible. ClassPerkService
wires the Ghost and Scout perks into them.

### Noticing changes

Joe notices only changes he sees (view cone and line of sight): a door he knew was shut now open, a
window opened, a light switched, a prop moved or tipped. He investigates the room behind it or the
spot, often closes the door behind him, and sometimes puts a prop back
(`PropPhysicsService:ResetProp`). Never during a chase or a pressure plan; capped by
`JoeConfig.Noticing.Cooldown` and `ObjectCooldown`. See `JoeAI/Perception/Changes.luau`.

### Stairs and multiple floors

`WaypointSpacing = 4` with `AgentCanJump = true` handles most staircases, but two extra rules are required:

1. **Jump waypoints.** When `waypoint.Action == Enum.PathWaypointAction.Jump`, call
   `humanoid:ChangeState(Enum.HumanoidStateType.Jumping)` rather than relying on `MoveTo`.
2. **Vertical waypoint tolerance.** The arrival check is `(joePos - wp.Position).Magnitude < Agent.WaypointRadius`
   (4 studs) using the **full 3D** distance, not planar. A planar check makes Joe consider a waypoint directly
   above him on a landing already reached, and he stops climbing.

`Shared/Util/StepAssist.luau` is applied to Joe's rig as well as the player's, for kerbs and low furniture
that the navmesh flattens but the physics does not.

### Stuck detector

Sampled every `Chase.StuckSampleSeconds` (0.5 s) in any moving state:

```
if (currentPosition - lastSample).Magnitude < Chase.StuckDistance then stuckTime += dt else stuckTime = 0 end
```

`Chase.StuckDistance` = 1.5 studs per sample. Recovery escalates:

| `stuckTime` | Action |
|---|---|
| ≥ 1.0 s | Force a repath. |
| ≥ 2.0 s | Repath to a point 8 studs back along the path already walked, then to the goal. |
| ≥ 3.5 s | Teleport to the nearest `RoomGraph` node within 30 studs that has line of sight to neither Joe's current position nor any player. If none, drop to `Routine`. |

The teleport is the last resort and must never be visible: the "no player has line of sight" test is
non-negotiable. A stuck Joe that visibly blinks is worse than a stuck Joe.

### The grab

Checked every tick while in `Chase`:

```
distance <= Chase.GrabReach (5.5 studs)
and angle between joe.LookVector and (target - joe) <= Chase.GrabAngle (45 degrees)
and target is not Hidden
and now - lastGrabAt >= Chase.GrabCooldown (2 s)
```

On success: play `Joe/Grab`, freeze both characters for `Chase.GrabHoldSeconds` (1.2 s), fire
`GameEvents.PlayerCaught`, then resolve per [§11](#11-catching-a-player).

## 7. Search

Entered when `Chase` loses the target. The anchor is `lastSeenPosition`.

### Candidate generation

`Search.luau` builds an ordered list once on entry and refreshes it when the anchor moves:

1. **The anchor itself**, always first.
2. **Hiding spots** tagged `HidingSpot` within `Search.RingRadius` (22 studs) of the anchor — weight 3.0.
3. **Room exits** (door nodes of the anchor's room, from `RoomGraph`) — weight 2.0.
4. **Adjacent room centres**, one graph hop from the anchor's room — weight 1.5.
5. **Ring points**: `Search.RingPoints` (6) positions evenly spaced on a circle of `RingRadius` around the
   anchor, discarded if not on the navmesh — weight 1.0.

Candidates are sorted by `weight / (1 + distanceFromAnchor / RingRadius)`, so a hiding spot twice as far as a
ring point still wins, but a hiding spot across the house does not. The list is capped at
`Search.MaxCandidates` (8).

### Walking the list

Joe takes the top unvisited candidate, paths to it, and on arrival performs a `Search.ScanSeconds` (2.0 s)
look-around identical to `Investigate`'s. At a hiding-spot candidate he additionally plays
`Joe/OpenHidingSpot` and any player inside is force-revealed (`HidingService` ejects them, stance becomes
`Still`, suspicion set to `Perception.ChaseThreshold` — being found in the wardrobe is a caught-you moment,
not a coin flip).

The **visited set** is a `{ [Instance | string]: true }` keyed by the candidate's node id, cleared only on
state exit. He does not recheck a point within one search, which is both cheaper and much more readable than
a pure weighted re-draw.

When the list is exhausted before `GiveUpSeconds`, the anchor moves to the last visited candidate and a fresh
ring is generated from there — the search expands outward rather than ending early.

### Give-up and handoff

`Search.GiveUpSeconds` = 35 s from entry, not from the last candidate. On expiry:

- State → `Routine`.
- Every player who was the search target keeps `Search.ResidualSuspicion` (0.40) — just under the suspicious
  threshold, so the next frame of visibility trips him instantly. He is rattled, and the player can feel it.
- The room the search ended in gets a routine-weight bonus of `Routine.SearchedRoomBonus` (×2.0) that decays
  over `Routine.SearchedRoomDecay` (60 s). He keeps drifting back to where he lost you, without patrolling it.

## 8. Routine and the activity scheduler

The routine is the answer to "unpredictable but understandable". It is a weighted draw from a stable pool.

```lua
export type Activity = {
	id: string,
	baseWeight: number,
	dwellRange: { number },   -- { min, max } seconds
	anim: string,
	rooms: { string }?,       -- RoomGraph room ids this activity can occur in; nil = any
	cooldown: number,         -- seconds before this activity id can be drawn again
	interaction: string?,     -- an Interaction handler to run on arrival
}
```

| `id` | `baseWeight` | `dwellRange` | `cooldown` | Notes |
|---|---|---|---|---|
| `RoomVisit` | 10 | 4–10 | 0 | Walk in, stand, leave. The connective tissue. |
| `FurnitureUse` | 6 | 8–20 | 25 | Sit, lean, use a workbench. Longest dwell; the players' best window. |
| `ContainerCheck` | 5 | 3–7 | 20 | Opens a cupboard. Raises no stimulus (it is his house). |
| `WindowLook` | 4 | 5–12 | 30 | Faces outward — a real blind spot, learnable |
| `OutsidePatrol` | 3 | 15–35 | 90 | Leaves the house entirely. The second-best window. |
| `StandIdle` | 3 | 3–8 | 0 | Just stops. Prevents the pace from being metronomic. |
| `DoorSweep` | 2 | 2–4 | 45 | Walks a corridor closing every open door. The strongest tell. |

### Destination weighting

For each candidate room `r` reachable in `RoomGraph`:

```
weight = room.baseWeight
       * recencyPenalty(r)
       * adjacencyBonus(r)
       * searchedBonus(r)
```

- `recencyPenalty(r)` = `clamp(elapsedSinceVisit / Routine.RoomRecencySeconds, Routine.RecencyFloor, 1)`.
  `RoomRecencySeconds` = 90, `RecencyFloor` = 0.15. A room he just left is 15% as likely; it recovers to full
  over 90 seconds. This is what guarantees coverage without a queue.
- `adjacencyBonus(r)` = 1.35 if `r` is adjacent to his current room, else 1.0. Keeps movement locally coherent
  so he does not read as teleporting between wings, while still allowing a long walk.
- `searchedBonus(r)` = the decaying `Routine.SearchedRoomBonus` from §7.
- The room he is currently in is excluded outright.

The activity is then drawn from the pool filtered to activities whose `rooms` allows the chosen room and whose
`cooldown` has elapsed, weighted by `baseWeight`.

### Why this is not random noise

Randomness is in the *draw*, never in the *rule*. The three properties a player can learn and exploit:

1. **Coverage is guaranteed.** Recency decay means every room is visited on a bounded schedule. You can wait
   out a room, but not forever — planning around "he never comes here" is impossible, and so is being
   ambushed by pure chance.
2. **Locality is preserved.** The adjacency bonus means Joe's *next* room is usually near his current one.
   Watching him enter the east wing tells you the west wing is briefly safe. That is a real, reliable read.
3. **Long dwells are visible.** `FurnitureUse` and `OutsidePatrol` are the long windows, and both have loud,
   distinctive animations and audio. The player's skill is recognising the window has opened, not guessing.

`Routine.InterruptChance` = 0.15, rolled once per second of dwell, abandons the activity early. It costs the
player the certainty that a sit-down means a fixed number of seconds, which is precisely the GDD's
"occasionally stopping what he is doing and choosing another activity".

## 9. Environment interaction

`Modules/JoeAI/Interaction.luau` owns every case where Joe touches the world.

### Doors

Doors are models tagged `JoeDoor` with a `DoorState` string attribute (`"Open"`, `"Closed"`, `"Locked"`) and a
`PathfindingModifier` whose label follows that attribute.

- **Crossing.** When Joe's next waypoint is within `Interaction.DoorReach` (6 studs) of a closed door on his
  path, he plays `Joe/OpenDoor`, sets `DoorState = "Open"`, and continues. He does not stop.
- **Closing behind himself.** After passing through, if the door's `AutoClose` attribute is true, he closes it
  after `Interaction.DoorCloseDelay` (1.5 s). Raises **no** stimulus — Joe's own noise never feeds his own
  perception.
- **The tell.** In `Routine` and `DoorSweep`, an open door whose `OpenedBy` attribute names a player (set by
  `InteractController`'s door intent) is closed **and** raises `Suspicious`-adjacent behaviour: Joe plays
  `Joe/CloseDoorSuspicious`, faces through the doorway for `Interaction.DoorTellSeconds` (2 s), and every
  player's `OpenedBy` record on that door is cleared. It is not a stimulus and does not change state; it is a
  free, legible signal to a watching player that Joe knows the house is wrong.
- **Locked doors.** `DoorState = "Locked"` makes the modifier `LockedDoor` (`math.huge`). Joe never unlocks a
  door players locked; he re-routes. A door *players* unlocked stays unlocked for the round.

### Furniture and props

A `JoeActivityNode` part tagged `JoeActivity`, whose `Activity` string attribute names the activity it
satisfies and whose CFrame is the stand position and facing (see [WORLD.md](WORLD.md)). `FurnitureUse` and
`ContainerCheck` resolve their destination from these, never from a hard-coded path. A node in use is marked
with a `JoeUser` object value so two activities cannot claim it.

### The car

A model at `Workspace.Property.Driveway.Car`, tagged `JoeCar`, with `PrimaryPart = DriverSeat` and a
`CarPath` folder of `CarWaypoint` parts ordered by their `Order` attribute, leading off the property. Joe does not drive physically: the car is
CFrame-tweened along the route. Physical driving is a whole other problem and buys nothing.

### Power Plant sequence

Owned by `JoeTripService`. Sub-state, replicated only as the coarse `Gone`.

| # | Sub-state | Behaviour | Duration | Abortable |
|---|---|---|---|---|
| 1 | `Decide` | Roll passes; the routine activity is abandoned | instant | — |
| 2 | `WalkToCar` | Path to `Car.DriverSeat` at `Travel` speed; perception still **active** | until arrival | **Yes** — sabotage or a chase-threshold suspicion cancels the trip and starts its cooldown |
| 3 | `EnterCar` | `Joe/EnterCar`, model parented to the car, perception suspended | 1.5 s | No |
| 4 | `DriveOut` | `CarStart` audio, tween along `Route` | `Trip.DriveSeconds` 6 s | No |
| 5 | `Away` | Joe despawned from the house. **This is the player window.** | `Trip.AwaySeconds`, 75–120 s uniform | No |
| 6 | `DriveBack` | Tween the route in reverse, `CarReturn` audio at step start — house-wide | `Trip.DriveSeconds` 6 s | No |
| 7 | `ExitCar` | `Joe/ExitCar`, model re-parented, perception resumes | 1.5 s | No |
| 8 | `Resume` | State → `Routine`, forced first destination is the front door's room | instant | — |

Roll parameters:

| Constant | Value | Rationale |
|---|---|---|
| `Trip.CheckInterval` | 60 s | One roll a minute; a per-tick roll is unreadable |
| `Trip.Chance` | 0.18 | ≈1 trip per 5.5 minutes of eligible time |
| `Trip.MinRoundElapsed` | 120 s | Never in the opening two minutes — the round must establish threat first |
| `Trip.Cooldown` | 240 s | From the end of the previous trip |
| `Trip.AwaySeconds` | `{75, 120}` | Long enough for one deep objective, short enough to be tense |
| `Trip.MaxPerRound` | 2 | A 10-minute round cannot become a walking simulator |

A trip is only rolled from `Routine` or `Idle`, never with any player above `Perception.SuspiciousThreshold`.

`CarReturn` fires at the **start** of step 6, buying the players a full `Trip.DriveSeconds` of warning. It is
the only house-wide audio cue in the game and that is why it is reliable.

## 10. Sabotage and stun

### The contract

A sabotage interaction is any world interaction that ends in `JoeSabotageService:Apply`. To be accepted it
must satisfy, **server-side, in this order**:

1. The interaction point is a `SabotageTarget` model tagged `JoeSabotage` with a `SabotageKind` attribute in
   `{"Knockdown", "Stun", "Distract", "Delay"}`.
2. The requesting player's `HumanoidRootPart` is within `Sabotage.Reach` (8 studs) of the point's
   `PrimaryPart` — the same reach check every interaction uses, never a client assertion.
3. The player is alive, in the active round, and not `Downed`.
4. The point's own cooldown has elapsed (`Sabotage.PointCooldown`, 45 s).
5. The player's own cooldown has elapsed (`Sabotage.PlayerCooldown`, 20 s).
6. The global cooldown has elapsed (`Sabotage.GlobalCooldown`, 25 s).
7. The round's stun budget is not spent (`Sabotage.RoundBudget`, 6).
8. Joe is not inside `Stun.IFrameSeconds`, not already `Stunned`, and not in `Travel` past step 3.
9. For `Knockdown` and `Stun`: Joe is within `Sabotage.EffectRadius` (14 studs) of the point. A trap you
   spring from across the house does nothing; you must bait him to it.

Any failure returns silently to the caller with a reason string and **does not** consume a cooldown. The
packet is an action packet, so it is validated in full rather than merely rate-limited through `PacketGuard`.

### Effects

| `SabotageKind` | Effect | Base duration | Notes |
|---|---|---|---|
| `Knockdown` | `Stunned` + ragdoll via `RagdollModule` | `Stun.KnockdownSeconds` 6 s | Loudest, longest, rarest |
| `Stun` | `Stunned`, no ragdoll | `Stun.StunSeconds` 4 s | The standard crafted-item effect |
| `Delay` | `Stunned`, staggered in place | `Stun.DelaySeconds` 2.5 s | Cheap, common, buys a corner |
| `Distract` | **Not** a stun. Raises a `Scripted` stimulus at a chosen lure point and forces `Investigate` | `Stun.DistractSeconds` 8 s of committed investigation | Works *during* `Chase`, which nothing else does |

`Distract` being the only thing that breaks a chase is the reason to craft it, and it is why `Chase` is
otherwise stimulus-proof.

### Diminishing returns

```
effective = base * (Stun.DiminishFactor ^ stunsThisRound)
effective = math.max(effective, base * Stun.DiminishFloor)
```

`Stun.DiminishFactor` = 0.85, `Stun.DiminishFloor` = 0.40. The sixth stun of a round lasts 44% of the first
and is also the last one the budget allows. Between the budget, the global cooldown and diminishing returns,
the maximum total time Joe can be disabled in a 10-minute round is under 30 seconds.

### I-frames and recovery

On recovery Joe gains `Stun.IFrameSeconds` (1.5 s) of immunity to all sabotage. On the same tick he plays
`Joe/GetUp` and `JoeAngry`, and for `Stun.RageSeconds` (15 s) his `Chase.RepathSeconds` drops to 0.4 and
`Perception.BaseGain` rises by `Stun.RageGainBonus` (×1.25). Stunning Joe is correct play and it makes the
next thirty seconds worse. That trade is the design.

If the sabotaging player was within line of sight at the moment of the stun, `attacker` is recorded and
recovery routes to `Chase`; otherwise to `Search` anchored on the sabotage point.

## 11. Catching a player

On a successful grab:

1. `Joe/Grab` plays on Joe; the target plays `Player/Grabbed`. Both are frozen for
   `Chase.GrabHoldSeconds` (1.2 s).
2. `GameEvents.PlayerCaught:Fire(player, joeState)` — quests, stats and `RoundService` all read it here.
3. The target is set **Downed** and teleported to `Catch.DropOffset` (the floor at the grab point, so the
   downed body is a visible landmark).
4. Joe enters `Search` on the catch site for `Chase.PostCatchSearch` (10 s) — teammates who came to help are
   in immediate danger, which is what makes the rescue a decision.

### Downed vs Removed (co-op)

| Catch # for that player | Result |
|---|---|
| 1st | **Downed.** Immobile, no interactions, can look and speak. `Catch.DownedSeconds` = 45 s to bleed out. |
| 2nd | **Removed.** Spectator for the rest of the round. No further revives. |

A teammate revives a Downed player by holding the prompt for `Catch.ReviveSeconds` (6 s) within
`Catch.ReviveReach` (6 studs), uninterrupted. The revived player returns at `Catch.ReviveHealth` (50%) and
with `Catch.ReviveSprintLockout` (10 s) of no sprint — the rescue is real but the pair is vulnerable
immediately afterwards.

Bleeding out with no revive is a Removal, not a second catch, so an ignored teammate is out for good.

The round ends (loss) when every non-escaped player is Removed. `RoundService` owns that check; `JoeService`
only fires the event.

## 12. Module breakdown

Exact paths, matching the pivot manifest. Every module name is unique across `Shared/` + `Services/` and
`Shared/` + `Controllers/`, as `ModuleLoader` requires.

### `src/ServerScriptService/Server/Services/JoeService.luau`

The only public face of Joe. Owns the Model, the Humanoid, the 10 Hz tick, and the `JoeAI` agent instance.
Other services call this and nothing deeper.

```lua
function JoeService:Spawn(house: Model): boolean
function JoeService:Despawn()
function JoeService:GetState(): JoeState
function JoeService:GetModel(): Model?
function JoeService:Stun(kind: StunKind, seconds: number, attacker: Player?): boolean
function JoeService:Distract(position: Vector3, seconds: number): boolean
function JoeService:RaiseStimulus(stimulus: Stimulus)         -- forwards to the agent's queue
function JoeService:GetSuspicion(player: Player): number       -- server-only reads
function JoeService:IsAway(): boolean
```

### `src/ServerScriptService/Modules/JoeAI/init.luau`

Kit entry point. Assembles one agent from the five pieces; holds no game rules.

```lua
export type Agent = { ... }
function JoeAI.new(options: {
	model: Model,
	rooms: RoomGraph.Graph,
	config: JoeConfig.Config,
	onStateChanged: (new: JoeState, old: JoeState) -> (),
	onCaught: (player: Player) -> (),
	getPlayers: () -> { Player },
}): Agent
function Agent:Tick(dt: number)
function Agent:Push(stimulus: Stimulus)
function Agent:Stun(kind: string, seconds: number, attacker: Player?)
function Agent:GetRecord(player: Player): PerceptionRecord?
function Agent:Destroy()
```

### `src/ServerScriptService/Modules/JoeAI/Perception.luau`

Cone, distance, raycasts, stance, light, the suspicion table, the round-robin ray scheduler.

```lua
function Perception.new(model: Model, config): Perception
function Perception:Update(dt: number, players: { Player })
function Perception:Get(player: Player): PerceptionRecord?
function Perception:Best(): (Player?, number)               -- highest suspicion and its value
function Perception:Set(player: Player, value: number)      -- forced reveal, residual carry
function Perception:Suspend(suspended: boolean)
function Perception:Promote(player: Player)                 -- chase target to the front of the ray queue
function Perception:Forget(player: Player)                  -- PlayerRemoving
```

### `src/ServerScriptService/Modules/JoeAI/Locomotion.luau`

`PathfindingService` wrapper: compute, follow, repath, jump waypoints, stuck detection and recovery.

```lua
function Locomotion.new(model: Model, config): Locomotion
function Locomotion:MoveTo(position: Vector3): boolean       -- false when no path
function Locomotion:Stop()
function Locomotion:Update(dt: number)
function Locomotion:SetSpeed(speed: number)
function Locomotion:IsMoving(): boolean
function Locomotion:HasArrived(): boolean
function Locomotion:DistanceTravelled(): number              -- for Stimulus.MinTravelBeforeSwitch
function Locomotion:IsStuck(): boolean
```

### `src/ServerScriptService/Modules/JoeAI/Brain.luau`

The state machine only: entry/exit conditions, thresholds, timers. No pathfinding, no raycasts.

```lua
function Brain.new(agent, config): Brain
function Brain:Update(dt: number)
function Brain:GetState(): JoeState
function Brain:Force(state: JoeState, reason: string)        -- admin commands, trip handoff
```

### `src/ServerScriptService/Modules/JoeAI/Routine.luau`

Weighted activity and destination scheduler, cooldowns, per-room recency.

```lua
function Routine.new(rooms, config): Routine
function Routine:Next(currentRoom: string?): { room: string, activity: Activity, dwell: number }?
function Routine:MarkVisited(room: string)
function Routine:BoostRoom(room: string, factor: number, decaySeconds: number)
function Routine:Reset()
```

### `src/ServerScriptService/Modules/JoeAI/Search.luau`

Candidate ring generation, weighting, visited set, expansion.

```lua
function Search.new(rooms, config): Search
function Search:Begin(anchor: Vector3)
function Search:Next(): Vector3?                             -- nil when exhausted
function Search:MarkVisited(id: string)
function Search:Reanchor(anchor: Vector3)
function Search:Elapsed(): number
```

### `src/ServerScriptService/Modules/JoeAI/Interaction.luau`

Doors, props, the car body, animation dispatch.

```lua
function Interaction.new(model: Model, config): Interaction
function Interaction:OpenDoor(door: Model): boolean
function Interaction:CloseDoor(door: Model, suspicious: boolean): boolean
function Interaction:UseProp(prop: Model, activity: string): boolean
function Interaction:Release()                               -- drop any claimed prop
function Interaction:PlayAnim(name: string, looped: boolean?)
function Interaction:DoorsOnPath(waypoints: { PathWaypoint }): { Model }
```

### `src/ServerScriptService/Server/Services/JoeTripService.luau`

The eight-step Power Plant sequence, the roll, the car tween.

```lua
function JoeTripService:Roll(): boolean
function JoeTripService:Begin(): boolean
function JoeTripService:Abort(): boolean                     -- only during WalkToCar
function JoeTripService:IsAway(): boolean
function JoeTripService:RemainingAway(): number
```

### `src/ServerScriptService/Server/Services/JoeSabotageService.luau`

The nine-step accept contract, cooldown tables, the round budget, diminishing returns.

```lua
function JoeSabotageService:Apply(player: Player, point: Model): (boolean, string?)
function JoeSabotageService:CanApply(player: Player, point: Model): (boolean, string?)
function JoeSabotageService:BudgetRemaining(): number
function JoeSabotageService:ResetRound()
```

### `src/ReplicatedStorage/Shared/Util/VisionCone.luau`

Pure cone and falloff maths, safe on both sides. Joe's sight uses it.

```lua
function VisionCone.Angle(from: CFrame, to: Vector3): number   -- degrees off the look vector
function VisionCone.InCone(from: CFrame, to: Vector3, fovDegrees: number, verticalDegrees: number?): boolean
function VisionCone.AngleFactor(angle: number, halfFov: number, falloff: number): number
function VisionCone.DistanceFactor(d: number, fullRange: number, sightRange: number): number
```

### `src/ReplicatedStorage/Shared/Util/StimulusKit.luau`

```lua
StimulusKit.FALLOFF_EXPONENT = 1.5
function StimulusKit.Falloff(distance: number, radius: number): number
function StimulusKit.Score(loudness: number, distance: number, radius: number, age: number, ttl: number): number
function StimulusKit.Strength(kind: string, loudness: number): number   -- reach as a fraction of HearingReferenceRange
```

### `src/ReplicatedStorage/Shared/Config/RoomGraph.luau`

Rooms, adjacency, and which rooms carry hiding spots, material spawns and objectives. Joe never hard-codes a
Workspace path; every destination resolves through here. See [WORLD.md](WORLD.md) for the instance names.

### `src/ReplicatedStorage/Shared/Config/JoeConfig.luau`

Every constant in [§15](#15-joeconfig).

### `src/StarterPlayerScripts/Client/Controllers/JoeAwarenessController.luau`

Display only. Consumes `SuspicionUpdate` and `JoeHint`; decides nothing. Builds its own `JoeAwareness`
ScreenGui in code.

Renders: the suspicion meter (an eye that opens with the local value and a bar, red past
`SuspiciousAt`, the pupil throbbing at 1 while Joe is after you), a red edge vignette pulsing while you are
hunted, and an arrow around the screen centre pointing at Joe while you are above `SuspiciousAt` (red when
he can see you). It never draws another player's suspicion. No heartbeat sound yet: `EffectRegistry.Heartbeat`
has no asset.

## 13. Packets

Declared in `src/ReplicatedStorage/Shared/PacketSync.luau`. **Packet ids are positional** — these names must
be placed by the single PacketSync owner in the agreed order and never reordered afterwards.

| Packet | Direction | Send | Payload |
|---|---|---|---|
| `JoeHint` | S → C | `:FireClient(player, data)` | `{ distance, dirX, dirZ, visible }` every 0.15 s while above `SuspiciousAt`; `{ distance = -1 }` once when it drops |
| `SuspicionUpdate` | S → C | `:FireClient(player, data)` | `{ value }` 0–1, on change (0.02 steps), 1 while Joe hunts that player |
| `CrouchIntent` | C → S | `:Fire(data)` | `{ crouching }`; `SprintService` decides and mirrors it as the character's `Crouching` attribute |
| `NoiseEmitted` | S → C | `:Fire(data)` broadcast | `{ kind: string, position: Vector3, loudness: number }` |
| `Sabotage` | C → S | `:Fire(data)` | `{ point: Instance }` — action packet, fully validated, never `PacketGuard`-only |
| `JoeDebug` | S → C | `:FireClient(player, data)` | Admin only. `{ enabled, notice?, rig?, joe?, layers?, items? }`, built by `JoeAI/Overlay` (see [Debug overlay](#debug-overlay)). Gated on `CommandService:IsAdmin`; in a live server an admin who is alive in the round gets only a notice |

`JoeHint` field notes:

- `state` is the **coarse** value: `"Idle" | "Routine" | "Alerted" | "Chase" | "Gone" | "Stunned"`.
- `suspicion` is the receiving player's own value only.
- `distanceBand` is `0` (>100 studs), `1` (40–100), `2` (15–40), `3` (<15). Bands, not distance, so the value
  is useless for triangulation but sufficient for audio mixing.
- `bearing` is the yaw in radians from the player's look direction to Joe, sent **only** when `distanceBand`
  ≥ 2 and only for the directional audio cue. At band 0 and 1 it is `0`.

### Debug overlay

Admins toggle it with **F7**, `/joedebug [on|off]`, or the Admin Panel. `GameConfig.Debug.JoeAI = true` turns
it on for admins as they join. `JoeDebugService` sends one frame every `OverlayTickSeconds` (JoeAI/Config)
and only while someone is watching. `JoeDebugController` draws it with `Shared/Util/DebugDraw`: a summary
above Joe, a tag over each player, shapes in the world, and a panel that shows or hides each layer.

Built-in layers (`JoeAI/Overlay/Layers.luau`): **State** (state, why and for how long, speed, destination),
**Vision** (cone, instant-detect ring, per-player distance / cone / ray fraction / sight confidence),
**Hearing** (hearing rings, current noise and glimpse cues), **Chase** (catch ring, target, last seen,
predicted goal, search points, ignored players), **Path** (current waypoints), **Doors** (door range, doors
held open), **Activities** (every `JoeActivity` node with its cooldown) and **Events** (the last
`OverlayEventCount` `Diagnostics.Record` calls).

To add a layer, append an entry to `Layers.luau`, or call `Overlay.Register` from any server module. The
client needs no change, because every layer is drawn from the same generic shapes:

```lua
Overlay.Register("Hiding", function(controller, frame)
	frame:Text("closets checked: 3")                     -- a line in Joe's summary
	frame:Ring("joe", 20, nil, "hide check")             -- "joe" follows Joe live on the client
	frame:Cone("joe", 40, 30)                            -- origin, range, half angle, forward?, color?
	frame:Line("joe", closet.Position)
	frame:Point(closet.Position, nil, "closet")
	frame:Path(points, nil, currentIndex)
	frame:Tag(player, "hidden", nil, 0.5)                -- text over a player, optional 0..1 bar
end, { color = Color3.fromRGB(120, 255, 200), order = 45 })
```

Layers read the controller and must not change it: read fields directly (for example
`perception.visibleTarget`) instead of calling getters that clear state. Values that only exist inside a
running behaviour go on `controller.blackboard` (`context.blackboard`), which is cleared on every state
change; Pursuit writes `chaseGoal`, `occluded`, `searchPoints`, `searchIndex`, and ActivitySpot writes
`activity`. Any new `Diagnostics.Record` event shows up in the Events layer automatically.

## 14. GameEvents

Declared in `src/ReplicatedStorage/Shared/GameEvents.luau`.

### Fired by this system

| Event | Signature | Fired when |
|---|---|---|
| `JoeStateChanged` | `(new: JoeState, old: JoeState)` | Every brain transition. The full fine-grained state, server-side only. |
| `JoeStunned` | `(player: Player?, kind: string, seconds: number)` | A sabotage is accepted. `player` is the saboteur. |
| `JoeDeparted` | `()` | Trip step 4, the car leaves |
| `JoeReturned` | `()` | Trip step 7, Joe exits the car |
| `NoiseEmitted` | `(kind: NoiseKind, position: Vector3, player: Player?)` | `StimulusService:Raise` accepts |
| `PlayerCaught` | `(player: Player)` | The grab resolves |

### Consumed by this system

| Event | Reaction |
|---|---|
| `RoundStarted` | `JoeService:Spawn`, reset routine, perception, sabotage budget and trip counters |
| `RoundEnded` | `JoeService:Despawn`, destroy the agent, release the Janitor |
| `PlayerEscaped` | `Perception:Forget(player)`; if they were the chase target, transition to `Search` on their last known position |
| `ObjectUsed` | When the crafted item's `effect` is `"Distract"`, call `JoeService:Distract` at the item's position |
| `ObjectiveCompleted` | Raise a `Scripted` stimulus at the objective's position if the objective's `raisesAlarm` flag is set |

Nothing in `JoeAI` calls `QuestService`, `StatsService` or `RewardService` directly. They subscribe.

## 15. JoeConfig

`src/ReplicatedStorage/Shared/Config/JoeConfig.luau`. `--!strict`, one table, plain data, no requires.
Every row also appears in [BALANCE.md](BALANCE.md).

```lua
return {
	Joe = {
		TickRate = 10,                    -- Hz; brain, perception and steering share one tick
		TickInterval = 0.1,               -- seconds; 1 / TickRate
		HintRate = 5,                     -- Hz; JoeHint sends per player
		HintRange = 140,                  -- studs; beyond this a client gets no hint
	},

	Speed = {
		Idle = 0,
		Routine = 10,                     -- below player walk (16); he is never rushing
		Suspicious = 13,                  -- a purposeful walk toward the disturbance
		Investigate = 12,
		Chase = 25,                       -- one stud above player sprint (24)
		Search = 12,
		Travel = 12,
	},

	Perception = {
		BaseGain = 2.2,                   -- per second; 0.45s to full at all factors 1
		FovDegrees = 110,                 -- horizontal, total
		FovVerticalDegrees = 70,
		PeripheralFalloff = 0.65,         -- cone edge gains at 35% of centre
		FullRange = 18,                   -- studs; full rate at or inside
		SightRange = 70,                  -- studs; zero beyond
		DefaultLight = 1.0,
		LitFloorWithTorch = 0.85,         -- carrying a light cannot be hidden by a dark room
		DecayGrace = 1.5,                 -- seconds before decay begins after losing sight
		DecayRate = 0.28,                 -- per second; ~3.6s from full to zero
		SuspiciousThreshold = 0.35,
		ChaseThreshold = 1.0,
		ReleaseSeconds = 2.5,
		RayBudgetPerTick = 4,             -- 2 players' worth; 40 rays/second, flat
		RayStaleSeconds = 0.35,
		Stance = {
			Sprinting = 1.35,
			Walking = 1.0,
			Still = 0.7,
			Crouched = 0.55,
			Hidden = 0.0,
		},
	},

	Agent = {
		Radius = 2.5,
		Height = 6,
		WaypointSpacing = 4,
		WaypointRadius = 4,               -- 3D arrival tolerance; planar breaks stairs
		Costs = {
			Door = 1,
			LockedDoor = math.huge,
			Window = 6,
			Clutter = 3,
			Stairs = 1.2,
		},
	},

	Idle = {
		MaxSeconds = 8,
		GlanceSeconds = 3.5,
	},

	Suspicious = {
		MaxSeconds = 10,                  -- then investigate rather than stare forever
	},

	Investigate = {
		LookAroundSeconds = 4,
		ScanHold = 1.2,                   -- the cone must rest for perception to fire
	},

	Chase = {
		RepathSeconds = 0.45,
		RepathMoveThreshold = 6,          -- studs of goal drift forcing an early repath
		AimJitter = 3,                    -- studs of lateral error, re-rolled per repath
		TrackMemory = 1.2,                -- seconds of extrapolation after losing sight
		LeadSeconds = 0.6,                -- how far ahead he leads your last direction
		LostSightGrace = 3.0,             -- seconds without sight before Search
		PathFailLimit = 3,
		DirectSteerSeconds = 1.5,
		StuckSampleSeconds = 0.5,
		StuckDistance = 1.5,              -- studs per sample below which he counts as stuck
		GrabReach = 4.5,
		GrabAngle = 45,                   -- degrees
		GrabCooldown = 2,
		GrabHoldSeconds = 1.2,
		CatchRecoverSeconds = 4,
		PostCatchSearch = 10,
		MusicRange = 100,                 -- studs; chase layer audibility for non-targets
	},

	Search = {
		RingRadius = 30,
		RingPoints = 5,
		MaxCandidates = 5,
		ScanSeconds = 3.0,
		GiveUpSeconds = 35,
		ResidualSuspicion = 0.4,
		MutterInterval = 7,
		Weights = {
			HidingSpot = 3.0,
			RoomExit = 2.0,
			AdjacentRoom = 1.5,
			RingPoint = 1.0,
		},
	},

	Routine = {
		InterruptChance = 0.15,           -- per second of dwell
		RoomRecencySeconds = 90,
		RecencyFloor = 0.15,
		AdjacencyBonus = 1.35,
		SearchedRoomBonus = 2.0,
		SearchedRoomDecay = 60,
		HumVolume = 0.35,
	},

	Stimulus = {
		Ttl = 8,
		QueueSize = 16,
		HearingFloor = 0.12,
		InterruptIdle = 0.15,
		InterruptAlert = 0.30,
		InterruptSearch = 0.35,
		BetterFactor = 1.25,              -- a rival stimulus must beat the current one by this
		ReactCooldown = 4,
		SourceCooldown = 10,
		PlayerCooldown = 2.5,
		MinTravelBeforeSwitch = 6,        -- studs; stops the pivot-forever bug
		VoiceRange = 45,
	},

	Interaction = {
		DoorReach = 6,
		DoorCloseDelay = 1.5,
		DoorTellSeconds = 2,
	},

	Trip = {
		CheckInterval = 90,
		Chance = 0.18,
		MinRoundElapsed = 120,
		Cooldown = 240,              -- MinInHouseSeconds in BALANCE.md
		AwaySeconds = 150,
		TravelOutSeconds = 15,
		TravelBackSeconds = 12,
		ReturnAlertLead = 20,
		MaxPerRound = 2,
	},

	Sabotage = {
		Reach = 8,
		EffectRadius = 14,                -- Joe must be this close for Knockdown/Stun
		PointCooldown = 90,
		PlayerCooldown = 45,
		GlobalCooldown = 25,
		RoundBudget = 6,
	},

	Stun = {
		KnockdownSeconds = 12,
		StunSeconds = 8,
		DelaySeconds = 5,
		DistractSeconds = 6,
		ForcedAnimationSeconds = 4,
		IFrameSeconds = 1.5,
		DiminishFactor = 0.85,
		DiminishFloor = 0.40,
		RageSeconds = 15,
		RageGainBonus = 1.25,
		RageRepathSeconds = 0.4,
	},

	Catch = {
		DownedSeconds = 45,
		ReviveSeconds = 6,
		ReviveReach = 6,
		ReviveHealth = 0.5,
		ReviveSprintLockout = 10,
		DropOffset = 0,                   -- studs above the grab point; the body is a landmark
	},
}
```
