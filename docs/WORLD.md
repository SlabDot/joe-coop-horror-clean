# World spec

The contract between the map in Studio and the code. Every instance name, attribute, tag and folder
that code looks up is named here. A builder who follows this file produces a map the code runs on with
no code change; a coder who follows this file never hard-codes a Workspace path.

Every name is **exact and case-sensitive**. Code resolves instances with `FindFirstChild` along the path
shown, or with `CollectionService:GetTagged`, never with a recursive name search. The one module allowed
to know these literal paths is `Shared/Util/Maps.luau`; everything else asks Maps.

Companion docs: [JOE_AI.md](JOE_AI.md) for the AI that consumes the navmesh and perception contracts,
[BALANCE.md](BALANCE.md) for every tunable number, [AUDIO.md](AUDIO.md) for sound names,
[ANIMATIONS.md](ANIMATIONS.md) for Joe's clip names.

---

## 1. Place structure

**Lobby and match live in the same place, as two separated regions of one Workspace.**

The lobby sits at a fixed origin far from the house (see `LobbyOrigin` / `HouseOrigin` below), and
StreamingEnabled keeps only the region a player is actually in resident on their client.

Why one place and not a reserved-server teleport:

- A 2–4 player co-op round is short. A `TeleportService` round trip costs 8–15s of black screen each way
  and re-runs `DataManager` profile loading on both ends; a same-place move is a `CFrame` write.
- The server already owns one authoritative Joe. Keeping lobby and match in one server means `RoundService`
  never has to serialise match state across a teleport boundary.
- Players who die or escape early become spectators and then return to the lobby UI without leaving the
  server, so the queue for the next round is the same player set.
- Persistence is unaffected: nothing about the house is saved, so there is nothing for a teleport to carry.

The cost is that one server runs one house at a time. That is accepted: the server is sized for a single
2–4 player party, and `MatchmakingService` forms exactly one party per server.

Region separation is by distance, not by parenting tricks. Keep the two origins at least 4096 studs apart
on X so no streaming radius can ever bridge them.

| Region | Origin attribute on `Workspace` | Purpose |
|---|---|---|
| Lobby | `LobbyOrigin` (Vector3) | Spawn on join, hub UI, queue, leaderboard boards |
| House + Property | `HouseOrigin` (Vector3) | The match |
| Power Plant | `PowerPlantOrigin` (Vector3) | Joe's away destination; players never go here |

---

## 2. Workspace folder layout

```
Workspace
├─ Lobby (Folder)
│  ├─ Spawns (Folder)               LobbySpawn parts, SpawnLocation, Neutral = true
│  ├─ Boards (Folder)               LeaderboardBoard models, one per category
│  ├─ StagePads (Folder)            one platform Model per house stage: Stage1Pad, Stage2Pad, Stage3Pad
│  │  └─ QueuePad (Part)            invisible trigger volume, tagged JoeZone, ZoneKind = "Queue",
│  │                                Stage = 1-3; standing inside it queues for that stage
│  └─ Props (Folder)                art only; code never reads it
├─ House (Folder)                   the building shell
│  ├─ Doors (Folder)                every Door model, flat, no nesting
│  ├─ Windows (Folder)
│  ├─ Stairs (Folder)               StairBoards (JoeBoards): the boards between ground and middle floor
│  ├─ Markers (Folder)              invisible gameplay parts, grouped by system
│  │  ├─ Stages (Folder)            everything the stage system reads (see "Stages" below)
│  │  │  ├─ LadderSpots             JoeLadderSpot Bottom/Top pairs
│  │  │  ├─ SecretSpots             JoeSecretSpot, one per stage
│  │  │  ├─ StageZones              JoeStageZone boxes
│  │  │  └─ Seals                   JoeStageSeal parts (the basement pit grate)
│  │  ├─ Exits, Basement, Objectives, Secrets, Sabotage, ItemSpawns, MaterialSpawns, Activities
│  │  └─ JoeSpawn
│  └─ Walls, Furniture, ... art, no contracts
├─ Interior (Folder)
│  └─ Rooms (Folder)                furniture grouped per room; RoomGraphBuilder reads its Zone parts
├─ Rooms (Folder)                   JoeRoom bounds, written by RoomGraphBuilder
│  ├─ basement / ground / middle / upper (Folder)
│  │  └─ <RoomId> (Part, or Model of Parts)
├─ Property (Model)                 not built yet; everything outdoors inside the fence
│  ├─ Yard (Folder)                 Room models for outdoor areas (same contract as indoor rooms)
│  ├─ Driveway (Model)
│  │  ├─ Car (Model)                Joe's car, PrimaryPart = DriverSeat (VehicleSeat)
│  │  └─ CarPath (Folder)           ordered CarWaypoint parts, the drive-off route
│  ├─ Exits (Folder)                reserved; the exits live in House/Markers/Exits for now
│  └─ Fence (Folder)                CanCollide boundary art
├─ PowerPlant (Model)               not built yet
│  ├─ PowerPlantArrival (Part)      Joe's car parks here; Joe is hidden while Away
│  └─ Props (Folder)
├─ Joe (Model)                      Joe's rig. See §5. Persistent, never streamed out.
├─ TutorialHouses (Folder)          created at runtime: one practice house clone per player in the tutorial
├─ MatchProps (Folder)              created at runtime by HouseService; emptied at round end
│  ├─ Materials (Folder)            spawned material pickups
│  └─ Crafted (Folder)              dropped crafted items
└─ Terrain
```

`MatchProps` and `TutorialHouses` are the only folders code creates. The practice house template
lives in `ServerStorage.Tutorial.PracticeHouse` (see "Tutorial" below); a pre-rework copy of the
whole Workspace is kept in `ServerStorage.MapBackup_2026-10-01` with its tags stripped and scripts
disabled. `Maps` requires `Lobby`, `Lobby/Spawns`, `House`,
`House/Doors`, `House/Windows`, `Interior` and `Rooms`, and warns and refuses a live round if one is
missing (§10). `Property` and `PowerPlant` become required when Joe's car trip is built.

### ReplicatedStorage assets

`ReplicatedStorage.Assets` carries `$ignoreUnknownInstances` in `default.project.json`, so Studio-authored
contents survive Argon syncs.

| Folder | Contents | Resolved by |
|---|---|---|
| `Assets/Items` | One Model per craftable item, named by `CraftingRecipes[].model` | CraftedItemService, CraftingController preview |
| `Assets/Materials` | One Model per material, named by `Materials[].model` | MaterialService when spawning into a `MaterialSpawn` |
| `Assets/Food` | One Model per food recipe id | FoodService spawned meals, hotbar previews, held food |

Every model in `Assets/Items`, `Assets/Food` and `Assets/Materials` has a PrimaryPart, anchored and
non-colliding parts, and its pivot at the bottom centre, so it sits on whatever point it is pivoted to.
How it is held comes from `Shared/Util/ItemGrip`: a long item is held near one end pointing forward,
anything else at its centre; an Attachment named `Grip` inside the model overrides that (the Medkit
has one), and a Part named `Grip` marks where the fist closes, the item pointing away from it (Lockpick,
Taser). Per-item size and angle fixes go in `HoldingConfig.Grips`, not in the model. `Workspace.ItemCheck` is a test lineup of every item on the floor and in an R6 and an R15
hand; delete it before publishing.
| `Assets/Joe` | `JoeRig` (Model), plus `Animations` (Folder of Animation objects, names in [ANIMATIONS.md](ANIMATIONS.md)) | JoeService on round start |
| `Assets/Effects` | One Model or ParticleEmitter-carrying Part per `EffectRegistry` entry | EffectController |

---

## 3. The house

### Floors

Floors are the folders under `Workspace/Rooms`. The folder name is the floor id used by `RoomGraph.luau`
and by Joe's routine weighting. RoomGraphBuilder derives each room's floor from its height, never by hand.

`basement` | `ground` | `middle` | `upper`, plus `outside` for the single `Outside` graph node, which has
no bounds.

### Rooms

**Every navigable indoor area is a `Room`.** Rooms are the unit Joe's routine, search and objective
placement all reason about; nothing indoors may be reachable that is not inside some room's bounds.

`ServerStorage/Tools/RoomGraphBuilder` generates both the bounds and the graph: it reads the Zone parts
under `Interior/Rooms`, writes `Workspace/Rooms/<floor>/<RoomId>`, and exports `RoomGraph.Rooms` and
`RoomGraph.Links` to `ServerStorage.RoomGraphExport` for pasting into `Shared/Config/RoomGraph.luau`.

```
Rooms/ground/Bedroom (Model)        or a single Part for a one-box room
├─ Bedroom (Part)                   tagged JoeRoom. One box of the room's walkable volume.
└─ Bedroom (Part)                   more boxes for an L-shaped or long room
```

| Instance | ClassName | Required attributes | Tag | What code does with it |
|---|---|---|---|---|
| Bounds part | Part | `RoomId` (string), `Floor` (string), `Indoor` (boolean) | `JoeRoom` | `HouseService` groups every part with the same `RoomId` into one room and answers `RoomAt(position)`. Invisible, `CanCollide = false`, `CanQuery = false`, `CanTouch = false`, `Anchored` |

`RoomId` must match a row in `Shared/Config/RoomGraph.luau`, and `Floor` must equal both that row's
`floor` and the floor folder the part sits under; code warns on a mismatch rather than inferring it,
because a mis-filed room silently breaks Joe's floor transitions. A bounds part without its own
`RoomId`/`Floor` inherits them from its nearest ancestor Model.

---

## 4. Named instance contracts

All marker parts are `Anchored = true`, `CanCollide = false`, `CanQuery = false`, `CanTouch = false`,
`Transparency = 1` unless the row says otherwise. Contract instances live under their room's `Nodes`
folder except where noted.

### Doors

Every door is a Model in `House/Doors`, not under a room, because a door belongs to two rooms.

| Instance | ClassName | Required attributes | Tag | Used by |
|---|---|---|---|---|
| `<DoorName>` | Model | `DoorId` (string, unique), `RoomA` (string RoomId), `RoomB` (string RoomId), `SwingDegrees` (number, signed: positive opens toward RoomB), `Locked` (boolean, authored default), `KeyItem` (string recipe id or `""`), `NoiseLoudness` (number 0–1), `JoeCanUse` (boolean) | `JoeDoor` | DoorService opens/closes; JoeAI.Interaction opens it in path; StimulusService raises a `DoorOpened` stimulus at `Hinge.Position` with `NoiseLoudness` |
| `Hinge` | Part | — | — | The rotation pivot. The door Model's `PrimaryPart` must be `Hinge`. `CanCollide = false`, invisible |
| `Slab` | Part | — | — | The visible door leaf, `CanCollide = true`. Welded to `Hinge` |
| `Prompt` | Attachment (on `Slab`) | — | — | InteractController parents a ProximityPrompt here |

The door swings by rotating `Hinge` around its Y axis by `SwingDegrees`; nothing else moves. Authors set
`Hinge` at the real hinge edge with its LookVector pointing into `RoomB`.

`JoeCanUse = false` marks a door Joe never opens (a closet a player can hide behind, a boarded door).
`Locked = true` is the crafting gate. With `KeyItem = ""` any unlock item (Lockpick, Crowbar, Master Key)
opens it; a non-empty `KeyItem` needs that item or the Master Key. `DoorService` restores every door's
authored `Locked` at round start, and the player door handler refuses a locked handle. Joe carries keys:
locked doors stop players, never him.

### Hiding spots

| Instance | ClassName | Required attributes | Tag | Used by |
|---|---|---|---|---|
| `HidingSpot` | Model | `SpotId` (string, unique), `Capacity` (number, 1 or 2), `SpotKind` (string: `Wardrobe`, `UnderBed`, `Crate`, `Locker`, `Curtain`), `PeekAllowed` (boolean) | `JoeHidingSpot` | HidingService validates enter/leave; JoeAI.Search adds it to the search list |
| `EnterPoint` | Part | — | — | The character is CFramed here on enter; `.CFrame` is read directly, LookVector faces where the hider looks |
| `ExitPoint` | Part | — | — | The character is CFramed here on leave. Must be outside the spot's collision |
| `CameraPoint` | Part | — | — | HidingController parks the camera here |
| `Door`, `Door1`, `Door2`, ... | Model or Part, optional, direct child | — | — | `Modules/HidingDoors` stands it open while the spot is empty, pulls it ajar while someone is inside, and pushes it wider while they peek. It hinges on the edge away from the spot's middle and opens toward `ExitPoint` |

`HidingSpot` Models keep their display name as `HidingSpot`; uniqueness comes from `SpotId`, not the
instance name, so a room may contain several.

### Material spawns

| Instance | ClassName | Required attributes | Tag | Used by |
|---|---|---|---|---|
| `MaterialSpawn` | Part | `SpawnId` (string, unique), `Rarity` (string: `Common`, `Uncommon`, `Rare`), `SpawnWeight` (number, default 1), `Concealed` (boolean) | `JoeMaterialSpawn` | MaterialService picks spawns per rarity at round start and clones the material model to `MatchProps/Materials` at this CFrame |

`Rarity` gates which materials may appear here; `SpawnWeight` biases the pick inside that rarity.
Rare and Secret materials prefer deep spots: rooms more than one hop from `Outside`, and anything in
the basement. Container spawns (`Concealed = true`) sit inside drawers, cabinets and boxes.
`Concealed = true` means the spawn is inside a container or otherwise not visible from the room centre —
MaterialController suppresses its world marker until the player is within prompt range.

### Food props

Food is the one pickup that is **not** spawned onto a node. The props are authored where they
belong — pantries, fridges, cabinets, gym benches — and `FoodService` finds them by name.

| Instance | ClassName | Required attributes | Tag | Used by |
|---|---|---|---|---|
| `Bread`, `Milk`, `Apple`, `WaterBottle` | Model | — | — | FoodService arms `GameConfig.Hunger.Food.MaxPickups` of them at random each round with a `FoodPrompt` ProximityPrompt, and puts the ones that were taken back when the round ends |

The Model's **name is the item id**: it must match a `Found = true` recipe file under
`Shared/Config/Crafting/Recipes`. Adding a food is one recipe file plus props named after it;
renaming one in Studio silently un-stocks the house, which is what the service's
`no food props under ...` warning is for.

Two rules for builders:

- The prop needs a `BasePart` somewhere inside it, since the prompt is parented to `PrimaryPart`
  or the first descendant part.
- A food Model nested inside another food Model is ignored, so the inner mesh of a `Bread` model
  may keep any name that is not itself a food id.

Props live under `Workspace.Interior` (`Maps.Interior()`), falling back to `Workspace.House` and
then the whole Workspace. Anything outside the house — leftover set dressing in `Workspace.World`
— is out of the search on purpose.

### Objective nodes

| Instance | ClassName | Required attributes | Tag | Used by |
|---|---|---|---|---|
| `ObjectiveNode` | Part or Model (the prompt goes on its PrimaryPart or first part), usually the prop itself: a key, the box, the button | `ObjectiveId` (string, must match a row in `RoundConfig.Objectives`) | `JoeObjective` | ObjectiveService puts a prompt on it: a timed hold for `Hold` objectives, a keypad for `Code` ones. It validates reach, prerequisites, the required item and the code, then fires `ObjectiveCompleted` |
| `ObjectiveProp` | Any part or Model | `ObjectiveId` (string), `OnComplete` (`"Hide"` or `"Show"`) | `JoeObjectiveProp` | ObjectiveService hides (or reveals) it when that objective completes (a taken key, killed lasers) and restores it at round end |
| `CodeClue` | Part whose Front face shows the clue | `ObjectiveId` (a `Code` objective) | `JoeCodeClue` | ObjectiveService draws that round's sums on it; the answer is the two sums written one after the other |
| `Interact` | Part | — | — | `CanQuery = true`, visible. Holds the ProximityPrompt and is what the player looks at |
| `Marker` | Attachment (on `Interact`) | — | — | ObjectiveController anchors the world marker here |

### Escape points

| Instance | ClassName | Required attributes | Tag | Used by |
|---|---|---|---|---|
| `EscapePoint` | Part, in `House/Markers/Exits` | `Exit` (string: `"FrontGate"` or `"Balcony"`) | `JoeEscape` | Live in stages whose `exits` list names it, and only while someone carries Joe's secret or after it has been carried out (DoorService also unlocks every door with `KeyItem = "JoeSecret"`). EscapeService counts a living player standing within `Exits.ZoneRadius` of it for `EscapeHoldSeconds` as escaped and fires `PlayerEscaped` |
| `Interact` | Part | — | — | Prompt anchor, visible |
| `ExitPoint` | Part | — | — | The escaped player is CFramed here and becomes a spectator |

`FrontGateExit` sits at the end of the gravel drive; `BalconyExit` past the balcony door (stage 3 only).

### Sabotage targets

| Instance | ClassName | Required attributes | Tag | Used by |
|---|---|---|---|---|
| `SabotageTarget` | Part (or Model) beside furniture Joe uses | `SabotageId` (string, unique); usually also a `JoeActivityNode` so Joe visits it | `JoeSabotage` | JoeSabotageService puts a "Rig it" hold prompt on it (costs one `JoeConfig.Stun.SabotageItem` charge, or use the item from the hotbar). Joe coming within `SabotageTriggerRadius` of a rigged target is knocked down through `JoeService:Stun`, which enforces the per-round, per-player and immunity limits |
| `Interact` | Part | — | — | Prompt anchor, visible |
| `TriggerPoint` | Part | — | — | Joe must be within the sabotage radius of this part for the sabotage to land |

`ArmWhileChasing = false` marks a sabotage that only works on a Joe who is going about his routine
(pulling a chair out from under him), so it can never be used as a panic button mid-chase.

### Joe activity nodes

| Instance | ClassName | Required attributes | Tag | Used by |
|---|---|---|---|---|
| `JoeActivityNode` | Part | `ActivityId` (string, unique), `Activity` (string: `Idle`, `Sit`, `Use`, `Inspect`, `Sleep`, `Cook`, `Watch`, `Patrol`), `DwellWeight` (number), `MinDwellSeconds` (number), `MaxDwellSeconds` (number), `AnimName` (string or `""`) | `JoeActivity` | `JoeAI/ActivityPlanner` picks it; `JoeAI/Events/ActivitySpot` runs it; the client plays `AnimName` from `Assets/Joe/Animations` |

Joe stands at the part's position facing its LookVector. For `Sit`, `Sleep` and `Watch` the part is where
Joe's rig is pivoted while seated: he walks to a point just in front of it, sits using the sofa clips, and
stands back up where he came from. `Sleep` also shows the tired head. `Use`, `Cook` and `Inspect` stand
and face the part; `Patrol` stands and glances left and right; `Idle` just stands. An empty `AnimName` uses
the default for that behaviour, and a name with no matching clip falls back to `Idle`.

`DwellWeight` is the relative chance this node is chosen. The live AI does not use rooms yet: it picks from
every node within `ActivitySpotMaxDistance` by weight, skipping nodes visited in the last
`ActivitySpotCooldown` seconds, instead of choosing a `RoomGraph` room first. `ActivityId` is not read yet.

Every room a builder wants Joe to visit needs at least one `JoeActivityNode`. A room with none is
never a routine destination (it is still searchable and still pathable).

### Spawns and the car

| Instance | ClassName | Required attributes | Tag | Used by |
|---|---|---|---|---|
| `JoeSpawn` | Part | `Priority` (number) | `JoeSpawn` | JoeService CFrames the rig here at round start; highest `Priority` wins, ties random. Lives anywhere inside the house |
| `PlayerSpawn` | Part | `SpawnIndex` (number 1–4) | `JoePlayerSpawn` | RoundService seats players by index at round start. Lives in `World/SpawnCamp/PlayerSpawns`, four of them in a ring around the campfire |
| `LobbySpawn` | SpawnLocation | — | — | `Neutral = true`, `Enabled = true`. In `Lobby/Spawns`. Default respawn location |
| `Car` | Model | `CarId` (string) | `JoeCar` | JoeTripService. `PrimaryPart` must be `DriverSeat` |
| `DriverSeat` | VehicleSeat | — | — | Joe's Humanoid sits here via `:Sit()`. `Disabled = true` so players cannot occupy it |
| `CarWaypoint` | Part | `Order` (number, 1..n) | `JoeCarWaypoint` | JoeTripService tweens the car through these in `Order`. Last waypoint is off the property |
| `PowerPlantArrival` | Part | — | `JoePowerPlant` | The car's parking CFrame while Joe is `Away`. Joe's rig is parented to `ServerStorage` for the duration, so no client sees him |

### Noise, windows, lights

| Instance | ClassName | Required attributes | Tag | Used by |
|---|---|---|---|---|
| `NoiseEmitter` | Part | `EmitterId` (string, unique), `Loudness` (number 0–1), `Continuous` (boolean), `EmitterKind` (string: `Radio`, `TV`, `Machine`, `Clock`, `Pipe`) | `JoeNoiseEmitter` | StimulusService raises a `Noise` stimulus here. `Continuous = true` emitters mask player noise inside the room and are a valid distraction target |
| `Window` | Model | `WindowId` (string, unique), `Climbable` (boolean), `RoomInside` (string RoomId), `BreakLoudness` (number 0–1) | `JoeWindow` | InteractController offers a climb prompt when `Climbable`; StimulusService raises `GlassBreak` at `Frame.Position` with `BreakLoudness` |
| `Frame` | Part | — | — | The window opening. `CanCollide = false` when `Climbable` |
| `LightSource` | Model | `LightId` (string, unique), `Lit` (boolean, authored default), `Radius` (number, studs), `PlayerSwitchable` (boolean) | `JoeLight` | JoeAI.Perception's light modifier: a player inside `Radius` of a `Lit` light is easier to see; a player in an unlit room is harder. Joe reacts to a light state changing as a stimulus |
| `Bulb` | Part | — | — | Holds the `PointLight`/`SpotLight`. Visible |
| `Switch` | Part | — | — | Prompt anchor when `PlayerSwitchable`. Visible |

---

## 5. Joe's rig

`Workspace.Joe` is a Model cloned from `ReplicatedStorage.Assets.Joe.JoeRig` by `JoeService` at round
start and destroyed at round end.

| Requirement | Detail |
|---|---|
| `Humanoid` | Present. `RigType = R15`. `HumanoidDescription` is authored on the rig, not applied at runtime |
| `PrimaryPart` | `HumanoidRootPart` |
| `Head` | Present and named `Head` — `Perception` raycasts from `Head.Position`, not from the root |
| `EyePoint` | Attachment on `Head`, LookVector is Joe's gaze direction. The FOV cone is measured from this, so a rig whose head mesh faces oddly is corrected here and nowhere else |
| `GrabReach` | Attachment on `HumanoidRootPart`. The catch check measures from this point |
| `Animator` | Under `Humanoid`. Clip ids come from `Assets/Joe/Animations` by name |
| Collision | Every part `CanCollide = true` except accessories. Joe must not be `Massless` |
| Network | Joe is server-owned. `HumanoidRootPart:SetNetworkOwner(nil)` is set by `JoeService`; never let a client own him |

Joe's rig is **never** streamed out for a client in the house (see §8).

---

## 6. CollectionService tags

The complete tag list. Every tag string is prefixed `Joe` so a tag from an imported model can never
collide with one of ours.

| Tag | Applied to | Read by |
|---|---|---|
| `JoeRoom` | Room `Bounds` part | HouseService, JoeService, ZonePlus room zones |
| `JoeZone` | Lobby `QueuePad` and any non-room trigger volume | MatchmakingService |
| `JoeDoor` | Door Model | DoorService, JoeAI.Interaction, JoeAI.Locomotion path cost |
| `JoeWindow` | Window Model | InteractController, StimulusService |
| `JoeHidingSpot` | HidingSpot Model | HidingService, JoeAI.Search |
| `JoeMaterialSpawn` | MaterialSpawn part | MaterialService |
| `JoeObjective` | ObjectiveNode part or Model | ObjectiveService |
| `JoeObjectiveProp` | ObjectiveProp part or Model | ObjectiveService |
| `JoeCodeClue` | CodeClue part | ObjectiveService |
| `JoeLaser` | A laser beam part; touching it while shown raises a house-wide alarm | PuzzleService |
| `JoeAlarm` | Alarm Model that flashes when an alarm goes off | PuzzleService |
| `JoeEscape` | EscapePoint part | EscapeService |
| `JoeSabotage` | SabotageTarget Model | JoeSabotageService |
| `JoeActivity` | JoeActivityNode part | JoeAI.Routine |
| `JoeSpawn` | JoeSpawn part | JoeService |
| `JoePlayerSpawn` | PlayerSpawn part | RoundService |
| `JoeCar` | Car Model | JoeTripService |
| `JoeCarWaypoint` | CarWaypoint part | JoeTripService |
| `JoePowerPlant` | PowerPlantArrival part | JoeTripService |
| `JoeNoiseEmitter` | NoiseEmitter part | StimulusService |
| `JoeLight` | LightSource Model | JoeAI.Perception |
| `JoeSecret` | Invisible trigger volume a player discovers by standing in it | SecretService. Requires `SecretId` (string); `SecretName` (string) is what the player is told |
| `JoeSecretProp` | Part or Model hidden for the round once its secret is found (a panel that swings open) | SecretService. Requires `SecretId` |
| `JoeItemSpawn` | Invisible point on a table, shelf or floor | ItemSpawnService places `CraftingConfig.ItemSpawning.Count` ready-made tools on random points each round; the model comes from `Assets/Items/<itemId>` or a placeholder |
| `JoeHatch` | A hatch end: `HatchId` (string, shared by the pair) and `Side` (`"Top"` or `"Bottom"`) | BasementService. Its prompt moves a player to the other end; Joe takes it when he follows |
| `JoeSlideDoor` | Basement security door Model; optional `NeverArmed` (boolean) | SecurityDoorService |
| `JoeSlideLeaf` | A sliding leaf inside a `JoeSlideDoor`, with a `PathfindingModifier` (`PassThrough = true`) so Joe paths through it closed | SecurityDoorService |
| `JoeDoorAlarm` | Alarm light Model above a security door; `DoorId` names the door | SecurityDoorService |
| `JoeBoards` | Model or Part nailed over a way through: `BoardsId` (string), optional `OpensAtStage` (number; boarded shut with no prompt before it) and `GateId` (objective completed when pried) | BoardsService. A Crowbar pries it off; Joe's learned boards are made by code with the same prompt |
| `JoeLadderSpot` | Invisible Part: `LadderId` (string, shared by the pair), `Side` (`"Bottom"`/`"Top"`); the Bottom also carries `OpensAtStage` and `GateId` | LadderService. A crafted Ladder set up at the Bottom opens a climb between the two for the round |
| `JoeLadderProp` | The ladder art for a spot, `LadderId` | LadderService hides it until a Ladder is placed |
| `JoeSecretSpot` | Invisible Part on the floor where Joe's secret appears: `Stage` (number) | JoeSecretService uses the highest `Stage` not above the round's stage; stage 3 builds the vault around it |
| `JoeStageZone` | Invisible box: `OpensAtStage` (number) | StageService. Points inside it are sealed in earlier stages: nothing spawns there and Joe's routine never plans into it |
| `JoeStageSeal` | Collidable Part in the `PlayerBarrier` collision group: `OpensAtStage` (number) | StageService. Solid and visible before that stage, gone from it on |
| `JoePushable` | Chair, stool, box or crate Model (small to medium; never a door, hiding spot, objective or carryable) | PropPhysicsService. Unanchored with server ownership during a round so Joe shoves it and a hard player bump is heard; reset to its authored CFrame and anchored at round end. Gets a PassThrough `PathfindingModifier` so Joe walks into it |
| `JoeCarryable` | Small handheld prop Model (at most 6 studs and 8 parts, no scripts); optional `InteractionName`, `CarryWeight` (0.5-4), `ImpactNoise` (0.1-1; under 0.5 lands as a Drop noise, else a Throw) | WorldInteractions. Picked up and thrown in a round; returns to its authored spot at round start and end, or 120 s after a throw |
| `JoeOpaque` | Any part that must block Joe's sight even though it is not collidable | JoeAI.Perception raycast whitelist |
| `JoeSeeThrough` | Any collidable part Joe can see through (glass, railings, chain fence) | JoeAI.Perception raycast blocklist |

Code-made prompts go through `Shared/Util/PromptKit`. Prompts at one spot take separate key slots
(E, F, R, T) so none hides another, and a locked one stays visible saying what it needs.

A hiding spot faces from its `EnterPoint` toward its `ExitPoint`, flattened; `CameraPoint`'s position
is used, its rotation is not. Put the ExitPoint in front of the spot's door.

Stage attributes on existing instances:

| Attribute | On | Meaning |
|---|---|---|
| `Stage` | Lobby `QueuePad` | Which stage's queue the pad is |
| `LockedFromStage` | A `JoeDoor` authored `Locked` | The door is only locked from that stage on (the Button Room door is open in stage 2, locked in 3) |
| `OpensAtStage` | A `JoeSlideDoor` | Before that stage the door only opens for Joe (door 9 seals the basement beyond its first corridor in stage 1, the lower storey doors in stages 1-2) |
| `KeyItem = "JoeSecret"` | A `JoeDoor` | Opens once someone picks up Joe's secret (the balcony door) |

The `PlayerBarrier` collision group (registered by `COLLISION.server.luau`) collides with players but
not with Joe. The `Pushable` group collides with everything; PropPhysicsService puts live
`JoePushable` props in it. Stage boards and seals use it, with a `PathfindingModifier` (`PassThrough = true`), so the
house stays Joe's to walk while players have to open it.

`JoeOpaque` and `JoeSeeThrough` are the escape hatches for the two cases where collision and vision
disagree. Default behaviour, with neither tag: a part blocks sight when `CanCollide` and `Transparency < 0.5`.

---

## 7. Attribute convention

- Attribute names are **PascalCase**, matching the code style for saved keys.
- Types are Roblox attribute types only: `string`, `number`, `boolean`, `Vector3`, `CFrame`, `Color3`.
  There are no table attributes; a list is a comma-separated `string` with no spaces
  (`RequiredObjectives = "Fusebox,Keycard"`), split with `string.split(v, ",")`.
- Enum-like attributes are `string` and the allowed values are listed in this doc. Code validates and
  warns on an unknown value rather than falling through to a default, because a typo'd
  `SabotageKind` would otherwise silently become a no-op.
- Ids (`RoomId`, `DoorId`, `SpawnId`, ...) are `string`, lowercase-insensitive but conventionally
  PascalCase, and unique **within their kind** across the whole place.
- Numbers are authored in the unit named in [BALANCE.md](BALANCE.md): studs for distance, seconds for
  time, 0–1 for normalised loudness and weights.
- An attribute this doc lists as required must exist. Code does not invent a default for a required
  attribute; it warns and excludes the instance from its system (§10).

---

## 8. Streaming

`default.project.json` sets `Workspace.StreamingEnabled = true`. The implications are not symmetric.

**The server is never affected.** `Workspace` on the server always holds every instance, so Joe's
pathfinding, perception raycasts and room zone tests always run against the full map. No AI logic may
ever be moved to the client "because the part is there".

**The client sees a partial world.** Three consequences for the map:

| Requirement | How |
|---|---|
| Joe is always visible when he should be | `Workspace.Joe` gets `ModelStreamingMode = Persistent`. A Joe who pops in at 3 studs is worse than no Joe |
| The house shell never pops | `House/Structure` is set `ModelStreamingMode = PersistentPerPlayer` and added for the four match players by `HouseService`. Interior walls appearing late let a player see through the map |
| Perception cues match the server | `JoeAwarenessController` renders suspicion, heartbeat and directional audio from **server hints only** (`JoeHint` packet). It must never raycast at Joe or read his position to decide anything, because his parts may be unstreamed. See [JOE_AI.md](JOE_AI.md) |

Persistent or persistent-per-player, exhaustively: `Workspace.Joe`, `House/Structure`, `House/Doors`,
`Property/Exits`, and `Lobby` while the player is in the lobby. Everything else streams normally.

Set `StreamingTargetRadius` generously (a house interior is dense and small) — the value lives in
[BALANCE.md](BALANCE.md) as `Streaming.TargetRadius`.

---

## 9. Navmesh and pathfinding

Joe navigates with `PathfindingService`, computing paths with agent parameters sized to his R15 rig.
`PathfindingService` reads collision geometry plus `PathfindingModifier` objects; it does not read our tags.

### Collision rules

| Must be `CanCollide = true` | Must be `CanCollide = false` |
|---|---|
| Floors, walls, ceilings, stairs, the fence | Every marker part in §4 |
| Door `Slab` (when closed) | Door `Hinge` |
| Furniture Joe must walk around | Room `Bounds` |
| Climbable `Window.Frame` when `Climbable = false` | `Window.Frame` when `Climbable = true` |

Anything `CanCollide = false` is invisible to the navmesh, which is exactly why every marker part is
non-collidable: a marker must never carve a hole in Joe's world.

### PathfindingModifiers

A `PathfindingModifier` is a child of the part it modifies, with `PassThrough = false` and a `Label`.
The label's cost is supplied by code through `PathfindingService:CreatePath({ Costs = ... })`; the
builder only has to apply the right label.

| Label | Applied to | Cost | Why |
|---|---|---|---|
| `Door` | Door `Slab` | 2 | Joe prefers an open route but will open a door when it is meaningfully shorter |
| `Stairs` | Every stair tread and the ramp part under it | 1.5 | Nudges Joe to a flat route when one exists, without banning floor changes |
| `Furniture` | Sofas, tables, any low prop Joe can technically walk over | 4 | Joe walks around furniture instead of clambering, which is what "does not get stuck on furniture" means in practice |
| `Outdoor` | `Property/Yard` ground parts | 1.2 | Slight indoor preference so routine Joe stays in the house more than out of it |
| `Vent` | Crawl spaces and gaps sized for a player | `math.huge` | Player-only routes Joe must never attempt |


### Agent parameters

Joe's agent box is authored once in `Shared/Config/JoeConfig.luau` (`Agent.Radius`, `Agent.Height`,
`Agent.MaxSlope`, `Agent.CanJump`). Every doorway, stair and corridor the builder makes must be wider
than `Agent.Radius * 2` and taller than `Agent.Height`, or Joe cannot use it and the room becomes a safe
room by accident. Rows in [BALANCE.md](BALANCE.md).

### Reachability rule

**Every room must be reachable from every other room by `PathfindingService` with Joe's agent
parameters, treating all doors as openable.** No exceptions, including the attic and the basement. A
room Joe cannot reach is a permanent hiding place and breaks the game's core tension.

The reachability check runs at round start: `HouseService` computes a path between every pair of rooms
in `RoomGraph` and warns on each unreachable pair (§10). It is O(n²) on room count, which at ~20 rooms is
a few hundred `ComputeAsync` calls; it runs once, in Studio and in a dev-flagged server boot, not every
round in production.

---

## 10. Builder checklist

Tick these on a new house before handing it to the code lane.

1. `Workspace` has `LobbyOrigin` and `HouseOrigin` Vector3 attributes, with lobby and house at least
   4096 studs apart on X (`PowerPlantOrigin` too once the Power Plant exists).
2. The folders `Maps` requires (§2) exist. `Workspace/MatchProps` does **not** exist — code creates it.
3. RoomGraphBuilder has been run and its export pasted into `Shared/Config/RoomGraph.luau`.
4. Every `JoeRoom` part has `RoomId` + `Floor` attributes, and every `RoomId` appears in `RoomGraph`.
5. Every room in `RoomGraph` has at least one link, and Joe can reach every room.
6. Every door is in `House/Doors`, has `PrimaryPart = Hinge`, and `RoomA`/`RoomB` naming two real
   `RoomId`s that the door physically connects.
7. Every door `Slab` has a `PathfindingModifier` labelled `Door`.
8. Every stair tread carries a `Stairs` modifier; every walk-over-able prop carries `Furniture`.
9. Every room a builder wants Joe to spend time in has at least one `JoeActivityNode`.
10. At least one `MaterialSpawn` of each `Rarity` exists, spread across at least three rooms per rarity.
11. At least one `HidingSpot` per floor that has rooms, and at least four in the house total.
12. Every `ObjectiveNode`'s `ObjectiveId` matches a row in `RoundConfig.Objectives`, and every objective in
    that config has exactly one node. Every `Code` objective has a `JoeCodeClue`.
13. At least `RoundConfig.Exits.Count` `EscapePoint` parts exist past the EXIT door, and that door has
    `Locked = true`, `KeyItem = "HouseKeys"`.
14. Exactly four `PlayerSpawn` parts exist with `SpawnIndex` 1–4, and at least one `JoeSpawn`.
15. `Property/Driveway/Car` has `PrimaryPart = DriverSeat`, and `CarPath` has at least three
    `CarWaypoint` parts with contiguous `Order` values starting at 1.
16. `PowerPlant/PowerPlantArrival` exists.
17. Every marker part is Anchored, invisible, non-collidable, non-query, non-touch.
18. Every attribute this doc lists as required is present on every instance of that kind, with the right
    type, and every enum-valued attribute holds a listed value.
19. Every id attribute is unique within its kind.
20. `ModelStreamingMode` is set per §8 on `House/Structure`, `House/Doors` and `Property/Exits`.
21. Run the round-start validation in Studio (`/validateworld` via CommandService) and resolve every
    warning. A clean run prints no `[HouseService]` or `[Maps]` lines.

### Validation warnings code emits

`HouseService` validates at round start and `Maps` validates at boot. Every warning is tagged with its
module per the style rules and names the offending instance's full path.

| Condition | Warning | Severity |
|---|---|---|
| A §2 folder is missing | `[Maps] missing required folder Workspace.<path>` | Blocks the round |
| A `JoeRoom` part (and its ancestor Model) has no `RoomId` | `[HouseService] room bounds at <path> has no RoomId` | Part excluded |
| `RoomId` not in `RoomGraph` | `[HouseService] room '<id>' is not declared in RoomGraph` | Room excluded |
| `Floor` differs from the RoomGraph row | `[HouseService] room '<id>' says Floor='<a>' but RoomGraph says '<b>'` | Part excluded |
| `Floor` differs from the floor folder | `[HouseService] room '<id>' says Floor='<a>' but sits under '<b>'` | Part excluded |
| An indoor RoomGraph room has no bounds | `[HouseService] RoomGraph declares room '<id>' but the house has no bounds tagged for it` | Warn only |
| A door names a `RoomA`/`RoomB` that is not a real room | `[HouseService] door '<id>' references unknown room '<x>'` | Door excluded |
| A door Model's `PrimaryPart` is not `Hinge` | `[HouseService] door '<id>' PrimaryPart must be Hinge` | Door excluded |
| A room pair is not pathable | `[HouseService] '<a>' cannot reach '<b>'` | Blocks the round |
| No `JoeSpawn` tagged | `[JoeService] no JoeSpawn found; Joe will not spawn` | Blocks the round |
| Fewer than four `PlayerSpawn`s, or a duplicate `SpawnIndex` | `[RoundService] expected 4 PlayerSpawn parts with SpawnIndex 1-4, found <n>` | Blocks the round |
| `ObjectiveId` with no config row | `[ObjectiveService] node '<id>' has no Objectives config row` | Node excluded |
| An objective with no node | `[ObjectiveService] objective '<id>' has no ObjectiveNode in the house` | Warn only; a missing key node makes the round unwinnable |
| An enum attribute holds an unlisted value | `[<Service>] <path> has <Attr>='<v>', expected one of <list>` | Instance excluded |
| A required attribute is absent | `[<Service>] <path> is missing required attribute <Attr>` | Instance excluded |
| No `MaterialSpawn` for a rarity that a recipe needs | `[MaterialService] no <Rarity> spawn points in the house` | Warn only |
| `Car.PrimaryPart` is not a VehicleSeat | `[JoeTripService] Car PrimaryPart must be a VehicleSeat` | Trips disabled |
| `CarWaypoint` Order values not contiguous from 1 | `[JoeTripService] CarPath Order values must run 1..n` | Trips disabled |

"Blocks the round" means `RoundService` refuses to leave `Countdown` and notifies the lobby rather than
starting a broken match. "Instance excluded" means the system drops that one instance and keeps going.

---

## The basement

`Workspace/Basement` is a separate two-storey level (floors at y -104 and -123) with no physical
stairs to the house, so nothing paths into it. The `JoeHatch` pair joins it to the house: `Top` on the
Deposit Room floor, `Bottom` at the foot of a ladder in the east corridor behind door 9. Anything
below `RoundConfig.Basement.DepthY` counts as the basement.

- **Security doors.** The 14 sliding doors open for anyone within `SecurityDoors.OpenRadius` on their
  own floor, Joe included. `ArmedPerRound` of them are armed at random each round (alarm light red,
  others green); a player opening an armed door sets off a house-wide alarm. Door 9, the entrance
  from the ladder, is `NeverArmed`.
- **Joe.** An alarm below `DepthY` brings Joe down the hatch after `JoeFollowDelay`, as does chasing
  someone within `JoeFollowRadius` of the hatch they climb through (either direction). After
  `JoeReturnCalmSeconds` calm in the basement he climbs back up. He never starts a Power Plant trip
  from down there.
- **Key.** `BasementKey` sits deep in the PC room.

## Windows

All 22 windows in `House/Windows` carry the `JoeWindow` tag and `WindowId` (Window01..Window22),
`Open` and `Climbable` attributes. Each has an invisible `Frame` part (prompts attach to it and
JoeAI's noticing samples it), a `Glass` pane, and, where both sides are walkable floor, `InsideStand`
and `OutsideStand` parts. WindowService opens and closes them (a small noise), climbs players through
climbable ones by teleport, resets them closed each round, and keeps windows on sealed floors shut.
Seven are climbable today. Tunables are in `WindowsConfig`.

## Lobby

`Workspace.Leaderboards` holds one board Model per LeaderboardService board (Currency, Playtime);
LeaderboardService reads that path, not `Lobby/Boards`. `Lobby/Props` holds the lobby map: `Map`
(House, Fence, Trees, Ground, Yard), `Display` (props shown off on the shelf and above the house) and
`Lights`. `Lobby/StagePads` holds the three queue pads, built on the map's glowing pads. Each pad is a walled box
(`Walls`, invisible): walking into its `JoinPad` (in front, -Z) puts a player inside and queues them if they
may join; Leave, or losing their queue, moves them to its `ExitPoint`. The first player in is the box's host and picks
its size (1-4) and friends-only in the StartGame panel, and can press Start to go without waiting for the fill timer;
MatchmakingService enforces all three. Each `QueuePad` holds the
map's `QueueSign` BillboardGui (`Frame` → `Inside`, `TextLabel`, `Friends`); QueueZoneController only sets its text.

`Lobby/Props/Interactible` holds the stands players walk up to. Each has a `Prompt` part whose
ProximityPrompt carries a `Panel` attribute; LobbyInteractController opens that panel when it fires.
`Shop` opens the shop. `Classes` is a stage: its invisible `CharacterSpot` sits on the stage floor facing
the audience, and `CameraSpot` is the camera's CFrame while the Classes panel is open (ClassesController
puts a copy of the player's avatar on the spot). Move either part in Studio to reframe the shot.

## Stages

The house opens in three stages ([GAME_PLAN.md](GAME_PLAN.md), `RoundConfig.Stages`). Everything
that differs per stage is authored here, so changing what a stage contains is a Studio edit plus, at
most, one config row:

| What | Where | How to change it |
|---|---|---|
| Floors in play | `RoundConfig.Stages[n].floors` | Floors come from room bounds (`Rooms/<floor>`), else `RoundConfig.FloorLevels` by height |
| Basement share | `House/Markers/Stages/StageZones`, `OpensAtStage` on security doors | Resize a zone box or move the attribute to another door |
| Stairs to the middle floor | `House/Stairs/StairBoards` | `OpensAtStage` on the model |
| Ladders | `House/Markers/Stages/LadderSpots` plus the `JoeLadderProp` art | Copy a Bottom/Top pair and give it a new `LadderId` |
| Where Joe's secret is | `House/Markers/Stages/SecretSpots` | Move the part, or add one with a new `Stage` |
| Exits | `House/Markers/Exits`, `Exit` attribute | List the name in the stage's `exits` |
| Gates and keys | `RoundConfig.Objectives` (`stage` per row) plus the `JoeObjective` node in the house | A Hold row needs a node with the same `ObjectiveId` |
| Hatch padlocks | `RoundConfig.Stages[n].padlocks` | Colours map to keys in `RoundConfig.Hatch.PadlockKeys` |

Doors added for reachability (all `JoeCanUse`, unlocked): `CameraRandom1 - ThirdKeyRoom`,
`HallWay Upstairs1 - Upper Hall`, `Middle Hall - CameraRitualica` and `Backroom - Empty Room 2`.
HiddenRoom is entered from the Middle Hall corridor through `HiddenRoomBoards` (`JoeBoards`,
`BoardsId=HiddenRoom`, no `OpensAtStage` or `GateId`; a Crowbar pries it).

## Tutorial

`ServerStorage.Tutorial.PracticeHouse` is a small Model cloned per player, `TutorialSteps.HouseSpacing`
studs apart along X from the template's position. Its parts are found **by name**, never by tag, so a
clone can never feed the round's tag-driven systems:

| Name | What |
|---|---|
| `Spawn` | Where the player starts (also the template's PrimaryPart) |
| `Materials` | Folder of pickup parts, each with `MaterialId` |
| `BackBoards` | Model with a `Blocker` PrimaryPart, pried with the Crowbar |
| `Laser` | Beam across the hall; walking through it is step 4 |
| `Locker`, `LockerInside` | The hiding place, and where the player is put inside it |
| `JoeSeat`, `JoeCheck` | Where the scripted Joe sits, and where he looks after the alarm |
| `Key` | Taken in step 6 |
| `FrontDoor`, `Exit` | Unlocked with the key; standing on `Exit` ends the tutorial |
| `Restart5`, `Restart6`, `Restart7` | Where a caught or respawned player restarts a step: the marker a step names as `restart` in `TutorialSteps` (Hide 5, Crouch and Sneak 6, Escape 7). Steps without one restart at `Spawn` |

Joe in the tutorial is `ServerStorage.Tutorial.Joe` if it exists, otherwise a rig built from
`ReplicatedStorage.Assets.Joe.Visual` (the server's `JoeNPC` is invisible; clients draw the real Joe
from that visual). It walks by `Humanoid:MoveTo` and plays the Walk and Idle animations from
`Assets.Joe.Animations` on the server.
