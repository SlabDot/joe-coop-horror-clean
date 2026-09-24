--!strict

export type Phase = "Lobby" | "Countdown" | "Active" | "Ending"

export type DifficultyId = "Easy" | "Normal" | "Hard"

export type Difficulty = {
	id: DifficultyId,
	name: string,
	healthAfterCatch: { number },
	graceSeconds: number,
}

export type Objective = {
	id: string,
	name: string,
	room: string,
	requires: { string },
	requiresItem: string?,
	holdSeconds: number,
	noise: string,
	currency: number,
}

local RoundConfig = {}

RoundConfig.Party = {
	MinPlayers = 2,
	MaxPlayers = 4,
	-- Seconds the queue waits for MaxPlayers once MinPlayers are ready before starting anyway.
	FillSeconds = 30,
	-- A solo player can start after this long if nobody else queues, at HouseScaling's 1-player values.
	SoloFallbackSeconds = 90,
	AllowSolo = true,
}

-- Seconds each phase lasts. Active is the round clock players see.
RoundConfig.Phases = {
	Countdown = 10,
	Active = 900,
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
	[1] = { objectivesRequired = 2, materialNodeMultiplier = 0.7, joeSpeedMultiplier = 0.92 },
	[2] = { objectivesRequired = 3, materialNodeMultiplier = 0.85, joeSpeedMultiplier = 0.96 },
	[3] = { objectivesRequired = 4, materialNodeMultiplier = 1.0, joeSpeedMultiplier = 1.0 },
	[4] = { objectivesRequired = 5, materialNodeMultiplier = 1.15, joeSpeedMultiplier = 1.04 },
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
	-- Phases.Active expired.
	TimeUp = { outcome = "TimeUp", win = false },
}

-- A win is recorded per player, not per round: an escapee wins even if the team is wiped.
RoundConfig.Scoring = {
	EscapeCountsAsWin = true,
	-- The whole team gets this flag when every objective was completed, for quests and stats.
	FullClearBonus = true,
}

-- Objectives are authored per house layout; `room` is a RoomGraph node name. `requires` lists
-- objective ids that must be complete first, which is what makes the house a chain rather than
-- five parallel buttons.
RoundConfig.Objectives = {
	{
		id = "FindKeys",
		name = "Find the basement keys",
		room = "SecretKeyRoom",
		requires = {},
		holdSeconds = 2,
		noise = "Drop",
		currency = 40,
	},
	{
		id = "OpenBasement",
		name = "Open the basement door",
		room = "Hallway",
		requires = { "FindKeys" },
		requiresItem = "Lockpick",
		holdSeconds = 6,
		noise = "Door",
		currency = 40,
	},
	{
		id = "RestorePower",
		name = "Restore the fuse box",
		room = "Deposit Room",
		requires = { "OpenBasement" },
		requiresItem = "FuseCoupler",
		holdSeconds = 10,
		noise = "Break",
		currency = 60,
	},
	{
		id = "DisableAlarm",
		name = "Cut the alarm wiring",
		room = "Button Room",
		requires = { "RestorePower" },
		requiresItem = "Cutters",
		holdSeconds = 8,
		noise = "Craft",
		currency = 50,
	},
	{
		id = "UnlockGate",
		name = "Unlock the perimeter gate",
		room = "Outside",
		requires = { "DisableAlarm" },
		requiresItem = "Crowbar",
		holdSeconds = 8,
		noise = "Break",
		currency = 60,
	},
} :: { Objective }

-- Exits open only once this many objectives are complete; HouseScaling sets the count per party size.
RoundConfig.Exits = {
	-- Exit nodes in the map, tagged "JoeEscape". More exits than required, so the ending is a choice.
	Count = 3,
	-- Studs of the exit zone a player must stay inside for EscapeHoldSeconds.
	ZoneRadius = 8,
	-- Exits glow for everyone once unlocked; hiding the ending from teammates is not fun.
	BroadcastWhenUnlocked = true,
}

RoundConfig.Spectate = {
	-- An escaped or caught player spectates living teammates rather than returning to the lobby alone.
	Enabled = true,
	-- Caught players can still ping a position for the living, once per this many seconds.
	PingCooldown = 20,
}

return RoundConfig
