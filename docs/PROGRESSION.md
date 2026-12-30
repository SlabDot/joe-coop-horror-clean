# Progression

What the player earns, crafts, unlocks and sees. The design authority is the design brief; this
file turns it into implementable rules. Every number cited here has a row in [BALANCE.md](BALANCE.md) —
that file is the single source of truth for values, this one for meaning. Joe's own behaviour is in
[JOE_AI.md](JOE_AI.md), the house and its folders in [WORLD.md](WORLD.md), paid content in
[MONETIZATION.md](MONETIZATION.md).

## Two loops

**Meta loop (between matches, persists):**

```
Play → Complete Objectives → Earn Currency & Progress → Unlock Content → Try New Classes/Items → Play Again
```

**Match loop (inside the house, discarded at round end):**

```
Explore → Find Materials → Discover Recipe → Craft Item → Unlock New Possibilities → Explore Further
```

The match loop is not open-ended. It feeds a gate chain that ends at the basement hatch: open the
hatch, take what Joe hides down there, carry it to the exit. The house itself grows over three stages.
See [The game plan](#the-game-plan).

The line between them is absolute and every service respects it:

| Persists in the profile | Lives only in the match |
|---|---|
| Currency, class ownership, equipped class, class XP | Carried materials, crafted items, item charges |
| Cosmetics owned and equipped | Objective completion state, door unlock state |
| Lifetime stats, rank points, quest boards, secrets found | Per-match currency accrual (banked at round end) |
| Highest stage escaped (`HighestStage`) | Which stage this round is, its gates and its padlocks |

Nothing about the house is saved. A player who disconnects mid-match loses their carried items and
their whole round payout, which is only paid at round end (see *Banking*, below).

---

## Crafting

### Material tiers

Four tiers. Each round `MaterialService` fills a fixed number of spawn nodes (`CraftingConfig.Spawning`,
scaled by player count through `RoundConfig.HouseScaling`), rolling each node's tier by weight. Only the
tiers the stage allows are rolled, and only nodes on the stage's open floors are used.

| Tier | Stages | Where it spawns | Materials |
|---|---|---|---|
| Common | 1+ | Any open room | Scrap, Tape, Wire, Plank |
| Uncommon | 1+ | Any open room | Battery, Spring, Solvent, Glass |
| Rare | 2+ | Deep rooms only (room graph) | Circuit, Fuse, Gear |
| Secret | 3 | Deep rooms only | Key Blank |

A collected material does **not** respawn; the house's supply is finite and that is the pressure. When
Joe drives to the Power Plant the garage always holds one Rare material (see [The gates](#the-gates)).

### Inventory model

Two separate budgets (`CraftingConfig.Carry`), both held by `InventoryService` and cleared at round
start and end:

- **Tools and keys: 5 slots** (hotbar 1–5). Crafted tools, found tools and the keys and keycard.
- **Materials: 12 units** in total, any mix. The Scavenger carries more (`CarryCapacityAdd`).
- Picking up past either limit is refused server-side — nothing is silently dropped.
- **Joe's secret** is not in either budget. It is carried on the back and dropped with G or on a catch;
  any teammate can pick it up.

**On being caught.** There is no downed state and no bleed-out. A catch:

- drops **half the carried materials** (rounded down) where Joe grabbed the player, as pickups anyone
  can take;
- keeps every tool and key;
- sends the player back to the entrance in the front yard, with less health and a short grace in
  which Joe ignores them.

Each stage allows a set number of catches (its catch tier in `RoundConfig.Difficulty`; the plan's "3 / 2 /
2"). The catch after that ends the player's round and they spectate.

Dropping materials but keeping tools is the deliberate choice: losing a tool would erase minutes of
crafting, while losing raw materials is a setback the team can walk back and recover.

### Recipe discovery

Three states, and every recipe is in exactly one (`CraftingService`, from the recipe's config row):

1. **Known from the start** — no `Stage` and no `RevealedBy`: Lockpick, Crowbar, Noise Maker, Smoke Can,
   Medkit. A player who has never played can craft something useful in their first two minutes.
2. **Stage recipes** (`Stage = n`) — known once the player has escaped stage n−1 (`HighestStage`).
   Cutters and Fuse Coupler arrive on escaping Stage 1, Ladder and Master Key on escaping Stage 2.
3. **Revealed by crafting** (`RevealedBy`) — hidden until the player has crafted one of the listed
   recipes. A chain: crafting a Noise Maker reveals the Taser, crafting a Taser reveals the Tracker.
   Every finished craft is saved in `DiscoveredRecipes`, which is what these checks read.

Discovery is **per account, permanent, and shared to nobody** — teammates who have not unlocked a recipe
cannot craft it, even in the same round. There are no recipe notes and no class-gated recipes.

### Crafting act

- Crafting happens anywhere, from the crafting panel. There is no workbench; a workbench would pin the
  team to one room and flatten Joe's spatial pressure.
- Crafting **takes time** — a hold with a progress ring, cancelled by moving, being grabbed, or releasing
  the key. Craft seconds scale with tier (see [BALANCE.md](BALANCE.md)).
- Crafting **makes noise**. Every craft raises a `NoiseKind.Craft` at the player's position with a
  loudness proportional to craft time. Crafting a Rare item next to Joe's routine path is a real mistake
  the player can learn from. The Ghost class reduces this; nothing removes it.
- Materials are taken when the craft starts and **handed back if it is cancelled** — a cancelled craft
  costs nothing but time.

### Starter recipe table

Eleven crafted tools, one config file each under `Shared/Config/Crafting/Recipes`. Costs and craft
seconds are in [BALANCE.md](BALANCE.md). The keys, the keycard and food are found, never crafted.

| Item | Cost | Known | Exact use |
|---|---|---|---|
| Lockpick | 2 Wire, 1 Spring | start | One use. Opens a locked door quietly. Also found in the house. |
| Crowbar | 3 Scrap, 1 Tape | start | Three uses. Forces a locked door (loud), pries the hatch boards, the stair boards and any boards Joe nails up, and opens the yellow-key box. |
| Noise Maker | 2 Scrap, 1 Battery, 1 Wire | start | Thrown. Pulls Joe to where it lands. Also found. |
| Smoke Can | 1 Solvent, 2 Tape, 1 Scrap | start | Breaks Joe's line of sight in a room. Also found. |
| Medkit | 3 Tape, 1 Solvent, 1 Glass | start | Used on a teammate; counts as a revive. With no downed state it has nothing to clear yet. Also found. |
| Taser | 2 Battery, 3 Wire, 1 Circuit | craft a Noise Maker | Stuns Joe where he stands. |
| Tracker | 1 Circuit, 1 Battery, 2 Wire | craft a Taser | Shows Joe's room for a moment. Also found (rarely). |
| Cutters | 2 Scrap, 2 Spring, 1 Gear | escape Stage 1 | Disarms Joe's door traps; cuts the vault (sets off the alarm). |
| Fuse Coupler | 1 Fuse, 1 Gear, 2 Wire | escape Stage 1 | Kills the lasers from the Button Room panel. Never found. |
| Ladder | 4 Plank, 2 Scrap, 2 Tape | escape Stage 2 | Set at a ladder spot to open a climb for the whole team. Never found. |
| Master Key | 1 Key Blank, 2 Gear, 1 Fuse | escape Stage 2 | Opens any one padlock or door. |

**No item exists to pad a collectible count.** Every row above names a concrete thing it opens, breaks,
distracts, heals or reveals, and at least one house objective is unpassable without something from the
table. If a proposed craftable cannot fill the *Exact use* column with a sentence naming a specific
in-game interaction, it does not get built.

---

## The game plan

Decided on 2026-09-30 and built on 2026-10-01: **the house grows in stages**, **a
match is a chain of gates with shortcuts**, **the basement is the finale**, and **new players get a
short solo tutorial**. Where the build differs from the proposal below, the "As built" notes at the
end of this section say so.

### In one minute

- You and up to three friends sneak into Joe's house.
- The goal never changes: **get into the basement, take what Joe is hiding, get out.**
- The basement hatch is boarded up and padlocked. Every tool and key you need is behind another
  locked thing.
- You start with empty hands. You find materials, craft tools, and open the house one gate at a time.
- Joe lives there. He has a routine, hears noise, chases you, and changes the house after he catches
  you.
- The house starts small and gets bigger each time you win.

### What players loved in the Hello Neighbor alphas

The free alpha builds are rated 93% (Alpha 1) and 95% (Alpha 2) on Steam; the full game is 84% and
critics gave it 38 on Metacritic. Free builds score kinder, but the reasons people give are
consistent, and the favourites are the two small-house builds.

| Players loved | So we do this |
|---|---|
| One clear goal and one mystery: what is in the basement? | Every stage has the same goal. The hatch is visible from the first minute. |
| A small, believable house with several ways in | Stage 1 is one floor. Most gates have a second way through. |
| A neighbour who visibly reacts to your habits (boards the window you keep using, traps your route) | **Joe learns**, below. It must be something the player can see. |
| A neighbour you can trick, not only outrun | Joe has routines, investigates noise, can be distracted and stunned. Harder stages make him smarter, not just faster. |
| Human routines (TV, milk, putting things back) | Already built: the TV, the car trip, activity spots. |
| A short, clear tutorial (Alpha 2's was the most praised) | The tutorial, below. |
| Searching one house together (Secret Neighbor) | 2–4 player co-op is the whole game. |

| Players hated in the full game | So we avoid this |
|---|---|
| Puzzles with no clues ("need a wrench? check the fridge") | A locked gate always says what it needs. |
| The house growing into a giant surreal machine with platforming | Three stages, then stop. No jumping puzzles, no new wings. |
| A neighbour who always hunts or knows where you are | Joe goes back to his routine after a search. |
| "Learning AI" nobody could see working | Every change Joe makes is a visible object. |
| Being caught costing nothing | A catch costs materials, a life, and makes the house harder. |

### The tutorial

Every new player plays it once, alone, before their first match. It can be skipped, and replayed from
the Info panel.

- **Where:** a tiny practice house with three rooms, away from the lobby. Each player gets their own
  copy, so nobody else is in it.
- **Joe:** scripted. He does the same thing every time, so the lesson cannot go wrong.
- **Length:** about 4 minutes, never more than 5. If the player stands still for 20 seconds an arrow
  points at the next thing.
- **Failing:** being caught puts the player back at the start of that step. Nothing is lost.

| # | About | The player does | They learn |
|---|---|---|---|
| 1 | 0:00 | Picks up 3 Scrap and 1 Tape in the yard | Moving, picking up materials |
| 2 | 0:30 | Opens crafting and makes a Crowbar | Crafting |
| 3 | 1:00 | Pries the boards off the back door and goes in | Tools open gates, and make noise |
| 4 | 1:30 | Walks down the hall and trips a laser alarm | Traps; noise brings Joe |
| 5 | 2:00 | Joe comes. Hides in the locker until he leaves | Joe, and hiding |
| 6 | 2:45 | Joe sits at the TV with the key behind him. Sneaks past, or throws a Noise Maker to pull him away, and takes the key | Sneaking and distraction |
| 7 | 3:30 | Opens the front door with the key and stands in the exit | Keys, and escaping |
| 8 | 4:00 | Sees "You escaped", gets 100 Scrap, and lands in the lobby next to the Stage 1 pad | Now play with others |

Crafting, doors, lasers, lockers, keys and the exit zone already exist. New work: the practice house
(Studio), a scripted Joe, one copy per player, and the on-screen hints (`TutorialController` is a
stub today). `TutorialSteps` is replaced by these eight steps; the `Tutorial` save slot already
exists.

### A match, step by step

1. Spawn in the front yard with nothing.
2. Search the open rooms for materials, food and a few ready-made tools.
3. Craft the tool the next gate needs.
4. Open the gate. Behind it is what the next gate needs.
5. Take the boards and padlocks off the basement hatch in the Deposit Room.
6. Grab Joe's secret in the basement.
7. Carry it to the exit and stand there for 5 seconds.

You lose if the clock runs out or everyone is caught.

### What you carry

| Thing | How much |
|---|---|
| Tools and keys | 5 slots (hotbar 1–5) |
| Materials | 12 units (Scavenger carries more) |
| Ready-made tools in the house | 4 per round: Lockpick, Noise Maker, Smoke Can, Medkit or Tracker |
| Food | Lying around. Sprinting makes you hungry |
| Hiding places | Lockers. The ground floor has only 3 today and needs more |

### The three stages

Escape a stage once and the next one unlocks for good. The lobby has one queue pad per stage.

| | Stage 1: Ground Floor | Stage 2: Upstairs | Stage 3: The Whole House |
|---|---|---|---|
| Size of | Hello Neighbor Pre-Alpha | Alpha 2 | Alpha 1 |
| Floors | ground floor (14 rooms) and yard | + middle floor (13 rooms) | + upper floor (9 rooms) |
| Basement | first room only | half of it | all of it, with alarms and a vault |
| Hatch | boards + 1 padlock | boards + 2 padlocks | boards + 3 padlocks |
| Gates | 3 | 5 | 9 |
| Clock | 8 min | 12 min | 15 min |
| New materials | Common, Uncommon | Rare: Circuit, Fuse, Gear | Key Blank |
| New tools | Lockpick, Crowbar, Noise Maker, Smoke Can, Medkit | Cutters, Fuse Coupler, Taser, Tracker | Ladder, Master Key |
| Joe | Easy | Medium | Hard |
| Catches before you are out | 3 | 2 | 2 |
| Pay | ×1 | ×1.5 | ×2 |
| Exit | front gate | front gate | front gate or balcony |

Floors a stage does not use are closed off at the stairs. Nothing spawns there and Joe does not go
there.

### The gates

Each gate has a normal way and, where it makes sense, a shortcut that is cheaper but louder or
riskier.

| # | Stage | Gate | Normal way | Shortcut | You get |
|---|---|---|---|---|---|
| 1 | 1+ | Door between Bedroom and Gym | Lockpick (quiet, one use) | Crowbar (loud) | **Red key** |
| 2 | 1+ | Deposit Room door | Lockpick | Crowbar | The hatch |
| 3 | 1+ | Boards on the hatch | Crowbar | — | — |
| 4 | 2+ | Boarded stairs to the middle floor | Crowbar | Ladder to a window | Rare materials |
| 5 | 2+ | Lasers around the key | Fuse Coupler in the Button Room panel | Grab the key anyway; the alarm calls Joe | **Blue key** |
| 6 | 3 | Way up to the upper floor | Ladder | — | Classroom and key rooms |
| 7 | 3 | Button Room door | Solve the two sums on the classroom board | Lockpick or Crowbar | The laser panel |
| 8 | 3 | Box in the Third Key Room | Crowbar | — | **Yellow key** |
| 9 | 3 | Basement vault | Keycard from the Second Key Room | Cut through two alarm doors and run | Joe's secret |

- The hatch padlocks are red, blue and yellow. Stage 1 uses one, Stage 2 two, Stage 3 all three.
- A **Master Key** opens any one padlock. There is one Key Blank per house.
- **When Joe drives to the Power Plant**, the garage is safe to loot. It always holds one Rare
  material.

### Joe learns

Each time Joe catches someone he changes one thing, and the players can see it:

- he **boards the shortcut** the team used most (a Crowbar takes the boards off again), or
- he **sets a trap** on the door the team used most (Cutters disarm it; stepping in it is loud and
  holds you for a moment).

At most three changes a round, and none in Stage 1 or the tutorial. This is new work: nothing today
counts which doors and windows players use, and Joe has no traps.

### What unlocks, and when

| When | You get |
|---|---|
| First login | The tutorial, Stage 1, Scavenger, 250 Scrap, the basic recipes |
| Escape Stage 1 | Stage 2, and the Cutters and Fuse Coupler recipes |
| Escape Stage 2 | Stage 3, and the Ladder and Master Key recipes |
| Craft a Noise Maker, then a Taser | The Taser recipe, then the Tracker recipe |
| 1,200 / 2,000 / 2,800 Scrap | Runner / Ghost / Tinkerer |
| 10 escapes and 3,600 Scrap | Medic |
| 15 secrets and 6,000 Scrap | Scout |
| Rank 6, 50 matches, 100 escapes | The special cosmetics in `ShopConfig` |

At about 300 Scrap a match: Stage 2 in the first session, Runner after about 4 matches, Stage 3 by
the second session.

### Rules for the code

1. **Gates are shared.** One player opens a gate, the whole team is through and credited.
2. **A locked gate says what it needs**, on the prompt and in the HUD list.
3. **The exit does nothing until someone carries Joe's secret.**
4. **Joe's secret can be dropped** and picked up by a teammate. It is never used up.
5. **Opening a gate makes a noise Joe always hears.**
6. **Only the highest stage escaped is saved.** Everything else about a match is thrown away.

### What has to be built

| Who | Work |
|---|---|
| Studio | The tutorial house. Boarded stairs between floors. Hatch boards and three padlocks. Front-gate exit. Red key in the Gym. Keycard and "Joe's secret" props. More ground-floor lockers. Three lobby pads. **Real stairs to the upper floor** — Joe cannot climb the ladder props, so without them Stage 3 has no Joe upstairs |
| Config | A `Stages` table in `RoundConfig` (floors, clock, padlocks, basement share, Joe difficulty, pay). New `TutorialSteps`. Rows in [BALANCE.md](BALANCE.md) |
| Save data | One new key for the highest stage escaped, added by the `ProfileTemplate` owner |
| Round | Queue per stage. The round carries its stage and picks the difficulty from it (today nothing picks one). Unused floors are sealed |
| House | Materials, tools and food spawn only on open floors. The hatch locks and the carried secret. The exit checks for the secret. Only the stage's share of the basement opens |
| Joe | Difficulty from the stage instead of the fixed `"Medium"`. Routine stays on open floors. Joe learns |
| Tutorial | Per-player practice house, scripted Joe, hints |
| Items | The Ladder (does nothing today) |

Since fixed (2026-10-01): class perks, cosmetics on the character, quests and badges. Still weak:
ReviveSpeedMul does nothing because there is no revive rule yet, and badge ids are 0 until the
badges are created on the dashboard.

Perk consumers: WalkSpeedMul and SprintSpeedMul in SprintService; StaminaMaxMul (divides the sprint
drain) and StaminaRegenMul (divides the walk and idle drain) in HungerService, because hunger is the
stamina pool; CarryCapacityAdd in InventoryService; CraftSpeedMul in CraftingService; NoiseMul and
StunDurationMul in JoeService; DownsBeforeCaughtAdd in CatchService; MaterialYieldAdd (whole part =
extra units, fraction = chance of one more; Common and Uncommon only), JoeSightRangeMul (unaware scans
only) and HidingLeakMul (sight build-up while hidden but exposed, never on a locked target) in
ClassPerkService through `JoeAI/Perception/TargetModifiers`, clamped 0.2-2; InteractSpeedMul on every
prompt hold (client `InteractPerkController`, server `Modules/HoldCheck`); MaterialPingRadius in
MaterialController. Quests are `QuestService` (`QuestsConfig`: a 13-quest main chain and 3 dailies a
UTC day from a pool of 16), badges `BadgeAwardService`, cosmetics `CosmeticService`
(`CosmeticsConfig`, models in `ReplicatedStorage.Assets.Cosmetics`).

### As built

| Plan | Build |
|---|---|
| Gate 1: door between Bedroom and Gym | Both Gym doors are locked; either one opens the gate. The red key is on the Gym bench |
| Gate 2: Deposit Room door | Both Deposit Room doors are locked; either one opens the gate |
| Stage 2: get into the key room | Door 'Middle Hall - SecretKeyRoom' (Lockpick or Crowbar), before the blue key |
| Gate 4 shortcut: Ladder to a window | The Empty Room ladder (ground to middle floor) |
| Gate 6: Ladder to the upper floor | The Middle Hall ladder. Joe climbs ladders too (`LadderService`), in place of real stairs |
| Gate 9: vault | A vault cage around the secret in the far basement room: Keycard (quiet) or Cutters (alarm) |
| Basement share | Stage 1: the ladder corridor (door 9 shut). Stage 2: the upper storey. Stage 3: all |
| "Opening a gate makes a noise Joe always hears" | True for boards, padlocks, ladders and the vault. Door gates make the door's own noise, so a Lockpick stays quieter than a Crowbar |
| The exit does nothing until someone carries the secret | Exits close again if the carrier drops it; once it has been carried out they stay open |
| Joe learns: board the shortcut / trap the door | Shortcut = a placed ladder; door = the door players open most. Joe walks through his own boards |
| Tutorial "Info panel" replay | A "Tutorial" button in the topbar |

---

## Classes

Six classes covering the GDD's eight specialisation axes. Each has **one passive** (always on, no input)
and **one active** (a cooldown ability on a key). Numbers live in `Shared/Config/ClassesConfig.luau` and in
[BALANCE.md](BALANCE.md).

Each class **levels** independently from XP earned while it is equipped, to a cap. Levels scale the class's
own numbers only — never add a second ability, and never cross into another class's specialisation.

### The power ceiling rule

> No class may take an outcome from "impossible" to "possible". A class may only change how expensive an
> outcome is — in time, in noise, in risk, or in materials.

Concretely: no class opens a door another class cannot open, no class becomes invisible to Joe, no class
gets a free escape. A fully levelled class is worth roughly **20-25% efficiency** in its own lane, which
is felt over a fifteen-minute match and invisible over ten seconds. This is what keeps a co-op horror
game from having a mandatory pick.

### The six

| Class | Fantasy | Passive | Active | Unlock |
|---|---|---|---|---|
| **Scavenger** *(starter)* | The one who always finds something | Sees a faint outline on material pickups through walls within a short radius, and has a chance to recover one extra unit per pickup | **Sweep** — pings every uncollected material in the current room on the HUD for a few seconds | Owned from the first login |
| **Runner** | Outpaces Joe rather than avoiding him | Larger stamina pool and faster regeneration; vaults low obstacles without the stagger | **Second Wind** — a burst of sprint speed with no stamina drain, usable only while Joe is chasing | Currency |
| **Ghost** | Is never noticed in the first place | Quieter: footsteps, crafting and door use all raise a smaller stimulus, and Joe's suspicion builds slower on this player | **Hold Breath** — while stationary or hidden, freezes suspicion accumulation entirely for a short window | Currency |
| **Tinkerer** | Turns junk into answers | Crafts faster and quieter, and each craft has a chance to refund one material | **Field Repair** — instantly recharges a placed or held item (Flashlight, Camera, one Trap) without spending a Battery | Currency + *craft 25 items* |
| **Locksmith** | Doors are suggestions | Lockpicks are not consumed on a successful pick, and simple locks resolve faster | **Master Key** — one-shot opens any *simple* lock in reach with no Lockpick at all, on a long cooldown | Currency + *complete 15 objectives* |
| **Medic** | Keeps the squad standing | Revives teammates faster, and revived teammates come back with no injury penalty | **Rally** — grants every teammate within a radius a short stamina-regeneration and noise-reduction buff | Currency + *revive 10 teammates* |

**Coverage check against the GDD's axes:** exploration → Scavenger + Camera-friendly Tinkerer;
movement → Runner; stealth → Ghost; crafting → Tinkerer; escaping Joe → Runner (outrun) and Ghost
(never chased); finding materials → Scavenger; puzzles → Locksmith; supporting others → Medic.

### Why none is strictly better

- **Scavenger** solves supply but nothing about Joe. In a house where the team already has materials, it is
  the weakest pick — and it is the free one, which is correct.
- **Runner** is only good *after* a mistake. It converts a failed stealth play into a survivable one, and
  does nothing for a team that is never seen.
- **Ghost** prevents chases but cannot end one. Once Joe is committed, Hold Breath does not help and the
  Ghost has the smallest stamina pool of the six.
- **Tinkerer** multiplies a resource the team must already have. With no materials, its passive is zero.
- **Locksmith** removes a material cost (Lockpicks) and a time cost, but a Crowbar plus patience reaches
  every door it reaches. It is a convenience class by construction.
- **Medic** is the only class whose value is strictly zero in a flawless run and the highest in a bad one.
  It is also the only class whose abilities target other players, which makes it a squad pick rather than
  a solo one.

Every class therefore has a stated round shape where it is the worst pick. If a class cannot be given
that sentence, it is over-tuned.

### Class XP

XP is earned only by the equipped class, from the same actions that pay currency (objectives, escapes,
secrets, crafts). Levels come from a cost curve through `ProgressionKit.Tracks`, so the curve can be
re-tuned without a data migration. Levelling grants no unlocks — only the class's own numbers move, in
the direction its passive already points.

---

## Currency

One soft currency, profile key `Currency`, displayed without a symbol — use `Format.Short`, not
`Format.Money`, whose `$` prefix is an artifact of the pre-pivot codebase. It is the only thing the earned-currency shop takes.

### Earning

| Source | Pays | Rule |
|---|---|---|
| Gate completed | per-gate `currency` in `RoundConfig.Objectives` | One gate of the stage's chain ([The gates](#the-gates)). Every gate's value is paid to every player in the round, not only the one who opened it. Co-op should not race. |
| Stage pay | the whole round payout ×1 / ×1.5 / ×2 | The stage's `payMultiplier`, applied last by `RewardService`. |
| Successful escape | flat, plus a bonus scaled by how much time was left on the round clock | Only for players who actually reach an exit. |
| Team escape | a flat bonus on top, to every escapee | Paid only when *all* surviving players escape. The only mechanical incentive to not abandon a teammate. |
| New location discovered | flat, **first time per account only** | Tracked per room/area id in the profile. Cannot be farmed by re-entering. |
| Secret found | flat, **first time per account only** | Lore items and hidden rooms. Repeat visits pay nothing and the marker does not reappear. |
| Puzzle solved | flat | Per puzzle instance, once per match. |
| Sabotaging Joe | small flat | Capped per match (see below), so nobody farms a stunlock loop. |
| Survival | per whole minute alive inside the house | Starts accruing only after the first minute, so a player who joins and dies has earned nothing. |
| Match completed | flat participation payment | Requires having been in the house past the first minute and having completed at least one objective or found one material. |
| Quests / daily challenges | reward value from the quest config | Granted by `QuestService` over `QuestKit`, retried through the pending list so a grant is never lost. Both the service and its config are M4 work; the FoodTruck versions were deleted, not ported. |
| Rank tier reached | one-off bonus per tier | From `RankService` over `ProgressionKit.Ladder`. Also M4; the FoodTruck `RankService` and `Ranks.luau` were deleted. |

### Anti-farm rules

These are requirements on the services, not suggestions:

1. **First-time-only bonuses are server-checked against the profile**, never against a match-local set.
2. **Per-match currency cap.** Total currency banked from a single match is clamped. The cap sits above a
   good full-clear run, so it never punishes real play — it only kills loops.
3. **No reward for dying immediately.** Survival pay starts after the first minute; the participation
   payment has an objective-or-material precondition; escape pay requires an exit.
4. **Sabotage pay is capped per match** and the cap is lower than the number of sabotages a real chase
   produces, so it is a garnish, not an income.
5. **Currency is granted server-side only**, at the moments listed, through `CurrencyService` →
   `WalletKit`. No client packet ever carries an amount.
6. **AFK players earn nothing.** A player who has not moved or interacted for a full survival tick does
   not accrue that tick.

### Banking

Currency for gates, secrets, materials, crafts and sabotage is accumulated in a **per-match ledger**
(`RewardService`), not written to the profile as it is earned. Every ledger is settled once, when the
round ends — escaped and caught players included — then multiplied by the stage's pay. A player who
disconnects before then is paid nothing. The end-of-round screen shows the payout before the number
moves in the lobby — the payout screen *is* the progression feedback.

---

## Leaderboards

| Stat | Profile key | Scope | Meaning |
|---|---|---|---|
| Wins | `Stats.Wins` | Global | Rounds where every surviving player escaped |
| Escapes | `Stats.Escapes` | Global | Personal successful escapes |
| Objectives | `Stats.ObjectivesCompleted` | Global | Lifetime gates completed |
| Currency Earned | `TotalCurrency` | Global | Lifetime gross earned, never decremented by spending |
| Secrets | `Stats.SecretsFound` | Global | Distinct secrets found |
| Games Played | `Stats.MatchesPlayed` | Global | Matches entered past the first minute |

- **Global boards** are `OrderedDataStore`-backed, one store per stat, keyed by `UserId`, rendered on the
  physical boards in the lobby. They are the existing `LeaderboardService` plumbing with a new stat list.
- **Per-server** is the Roblox player list only (`LeaderstatsService`), showing **Escapes** and
  **Currency**. Two columns; a player list is not a dashboard.
- **Update cadence:** a player's entries are written on round end and on leave, never per-event. The board
  display refreshes on a fixed interval and on round end. Writes are `pcall`'d; a failed write is dropped,
  never retried in a loop.
- `TotalCurrency` is maintained automatically by `DataManager:AdjustValue`'s `Total<Key>` pairing, so a
  currency grant updates the leaderboard stat with no extra call. Spending must therefore go through a
  path that does **not** decrement the total.

---

## UI

### Lobby

**Play is always immediately visible** — it is never inside a submenu, never behind a tab, and never
covered by a modal that does not have an explicit close. Opening any panel leaves Play reachable in one
input. This is a hard requirement from the GDD, not a layout preference.

```
┌──────────────────────────────────────────────────────────────┐
│  [icon] 12,480                                 [?] Info      │  ← currency, top-left; info, top-right
├──────────────────────────────────────────────────────────────┤
│                                                              │
│      ┌────────────────────┐                                  │
│      │   WINS      142    │                                  │
│      │   ESCAPES   318    │       ██████████████████         │
│      │   SECRETS    27    │       █                █         │
│      │  (boards, world)   │       █     P L A Y    █         │
│      └────────────────────┘       █                █         │
│                                   ██████████████████         │
│                                    Queue: 2 / 4              │
│                                                              │
├──────────────────────────────────────────────────────────────┤
│   [ CLASSES ]        [ SHOP ]        [ LEADERBOARDS ]        │  ← bottom bar, always present
└──────────────────────────────────────────────────────────────┘
```

| Element | Behaviour |
|---|---|
| Play | Joins the queue. Becomes **Leave Queue** with a live position and party count while queued. Countdown replaces the label once the party is formed. |
| Classes | Panel: class cards with fantasy line, passive, active, level bar, unlock state. Equip is one click; equipping is blocked while queued past the countdown. |
| Shop | Panel, categories as tabs. See *Shop*. |
| Currency display | Persistent, top-left, ticks up on the end-of-round payout. |
| Leaderboards | Physical world boards for browsing plus a panel for the full stat list and the player's own rank on each. |
| Game Information | Patch notes, controls, and the one-screen "how a round works" explainer. Auto-opens on a player's first ever session and never again unless opened. |

### In-match HUD

```
┌──────────────────────────────────────────────────────────────┐
│ 09:42                              ◆ ◆ ◇ ◇                   │  ← round clock; danger cue
│                                                              │
│ STAGE 1 · GROUND FLOOR                                       │
│  ✓ Get into the Gym                                          │
│  ✓ Take the red key                                          │
│  ▸ Get into the Deposit Room  (Lockpick or Crowbar)          │
│  ▸ Pry the boards off the hatch  (Crowbar)                   │
│  ▸ Open the red padlock  (Red key or a Master Key)           │
│  ✗ Take Joe's secret             (needs: the hatch open)     │
│  ✗ Carry the secret to the exit  (needs: Joe's secret)       │
│ ▓▓▓▓▓▓▓▓░░  STAMINA                                          │
│ MATERIALS 8/12   [Crowbar][Lockpick][Red key][  ][  ]        │  ← 12 units, 5 tool/key slots
│ ● Mara  ● Dev  ✗ Kit(out)  ✦ Lior(escaped)                   │  ← teammate status
└──────────────────────────────────────────────────────────────┘
```

| Element | Shows |
|---|---|
| Round clock | Time remaining, from a `TimerKit` start+duration pair so client and server agree without ticking packets. Turns red under the final minute. |
| Stamina | Sprint budget. Drains on sprint, regenerates when walking or still. Empty forces a walk. |
| Inventory | Five tool/key slots on hotbar 1–5, the selected slot highlighted, with charge state; the material count out of 12. |
| Objective tracker | The stage's gates from `RoundConfig.Objectives` (rows from later stages left out), each done / open / locked. An unfinished gate shows its `needs` line, the same text as its prompt. Several gates can be open at once. |
| Teammate status | Per player: in the house, escaped, or out (caught once too often). |
| Danger cue | See below. |

### The danger cue — what it may and may not reveal

The cue is the diamond row top-right plus its audio and vignette. It is **display only**, driven by a
server hint, and the client never computes it.

**It may reveal:**

- A coarse *level* of Joe's attention on this player: unaware / suspicious / searching / chasing.
- That Joe has left the property (the "he's away" state, which the GDD builds opportunities around).
- Rising proximity as an audio intensity and a vignette, coarse enough to convey "close" without being
  read as a distance number.

**It may not reveal:**

- Joe's position, direction, room, or distance in studs. No arrow, no compass, no minimap dot. The only
  legitimate source of Joe's location is a placed Camera or looking at him.
- Which teammate Joe is currently pursuing.
- Joe's current routine target or the timing of his next state change.
- Anything at all while the player is a spectator that a living player could not also see.

The reason is stated in the GDD: *"his movement should feel responsive without allowing him to perfectly
know the player's position at all times."* The inverse holds for the player. A cue that resolves to a
direction turns a horror game into a positioning puzzle, and the entire Search state stops mattering.

---

## Shop

Three categories, static catalogue, no rotation and no stock counters. Everything is permanently owned
once bought.

| Category | Contents | Currency |
|---|---|---|
| Classes | The five unlockable classes | Earned currency (some also gated on a stat requirement) |
| Character Cosmetics | Outfits, masks, backpacks, hats | Earned currency; a premium subset is Robux-only |
| Cosmetic Effects | Escape trails, footstep effects, revive auras, lobby emotes | Earned currency; a premium subset is Robux-only |

Every row renders these fields — the list is a requirement, not a suggestion. The renderer is
`Shared/Util/ShopCard.luau`, which **does not exist yet**: the FoodTruck card renderer was deleted in
the 2026-09-18 cleanup and M4's Shop lane writes the replacement.

| Field | Source |
|---|---|
| Item name | Config row |
| Price | Config row, in the currency it is sold for |
| Ownership status | Server-checked against `OwnedClasses` / `OwnedCosmetics` |
| Unlock requirements | Config row, rendered as the *remaining* work ("4 / 15 objectives") |
| Preview | Viewport model for cosmetics, ability summary card for classes |

### States

| State | Look | Button |
|---|---|---|
| **Available** | Full colour, price shown | **Buy** |
| **Can't afford** | Full colour, price in red | Buy, disabled, tooltip naming the shortfall |
| **Locked** | Desaturated, price hidden | Requirement text with live progress, no button |
| **Owned** | Full colour, checkmark badge, price replaced by "Owned" | **Equip** / **Equipped** for anything equippable, otherwise no button |

Purchase validation is server-side on every path: own-check, price-check, requirement-check, then a
`WalletKit:Spend`. The client's rendered state is advisory. A `Spend` failure returns one of WalletKit's
reason strings and the UI surfaces it verbatim rather than guessing.

---

## Persistence

The keys this spec needs, **as `ProfileTemplate.luau` actually declares them.** That file is frozen and
authoritative; where this doc once asked for a different name, the schema's name is the one below.

| Key | Type | Default | Notes |
|---|---|---|---|
| `Currency` | number | `250` | The single soft currency. Mirrored to `PlayerData`. |
| `TotalCurrency` | number | `0` | Auto-maintained by `AdjustValue`; the Currency Earned leaderboard. Never decremented. |
| `OwnedClasses` | `{ [string]: boolean }` | `{ Scavenger = true }` | Class ids. |
| `EquippedClass` | string | `"Scavenger"` | Must always be a key present in `OwnedClasses`; validated on load. |
| `ClassXp` | `{ [string]: number }` | `{}` | Total XP per class id. Level is always derived from the curve, never saved. |
| `OwnedCosmetics` | `{ [string]: boolean }` | `{}` | Cosmetic and effect ids share one namespace. |
| `EquippedCosmetics` | `{ [string]: string }` | `{}` | Slot id → cosmetic id. |
| `DiscoveredRecipes` | `{ [string]: boolean }` | `{}` | Every recipe the player has crafted; `RevealedBy` recipes check it. Starter and Stage recipes are not stored — they come from config and `HighestStage`. |
| `HighestStage` | number | `0` | Highest stage escaped. Stage n is unlocked when this is at least n−1. Written by `StageService` on a first escape. |
| `SecretsFound` | `{ [string]: boolean }` | `{}` | Secret ids already found, so a bonus is paid once. |
| `RankPoints` | number | `0` | Written by `RankService`; the ladder re-sums from sources, this is the cached display value. |
| `Stats.MatchesPlayed` | number | `0` | Leaderboard: Games Played. |
| `Stats.Wins` | number | `0` | Leaderboard: Wins. |
| `Stats.Escapes` | number | `0` | Leaderboard: Escapes. |
| `Stats.Caught` | number | `0` | Not on a board; feeds quests and the end screen. |
| `Stats.ObjectivesCompleted` | number | `0` | Leaderboard: Objectives. Counts gates, not rounds. |
| `Stats.MaterialsCollected` | number | `0` | Lifetime materials collected; quest kind source. |
| `Stats.ItemsCrafted` | number | `0` | Lifetime items crafted; gates the Tinkerer unlock. |
| `Stats.SecretsFound` | number | `0` | Leaderboard: Secrets. A counter beside the `SecretsFound` set, to avoid an O(n) walk per read. |
| `Stats.Revives` | number | `0` | Gates the Medic unlock. |
| `Stats.JoeStuns` | number | `0` | Quest kind source. |
| `Stats.CurrencyEarned`, `Stats.TimeSurvived` | number | `0` | End-screen and quest sources. |
| `Quests` | QuestKit state | `{ Index = 1, Progress = {}, Claimed = {}, Pending = {} }` | Main board, Chain mode. |
| `DailyQuests` | QuestKit state | same shape | Daily board, Set mode. |

There is **no per-area discovery key.** This doc's currency table pays a first-time bonus for a new
location, but the schema has no `Discovered` set to check it against — only `SecretsFound`. Either that
payout folds into secrets or the schema owner adds the key; it cannot ship as written.

`Settings`, `Tutorial`, `DailyReward`, `PlaytimeReward`, `Boosts`, `GamePasses`, `RobuxSpent`,
`LastTimeJoined`, `LastTimeLeaved`, `Playtime` and `Visits` carry over from the existing schema unchanged.
The last four are written directly by `DataManager` and must not be removed.

**Mirror whitelist.** `DataManager.MIRROR_KEYS` should mirror `Currency` and `Settings` only. Everything
else on this list reaches the client through an owner-only packet or not at all — a mirrored key costs
bandwidth on every machine in the server on every change.
