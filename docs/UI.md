# UI spec

The contract between the interface in Studio and the client code. Every `ScreenGui`, frame, button and
attribute a controller looks up is named here. A builder who follows this file produces a GUI tree the
controllers drive with no code change; a coder who follows this file never invents a new panel shape.

Every name is **exact and case-sensitive**. Controllers resolve instances with `FindFirstChild` or with
`UIKit.Resolve`/`UIKit.Panel` along the path shown, never with a recursive name search.

Companion docs: [WORLD.md](WORLD.md) for the world-side instance contracts, [BALANCE.md](BALANCE.md)
for tunables, [AUDIO.md](AUDIO.md) for sound names, [MONETIZATION.md](MONETIZATION.md) for the store
catalogue, [ROADMAP.md](ROADMAP.md) for which lane owns which controller.

---

## 1. Ownership

**Nothing under `StarterGui` is in this repo.** `default.project.json` maps `ReplicatedFirst`,
`ReplicatedStorage`, `ServerScriptService`, `ServerStorage`, `StarterPlayer` and `Workspace` — there is
no `StarterGui` entry and no `src/StarterGui/`. Every `ScreenGui` a controller reaches for is authored
live in the place file and is edited in Studio, not here.

The same is true of two other trees controllers read:

| Tree | Owner | Read by |
|---|---|---|
| `StarterGui/*` | Studio (place file) | every UI controller |
| `SoundService.SoundEffects`, `SoundService.Music` | Studio (`SoundService` is `$className` only, no `$path`); not authored yet | SFXController, SettingsController |

This split is the single biggest source of silent UI failure: a renamed frame in Studio breaks a
controller with nothing in the diff. Every controller below therefore **degrades rather than errors** —
it warns once with its module tag and goes idle. A controller that hard-errors on a missing frame is a
bug.

Controllers only display. A controller may draw the suspicion meter; only the server decides whether
Joe saw you.

---

## 2. PlayerGui layout

```
PlayerGui
├─ HUD (ScreenGui)                 the always-on rail set. Never closed, only hidden.
│  ├─ LeftButtons (Frame)          ButtonStore and the rest of the left rail
│  │  └─ ButtonStore (GuiButton)
│  ├─ TopButtons (Frame)
│  ├─ ButtonDoubles (Frame)
│  ├─ Quests (Frame)               the quest rail
│  │  └─ QuestTemplate (Frame)     cloned per quest row; the template itself stays hidden
│  ├─ Boosts (Frame)               one child per boost/gamepass badge, each with a GamePassId attribute
│  │  └─ Percentage (TextLabel)
│  ├─ FriendBoost (Frame)          friends-in-server boost; may instead be named ButtonInvite
│  │  └─ Boost (TextLabel)
│  ├─ Currencys (Frame)
│  │  └─ Bananas (Frame)           currency counter — see §6, the name is FoodTruck residue
│  │     └─ Icon (ImageLabel)
│  ├─ Toast (Frame)                toast template, cloned by NotificationController
│  └─ OfflineText (Frame)          fallback toast template
├─ Settings (ScreenGui)            not authored; the panel lives in `Main`, see §7
└─ ScreenOrientation              set to LandscapeSensor at runtime; touch devices only
```

Panels may live in any of three homes and `UIKit.Panel` accepts all of them: their own top-level
`ScreenGui`, nested as `HUD.Center.<Name>` / `HUD.Centre.<Name>`, or as a Frame under the in-match
`Main` ScreenGui. Pick one per place file and stay consistent.

### Runtime-created ScreenGuis

These are built in code and must **not** be authored in Studio, or there will be two.

| Name | DisplayOrder | Created by | Shown when |
|---|---|---|---|
| `Notifications` | 5000 | NotificationController | a `Notify` packet arrives |
| `AdminPanel` | 9999 | AdminPanelController | the local player is an admin |
| `PerfDebugOverlay` | 9999 | PerfDebugController | Studio only |
| `SoundDebugOverlay` | — | SFXController | disabled by default |
| `StreamingPause` | 900 | StreamingPauseController | the client is streaming an area in |
| `UIAnimDim` | — | UIAnim | any panel opens (backdrop) |
| `JoeRuntimeGui` | — | `StarterPlayerScripts/JoeRuntime` | always (holds `InteractionHint`) |
| `HidingButtons` | 5 | HidingController | hidden: the E Leave and Q Peek keycap buttons; every other ScreenGui is put away by `UiCurtain` |
| `HidingVignette` | 4 | HidingController | hidden: black edges that fade in with the darkening |
| `BreathCheck` | 20 | BreathController | Joe is checking the player's spot: the hold-your-breath bar |
| `GameInfo` | 50 | GameInfoController | the topbar "i" icon opens it (a `HUDController` panel) |
| `LoadingScreen` | 1000 | `ReplicatedFirst/LoadingHandler` | joining, until the reveal; see §6 |
| `TransitionWipe` | 850 | TransitionController | round start/end, a catch, the tutorial, any other long teleport; see §6 |

---

## 3. The panel contract

Every openable panel has the same shape, because `UIKit.Panel` is the only resolver and
`HUDController` is the only thing allowed to change panel visibility.

```
<PanelName> (ScreenGui)
└─ Frame
   ├─ Header (Frame)               may instead be named BACKGROUND
   │  └─ ButtonExit (GuiButton)    may instead be named Close
   └─ Content (Frame)              may instead be named HOLDER
      └─ ScrollingFrame            ClipsDescendants is forced true by UIKit.Panel
```

`UIKit.Panel(playerGui, name, timeout?)` returns `{ Gui, Frame, Header, Content, ButtonExit }` or nil.
A controller that gets nil warns once and runs headless.

**`HUDController` owns panel visibility.** It registers each panel in `PANEL_NAMES` with `UIAnim`,
wires its exit button, and wires its opener: a wrapper in `Main.Left` or `Lobby.Buttons` **named after the panel**. A panel
added to `PANEL_NAMES` therefore gets its open/close motion, its X, its button and the exclusivity rule
with no further code. Others reach it through `OpenPanel` / `ClosePanel` / `TogglePanel` /
`CloseAllPanels` / `IsPanelOpen` / `SetPanelsLocked`; no other controller opens or closes a panel, they
fill one they are handed. A panel that is missing from the place file gets a named warning.

**Opening one panel closes every other one.** `Settings`, `Inventory`, `Crafting` and `Spectate` are all
registered, so they can never stack — `InventoryController` and `CraftingController` delegate their
`IsOpen`/`SetOpen`/`Toggle` here rather than touching `.Visible`. The HUD itself is not a panel: the hotbar and
the button strip stay up behind whatever is open, which is the point — you read the inventory with the
hotbar still in view. HUD chrome that should NOT share the screen with a menu says so through
`UIAnim.Chrome(obj, shouldShow)`: it shows the object when `shouldShow()` holds and no menu is up, and
hands back the refresh to call when the controller's own half changes. The hunger bar (answered), the
spectate strip (spectating) and the leave button (in a match) are all one line of it. `Main.StartGame` is deliberately NOT registered: no
controller owns it yet, and registering it would hide it at startup with nothing able to bring it back.

The end-of-round screen is modal rather than exclusive: it calls `SetPanelsLocked(true)`, which closes
everything and refuses to open anything until it is dismissed.

`HudKit` no longer has `SetOpen`/`IsOpen`. They were the "flip `.Visible` yourself" path, and leaving
them there invited a second owner for a frame `HUDController` already owns.

Motion comes from `UIAnim`: the panel rises and pops in, its rows cascade in behind it, the world blurs
and dims, and closing reverses it. Nothing about that is per-panel — registering is the whole cost.

`UIAnim` is where new motion belongs: `Open`/`Close`/`Snap` for panels, `Stagger` for a list,
`Stamp` for one element landing onto its resting scale (over 1× slams down, under 1× grows in),
`Pulse`, `Shake`, `Hold`, `Fade`. Compose a screen out of those with staggered delays rather than
hand-rolling tweens in a controller.

**Selecting and holding.** `UIAnim.Hold(obj, held, scale?)` is the "this one is active" state: a pop up
to `scale`, a slow breathe for as long as it stays held, and a settle back to rest on release. Scale
only, so it is safe on anything a `UIListLayout` positions. Any "active item" UI should call `Hold`
rather than grow its own. The hotbar is the exception on purpose: its held slot lifts and brightens
instead of breathing, so it reads at a glance without moving under the player's eye.

### The hotbar

`Main.Hotbar` is only a placement frame: `HotbarController` clears whatever is authored inside it and
builds the row in code, and `HungerController` reads the frame's `Position` for its resting line. Do not
author slots in Studio.

```
Main.Hotbar (Frame)                authored: position only
└─ Row (Frame)                     built; shown while the player carries anything
   ├─ 1 .. ItemCapacity (Frame)    one square slot per carry slot (CraftingConfig.Carry.ItemCapacity)
   │  └─ Plate                     dark plate + cream outline; lifts 6 px and brightens when held
   │     ├─ Charge                 red fill rising from the bottom while a throw winds up
   │     ├─ Icon                   the recipe's Icon, or the ItemPreview model when Icon is ""
   │     ├─ Number                 the slot key, keyboard only; red on the held slot
   │     ├─ Pips                   one dot per charge for multi-use items, spent ones hollow
   │     └─ Button                 tap/click: hold or put away; long-press on touch: drop
   ├─ ButtonL1, ButtonR1           gamepad glyphs (GetImageForKeyCode), shown with two or more items
   ├─ UseHeld (TextButton)         touch only, while something is held: Use / Eat / Throw
   └─ ItemName (TextLabel)         fades in above the row on a switch, then out
```

Slots are square, 8.5% of the screen height clamped to 44-84 px, and the row's bottom edge sits inside
the TV-safe 5%. Empty slots are faint outlines; the whole row goes away when nothing is carried, which is
when the hunger bar drops to the hotbar's line.

**Controls.** A number key (or clicking a slot) takes that item into the hand; the same key puts it
away. The mouse wheel and gamepad L1/R1 cycle through the carried items and wrap (the wheel is taken
from camera zoom only while something is carried and no menu is open). Left click, gamepad R2, or the
touch `UseHeld` button uses the held item (eating, for food). Backspace or D-pad left drops it, as does
a long press on a touch slot; G and D-pad down stay with the secret and world-prop drop. Switching has a
`HotbarConfig.SwitchCooldown` so spam cannot outrun the `HoldItem` packet; the server stays the
authority on what is held and carried.

**Throwing.** Items whose `Use` is listed in `HotbarConfig.Throw.Uses` (Noise Maker, Smoke Can) charge:
pressing starts the wind-up, releasing throws. Power is the hold time over `Throw.ChargeSeconds`,
0 to 1, and goes to the server as `power` in the `UseItem` payload; `CraftedItemService` clamps it
(missing means 1) and lands the noise between `Throw.MinDistance` and `Throw.MaxDistance`. While winding
up the controller sets `ThrowCharging` and `ThrowCharge` on the LocalPlayer for the held-item visuals.
Opening a menu, dying, putting the item away or picking up a world prop cancels the wind-up.

Item input is ignored while a TextBox has focus, while the hotbar is hidden by `SetHidden` or the
player is dead, while a panel is open (slot taps still work), and while the character carries a world
prop (`CarryingProp`). `HeldItemService` (packet `HoldItem`) shows the held model in the right hand for
everyone; the server still checks the item is carried on every use.

**In the hand.** Third person: the model is welded in the fist at `HoldingConfig.ThirdPerson` size, with
the stock tool pose. First person: `JoeRuntime` clones it onto its viewmodel arm, right of centre and a
little low, at `HoldingConfig.FirstPerson` size, never nearer the camera than `NearClearance`, casting no
shadow; it sways, bobs, sinks while crouched and dips out and back in on a switch. A world prop is carried
the same way and puts the held item away while it is in hand; hold click (R2, or the touch Throw button) to
charge its throw and let go to throw it, Q (L2) still aims without throwing. Per-item fixes go in
`HoldingConfig.Grips`; a model can also carry an Attachment or Part named `Grip` (see
[WORLD.md](WORLD.md)). Details in [ANIMATIONS.md](ANIMATIONS.md#holding-and-throwing).

**Hover in the `Main` kit.** Its buttons are an invisible `TextButton` filling an authored wrapper Frame
that carries the art, so scaling the *button* moved nothing the player could see. `UITweenController`
resolves that wrapper (blank, full-size button → animate the parent) and puts the grow, the tilt and the
icon hop there. Anything whose scale another controller owns opts out with `NoHover` on either half.

`Main.Left` is the in-match button strip (`Inventory`, `Crafting`); `HUDController` wires both by name.

### The bag (inventory panel)

`Main.Inventory` keeps only its frame and its authored `Close` wrapper (restyled in code, still wired by
`HUDController`); `InventoryController` builds the rest: a header with **Bag** and `Materials n/cap`, a
thin capacity bar that turns red when full, a grid of material cells (icon, name, count), a `Tools n/5`
row of the carried items with their uses left, and a details pane. The details pane follows the hovered,
clicked or gamepad-selected cell: name, rarity or uses, description, and for a material the known
recipes that need it (from `CraftSnapshot`, marked "ready" when craftable now); for a tool, how to hold
and use it on the current input. Icons follow the hotbar rule: config `Icon` first, `ItemPreview` model
otherwise.

Opening: `Main.Left.Inventory` or **B** (in a match only). Closing: the Close button, B, gamepad B or
Escape. On gamepad the first cell is selected on open and selection stays inside the panel
(`SelectionGroup`).

---

## 4. Controllers

### Lobby and progression

| Controller | Reads | Packets | Renders |
|---|---|---|---|
| `HUDController` | `HUD`, the `Settings` panel, openers in `Main.Left` and `Lobby.Buttons` | — | panel open/close and its motion; `Main.Left` shows in a match, `Lobby.Buttons` outside one |
| `ShopController` | `Lobby.Shop`: `CosmeticsTab`, `EffectsTab`, the `Item` template, `Info`; `PlayerData.Currency` | `ShopSnapshot` (recv); `RequestShop`, `BuyShopItem`, `EquipCosmetic` (send) | one card per entry of the shown category |
| `ClassesController` | `Lobby.Classes`: the `Class` row template, `Detail`, `Info`; `PlayerData.Currency` | `ClassSnapshot` (recv); `RequestClasses`, `EquipClass`, `UnlockClass` (send) | the class list and the selected class's card |
| `CurrencyController` | `HUD` currency subtree, `PlayerData.Currency` | — | the currency counter |
| `PlaytimeRewardController` | `HUD.Quests.QuestTemplate` → clone `PlaytimeQuest`; `Task`, `Progress`, `RewardIcon` | `PlaytimeRewardUpdate` (recv); `ClaimPlaytimeReward`, `RequestPlaytimeData` (send) | the playtime quest row |
| `FriendBoostController` | `HUD.FriendBoost` (or `ButtonInvite`) → `Boost` | `FriendBoostUpdate` (recv), `RequestFriendBoostData` (send) | friends-in-server boost, invite |
| `SettingsController` | `Main.Settings.ScrollingFrame` and its one `Setting` row template; `PlayerData.Settings` | `ToggleSetting` (send) | one toggle row per `SettingsConfig` entry |
| `TopBarPlusController` | its own TopbarPlus icons; opens `Settings` and `GameInfo` by name | — | topbar Game info / Settings / Feedback |
| `GameInfoController` | creates `GameInfo`; `Shared/Config/GameInfoConfig` | — | the How to play / Controls / Updates panel |

### Feedback and chrome

| Controller | Reads | Packets | Renders |
|---|---|---|---|
| `NotificationController` | creates `Notifications`; clones `HUD.Toast` or `HUD.OfflineText`, else draws a plate | `Notify` (recv) | stacked toasts and world labels |
| `EffectController` | binds click SFX across PlayerGui | `PlayEffect` (recv) | camera shake, UI click sound |
| `SFXController` | `SoundService.SoundEffects`; creates `SoundDebugOverlay` | — | UI click sound, sound debug |
| `StreamingPauseController` | creates `StreamingPause`; reads `LoadingScreenDone` | — | the "Loading area…" pill |
| `UiCurtain` | disables every PlayerGui ScreenGui (except those with `CurtainExempt`), CoreGui type and ProximityPrompt | — | cutscene curtain; returns a restore function |
| `TransitionController` | creates `TransitionWipe`; `RoundState`, the legacy `main` remote's `joe/jumpscare`, `LobbyReady`, the HumanoidRootPart position | `RoundState`, `Tutorial` (recv) | the fade-to-black wipe between areas |
| `UIAnim` | creates `UIAnimDim`; `Lighting.BlurCustom`; attributes `UIAnimBaseScale`, `UIAnimClosing`, `UIAnimNoStagger` | — | open/close tweens, backdrop blur, stagger |
| `UITweenController` | `HUD.LeftButtons`, `TopButtons`, `ButtonDoubles`, `Quests`, `Boosts`, `Currencys.Bananas.Icon`; hooks `Settings`, `Main`, `TutorialGui`, `AdminPanel`; attributes `NoHover`, `HoverHooked` | — | hover and press pops, rail slide, shine, icon bob |
| `ScreenOrientationController` | sets `PlayerGui.ScreenOrientation` | — | landscape lock on touch |
| `ResetController` | `SetCore("ResetButtonCallback", false)` | — | disables the reset button |
| `TutorialVisibilityController` | `HUD.LeftButtons`, `Boosts`, `ButtonDoubles`, `Quests`; TopbarPlus icons | — | hides and reveals the HUD during the tutorial |
| `AdminPanelController` | creates `AdminPanel` | `AdminCommand` (send) | the admin command list |
| `PerfDebugController` | creates `PerfDebugOverlay`; reads `HUD` | — | perf stats and toggles |

### Attribute conventions

| Attribute | On | Set by | Meaning |
|---|---|---|---|
| `GamePassId` | a `HUD.Boosts` child | Studio | which pass this badge tracks |
| `NoHover` | any GuiButton, or its wrapper | Studio, or the controller that builds it | UITweenController skips it. The hotbar slots and bag cells carry it |
| `ThrowCharging`, `ThrowCharge` | the LocalPlayer (client only) | HotbarController | a throwable is winding up; charge 0..1, both nil otherwise |
| `CarryingProp` | the character | WorldInteractions (server) | a world prop is in hand; the hotbar ignores item input and the held item is put away |
| `HoverHooked` | any GuiButton, or its wrapper | UITweenController | already wired; do not author |
| `UIAnimBaseScale`, `UIAnimClosing`, `UIAnimNoStagger` | a panel Frame | UIAnim | tween bookkeeping; do not author |
| `TutorialActive`, `TutorialHudRevealed` | the Player | TutorialController | gates the HUD reveal |
| `LoadingRevealSeconds`, `LoadingScreenDone` | the Player | LoadingHandler | loading finished; StreamingPause waits on it |
| `CurtainExempt` | a ScreenGui | LoadingHandler, TransitionController | `UiCurtain.hide` leaves it alone, so a cutscene can't switch off a full-screen cover |

---

## 5. Helpers

### `Shared/Util/UIKit.luau`

The kit's labels are **stacked**: a visible front layer over one or more offset back layers that make
the cartoon outline. Writing `TextLabel.Text` directly sets one layer and leaves the outline reading the
old string, so every text write goes through UIKit.

| Function | Returns | Notes |
|---|---|---|
| `SetText(label, text)` | — | writes the whole front/back stack |
| `SetButtonText(button, text)` | — | same, for a button's nested label |
| `SetFrontColor(label, color)` | `{ TextLabel }` | recolors the front layer(s) |
| `FrontLabel(label)` | `TextLabel?` | topmost layer of a stacked label |
| `SetIcon(image, assetId)` | `boolean` | false on an empty id rather than clearing the image |
| `Resolve(root, { names })` | `Instance?` | non-yielding path walk |
| `ResolveLabel(root, path)` | `TextLabel?` | |
| `ResolveButton(root, path)` | `GuiButton?` | |
| `Panel(playerGui, name, timeout?)` | panel table or nil | see §3; forces `ClipsDescendants` on Content scrollers |
| `UnmuteGradients(root, minOpacity?)` | count | fixes the kit's over-muted `UIGradient`s |

### `Shared/Util/WorldLabel.luau`

| Function | Returns |
|---|---|
| `Text(parent, opts)` | a stacked front/back text face |
| `SetText(label, text)` | writes through the face stack |
| `Plate(opts)` | a rounded plate backing |
| `Billboard(opts)` | `{ gui, plate, lines }` — the same shape even on failure, so callers never nil-check |

### `Shared/Config/ImagesConfig.luau`

`Ui.Currency`, `Ui.Robux`, and `Icon(name)` / `GamePass(key)`, both returning `""` on a miss.

---

## 6. Loading screen and transitions

### Loading screen

`ReplicatedFirst/LoadingHandler.client.luau` builds the `LoadingScreen` ScreenGui in code; nothing is
authored in Studio and there is no `ReplicatedFirst.Loading` template any more. Its text lives in
`ReplicatedFirst/LoadingConfig.luau` (ReplicatedFirst, because `ReplicatedStorage` may not have
replicated yet): the palette and font (`Style`: SpecialElite, background 8,6,7, cream 226,216,196, red
205,35,35, the same as the lobby), the title, one status line per milestone, the stall lines and the tips.

The screen is the dark background with black edge gradients for a vignette, a faint cream band that
drifts down it, the red `JOE` title that flickers now and then, the stage status line, a 2 px progress
line, and a tip that changes every `TipSeconds`. Everything sits inside 5 % safe margins and uses
`TextScaled` with size caps, so it reads on a phone and a TV. Reduced motion stops the drift and the
flicker. No light, glow or blur.

It waits, in order:

1. `game.Loaded` — "Unlocking the door..." (then preloads the hidden ScreenGuis, without waiting on it)
2. `ReplicatedStorage:GetAttribute("ServerFrameworkReady")` — "Joe is waking up..."
3. the player's `DataLoaded` attribute — "Loading your save..."; it **fails closed** if that is `false`
4. `Character` and `HumanoidRootPart` — "Finding you a way in..."

The progress line creeps inside each stage's band and never claims a milestone it hasn't reached.
Minimum show is 3 seconds, the failsafe is 45 seconds, and a stage that stalls for 20 seconds replaces
the tip with a stall line. Every other ScreenGui stays hidden until the reveal, which fades the screen
out over 0.8 s and then sets `LoadingRevealSeconds` and `LoadingScreenDone`.

### Transition wipe

`TransitionController` owns `TransitionWipe`: the same dark colour fades in over 0.4 s with one short
cream line, holds until the teleport has landed, waits 0.4 s for it to settle, and fades out over
0.6 s. No new packets; each trigger is something the client already sees:

| Moment | Seen as | Line | Clears when |
|---|---|---|---|
| Round start | `RoundState` `Countdown` with the local player in it; the wipe starts 0.4 s before the countdown ends | Night falls... | the player's own teleport, or the phase leaves `Countdown` (a cancelled countdown) |
| Round end | `RoundState` `Ending`, 0.4 s before it ends, over the results card | You got out. / Joe caught you. / Time's up. (own status) | the teleport, or the phase reaches `Lobby` |
| Caught | the legacy `main` remote's `joe/jumpscare` for the local character; the wipe waits for the jumpscare camera to hand back | Joe caught you. | the move to the yard, or the status turns `Caught` (then the spectator view shows) |
| Tutorial start | `LobbyReady` turns false while the player is in no round | Practice night... | the teleport, or the tutorial's first `State` |
| Tutorial end | `Tutorial` `State` `active = false` after an active one | Back to the lobby. | the teleport, or `LobbyReady` turns true |
| Anything else | the HumanoidRootPart moves more than 250 studs in one frame (leaving a round, a respawn) | — | a 0.15 s cut to black, then the fade out |

Only one wipe exists at a time: a second trigger takes over the one that is up and changes its line.
Every hold gives up after 8 seconds, and any cover is cleared after 15. The wipe never covers the
jumpscare, never flashes during the loading screen, a cutscene camera, or while the player is caught and
spectating. It sits at DisplayOrder 850, under `StreamingPause` (900) and the toasts, and above `Main`,
so the results card closes underneath it. Both covers carry `CurtainExempt`.

---

## 7. Known gaps

These are live defects in the UI layer, not future work. Each one is a thing a builder or coder will
otherwise rediscover the hard way.

| Gap | Effect |
|---|---|
| The old kit's Store, DailyRewards and ConfettiGui are gone from the code | their controllers, the group-reward pair, `DailyRewardService` and `DailyRewardsConfig` were removed, along with `UIKit.StoreSections` |
| `FriendBoostController.meta.json` and `PlaytimeRewardController.meta.json` both carry `noload` | ModuleLoader skips both. The HUD FriendBoost widget and the playtime quest row are never wired |
| `TutorialGui` is never created | `UITweenController`'s hook for it is inert; the tutorial banner is `Main.Tutorial` |
| `UITweenController`'s `buttonMap` is an empty table with a loop over it | dead code below a live file |

| `EventController` requires `ReplicatedStorage.Remotes.PromptEventRsvp` | no `Remotes` folder exists in `src/`; the controller logs that it is idle |
| FoodTruck text survives in user-facing strings and kit names | `NotificationController`'s examples cite tips and placement; `HUD.Currencys.Bananas` is the Joe currency counter; UIKit's doc names ItemShop, Decorations, Index and Sell scrollers |

### The crafting panel

`Main.Crafting` is a card list plus a detail pane, filled from the `CraftSnapshot` the server pushes:
one card per recipe the player has discovered, each carrying its own requirement rows.

```
Main.Crafting (Frame)
├─ ScrollingFrame
│  └─ Next (Frame)                 the card template — keep exactly one authored
│     ├─ Icon / TextLabel          recipe art and name; the icon dims when it is unaffordable
│     └─ Materials                 requirement strip, filled from the Material row template
├─ SidePanel
│  ├─ TextLabel ×2                 name, then description (same-named siblings, read by position)
│  ├─ Icon, Materials              the selected recipe, and its requirement rows
│  └─ Craft (Frame)                the button; its TextLabel is the state readout
└─ Close (Frame)
```

The selected card is held at 1.06 through `UIAnim.Hold`, the same primitive the hotbar's selected slot
uses, and re-applied after every rebuild since a snapshot re-clones the cards. Requirement rows read
`have/need` while something is short and the plain count once it is covered. The `Craft` label is the
one status line: `Craft`, `Missing`, the countdown while a craft runs (with `Bar.Filler` driven off
`TimerKit.Progress` if the button has one), or why the server refused — and the button pulses on a
refusal, because a press with no visible answer reads as a dead button.

`RecipeDiscovered` re-pulls the snapshot, so a recipe unlocked by the craft you just finished appears
without waiting for the next push, and the opening pull goes through `PullRetry` like every other
panel's.

`Main.Left.Crafting` opens it, wired by name like every other opener, and **C** does the same.

Card, row and slot art comes from the `Icon` field on each material and recipe in
`Shared/Config/Crafting`, which reads it from `ImagesConfig.Craft(<what it depicts>)` — art is keyed by
subject, not by recipe, so the wood id is one line however many wooden things end up using it.

### Leaving a round

`Main.Leave` is a single button, owned by `LeaveController`. It shows only while you are listed in the
match during `Countdown`/`Active` — off the same `RoundState` broadcast everything else reads — through
the same `UIAnim.Chrome` binding.

Pressing it fires `LeaveMatch`, and `RoundService:Leave` treats a quit exactly like a disconnect: the
player drops out of `matchPlayers`, goes back to the lobby and stops counting toward the end conditions,
so a team that all quits resolves the round instead of leaving it running over an empty house. The
button then retires itself, because the next broadcast no longer lists that player — and for the same
reason the spectate strip and its camera stand down too.

### Spectating

`Main.Spectate` is the strip the dead wear for the rest of the round — `Previous`, `Next`, `Close` —
and `SpectateController` owns it. It is **not** a `HUDController` panel: a menu closes when you open
another one, and this must not, so it is `UIAnim.Chrome` like the hunger bar.

Everything it needs is already in the `RoundState` broadcast: the caller's own status, and who is still
`Alive`. Both come out of `Shared/Util/RoundView`, which is where the three client readers of that
payload do their row checking. When the local status is `Caught` or `Escaped` during the `Active` phase and somebody is still
alive, the controller points `Camera.CameraSubject` at a living player's `Humanoid` and the strip cycles
through them in UserId order. The strip reads `[<] [Watching] [>] [Close]`, and `SpectateController` writes the watched player's
display name into the `Watching` plate. `Close` stops spectating for the rest of the match (the flag clears on the
next `matchId`), and the camera goes back to the player's own character. The hotbar goes away with the
camera — `HotbarController:SetHidden` — since the dead cannot use what they were carrying. A target whose character
streams in or respawns after the camera was pointed at it is re-acquired by a half-second re-subject
check — without it a spectator sits looking at their own body.

Joe's catch drives it for real: `JoeService` fires `GameEvents.PlayerCaught`, `RoundService` sets the
status, and the strip follows off the next broadcast. `/spectate` (`/spectate off`) fakes that state at
one client for testing without a Joe or a full party; it needs a second player in the server to have
anything to watch.

### The end-of-round screen

`Main.Respawn` is the results overlay, not a popup: a full-screen backdrop with one card
(`Holder`) on it. `RespawnController` owns it.

```
Main (ScreenGui)
└─ Respawn (Frame)                 full-screen backdrop, ZIndex lifted above the rest of Main
   └─ Holder (Frame)               the card; UIAnim registers and animates this, not the backdrop
      ├─ Title / Quote             the result copy, from Shared/Config/ResultsConfig
      ├─ Timer (TextLabel)         "Returning in n seconds...", counted off the Ending phase
      ├─ Breakdown (Frame)         built in code: the itemised payout, a column beside the card
      └─ Frame
         ├─ Revive (Frame)         hidden until ResultsConfig.Revive.Enabled
         └─ PlayAgain (Frame)      queues the player for the next round
```

It opens on `RoundResult` (per player, so it carries that player's own `status`) and closes when
`RoundState` reports any phase but `Ending`.

**The payout is itemised.** `RewardService:Settle` returns `lines = { { label, amount } }` with the
total and XP, and `RoundResult` forwards them. Base lines come first (objectives, materials, crafts,
stuns, new secrets, survival, escape), then each multiplier (team bonus, round lost, stage) as its own
line worth what it added, so the rows always sum to the total. `Breakdown` draws one row per line
(label left, signed amount and the currency icon right), then a Total row and an XP row; the client
keeps at most 12 lines and drops any malformed one. The rows cascade in after the countdown. Nothing on
it is selectable, so the gamepad path through the card is unchanged.

Test it without playing a round out: `/results [caught|escaped|team|timeup] [seconds]` fakes the
`RoundResult` + `Ending` pair at the caller alone (`/results off` closes it early), and the admin panel
has a button per outcome. A real round's next broadcast overwrites whatever it left behind.

**The entrance is a sequence, not one tween.** The backdrop fades up over 0.35s, the card rises and
pops (`UIAnim.Open` with the generic cascade turned off), then its parts land in reading order:
the title slams down from 1.55× at 0.10s, the quote grows in at 0.26s, the buttons cascade at 0.36s,
and the countdown arrives last at 0.52s. Inside the final five seconds each tick pulses the countdown.
Closing fades the backdrop out faster than it came in and drops the card. Every part of it honours
reduced motion, because each primitive does. The copy is chosen by status first and outcome second —
an escapee never reads "you lost" because the team was wiped behind them — and the countdown is
`TimerKit.Remaining` over the `Ending` phase's `startedAt`/`duration`, the same numbers the server
runs on.

**`PlayAgain`** fires `JoinQueue`. The queue is closed for the whole `Ending` phase, so the press is
held as an intent and re-sent when `QueueState` reports the queue open — the label then tracks the
queue from that same packet. **`Revive`** has no server rule behind it (nothing can buy a lost round
back yet), so it stays hidden behind `ResultsConfig.Revive.Enabled`.

The backdrop's ZIndex is lifted above everything else in `Main`: the kit is `ZIndexBehavior.Sibling`,
where a slot at ZIndex 5 draws over a backdrop at 1 whatever the tree says, so the hotbar and the
hunger bar used to sit on top of the results.

### The settings panel

`Main.Settings` holds **one** authored row, `ScrollingFrame.Setting`. `SettingsController` takes it as a
template and clones it once per entry in `Shared/Config/SettingsConfig` — Music, SFX, VFX and Graphics
today. Adding or reordering a setting is a config row; the panel is never edited for it.

```
Main (ScreenGui)
├─ Left (Frame)                    the button strip; a wrapper named after a panel opens it
│  └─ Settings (Frame)             TextButton + Icon + Title, cloned from the Inventory button
└─ Settings (Frame)                opened by that button, the topbar icon or HUDController, closed by Close
   ├─ Close (Frame)                its GuiButton is the child, not the frame
   └─ ScrollingFrame
      └─ Setting (Frame)           the template — keep exactly one authored
         ├─ Button (Frame)         TextButton + stacked On/Off ImageLabels
         ├─ Description            the setting's NAME
         └─ Title                  the line of explanation (the two are authored swapped)
```

The `On`/`Off` faces are both `Visible`; the state shows through `ImageTransparency`. The server owns
the value: a press fires `ToggleSetting`, `SettingsService` flips it against `SettingsConfig`, and the
change comes back through `PlayerData.Settings`. Consumers read that mirror through
`Shared/Util/ClientSettings` (`Get` / `Observe`) — `MusicController` for Music, `SFXController` for
SFX, `EffectController` for VFX. Graphics has no other consumer, so `SettingsController` applies it
locally (`Lighting.GlobalShadows` and the post-effects).

### The quests panel and the tutorial banner

```
Lobby (ScreenGui)
└─ Quests (Frame)                  cloned from Inventory; registered in HUDController
   ├─ MainTab, DailyTab, Close     buttons in the Close style; the tab not shown is dimmed
   ├─ ScrollingFrame
   │  └─ Quest (Frame)             the row template: Title, Bar.Fill, Bar.Progress, Reward, Claim
   ├─ Empty                        shown when the board has no rows
   └─ Info                         under the panel: main step, or the daily reset clock
Main (ScreenGui)
└─ Tutorial (Frame)                top-centre banner: Step, Text, Bar.Fill (steps done), Skip
```

`QuestController` fills `Lobby.Quests` from `QuestSnapshot`; `TutorialController` fills `Main.Tutorial`
from the `Tutorial` state packet. Neither uses a TopbarPlus icon any more.

### The lobby ScreenGui: rail, start game, shop and classes

Lobby UI lives in its own ScreenGui, `Lobby`; `Main` holds only match UI. HUDController turns the whole
`Lobby` ScreenGui off when the player enters a match and back on when they leave it (never at startup:
LoadingHandler owns Enabled until the loading screen is gone). In the lobby, `Main.Left` and `Main.Hunger`
stay hidden (HUDController and HungerController). `HudKit.Panel` and `UIKit.Panel`
look in both, so a panel is found by name wherever it sits.

```
Lobby (ScreenGui)
├─ Buttons (Frame)                 cloned from Main.Left; shown only outside a match
│  ├─ Shop, Classes, Quests        openers, wired by name; Quests carries the claimable dot
├─ Leave (Frame)                   leave the queue box; shown while queued (LeaveController)
├─ StartGame (Frame)               shown to the host of a stage pad box (StartGameController)
│  ├─ ServerSize/1..5              party size; sizes above RoundConfig.Party.MaxPlayers are hidden
│  ├─ FriendsOnly                  On/Off images, state shown through ImageTransparency
│  └─ Start                        starts the round now with whoever is in the box
├─ Shop (Frame)                    cloned from Quests; closed when a match starts
│  ├─ CosmeticsTab, EffectsTab     one tab per ShopConfig category except Classes
│  ├─ ScrollingFrame (UIGridLayout)
│  │  └─ Item (Frame)              card template: Slot.Kind, Title, Price, Action
│  └─ Info                         the player's coins
└─ Classes (Frame)                 full-screen, transparent; NoBackdrop attribute, so the stage behind it is not blurred
   ├─ Left (Frame)                 the class list, docked left; the avatar stands in the open middle
   │  ├─ ScrollingFrame
   │  │  └─ Class (Frame)          row template: Icon, Title, Level (level and perks owned), Status, Select, Selected
   │  ├─ Close, Empty
   │  └─ Info                      the player's coins
   └─ Detail (Frame)               docked right: Icon, Title, Level, Bar.Fill, Bar.Progress, Blurb, Requirement,
      │                            Upgrade (unlock the next perk), Action (buy / equip)
      ├─ PerksHeader               perks owned out of three
      └─ Perks (UIListLayout)
         └─ Perk (Frame)           card template: Badge (number or tick), Name, Text, State, Stroke
```

Each client always sees a copy of its own avatar idling on the lobby stage's `CharacterSpot` (see WORLD.md,
Lobby), rebuilt on respawn and outfit changes. While Classes is open the camera sits on `CameraSpot`; the player's own body is hidden and their controls
are off until it closes. The rest of the interface is hidden too: other ScreenGuis, everything in `HUD` but
`Notifications`, the button rails (`HUDController:SetRailsHidden`), the player list, backpack and prompts. A panel with the `NoBackdrop` attribute opens without the blur and dim.

The Action buttons only send intents (buy, equip, unlock); `ShopService` and `ClassService` decide
and answer with a fresh snapshot. The rail icons are emoji placeholders in a `TextLabel` named `Icon`;
swap in an `ImageLabel` of the same name for real art.

### The game info panel

The brief's lobby "Game Information" element. `GameInfo` is built in code by `GameInfoController`
(do not author it in Studio), in the panel-contract shape, so `HUDController` registers it like any other
panel: it is exclusive, gets the `UIAnim` motion, and its `Header.ButtonExit` is wired there. It is not
lobby-only, so it opens in a match too.

```
GameInfo (ScreenGui)               DisplayOrder 50, built by GameInfoController
└─ Frame                           dark plate, centred, 62% x 80% capped at 760 x 560 (inside the TV-safe 5%)
   ├─ Header                       Title, ButtonExit
   ├─ Tabs                         one TextButton per GameInfoConfig.Tabs row
   └─ Content
      └─ ScrollingFrame            the tab's rows; selectable so a controller can scroll it
```

Every word is in `Shared/Config/GameInfoConfig`: `HowToPlay` (headed sections), `Controls` (one row per
action, keyboard key names, gamepad `KeyCode`s, touch text) and `Updates` (short patch notes). Editing the
text is a config change; the panel is never edited for it. Controls shows the current input mode only and
redraws when it changes; gamepad keys are drawn with `UserInputService:GetImageForKeyCode`, falling back
to the key's name, and a row with no gamepad binding shows its `gamepadText`.

Opening: the TopbarPlus "i" icon (`TopBarPlusController`), or a `Lobby.Buttons.GameInfo` wrapper if one is
ever authored, since `HUDController` wires openers by name. Closing: the X, the icon, B or Escape (bound
only while it is open). On gamepad the active tab is selected on open; D-pad moves between the tabs, the X
and the scroller, and selection stays inside the panel. Nothing is saved: it never opens on its own.

### The hunger bar

The in-match widgets live in a second ScreenGui, `Main`, resolved through `Shared/Util/HudKit`
rather than `UIKit.Panel`. `Main` is not otherwise documented here yet; the hunger bar is, because
it is wired.

```
Main (ScreenGui)
└─ Hunger (Frame)                  hidden until the server reports the player is in a round
   ├─ CanvasGroup
   │  └─ Filler (Frame)            X scale is the fraction; tinted red while starving
   └─ Number (TextLabel) ×2        the standing hint, and the "Hunger (n/100)" readout
```

| Controller | Reads | Packets | Owns |
|---|---|---|---|
| `HungerController` | `Main.Hunger`, `UIAnim.OnPanelsOpenChanged` | `HungerState` (recv), `RequestHungerState` (send) | the fill, the readout and the bar's own visibility |

The two `Number` labels are same-named siblings. The readout is picked as the one whose **authored**
text contains `Hunger`, so the hint may be reworded freely but the readout's placeholder must keep
that word. Nothing else on the client decides anything: hunger, the starving flag and whether sprint
is allowed are all server state, and `HungerService` is the only writer.

The bar rides above the hotbar items while the hotbar holds any, and drops to the hotbar's own line
when it is empty.

There is **no stamina bar**: sprinting costs hunger, so the hunger bar is the only bar. Its
animation carries that — the readout counts toward the real value rather than snapping, eating
flashes the fill bright and pops the panel, crossing into low or starving pulses once, and starving
keeps a slow 2.5 s heartbeat.

| Controller | Reads | Packets | Owns |
|---|---|---|---|
| `SprintController` | — (binds `LeftShift`/`RightShift` for sprint and `ButtonL3` as a sprint toggle, `LeftControl`/`ButtonR3` for the crouch toggle, through `ContextActionService`); the character's `Crouching` attribute | `SprintIntent`, `CrouchIntent` (send) | sprint and crouch input; lowers `Humanoid.CameraOffset` while crouched |

`SprintController` sends intent and nothing else. It never touches `WalkSpeed`: **`SprintService`
is the only writer of a player's `Humanoid.WalkSpeed`**, because sprinting and starving both want
that one property. On touch, `GameConfig.Mobile.SprintIsToggle` makes the same action a toggle and
`ContextActionService` supplies the on-screen button.

The `InteractionHint` (the "drop / throw" line from the legacy `JoeRuntime` script, once `uhh`) sits at scale
`0.76`, just above the bar's raised top edge at `0.77`. It used to sit at a fixed pixel offset from
the bottom while the bar sits in scale, so the two overlapped on short windows and not on tall
ones.

### Not built yet

The in-match HUD does not exist. [ROADMAP.md](ROADMAP.md) assigns it as follows, and each lane adds its
section to this file when it lands:

| Element | Lane | Milestone |
|---|---|---|
| Queue panel and round timer | Lane Round (`QueueController`, `RoundController`) | M0.C |
| Heartbeat sound for the chase (meter, vignette and direction arrow are built) | Lane Awareness UI (`JoeAwarenessController`) | M1 |
| Objective list, carried material stack, craft panel | M3 lanes | M3 |
| Leaderboards | Lane Lobby UI, Lane Stats | M4 |

The brief requires six lobby elements — Play, Classes, Shop, Currency Display, Leaderboards and Game
Information — with Play always immediately visible. Leaderboards is the one still missing.
