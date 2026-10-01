--!strict
-- Kinds: Match, Escape, ReachStage (value: highest stage escaped), Objective, SecretFound, SecretTaken,
-- SecretDelivered, Material, Craft, ItemUsed, Stun, Hide, Revive, Shortcut, Earn.
-- Ids are numbers and unique across both boards; claims are sent by id alone.

export type Quest = {
	id: number,
	kind: string,
	target: number,
	filter: { [string]: any }?,
	text: string,
	rewards: { currency: number },
}

local PADLOCKS = { "RedPadlock", "BluePadlock", "YellowPadlock" }

local QuestsConfig = {}

QuestsConfig.Main = {
	{ id = 1, kind = "Match", target = 1, text = "Play a round in Joe's house", rewards = { currency = 50 } },
	{ id = 2, kind = "Material", target = 5, text = "Collect 5 materials", rewards = { currency = 50 } },
	{
		id = 3,
		kind = "Craft",
		target = 1,
		filter = { recipe = { "Lockpick", "Crowbar" } },
		text = "Craft a Lockpick or a Crowbar",
		rewards = { currency = 75 },
	},
	{ id = 4, kind = "Hide", target = 1, text = "Hide from Joe", rewards = { currency = 50 } },
	{
		id = 5,
		kind = "Objective",
		target = 1,
		filter = { objective = "RedKey" },
		text = "Take the red key",
		rewards = { currency = 75 },
	},
	{
		id = 6,
		kind = "Objective",
		target = 1,
		filter = { objective = PADLOCKS },
		text = "Open a padlock",
		rewards = { currency = 100 },
	},
	{
		id = 7,
		kind = "ReachStage",
		target = 1,
		text = "Escape the Ground Floor to unlock Upstairs",
		rewards = { currency = 150 },
	},
	{ id = 8, kind = "Stun", target = 1, text = "Stun Joe", rewards = { currency = 100 } },
	{
		id = 9,
		kind = "SecretTaken",
		target = 1,
		text = "Take Joe's secret from the basement",
		rewards = { currency = 125 },
	},
	{ id = 10, kind = "SecretDelivered", target = 1, text = "Carry Joe's secret out", rewards = { currency = 200 } },
	{
		id = 11,
		kind = "ReachStage",
		target = 2,
		text = "Escape Upstairs to unlock the Whole House",
		rewards = { currency = 250 },
	},
	{
		id = 12,
		kind = "Objective",
		target = 1,
		filter = { objective = "Vault" },
		text = "Open the basement vault",
		rewards = { currency = 200 },
	},
	{ id = 13, kind = "ReachStage", target = 3, text = "Escape the Whole House", rewards = { currency = 500 } },
} :: { Quest }

QuestsConfig.Daily = {
	PerDay = 3,
	-- Mixed into the UTC day number so the daily roll can be reshuffled without changing the pool.
	Seed = 7919,
	Pool = {
		{ id = 101, kind = "Escape", target = 1, text = "Escape the house", rewards = { currency = 100 } },
		{ id = 102, kind = "Match", target = 3, text = "Play 3 rounds", rewards = { currency = 75 } },
		{ id = 103, kind = "Material", target = 15, text = "Collect 15 materials", rewards = { currency = 75 } },
		{
			id = 104,
			kind = "Material",
			target = 1,
			filter = { rarity = { "Rare", "Secret" } },
			text = "Find a rare material",
			rewards = { currency = 100 },
		},
		{ id = 105, kind = "Craft", target = 3, text = "Craft 3 items", rewards = { currency = 75 } },
		{
			id = 106,
			kind = "Craft",
			target = 1,
			filter = { recipe = "Medkit" },
			text = "Craft a Medkit",
			rewards = { currency = 75 },
		},
		{ id = 107, kind = "Stun", target = 2, text = "Stun Joe twice", rewards = { currency = 100 } },
		{ id = 108, kind = "Hide", target = 3, text = "Hide from Joe 3 times", rewards = { currency = 50 } },
		{ id = 109, kind = "Revive", target = 1, text = "Revive a teammate", rewards = { currency = 100 } },
		{
			id = 110,
			kind = "Objective",
			target = 2,
			filter = { objective = PADLOCKS },
			text = "Open 2 padlocks",
			rewards = { currency = 100 },
		},
		{ id = 111, kind = "Objective", target = 5, text = "Complete 5 objectives", rewards = { currency = 75 } },
		{ id = 112, kind = "SecretFound", target = 1, text = "Find a secret in the house", rewards = { currency = 100 } },
		{ id = 113, kind = "SecretDelivered", target = 1, text = "Carry Joe's secret out", rewards = { currency = 150 } },
		{ id = 114, kind = "Shortcut", target = 2, text = "Use 2 shortcuts", rewards = { currency = 75 } },
		{
			id = 115,
			kind = "Earn",
			target = 500,
			filter = { source = "Round" },
			text = "Earn 500 coins from rounds",
			rewards = { currency = 100 },
		},
		{ id = 116, kind = "ItemUsed", target = 3, text = "Use 3 crafted items", rewards = { currency = 75 } },
	} :: { Quest },
}

-- Roblox badge ids for this universe; id 0 skips the award.
QuestsConfig.Badges = {
	-- [stageId] = badge for the first escape of that stage.
	StageEscaped = { [1] = 0, [2] = 0, [3] = 0 } :: { [number]: number },
	FirstSecretDelivered = 0,
}

return QuestsConfig
