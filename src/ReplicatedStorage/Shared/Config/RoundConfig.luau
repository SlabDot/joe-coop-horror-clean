--!strict

export type Phase = "Lobby" | "Countdown" | "Active" | "Ending"

export type DifficultyId = "Easy" | "Normal" | "Hard"

export type Difficulty = {
	id: DifficultyId,
	name: string,
	healthAfterCatch: { number },
	graceSeconds: number,
}

-- "Hold" completes on a timed prompt hold; "Code" opens a keypad whose answer is generated each round;
-- "Gate" completes when another system reports it (a door forced, boards pried, a padlock opened).
export type ObjectiveKind = "Hold" | "Code" | "Gate"

export type Objective = {
	id: string,
	name: string,
	-- First stage this objective is part of; earlier stages leave it out.
	stage: number,
	-- What opens it, shown on the prompt and in the HUD while it is not done.
	needs: string?,
	room: string?,
	kind: ObjectiveKind,
	requires: { string },
	requiresItem: string?,
	holdSeconds: number,
	noise: string,
	currency: number,
	-- Item handed to the player who completes it (a key, the keycard).
	grantsItem: string?,
	-- The gate that uses up that item. Until it is done, a holder leaving the round puts the item
	-- back where it was found.
	spentBy: string?,
	-- DoorId that DoorService unlocks when this objective completes.
	unlocksDoor: string?,
	-- Opening any of these doors, by any means, completes the objective.
	doorIds: { string }?,
	-- Taking this while that objective is not done sets off the house alarm.
	alarmUnless: string?,
}

export type JoeDifficulty = "Easy" | "Medium" | "Hard"
export type PadlockColor = "Red" | "Blue" | "Yellow"

export type Stage = {
	id: number,
	name: string,
	-- RoomGraph floor names players and Joe may use. The basement is gated by its own doors.
	floors: { [string]: boolean },
	activeSeconds: number,
	padlocks: { PadlockColor },
	-- RoundConfig.Difficulty tier: how many catches a player survives.
	catchTier: DifficultyId,
	joe: JoeDifficulty,
	payMultiplier: number,
	-- Material rarities that spawn; the rarer ones arrive with later stages.
	materialRarities: { string },
	-- Whether Joe changes the house after a catch (JoeConfig.Learning).
	joeLearns: boolean,
	-- JoeEscape parts whose Exit attribute is listed here are live this stage.
	exits: { string },
}

local RoundConfig = {}

-- The house grows in three stages. Escaping a stage once unlocks the next for the account
-- (profile key HighestStage). Floors a stage does not use are sealed: nothing spawns there and
-- Joe does not plan routes into them.
RoundConfig.Stages = {
	{
		id = 1,
		name = "Ground Floor",
		floors = { ground = true, outside = true },
		activeSeconds = 480,
		padlocks = { "Red" },
		catchTier = "Easy",
		joe = "Easy",
		payMultiplier = 1,
		materialRarities = { "Common", "Uncommon" },
		joeLearns = false,
		exits = { "FrontGate" },
	},
	{
		id = 2,
		name = "Upstairs",
		floors = { ground = true, middle = true, outside = true },
		activeSeconds = 720,
		padlocks = { "Red", "Blue" },
		catchTier = "Normal",
		joe = "Medium",
		payMultiplier = 1.5,
		materialRarities = { "Common", "Uncommon", "Rare" },
		joeLearns = true,
		exits = { "FrontGate" },
	},
	{
		id = 3,
		name = "The Whole House",
		floors = { ground = true, middle = true, upper = true, outside = true },
		activeSeconds = 900,
		padlocks = { "Red", "Blue", "Yellow" },
		catchTier = "Normal",
		joe = "Hard",
		payMultiplier = 2,
		materialRarities = { "Common", "Uncommon", "Rare", "Secret" },
		joeLearns = true,
		exits = { "FrontGate", "Balcony" },
	},
} :: { Stage }

-- Where a floor starts, for points outside every room's bounds (the yard, the stairwell). Checked
-- top down; anything below Basement.DepthY is the basement.
RoundConfig.FloorLevels = {
	{ floor = "upper", fromY = 56 },
	{ floor = "middle", fromY = 30 },
	{ floor = "ground", fromY = -math.huge },
}

RoundConfig.Party = {
	MinPlayers = 2,
	MaxPlayers = 4,
	-- Seconds the queue waits for MaxPlayers once MinPlayers are ready before starting anyway.
	FillSeconds = 30,
	-- A solo player can start after this long if nobody else queues, at HouseScaling's 1-player values.
	SoloFallbackSeconds = 90,
	AllowSolo = true,
}

-- Seconds each phase lasts. The round clock players see comes from the stage.
RoundConfig.Phases = {
	Countdown = 10,
	Ending = 20,
	-- Seconds in the lobby between rounds before the queue reopens.
	LobbyCooldown = 20,
}

RoundConfig.Timing = {
	-- Joe stays in Idle for this long after the round starts, so nobody is grabbed at spawn.
	JoeGraceSeconds = 20,
	-- Last N seconds of Active: Joe's chase gives up slower and exits stay lit, to force an ending.
	EndgameSeconds = 120,
	EndgameChaseGiveUpMultiplier = 1.6,
	-- Seconds of standing in an exit zone to escape; interrupted by taking a grab.
	EscapeHoldSeconds = 5,
	-- After the first escape, everyone else has this long before the round force-ends.
	EscapeGraceSeconds = 60,
}

-- Per player count, so a 2-player round is not a 4-player round with fewer hands.
RoundConfig.HouseScaling = {
	[1] = { materialNodeMultiplier = 0.7, joeSpeedMultiplier = 0.92 },
	[2] = { materialNodeMultiplier = 0.85, joeSpeedMultiplier = 0.96 },
	[3] = { materialNodeMultiplier = 1.0, joeSpeedMultiplier = 1.0 },
	[4] = { materialNodeMultiplier = 1.15, joeSpeedMultiplier = 1.04 },
}

-- How forgiving Joe's grab is. `healthAfterCatch[n]` is the fraction of max health a player is
-- left on after their nth catch, so its length is how many catches they survive; the next one
-- ends their round. An empty list means the first grab is final. `graceSeconds` is how long Joe
-- stops treating them as a target after a survivable catch, measured from the teleport.
RoundConfig.Difficulty = {
	Default = "Normal" :: DifficultyId,
	Order = { "Easy", "Normal", "Hard" } :: { DifficultyId },
	Tiers = {
		Easy = {
			id = "Easy",
			name = "Easy",
			healthAfterCatch = { 0.75, 0.5, 0.25 },
			graceSeconds = 15,
		},
		Normal = {
			id = "Normal",
			name = "Normal",
			healthAfterCatch = { 0.6, 0.3 },
			graceSeconds = 10,
		},
		Hard = {
			id = "Hard",
			name = "Hard",
			healthAfterCatch = {},
			graceSeconds = 0,
		},
	} :: { [DifficultyId]: Difficulty },
}

-- A round ends the moment any of these is true; they are checked in this order.
RoundConfig.EndConditions = {
	-- Every player who is still alive has reached an exit.
	AllEscaped = { outcome = "Escaped", win = true },
	-- Every player is caught or bled out.
	AllCaught = { outcome = "Caught", win = false },
	-- The stage clock expired.
	TimeUp = { outcome = "TimeUp", win = false },
}

-- A win is recorded per player, not per round: an escapee wins even if the team is wiped.
RoundConfig.Scoring = {
	EscapeCountsAsWin = true,
	-- The whole team gets this flag when every objective was completed, for quests and stats.
	FullClearBonus = true,
}

-- The gate chain, in the order the HUD lists it. `room` is a RoomGraph node name. Every row says
-- what opens it; most gates have a normal way and a cheaper but louder shortcut. "Scripted" is a
-- noise Joe hears wherever he is. Door gates make the door's own noise instead, so a Lockpick
-- stays quieter than a Crowbar; "None" adds nothing.
RoundConfig.Objectives = {
	{
		id = "GymDoor",
		name = "Get into the Gym",
		stage = 1,
		needs = "Lockpick (quiet) or Crowbar (loud)",
		room = "Gym",
		kind = "Gate",
		requires = {},
		holdSeconds = 0,
		noise = "None",
		currency = 25,
		doorIds = { "Bedroom - Gym", "Ground Hall_2 - Gym" },
	},
	{
		id = "RedKey",
		name = "Take the red key",
		stage = 1,
		room = "Gym",
		kind = "Hold",
		requires = {},
		holdSeconds = 1.5,
		noise = "Drop",
		currency = 30,
		grantsItem = "RedKey",
		spentBy = "RedPadlock",
	},
	{
		id = "StairBoards",
		name = "Get upstairs",
		stage = 2,
		needs = "Crowbar on the stair boards, or a Ladder in the Bedroom",
		kind = "Gate",
		requires = {},
		holdSeconds = 0,
		noise = "Scripted",
		currency = 30,
	},
	{
		id = "LaserButton",
		name = "Kill the lasers from the Button Room panel",
		stage = 2,
		needs = "Fuse Coupler",
		room = "Button Room",
		kind = "Hold",
		requires = {},
		requiresItem = "FuseCoupler",
		holdSeconds = 5,
		noise = "Scripted",
		currency = 50,
	},
	{
		id = "SecretKeyDoor",
		name = "Get into the key room",
		stage = 2,
		needs = "Lockpick (quiet) or Crowbar (loud)",
		room = "SecretKeyRoom",
		kind = "Gate",
		requires = {},
		holdSeconds = 0,
		noise = "None",
		currency = 25,
		doorIds = { "Middle Hall - SecretKeyRoom" },
	},
	{
		id = "SecretKey",
		name = "Take the blue key",
		stage = 2,
		needs = "Lasers off, or grab it and run",
		room = "SecretKeyRoom",
		kind = "Hold",
		requires = {},
		holdSeconds = 2,
		noise = "Drop",
		currency = 40,
		grantsItem = "BlueKey",
		spentBy = "BluePadlock",
		alarmUnless = "LaserButton",
	},
	{
		id = "UpperLadder",
		name = "Get up to the top floor",
		stage = 3,
		needs = "Ladder in the Middle Hall",
		kind = "Gate",
		requires = {},
		holdSeconds = 0,
		noise = "Scripted",
		currency = 30,
	},
	{
		id = "ClassroomCode",
		name = "Open the Button Room",
		stage = 3,
		needs = "The sums on the classroom board, or a Lockpick or Crowbar",
		room = "ClassRoom",
		kind = "Code",
		requires = {},
		holdSeconds = 0,
		noise = "Door",
		currency = 40,
		unlocksDoor = "Button Room - WatchRoom1",
		doorIds = { "Button Room - WatchRoom1" },
	},
	{
		id = "ThirdKey",
		name = "Pry open the box for the yellow key",
		stage = 3,
		needs = "Crowbar",
		room = "ThirdKeyRoom",
		kind = "Hold",
		requires = {},
		requiresItem = "Crowbar",
		holdSeconds = 4,
		noise = "Break",
		currency = 50,
		grantsItem = "YellowKey",
		spentBy = "YellowPadlock",
	},
	{
		id = "SecondKey",
		name = "Take the keycard",
		stage = 3,
		room = "SecondKeyRoom",
		kind = "Hold",
		requires = {},
		holdSeconds = 1.5,
		noise = "Drop",
		currency = 40,
		grantsItem = "Keycard",
		spentBy = "Vault",
	},
	{
		id = "DepositDoor",
		name = "Get into the Deposit Room",
		stage = 1,
		needs = "Lockpick (quiet) or Crowbar (loud)",
		room = "Deposit Room",
		kind = "Gate",
		requires = {},
		holdSeconds = 0,
		noise = "None",
		currency = 25,
		doorIds = { "Deposit Room - Ground Hall_2", "Deposit Room - Ground Hall_2 #2" },
	},
	{
		id = "HatchBoards",
		name = "Pry the boards off the hatch",
		stage = 1,
		needs = "Crowbar",
		room = "Deposit Room",
		kind = "Gate",
		requires = {},
		holdSeconds = 0,
		noise = "Scripted",
		currency = 30,
	},
	{
		id = "RedPadlock",
		name = "Open the red padlock",
		stage = 1,
		needs = "Red key or a Master Key",
		room = "Deposit Room",
		kind = "Gate",
		requires = {},
		holdSeconds = 0,
		noise = "Scripted",
		currency = 30,
	},
	{
		id = "BluePadlock",
		name = "Open the blue padlock",
		stage = 2,
		needs = "Blue key or a Master Key",
		room = "Deposit Room",
		kind = "Gate",
		requires = {},
		holdSeconds = 0,
		noise = "Scripted",
		currency = 30,
	},
	{
		id = "YellowPadlock",
		name = "Open the yellow padlock",
		stage = 3,
		needs = "Yellow key or a Master Key",
		room = "Deposit Room",
		kind = "Gate",
		requires = {},
		holdSeconds = 0,
		noise = "Scripted",
		currency = 30,
	},
	{
		id = "Vault",
		name = "Open the basement vault",
		stage = 3,
		needs = "Keycard, or Cutters (sets off the alarm)",
		kind = "Gate",
		requires = {},
		holdSeconds = 0,
		noise = "None",
		currency = 60,
	},
	{
		id = "TakeSecret",
		name = "Take Joe's secret from the basement",
		stage = 1,
		needs = "The hatch open",
		kind = "Gate",
		requires = {},
		holdSeconds = 0,
		noise = "Drop",
		currency = 60,
	},
	{
		id = "Deliver",
		name = "Carry the secret to the exit",
		stage = 1,
		needs = "Joe's secret",
		kind = "Gate",
		requires = { "TakeSecret" },
		holdSeconds = 0,
		noise = "None",
		currency = 0,
	},
} :: { Objective }

-- The house puzzles around the objectives.
RoundConfig.Puzzles = {
	-- The classroom code is the answers to two sums on the board, each addend 1..CodeAddendMax.
	CodeAddendMax = 9,
	-- Seconds a player waits after a wrong code, so the keypad cannot be brute-forced.
	CodeRetrySeconds = 3,
	-- Seconds between alarms from one player walking through the laser beams.
	LaserAlarmCooldown = 6,
	-- Seconds the alarm lights flash after the lasers are killed or tripped.
	AlarmFlashSeconds = 8,
}

-- The basement is a separate level under the house, reached through the Deposit Room hatch. Joe
-- cannot path to it, so he takes the hatch too.
RoundConfig.Basement = {
	-- Anything below this height is in the basement.
	DepthY = -50,
	HatchHoldSeconds = 1,
	HatchCooldownSeconds = 3,
	-- Joe follows a player he is hunting through the hatch when he is this close to it.
	JoeFollowRadius = 40,
	-- Seconds between an alarm or a chase reaching the hatch and Joe coming through it.
	JoeFollowDelay = 4,
	-- Seconds Joe spends calm in the basement before he climbs back up.
	JoeReturnCalmSeconds = 12,
}

-- The Deposit Room hatch is boarded and padlocked; the stage decides how many padlocks.
RoundConfig.Hatch = {
	BoardsHoldSeconds = 4,
	PadlockHoldSeconds = 1.5,
	-- Key item that opens each padlock. A Master Key opens any one.
	PadlockKeys = { Red = "RedKey", Blue = "BlueKey", Yellow = "YellowKey" } :: { [string]: string },
	UniversalKey = "MasterKey",
	Tool = "Crowbar",
}

-- Joe's secret: the thing in the basement the whole match is about.
RoundConfig.Secret = {
	PickupHoldSeconds = 2,
	-- Seconds after a drop before anyone can pick it up again, so a mashed key cannot juggle it.
	RegrabSeconds = 1,
	-- The stage 3 vault around the secret: a quiet keycard, or loud cutters that sound the alarm.
	VaultKeycard = "Keycard",
	VaultKeycardHoldSeconds = 2,
	VaultCutter = "Cutters",
	VaultCutHoldSeconds = 5,
}

-- Boards nailed over a way through: the stairs between stages, and whatever Joe boards up.
RoundConfig.Boards = {
	HoldSeconds = 3,
	Tool = "Crowbar",
}

-- Ladder spots: a crafted Ladder placed at the foot opens a climb for the rest of the round.
RoundConfig.Ladders = {
	Item = "Ladder",
	PlaceHoldSeconds = 2,
	ClimbHoldSeconds = 1,
	ClimbCooldownSeconds = 2,
	-- Joe follows a player he is chasing up or down a ladder when he is this close to its foot.
	JoeFollowRadius = 40,
	JoeFollowDelay = 3,
	-- Seconds Joe spends calm on a floor he reached by ladder before he climbs back down.
	JoeReturnCalmSeconds = 45,
	-- Per calm second, the chance Joe climbs a placed ladder to check the floor above.
	JoeVisitChancePerSecond = 0.004,
}

-- The basement's sliding security doors. They open for anyone nearby, Joe included; a player
-- opening an armed one sets off its alarm.
RoundConfig.SecurityDoors = {
	OpenRadius = 9,
	-- The basement's two storeys are stacked, so a door only opens for someone on its own floor.
	OpenHeight = 8,
	CloseDelay = 1.5,
	SlideSeconds = 0.35,
	SlideDistance = 6.5,
	-- Doors armed at random each round; their alarm light shows red.
	ArmedPerRound = 4,
}

-- Exits do nothing until someone carries Joe's secret. Once it has been carried out they stay
-- open for the rest of the team.
RoundConfig.Exits = {
	-- Studs of the exit zone a player must stay inside for EscapeHoldSeconds.
	ZoneRadius = 8,
	-- Exits glow for everyone once open; hiding the ending from teammates is not fun.
	BroadcastWhenUnlocked = true,
}

RoundConfig.Spectate = {
	-- An escaped or caught player spectates living teammates rather than returning to the lobby alone.
	Enabled = true,
	-- Caught players can still ping a position for the living, once per this many seconds.
	PingCooldown = 20,
}

function RoundConfig.GetStage(stageId: number): Stage
	return RoundConfig.Stages[stageId] or RoundConfig.Stages[1]
end

return RoundConfig
