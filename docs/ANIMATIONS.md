# Animations

Every clip the Joe game needs, what plays it, and the rules that keep Joe's body language readable.

Related: [AUDIO.md](AUDIO.md), [BALANCE.md](BALANCE.md), [WORLD.md](WORLD.md).

## Where ids live

All animation asset ids live in one config, `src/ReplicatedStorage/Shared/Config/AnimationsConfig.luau`,
a plain nested table with no requires and no side effects:

```lua
AnimationsConfig.Joe = {
	Walk = { Id = "rbxassetid://0", Priority = "Movement", Looped = true, Speed = 1 },
	...
}
AnimationsConfig.Player = { ... }
```

Every row carries `Id`, `Priority`, `Looped` and an optional `Speed` and `FadeTime`. `Id = ""` means the
clip is not published yet: the loader skips it silently and the rig keeps its stock pose. A row is never
deleted — an unpublished clip is `""` so code can reference the name before an animator exists.

`Shared/Config/CharacterAnims.luau` stays as-is and keeps owning **player locomotion ids written into the
stock `Animate` script** (Idle / Walk / Run / Jump). `AnimationsConfig.Player` owns only the clips
`Animate` does not know about: crouch, vault, hide, craft, sabotage, throw, downed, revive, escape.
Two files, one rule: if the stock `Animate` script plays it, it is in `CharacterAnims`; otherwise it is in
`AnimationsConfig`.

### Naming

- Asset name and config key are `<Rig>_<Verb><Qualifier>`: `Joe_OpenDoor`, `Joe_IdleScratch`,
  `Player_CraftLoop`, `Player_VaultWindow`.
- The verb names **what the rig is doing**, never the prop or the room. One `Joe_UseFurniture_Sit` clip
  serves every chair in the house; one `Player_Sabotage` serves every sabotage point.
- Loop clips that have a distinct wind-up or wind-down split into `<Name>In`, `<Name>Loop`, `<Name>Out`
  (`Player_CraftIn`, `Player_CraftLoop`, `Player_CraftOut`). The loop is the only looped row.
- Mobile-only variants use the `_Mobile` suffix and are resolved through
  `Shared/Util/AnimVariant.luau`, which is already in the keep set. Add one only when a clip reads badly
  on a phone; the unsuffixed clip is the fallback everywhere, including console.
- R15 only. Joe's rig is a `Model` with a `Humanoid` and an `Animator`, same as a player character, so
  clips authored on the player rig retarget onto Joe if his proportions match the R15 skeleton.

## Joe

Joe's `Animator` is driven from `JoeAI/Brain.luau` via `JoeService`, never from a controller. The client
receives only the state name on `JoeHint` and plays nothing — Joe's animation is replicated by the
`Humanoid` because the server owns his rig and has network ownership of it.

| Name | Rig | Priority | Looped | Length | Trigger |
|---|---|---|---|---|---|
| `Joe_Idle` | Joe | Idle | yes | 6.0s | Brain state `Idle`, base layer whenever nothing else plays |
| `Joe_IdleScratch` | Joe | Idle | no | 3.2s | Idle variant, rolled every `JoeConfig.IdleVariantSeconds` |
| `Joe_IdleStretch` | Joe | Idle | no | 4.0s | Idle variant |
| `Joe_IdleCheckWatch` | Joe | Idle | no | 2.6s | Idle variant; also the beat before `Routine` picks a new room |
| `Joe_Walk` | Joe | Movement | yes | 1.1s | `Humanoid.MoveDirection` non-zero and `WalkSpeed <= JoeConfig.Speeds.Routine` |
| `Joe_Run` | Joe | Movement | yes | 0.75s | `WalkSpeed >= JoeConfig.Speeds.Chase` |
| `Joe_WalkSuspicious` | Joe | Movement | yes | 1.4s | `Suspicious` and `Search` states; slower, head tracking |
| `Joe_LookAround` | Joe | Action | no | 3.5s | `Search` state, on arrival at each search waypoint |
| `Joe_AlertTurn` | Joe | Action2 | no | 0.9s | Suspicion crosses `JoeConfig.Suspicion.ChaseThreshold`; snaps Joe to face the stimulus |
| `Joe_OpenDoor` | Joe | Action | no | 1.2s | `Interaction.OpenDoor`, door swings on the clip's 0.55s keymarker |
| `Joe_CloseDoor` | Joe | Action | no | 1.0s | `Interaction.CloseDoor` |
| `Joe_SlamDoor` | Joe | Action | no | 0.7s | `Interaction.CloseDoor` while in `Chase` |
| `Joe_UseFurniture_Sit` | Joe | Idle | yes | 5.0s | Routine activity `Sit`, held for the activity's dwell time |
| `Joe_UseFurniture_Lean` | Joe | Idle | yes | 5.0s | Routine activity `Lean` |
| `Joe_UseFurniture_Inspect` | Joe | Action | yes | 4.5s | Routine activity `Inspect` (counters, shelves, workbench) |
| `Joe_SitIn` | Joe | Action | no | 1.4s | Transition into `Joe_UseFurniture_Sit` |
| `Joe_SitOut` | Joe | Action | no | 1.2s | Transition out of sitting, before any move order |
| `Joe_PickUp` | Joe | Action | no | 1.6s | `Interaction.PickUpObject`, e.g. a prop a player knocked over |
| `Joe_PutDown` | Joe | Action | no | 1.4s | `Interaction.PutDownObject` |
| `Joe_Sweep` | Joe | Action | yes | 4.0s | Routine activity `Chore` |
| `Joe_Cook` | Joe | Action | yes | 5.5s | Routine activity `Chore` in the kitchen |
| `Joe_EnterCar` | Joe | Action3 | no | 2.2s | `JoeTripService` departure, Joe welds to the car on the clip's end |
| `Joe_ExitCar` | Joe | Action3 | no | 2.0s | `JoeTripService` return, before control returns to `Routine` |
| `Joe_DriveIdle` | Joe | Idle | yes | 4.0s | Joe welded in the driver seat during the trip (only visible if the car is on-screen) |
| `Joe_Stun` | Joe | Action4 | no | 0.8s | `JoeService:Stun`, the hit reaction |
| `Joe_Knockdown` | Joe | Action4 | no | 1.1s | Sabotage that knocks Joe down; ends on the floor pose |
| `Joe_Downed` | Joe | Action4 | yes | 2.0s | Held on the floor for the remainder of `JoeConfig.Stun.KnockdownSeconds` |
| `Joe_Recover` | Joe | Action4 | no | 2.4s | Getting up; movement orders are refused until it finishes |
| `Joe_Grab` | Joe | Action4 | no | 1.3s | Joe within `JoeConfig.GrabReach` of a player; the catch resolves on the 0.6s keymarker |
| `Joe_Taunt` | Joe | Action2 | no | 2.0s | Fired once after a successful grab, before the caught player is moved out |
| `Joe_Distracted` | Joe | Action2 | no | 2.8s | A thrown distraction lands nearby; Joe turns to it and is move-locked for the clip |

### Routine activity clips

`JoeAI/Routine.luau` picks an activity per room. Each activity names a clip key, so adding an activity is
a config row plus one clip, never a code change:

| Activity | Clip | Rooms | Dwell |
|---|---|---|---|
| `Sit` | `Joe_UseFurniture_Sit` | LivingRoom, Study | 12–30s |
| `Lean` | `Joe_UseFurniture_Lean` | Hallway, Garage, Porch | 6–15s |
| `Inspect` | `Joe_UseFurniture_Inspect` | Kitchen, Basement, Workshop | 8–20s |
| `Chore` | `Joe_Sweep` / `Joe_Cook` | Kitchen, Hallway, Basement | 10–25s |
| `Patrol` | none (locomotion only) | any | 0s |
| `Watch` | `Joe_LookAround` | Windows, Stairs, Porch | 4–10s |

Dwell ranges are tunables and belong in `JoeConfig.Routine.Dwell` with rows in [BALANCE.md](BALANCE.md).

## Joe's animations as gameplay tells

**This is the core readability rule: a player who can see Joe must be able to name his state without any
HUD.** The suspicion meter is a convenience, not the source of truth. Every state below has exactly one
unmistakable silhouette, and no two states share a silhouette.

| State | The tell | What it must read as at 20 studs, from behind, in low light |
|---|---|---|
| `Routine` | `Joe_Walk` + an activity clip, head level, arms relaxed | "He hasn't noticed anything." Gait is even and unhurried. |
| `Suspicious` | `Joe_WalkSuspicious`, head sweeping left/right, shoulders raised | "Something got his attention but he doesn't know where I am." Head motion is the tell, and it is exaggerated so it survives distance. |
| `Suspicious` → `Chase` | `Joe_AlertTurn`, a hard snap of the whole torso toward the stimulus | "He has locked on. Run now." This is the single most important clip in the game — it is the player's only fair warning, so it must be instant, loud in silhouette, and never play for any other reason. |
| `Chase` | `Joe_Run`, forward lean, long arm swing | "He knows exactly where I am." Distinct from `Joe_Walk` by lean angle alone, not just by speed. |
| `Search` | `Joe_WalkSuspicious` between waypoints, `Joe_LookAround` at each one | "He lost me but he is still hunting." Read as the stop-and-scan rhythm: move, stop, scan, move. |
| `Stunned` | `Joe_Stun` / `Joe_Knockdown` → `Joe_Downed` | "He is out of the fight, and I can see how long for." `Joe_Downed` loops on the floor so remaining time is readable from the pose, not from a timer. |
| Recovering | `Joe_Recover` | "The window is closing." Deliberately slow and legible so players commit to leaving rather than gambling. |
| `Away` | `Joe_EnterCar` → car leaves | "The house is safe for a while." The departure must be witnessable from a window; it is the only signal the trip started. |
| Returning | Car arrives, `Joe_ExitCar` | "Time is up." Same rule: witnessable from inside. |

Two design constraints that follow from this:

1. **No state may be entered without its entry clip playing.** A state change that is only a number
   change is a bug. `Brain` requests the clip and the state transition together.
2. **A tell clip is never shortened to fit a transition.** If `Joe_AlertTurn` is playing, the chase
   locomotion does not start until it completes. The 0.9s is a deliberate reaction window, and it is the
   same 0.9s in `JoeConfig` that `Brain` waits before issuing the first chase path.

## Player

Player action clips are played client-side for the local player by the controller that owns the
interaction, and the `Animator` replicates them to everyone. The server never plays a player clip; a
client that fakes one changes nothing, because the server validates the action separately.

| Name | Rig | Priority | Looped | Length | Trigger |
|---|---|---|---|---|---|
| `Idle` | Player | Idle | yes | 6.0s | stock `Animate`, id from `CharacterAnims.Idle` |
| `Walk` | Player | Movement | yes | 1.0s | stock `Animate` |
| `Run` | Player | Movement | yes | 0.7s | stock `Animate`, sprint speed |
| `Player_CrouchIdle` | Player | Idle | yes | 5.0s | crouch held, no input |
| `Player_CrouchWalk` | Player | Movement | yes | 1.5s | crouch held, moving |
| `Player_VaultWindow` | Player | Action3 | no | 1.4s | `InteractController` vault prompt; root motion is driven by code, the clip is cosmetic |
| `Player_ClimbUp` | Player | Action3 | no | 1.8s | ledge / crate climb prompt |
| `Player_HideEnter` | Player | Action3 | no | 1.2s | `HidingService` accepted an enter request |
| `Player_HideIdle` | Player | Idle | yes | 4.0s | held inside a hiding spot |
| `Player_HidePeek` | Player | Action | no | 1.0s | peek input while hidden; suppresses `Player_HideIdle` for its length |
| `Player_HideExit` | Player | Action3 | no | 1.0s | leaving a hiding spot |
| `Player_CraftIn` | Player | Action | no | 0.6s | craft accepted by `CraftingService` |
| `Player_CraftLoop` | Player | Action | yes | 2.0s | held for the recipe's craft seconds |
| `Player_CraftOut` | Player | Action | no | 0.8s | craft completed or cancelled |
| `Player_PickUp` | Player | Action | no | 1.0s | material pickup accepted |
| `Player_UseItem` | Player | Action | no | 1.2s | crafted item used |
| `Player_Interact` | Player | Action | no | 1.1s | generic objective / door / container interaction |
| `Player_Sabotage` | Player | Action2 | no | 1.6s | sabotage point interaction; the effect resolves on the 1.0s keymarker |
| `Player_Throw` | Player | Action2 | no | 0.9s | throwing a distraction; the projectile spawns on the 0.4s keymarker |
| `Player_Downed` | Player | Action4 | yes | 3.0s | caught by Joe with teammates still alive; a crawl-in-place loop |
| `Player_Revive` | Player | Action2 | yes | 2.5s | reviving a downed teammate, held for the revive duration |
| `Player_Escape` | Player | Action3 | no | 2.0s | escape accepted at an exit; plays before the spectator handoff |
| `Player_Exhausted` | Player | Idle | yes | 4.0s | stamina at zero, hands on knees, blends over `Idle` |

Root-motion clips (`Player_VaultWindow`, `Player_ClimbUp`, `Player_HideEnter`) do **not** move the
character. The controller tweens the `HumanoidRootPart` over the same duration and the clip only sells
it, because a client-authored root motion desyncs from the server's position check.

### Holding and throwing

Clips in use today (all verified as Animation assets; the throw clips are owned by the universe's group):

| Clip | Id | Played by | When |
|---|---|---|---|
| Roblox `R15Tool` (stock) | `rbxassetid://507768375` | `HeldItemService`, server, Action, looped | a hotbar item is in the hand (R6 falls back to `182393478`) |
| Tool hold (stock `Animate`) | — | the stock `Animate` script | a carried world prop (a `Tool`) is equipped |
| `Throw Windup` | `rbxassetid://100883810321778` | `JoeRuntime/Throw`, client | a carried prop or a hotbar throwable starts charging |
| `Throw Hold` | `rbxassetid://117652073687064` | `JoeRuntime/Throw`, looped | after the wind-up, until release |
| `Throw End` | `rbxassetid://123899506309586` | `JoeRuntime/Throw` | on release |

The first-person view has no clips: `JoeRuntime/init.client` drives a code-posed R6 arm (the
`ReplicatedStorage.R6_dontdelete` rig dressed with the player's avatar) from `Shared/Config/HoldingConfig`.
The held item sits in its fist through `Shared/Util/ItemGrip`, at `FirstPerson` sizes; the arm lags camera
turns (sway), bobs with move speed (more while sprinting), sinks while crouched, dips out of view and back
on every item change, and is hidden in third person, while hiding, during cutscenes and the jumpscare, and
when dead. The throw swing is `ThrowModule.ArmPose`: a pull-back proportional to the charge, a quick flick
on release, then a settle. Reduced motion (`GuiService.ReducedMotionEnabled`) scales sway, bob and breath
by `FirstPerson.ReducedMotionScale`.

Still missing: a dedicated `Player_HoldItem` pose (the stock tool pose raises the arm straight out, which
reads oddly with food and keys) and `Player_Throw` with a `Release` marker. Until they exist the stock
clips above stay.

## Driving the animator

One helper owns loading and playing on both rigs:
`src/ReplicatedStorage/Shared/Util/AnimKit.luau` (new, shared, `noload` — it is a pure helper).

```lua
local track = AnimKit.Load(animator, "Joe", "Walk")   -- memoised per Animator per key
AnimKit.Play(animator, "Joe", "AlertTurn", { fade = 0.05 })
AnimKit.StopAll(animator, "Joe", { keep = { "Walk" } })
```

- `Load` caches `AnimationTrack`s per `Animator` and per key. It never creates a second track for a key.
  A nil or `""` id returns nil and every call on it is a no-op — a missing clip is never an error.
- The cache is keyed by `Animator` and cleared from a `Janitor` when the character or Joe's model is
  destroyed. Nothing keyed by `Player` or by `Instance` may outlive its rig.
- `AnimKit` resolves `_Mobile` variants through `AnimVariant`.

### Joe's animator and the state machine

`JoeAI/Brain.luau` calls a single `_applyStateAnimation(state)` on every transition and nowhere else.
Locomotion is not part of it: `Joe_Walk`, `Joe_Run` and `Joe_WalkSuspicious` are driven by a separate
per-frame speed check against `Humanoid.WalkSpeed`, so a speed change mid-state cross-blends without a
state transition.

Layering, lowest to highest:

| Layer | Priority | Contents |
|---|---|---|
| Base | `Idle` | `Joe_Idle`, idle variants, `Joe_UseFurniture_*`, `Joe_DriveIdle` |
| Locomotion | `Movement` | `Joe_Walk`, `Joe_Run`, `Joe_WalkSuspicious` |
| Activity | `Action` | `Joe_OpenDoor`, `Joe_LookAround`, `Joe_PickUp`, `Joe_Sweep`, `Joe_Cook` |
| Reaction | `Action2` | `Joe_AlertTurn`, `Joe_Distracted`, `Joe_Taunt` |
| Scripted | `Action3` | `Joe_EnterCar`, `Joe_ExitCar` |
| Override | `Action4` | `Joe_Stun`, `Joe_Knockdown`, `Joe_Downed`, `Joe_Recover`, `Joe_Grab` |

`Action4` is exclusive: entering it stops every other track on Joe. Nothing else may claim `Action4`.

### Blend and transition rules

| Transition | Fade in | Fade out | Rule |
|---|---|---|---|
| Idle ↔ Walk | 0.20s | 0.20s | Standard locomotion cross-blend |
| Walk ↔ Run | 0.15s | 0.15s | Blends on the speed check, not on a state change |
| Routine → Suspicious | 0.25s | 0.25s | Soft, so it reads as a mood shift rather than a cut |
| Suspicious → Chase | **0.05s** | 0.05s | Deliberately near-instant. `Joe_AlertTurn` must feel like a snap. |
| Chase → Search | 0.30s | 0.30s | Slow; the deceleration is the tell that he lost you |
| Search → Routine | 0.40s | 0.40s | The slowest blend in the game; the "he gave up" release |
| Any → Stunned | 0.00s | 0.10s | Hard cut. An impact that blends reads as a stumble, not a hit. |
| Downed → Recover | 0.15s | 0.15s | Continuous from the floor pose |
| Recover → Routine | 0.30s | 0.30s | Joe accepts no move order until `Joe_Recover` fires `Stopped` |
| Sit/Lean in and out | 0.25s | 0.25s | `Joe_SitIn` / `Joe_SitOut` always bracket the looped pose |

Two hard rules:

- **Never blend into a state whose entry clip is a tell.** `AlertTurn`, `Stun`, `Knockdown` and `Grab`
  cut. Everything else blends.
- **Never play a tell clip for a non-tell reason.** Reusing `Joe_AlertTurn` as a generic "look at thing"
  animation destroys the contract with the player and is a design bug, not a polish note.

## Keymarkers

Clips that gate a gameplay result carry a named `KeyframeMarker`. Code listens with
`track:GetMarkerReachedSignal(name)` and never with a `task.delay`, so a clip retimed by the animator
stays in sync with its effect.

| Clip | Marker | What fires |
|---|---|---|
| `Joe_OpenDoor` | `DoorMove` | The door part begins its swing |
| `Joe_Grab` | `Catch` | `GameEvents.PlayerCaught` is fired |
| `Joe_EnterCar` | `Seated` | Joe welds to the seat, the car may start |
| `Joe_ExitCar` | `Unseated` | Joe unwelds, `Routine` resumes |
| `Player_Sabotage` | `Apply` | `JoeSabotageService` applies the stun or distract |
| `Player_Throw` | `Release` | The projectile is spawned server-side |
| `Player_PickUp` | `Grab` | The material instance is removed from the world |

## Publishing a clip

1. Animate against the real rig — the R15 player rig or Joe's model, not a fresh dummy.
2. Publish to **the group that owns this universe**. A clip owned by a personal account fails at runtime
   with `Asset is not approved for the requester`.
3. Verify: `MarketplaceService:GetProductInfo(id)` must return `AssetTypeId = 24` and a `Creator.Name`
   matching the owning group.
4. Put the id in `AnimationsConfig` (or `CharacterAnims` for stock locomotion) and add a registry row.

## Clip registry

| Name | Rig | Id | Mobile id | Notes |
|---|---|---|---|---|
| | | | | |

## Retired clips

| Name | Old id | Replaced on | Why |
|---|---|---|---|
| | | | |
