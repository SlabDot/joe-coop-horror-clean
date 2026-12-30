# Game Plan

## Overview

Joe is a co-op horror game for two to four players. The players sneak into Joe's house together and try to reach his basement before he catches them.

The goal of every match is the same: get into the basement, take what Joe is hiding, and get out.

Players start with nothing. They search the house for materials, craft tools, and use those tools to open locked parts of the house. The house starts small and becomes bigger each time the players win.

Everything in this plan is built (see the 2026-10-01 changelog entry). The numbers may change after playtesting; they live in `RoundConfig`, `JoeConfig` and `TutorialSteps`, with a row each in BALANCE.md.

## A Match

A match takes place in Joe's house and lasts between 8 and 15 minutes, depending on the stage.

The basement hatch is boarded up and padlocked. Everything the players need to open it is behind another locked door, so the house opens one step at a time.

The steps of a match:

1. Players spawn in the front yard with empty hands.
2. They search the open rooms for materials, food and a few ready-made tools.
3. They craft the tool the next locked area needs.
4. They open that area. Inside is what the area after it needs.
5. They remove the boards and padlocks from the basement hatch.
6. They take Joe's secret from the basement.
7. They carry it to the exit and stand there for 5 seconds.

The match is lost when:

- The timer runs out.
- Every player has been caught too many times.

A caught player is thrown back into the yard and drops half of their materials. They keep their tools.

After the match, players return to the lobby and receive Scrap, the game's currency. Nothing from inside the house is kept. Materials, tools and keys are gone.

## What the Player Has

Players carry very little, so they have to choose what to keep.

- 5 slots for tools and keys.
- Room for 12 materials.
- A few ready-made tools are placed in the house each match, such as a Lockpick, a Noise Maker or a Medkit.
- Food is found around the house. Sprinting makes the player hungry.
- Lockers can be used to hide from Joe.

The most important tools always have to be crafted. They are never found lying around.

## House Stages

The house has three stages. Each stage opens one more floor and adds one more padlock to the basement hatch.

A player unlocks the next stage by escaping the current one once. The unlock is permanent.

### Stage 1: Ground Floor

- Only the ground floor and the yard are open.
- The hatch has boards and 1 padlock.
- The match lasts 8 minutes.
- Joe is on his easiest setting. A player can be caught 3 times.
- Tools needed: Lockpick, Crowbar.

### Stage 2: Upstairs

- The middle floor opens.
- The hatch has boards and 2 padlocks.
- The match lasts 12 minutes.
- Joe is harder. A player can be caught 2 times.
- Rare materials appear.
- New tools: Cutters, Fuse Coupler, Taser, Tracker.
- Joe starts to react to what the players do.
- Players earn more Scrap than in Stage 1.

### Stage 3: The Whole House

- The upper floor opens, and so does the whole basement with its alarm doors and vault.
- The hatch has boards and 3 padlocks.
- The match lasts 15 minutes.
- Joe is on his hardest setting.
- New tools: Ladder, Master Key.
- Players earn the most Scrap here.

Floors that a stage does not use are closed off. Nothing spawns there and Joe does not go there.

## Locked Areas and Shortcuts

Each locked area has a normal way to open it. Many also have a shortcut. A shortcut costs fewer materials but is louder or more dangerous.

A locked area always tells the player what it needs.

Examples:

- A locked door can be opened quietly with a Lockpick, or loudly with a Crowbar.
- The boards on the hatch and on the stairs come off with a Crowbar.
- A key guarded by lasers can be taken safely after the lasers are switched off with a Fuse Coupler. It can also be grabbed straight away, but the alarm calls Joe.
- A door with a code can be opened by solving the sums on the classroom board, or forced with a Crowbar.
- A Master Key opens any one padlock on the hatch.
- When Joe drives away to the Power Plant, the garage is safe to search.

## Joe

Joe lives in the house. He is not always hunting.

- He follows a routine: he walks around, watches TV, checks rooms, and sometimes drives away.
- He hears noise and goes to look. Crafting, forcing doors and alarms all make noise.
- He chases players he sees. If he loses them, he searches, then goes back to his routine.
- Players can hide from him, distract him, and stun him for a short time.

From Stage 2, Joe also learns. After he catches a player, he changes one thing in the house:

- He boards up the shortcut the players used most, or
- He sets a trap on the door the players used most.

Players can always see what he changed, and they can undo it with the right tool.

## Tutorial

Every new player plays the tutorial once, alone, before their first match. It takes at most 5 minutes and can be skipped.

The tutorial takes place in its own small house. No other players are there. Joe does the same thing every time, so nothing can go wrong.

The steps of the tutorial:

1. Pick up materials in the yard.
2. Craft a Crowbar.
3. Use the Crowbar to get into the house.
4. Walk into a trap. The alarm goes off.
5. Joe comes. Hide in a locker until he leaves.
6. Get out and crouch. Crouching is silent and harder to see.
7. Sneak past Joe, or distract him, and take the key. The suspicion eye at the top fills while he can
   see you; crouching keeps it low, and a full eye is a catch.
8. Open the front door with the key and escape. A tip shows how to sprint and that sprinting makes you
   hungry.
9. Receive a small reward, learn that the "i" icon at the top opens Game Info, and arrive in the
   lobby, ready to play with other players.

Step text names the player's own controls (keyboard, controller or touch). If the player is caught,
they restart the current step. If they stand still for too long, an arrow shows where to go.

## Progression

Players keep their progress between matches.

Stages:

- Escaping Stage 1 unlocks Stage 2.
- Escaping Stage 2 unlocks Stage 3.

Recipes:

- The basic recipes are known from the start.
- New recipes appear when the player reaches a new stage.
- Some recipes appear after crafting a simpler item first.

Classes:

- Every player starts with the Scavenger.
- Runner, Ghost and Tinkerer are bought with Scrap.
- Medic needs Scrap and 10 escapes.
- Scout needs Scrap and 15 secrets found.
- A class makes something cheaper or faster. It never makes the impossible possible.

Cosmetics:

- Skins, hats and effects are bought with Scrap.
- A few need a rank or a milestone first.

A match pays about 300 Scrap. The first new class costs 1,200 Scrap, which is about four matches.

This creates a progression loop:

Play → Escape → Earn Scrap → Unlock a Stage, Class or Recipe → Play a Bigger House

## Design Goal

The game is inspired by the early alpha versions of Hello Neighbor. Those versions were the best loved, more than the full game.

Players loved:

- One clear goal and one mystery: what is in the basement?
- A small house that feels real, with several ways in.
- A neighbour who visibly reacts to what the player does.
- A neighbour who can be tricked, not only outrun.
- A short and clear tutorial.

Players disliked in the full game:

- Puzzles with no clues.
- A house that grew into a huge, strange machine with jumping puzzles.
- A neighbour who always knows where the player is.
- Being caught with no real cost.

Joe should keep the first list and avoid the second. The house should stay small and believable, every locked area should explain itself, and Joe should feel like a person who lives there and learns.
