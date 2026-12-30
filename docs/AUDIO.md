# Audio

The sound design spec. In a horror game the mix carries more of the fear than the art does, so the
mixing and tension sections below are the load-bearing part of this document — the inventory tables are
just the shopping list.

Related: [ANIMATIONS.md](ANIMATIONS.md), [BALANCE.md](BALANCE.md), [WORLD.md](WORLD.md).

**Asset ids are `TBD` throughout.** They come from Roblox uploads and are filled in as clips are
published. This is the only acceptable TBD in the doc set; every volume, distance and time below is a
real first-pass value.

## The diegetic rule

**Any sound that tells the player where Joe is must be a real positional `Sound` parented to a part in
the world, with `RollOffMode` and distances set so the falloff is the truth.** No HUD cue, no 2D pan, no
"Joe is near" beep. The player's ability to locate Joe by ear is a gameplay skill, and a non-positional
cue both cheapens it and lies when Joe is behind a wall.

Three consequences that are not negotiable:

- Joe's footsteps, breathing, humming and door sounds are parented to parts on **Joe's rig or the prop
  he touched**, never played through `SoundService`.
- The chase music is the one exception, and it is deliberately **non-directional** — it tells you *that*
  you are being chased, not *where from*. Music never substitutes for the footsteps.
- The client-side suspicion meter in `JoeAwarenessController` is a readability aid for new players. It
  must never be the first or the only signal; the audio always arrives first.

## Playing sounds

- One-shots and loops go through `SFXController` (client), reached from anywhere with
  `Shared/Util/Sfx.luau`: `Sfx.Play(name, volume?)` and `Sfx.PlayAt(name, where, volume?)`. Both are
  nil-safe and `pcall`'d, so a missing sound never breaks the caller.
- The library is `SoundService.SoundEffects`, looked up by name. Registration data lives in
  `Shared/EffectRegistry.luau` (`SoundId`, `Volume`, `PitchRange`, `Looped`, `RollOffMax`).
- Server code names an effect through `EffectService`, e.g. `EffectService:PlayAt("JoeGrab", model)`.
  The server never plays a sound itself; it names one and the clients play it.
- Music is `MusicController` (config `MusicConfig`): a lobby track, and in a round the Tension_Bed,
  Tension_Pulse and Tension_Chase layers from `SoundService.Music` cross-faded by Joe's state and
  distance, plus stingers on round start, alert, loss and escape. Sound effects are the Sounds in
  `SoundService.SoundEffects`, played by `SFXController` and routed to the category SoundGroups under
  `SoundService.SfxGroup` (Ambience, JoeSFX, WorldSFX, PlayerSFX, UI).
- Gameplay sounds are cued from game events in one place, `SoundCueService` (pickups, crafts,
  padlocks, the hatch, catches, escapes, stuns); alarms play from `PuzzleService:RaiseAlarm`.
- `Settings.Music` and `Settings.SFX` are mirrored through `PlayerData` and applied as **SoundGroup
  volumes**, not as start-time checks, so a toggle silences loops that are already playing.

### Permissions

Custom audio loads only in experiences owned by the same user or group that uploaded it. If the
universe changes owner, every custom sound must be re-uploaded. The runtime console is the source of
truth: play through and watch for `User is not authorized to access Asset`.

## Mixing

### Group structure

Six `SoundGroup`s under `SoundService`, created at boot by `SFXController`. Every sound in the game is
parented to exactly one. A sound with no group is a bug.

| SoundGroup | Base volume | Contents | Player setting |
|---|---|---|---|
| `Music` | 0.55 | Lobby music, the tension layers, round stingers | `Settings.Music` |
| `Ambience` | 0.40 | Room beds, wind, power plant hum, floorboard settle | `Settings.SFX` |
| `JoeSFX` | 1.00 | Everything emitted by Joe or by Joe's car | `Settings.SFX` |
| `WorldSFX` | 0.70 | Doors, impacts, containers, objectives, traps | `Settings.SFX` |
| `PlayerSFX` | 0.65 | Local and remote player footsteps, breathing, crafting, items | `Settings.SFX` |
| `UI` | 0.50 | Clicks, purchases, unlocks, notifications | `Settings.SFX` |

`JoeSFX` sits at 1.00 on purpose: it is the reference level and everything else is mixed against it.
Joe is never quieter than the room he is in.

### Ducking

Ducking is applied by `SFXController` as a tween on the target group's `Volume`, never by stopping or
restarting a sound. Ducks stack multiplicatively and the lowest wins; each has an attack and a release.

| Trigger | Ducked group | To | Attack | Release | Why |
|---|---|---|---|---|---|
| Chase music active | `Ambience` | ×0.25 | 0.4s | 2.0s | The room bed would fight the music and mask Joe's steps |
| Chase music active | `WorldSFX` | ×0.70 | 0.4s | 1.5s | Props stay audible but stop competing |
| Chase music active | `JoeSFX` | ×1.00 | — | — | **Never ducked.** Chase is exactly when his position matters most |
| Hidden in a hiding spot | `Ambience` | ×0.30 | 0.6s | 0.8s | Muffled, enclosed |
| Hidden in a hiding spot | `WorldSFX` | ×0.35 | 0.6s | 0.8s | Muffled |
| Hidden in a hiding spot | `PlayerSFX` | ×0.50 | 0.6s | 0.8s | Own breathing stays, own footsteps are gone anyway |
| Hidden in a hiding spot | `JoeSFX` | ×0.90 | 0.6s | 0.8s | The one thing you strain to hear. Barely touched. |
| Downed | `Ambience`, `WorldSFX` | ×0.40 | 0.5s | 1.0s | Tunnel-vision effect paired with the vignette |
| Downed | `Music` | ×0.60 | 0.5s | 1.0s | Room for the heartbeat |
| Round-end stinger | all but `Music` and `UI` | ×0.20 | 0.2s | 1.5s | The stinger lands clean |
| Any modal panel open in the lobby | `Ambience` | ×0.50 | 0.3s | 0.3s | Focus |

The hiding duck is the single most important one in the game: it must make the player feel sealed in
while leaving Joe's footsteps almost untouched, so the whole tension of hiding is listening to him
approach and pass.

### Rolloff

| Mode | Used for | `RollOffMinDistance` | `RollOffMaxDistance` |
|---|---|---|---|
| `InverseTapered` | Joe's footsteps, breathing, humming | 6 | 70 |
| `InverseTapered` | Player footsteps (heard by others) | 4 | 45 |
| `Inverse` | Door creaks, impacts, glass | 5 | 60 |
| `Inverse` | Objective and container interactions | 4 | 35 |
| `Linear` | Room ambience beds | 0 | room radius + 8 |
| `Linear` | Power plant hum, outdoor wind | 0 | 200 |
| `InverseTapered` | Car engine | 10 | 300 |
| 2D (no emitter) | Music, stingers, UI, local player breathing | — | — |

`InverseTapered` is the default for anything that must be *located*: it holds a usable level out to the
max distance and then goes to silence, which is what makes ear-tracking Joe through a house possible.
`Inverse` drops off faster and is right for one-shot props that should not carry between floors.

**Rolloff distances are derived, not hand-picked.** Joe's footstep `RollOffMaxDistance` and the
`StimulusService` hearing radius for a player's footstep must come from the same
`Shared/Config/JoeConfig.luau` values, read through `Shared/Util/StimulusKit.luau`. If a player can hear
Joe from further than Joe can hear them, or vice-versa, that asymmetry is a design decision recorded in
[BALANCE.md](BALANCE.md), never an accident of two hand-typed numbers.

## The tension system

Music is layered, not switched. Four stems, all the same tempo and key, all started together at the
round start and held at volume 0. A music controller (not built yet) cross-fades their volumes; no stem is ever
stopped and restarted mid-round, because a restart loses phase and the layers smear.

| Layer | What it is | Faded in when | Fade time |
|---|---|---|---|
| `Tension_Bed` | A low sustained drone, almost sub-bass | Round start, always at 0.35 | 3.0s |
| `Tension_Pulse` | A slow pulse, one hit per bar | Joe's state is `Suspicious`, **or** Joe is within 40 studs in any state | 1.5s |
| `Tension_Strings` | Rising dissonant strings | Joe's state is `Chase` | 0.35s |
| `Tension_Perc` | Driving percussion | Joe's state is `Chase` **and** he has had line of sight within the last 2s | 0.25s |

Fade-outs are always slower than fade-ins: `Tension_Perc` and `Tension_Strings` fade out over **2.5s**,
`Tension_Pulse` over **4.0s**. The music relaxing more slowly than it tightens is what makes a near-miss
feel like a near-miss instead of a switch flipping off.

The client drives this from the `JoeHint` packet plus its own distance measurement to Joe's rig.
The state comes from the server; the distance is local and needs no packet. **The client decides nothing
about gameplay here** — it only chooses volumes.

`Away` is its own case: when Joe departs for the power plant, all layers but `Tension_Bed` fade to 0
over 4.0s and `Tension_Bed` drops to 0.15. The house going quiet is the reward, and the player should
notice it without being told.

`Joe_AlertStinger` fires once on `Suspicious` → `Chase`, on top of the layers, 2D, and is the only
non-positional sound allowed to signal Joe's state. It is a punctuation mark on `Joe_AlertTurn`, not a
substitute for it.

## Joe

| Name | SoundGroup | Rolloff | Volume | Looped | Trigger |
|---|---|---|---|---|---|
| `Joe_Footstep_Wood` | JoeSFX | InverseTapered 6/70 | 0.85 | no | Footstep keymarker, surface `Wood`/`WoodPlanks` |
| `Joe_Footstep_Carpet` | JoeSFX | InverseTapered 6/55 | 0.55 | no | Surface `Fabric`. Quieter on purpose — carpeted rooms are where he sneaks up on you |
| `Joe_Footstep_Concrete` | JoeSFX | InverseTapered 6/80 | 0.90 | no | Surface `Concrete`/`Brick`, basement and garage |
| `Joe_Footstep_Tile` | JoeSFX | InverseTapered 6/75 | 0.90 | no | Surface `Marble`/`Slate`, kitchen and bathroom |
| `Joe_Footstep_Grass` | JoeSFX | InverseTapered 6/50 | 0.50 | no | Surface `Grass`/`Ground`, outdoors |
| `Joe_Footstep_Stairs` | JoeSFX | InverseTapered 6/80 | 0.95 | no | Parts tagged `Stairs`; the loudest step in the game, it is a floor-change warning |
| `Joe_Run_Footstep_*` | JoeSFX | InverseTapered 8/90 | 1.00 | no | Same surface set at chase speed; heavier sample, not a pitched-up walk |
| `Joe_Breath_Calm` | JoeSFX | InverseTapered 4/25 | 0.35 | yes | `Idle`, `Routine` |
| `Joe_Breath_Heavy` | JoeSFX | InverseTapered 5/40 | 0.70 | yes | `Chase`, `Search`; carries further than the calm loop |
| `Joe_Hum` | JoeSFX | InverseTapered 8/55 | 0.55 | yes | `Routine`, started on a 25% roll per activity |
| `Joe_Whistle` | JoeSFX | InverseTapered 8/65 | 0.60 | yes | `Routine`, the other 25%. Carries further than humming — the "he's upstairs" cue |
| `Joe_Mutter_Search` | JoeSFX | InverseTapered 5/40 | 0.65 | no | One line on arrival at each search waypoint, 4 variants |
| `Joe_Grunt_Suspicious` | JoeSFX | InverseTapered 5/45 | 0.70 | no | Entering `Suspicious` |
| `Joe_AlertShout` | JoeSFX | InverseTapered 8/90 | 1.00 | no | Entering `Chase`; positional, pairs with `Joe_AlertTurn` |
| `Joe_AlertStinger` | Music | 2D | 0.75 | no | Same moment, non-positional punctuation |
| `Joe_GiveUp` | JoeSFX | InverseTapered 5/45 | 0.60 | no | `Search` → `Routine`; an audible sigh, the all-clear |
| `Joe_DoorOpen` | JoeSFX | Inverse 5/60 | 0.70 | no | `Joe_OpenDoor` `DoorMove` marker |
| `Joe_DoorClose` | JoeSFX | Inverse 5/60 | 0.70 | no | `Joe_CloseDoor` |
| `Joe_DoorSlam` | JoeSFX | Inverse 6/85 | 1.00 | no | `Joe_SlamDoor` during a chase |
| `Joe_Grab` | JoeSFX | Inverse 4/40 | 1.00 | no | `Joe_Grab` `Catch` marker |
| `Joe_StunImpact` | JoeSFX | Inverse 4/50 | 0.95 | no | Sabotage lands |
| `Joe_Knockdown` | JoeSFX | Inverse 4/50 | 0.90 | no | Knockdown sabotage; body hitting the floor |
| `Joe_Recover_Grunt` | JoeSFX | InverseTapered 5/40 | 0.70 | no | `Joe_Recover` start; the "he's getting up" warning |
| `Joe_PickUpObject` | JoeSFX | Inverse 4/30 | 0.55 | no | `Joe_PickUp` |
| `Joe_Car_Start` | JoeSFX | InverseTapered 10/300 | 0.90 | no | `Joe_EnterCar` `Seated` marker |
| `Joe_Car_Drive` | JoeSFX | InverseTapered 10/300 | 0.80 | yes | Car in motion, pitch mapped to speed |
| `Joe_Car_Depart` | JoeSFX | InverseTapered 10/300 | 0.85 | no | Car leaves the property; audible from anywhere inside the house |
| `Joe_Car_Arrive` | JoeSFX | InverseTapered 10/300 | 0.90 | no | Car returns; **the single most important warning sound in the game** |
| `Joe_Car_DoorShut` | JoeSFX | Inverse 6/90 | 0.85 | no | `Joe_ExitCar` `Unseated` marker |

Footsteps are fired from `KeyframeMarker`s named `FootstepL` / `FootstepR` on the walk and run clips, not
from a timer, so a retimed gait stays in sync. The surface comes from
`Humanoid.FloorMaterial`, with the `Stairs` tag overriding it.

`Joe_Car_Arrive` must be audible in every interior room. That is intentional and is why its max distance
is 300: the power plant window closing without warning is unfair, and the sound of the car is the fair
warning.

## Environment

| Name | SoundGroup | Rolloff | Volume | Looped | Trigger |
|---|---|---|---|---|---|
| `Amb_House_General` | Ambience | Linear 0/60 | 0.30 | yes | Default interior bed, house-wide |
| `Amb_Room_Kitchen` | Ambience | Linear 0/28 | 0.25 | yes | Fridge hum, dripping tap |
| `Amb_Room_Basement` | Ambience | Linear 0/30 | 0.35 | yes | Low drone, water, distant pipes. The most oppressive bed. |
| `Amb_Room_Attic` | Ambience | Linear 0/25 | 0.28 | yes | Wind through boards, occasional creak |
| `Amb_Room_Garage` | Ambience | Linear 0/28 | 0.22 | yes | Tools settling, faint electrical buzz |
| `Amb_Room_Bathroom` | Ambience | Linear 0/20 | 0.20 | yes | Tap drip, tile reverb tail |
| `Amb_Outdoor_Wind` | Ambience | Linear 0/200 | 0.35 | yes | Anywhere outside the house shell |
| `Amb_PowerPlant_Hum` | Ambience | Linear 0/200 | 0.40 | yes | Near the power plant; also a distant landmark cue from the property |
| `Amb_Clock_Tick` | Ambience | Inverse 3/18 | 0.30 | yes | The hallway clock. A metronome the player unconsciously times Joe against. |
| `Env_Floorboard_Creak` | WorldSFX | Inverse 4/45 | 0.75 | no | A player steps on a part tagged `Creaky`. **Raises a stimulus.** |
| `Env_Door_Creak_Open` | WorldSFX | Inverse 5/55 | 0.65 | no | Any door opened slowly by a player |
| `Env_Door_Creak_Close` | WorldSFX | Inverse 5/55 | 0.60 | no | Door closed by a player |
| `Env_Door_Slam` | WorldSFX | Inverse 6/80 | 1.00 | no | Door released fast, or a player sprints through. **Loud stimulus.** |
| `Env_Door_Locked` | WorldSFX | Inverse 3/20 | 0.55 | no | Failed open on a locked door; quiet, raises no stimulus |
| `Env_Door_Unlock` | WorldSFX | Inverse 3/25 | 0.60 | no | A crafted key or tool unlocks a door |
| `Env_Impact_Wood` | WorldSFX | Inverse 4/50 | 0.70 | no | Prop with material `Wood` hits something |
| `Env_Impact_Metal` | WorldSFX | Inverse 4/60 | 0.80 | no | Material `Metal` |
| `Env_Impact_Glass` | WorldSFX | Inverse 5/75 | 0.95 | no | Glass breaking. The loudest environmental stimulus. |
| `Env_Impact_Cloth` | WorldSFX | Inverse 3/25 | 0.40 | no | Soft props; near-silent by design, the stealthy thing to knock over |
| `Env_Container_Open` | WorldSFX | Inverse 3/28 | 0.50 | no | Drawer, cabinet, box searched |
| `Env_Container_Rummage` | WorldSFX | Inverse 3/25 | 0.45 | yes | Held while searching a container |
| `Env_Hide_Enter` | WorldSFX | Inverse 3/20 | 0.55 | no | `Player_HideEnter` |
| `Env_Hide_Exit` | WorldSFX | Inverse 3/20 | 0.55 | no | `Player_HideExit` |
| `Env_Hide_Muffle` | Ambience | 2D | 0.30 | yes | Started for the hidden player only, alongside the hiding duck |
| `Env_Trap_Trigger` | WorldSFX | Inverse 4/55 | 0.85 | no | A trap or sabotage rig fires |
| `Env_Objective_Complete` | WorldSFX | Inverse 4/30 | 0.70 | no | `GameEvents.ObjectiveCompleted` |
| `Env_Secret_Found` | WorldSFX | Inverse 3/25 | 0.75 | no | `GameEvents.SecretFound`; a warm chime against the cold mix |

Room beds are driven by `ZonePlus` zones over the room volumes declared in
`Shared/Config/RoomGraph.luau`, cross-faded over **1.2s** on entry and exit. Two beds may overlap during
the fade; three may not, so doorway zones must not be nested.

### Floorboard creaks as a mechanic

`Env_Floorboard_Creak` is not decoration. Parts tagged `Creaky` are placed deliberately on the routes
between objectives, so moving fast on a good route is loud and moving slow on a bad route is quiet.
Stepping on one raises a stimulus through `StimulusService` at the part's position with a loudness
matching the sound's max distance. The rule: **every environmental sound loud enough for a player to
hear across a room is loud enough for Joe to hear too, using the same number.** If a sound is audible and
does not raise a stimulus, players learn to ignore audio, and the whole mix stops mattering.

## Player

| Name | SoundGroup | Rolloff | Volume | Looped | Trigger |
|---|---|---|---|---|---|
| `Ply_Step_Walk_<Surface>` | PlayerSFX | InverseTapered 4/45 | 0.55 | no | Walking; surface set matches Joe's |
| `Ply_Step_Run_<Surface>` | PlayerSFX | InverseTapered 5/70 | 0.85 | no | Sprinting. Raises a stimulus every step. |
| `Ply_Step_Crouch_<Surface>` | PlayerSFX | InverseTapered 2/18 | 0.25 | no | Crouch-walking. Raises no stimulus — this is what crouching buys. |
| `Ply_Breath_Calm` | PlayerSFX | 2D (local only) | 0.25 | yes | Default, local player |
| `Ply_Breath_Tense` | PlayerSFX | 2D (local only) | 0.45 | yes | Joe within 35 studs, or `Suspicious` |
| `Ply_Breath_Panic` | PlayerSFX | 2D (local only) | 0.70 | yes | Joe in `Chase` with line of sight |
| `Ply_Breath_Held` | PlayerSFX | 2D (local only) | 0.35 | yes | Hidden with Joe within 15 studs; strained, almost silent |
| `Ply_Heartbeat` | PlayerSFX | 2D (local only) | 0.60 | yes | Joe within 20 studs; BPM scales 60→130 across 20→4 studs |
| `Ply_Stamina_Gasp` | PlayerSFX | InverseTapered 3/25 | 0.65 | no | Stamina hits zero |
| `Ply_Exhausted` | PlayerSFX | InverseTapered 3/22 | 0.50 | yes | Held while stamina is at zero, under `Player_Exhausted` |
| `Ply_Pickup_Material` | PlayerSFX | Inverse 3/22 | 0.50 | no | Material pickup accepted |
| `Ply_Craft_Loop` | PlayerSFX | Inverse 3/28 | 0.55 | yes | Held for the recipe's craft seconds, under `Player_CraftLoop` |
| `Ply_Craft_Success` | PlayerSFX | Inverse 3/30 | 0.70 | no | Craft completed |
| `Ply_Craft_Fail` | PlayerSFX | Inverse 2/15 | 0.45 | no | Craft rejected; quiet, so a mistake is not a death sentence |
| `Ply_UseItem` | PlayerSFX | Inverse 3/28 | 0.60 | no | `Player_UseItem` |
| `Ply_Throw` | PlayerSFX | Inverse 3/25 | 0.55 | no | `Player_Throw` `Release` marker |
| `Ply_Sabotage_Apply` | PlayerSFX | Inverse 4/40 | 0.75 | no | `Player_Sabotage` `Apply` marker |
| `Ply_Vault` | PlayerSFX | Inverse 3/30 | 0.60 | no | `Player_VaultWindow` / `Player_ClimbUp` |
| `Ply_Downed` | PlayerSFX | Inverse 4/40 | 0.80 | no | Caught with teammates alive |
| `Ply_Downed_Loop` | PlayerSFX | Inverse 3/25 | 0.45 | yes | Held while downed; how teammates locate you |
| `Ply_Revive_Loop` | PlayerSFX | Inverse 3/25 | 0.50 | yes | Held during a revive |
| `Ply_Revive_Success` | PlayerSFX | Inverse 3/30 | 0.75 | no | Revive completed |
| `Ply_Escape` | PlayerSFX | Inverse 4/45 | 0.85 | no | Escape accepted at an exit |

Breathing and the heartbeat are **2D and local-only**. They describe the local player's fear, not a
world position, and broadcasting them would let a hidden player's panic give them away through a wall —
which reads as a bug, not as tension. Remote players' footsteps are positional; their breathing is not
played at all.

Breathing layers cross-fade over **0.8s** in and **2.0s** out, on the same slower-to-relax principle as
the music.

## UI

| Name | SoundGroup | Rolloff | Volume | Looped | Trigger |
|---|---|---|---|---|---|
| `Music_Lobby` | Music | 2D | 0.45 | yes | In the lobby, stopped on round start |
| `UI_Click` | UI | 2D | 0.45 | no | Every `GuiButton`, bound once by `SFXController` |
| `UI_Open` | UI | 2D | 0.50 | no | Panel opens |
| `UI_Close` | UI | 2D | 0.50 | no | Panel closes |
| `UI_Hover` | UI | 2D | 0.20 | no | Pointer enters a button (desktop only) |
| `UI_Purchase` | UI | 2D | 0.75 | no | Shop purchase succeeds |
| `UI_Error` | UI | 2D | 0.55 | no | Purchase or action rejected |
| `UI_Unlock` | UI | 2D | 0.85 | no | Class or cosmetic unlocked |
| `UI_Currency_Tick` | UI | 2D | 0.35 | no | Per tick of the currency counter animation |
| `UI_Notification` | UI | 2D | 0.50 | no | Toast appears |
| `UI_Quest_Complete` | UI | 2D | 0.70 | no | A challenge becomes claimable |
| `UI_Rank_Up` | UI | 2D | 0.90 | no | Prestige tier gained |
| `UI_Queue_Join` | UI | 2D | 0.50 | no | Entered the matchmaking queue |
| `UI_Queue_Ready` | UI | 2D | 0.80 | no | Party full, countdown begins |
| `Stinger_RoundStart` | Music | 2D | 0.80 | no | Countdown ends, round begins |
| `Stinger_Escape` | Music | 2D | 0.90 | no | This player escaped |
| `Stinger_RoundWin` | Music | 2D | 0.95 | no | Round ends with at least one escape |
| `Stinger_RoundLose` | Music | 2D | 0.95 | no | All players caught, or the timer expired |
| `Stinger_Caught` | Music | 2D | 0.85 | no | This player caught with no teammates left |

`Music_Lobby` fades out over **1.5s** on round start and back in over **2.0s** on return to the lobby.
Round stingers duck everything but `Music` and `UI` (see the ducking table) and do not overlap: a second
stinger requested while one is playing replaces it.

## Registry

Filled in as clips are uploaded. Add the row before the id goes into code.

| Name | SoundGroup | Id | Variants | Notes |
|---|---|---|---|---|
| | | | | |

## Wishlist

Highest impact first. Move a row into the tables above once it is wired in.

- [ ] Joe's footstep set — the whole stealth loop is unplayable without it
- [ ] `Joe_Car_Arrive` and `Joe_Car_Depart` — the power plant window is unreadable without them
- [ ] The four tension layers
- [ ] `Joe_AlertShout` + `Joe_AlertStinger`
- [ ] Player footstep set by stance and surface
- [ ] Room ambience beds
- [ ] `Env_Floorboard_Creak` and the door set
- [ ] Breathing and heartbeat layers
- [ ] UI and round stingers
