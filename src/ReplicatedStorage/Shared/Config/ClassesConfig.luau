--!strict

export type UnlockKind = "Free" | "Currency" | "Stat" | "Gamepass"

export type Unlock = {
	kind: UnlockKind,
	price: number?,
	stat: string?,
	atLeast: number?,
	gamepass: string?,
	text: string,
}

-- Every perk is a multiplier on a base value, or a flat addition where the field name says so.
-- A missing field means "no change"; ClassService applies only what is present.
export type Perks = {
	WalkSpeedMul: number?,
	SprintSpeedMul: number?,
	StaminaMaxMul: number?,
	StaminaRegenMul: number?,
	NoiseMul: number?,
	CraftSpeedMul: number?,
	CarryCapacityAdd: number?,
	MaterialYieldAdd: number?,
	ReviveSpeedMul: number?,
	InteractSpeedMul: number?,
	HidingLeakMul: number?,
	JoeSightRangeMul: number?,
	DownsBeforeCaughtAdd: number?,
	MaterialPingRadius: number?,
	StunDurationMul: number?,
	ThrowNoiseMul: number?,
	DistractLingerMul: number?,
	NutritionMul: number?,
	RandomItemsAdd: number?,
	JackpotChanceAdd: number?,
	RareRollsAdd: number?,
}

-- One of a class's three perks. The first comes with the class; the others are bought in order.
export type Perk = {
	name: string,
	price: number,
	stats: Perks,
	-- Each class level past 1 adds this to the matching stat, up to MaxLevel.
	perLevel: Perks?,
	-- Items handed out at round start while this perk is unlocked.
	kit: { string }?,
}

-- An entry in the Gambler's roll table, drawn by `weight` once the class reaches `level`. A `rare`
-- row is only drawn with the RareRollsAdd perk.
export type RollItem = {
	item: string,
	weight: number,
	level: number,
	rare: boolean?,
}

export type Class = {
	id: string,
	name: string,
	blurb: string,
	-- Placeholder emoji until the class has real art.
	icon: string,
	unlock: Unlock,
	-- Shown in the class list but cannot be bought or equipped yet.
	comingSoon: boolean?,
	perks: { Perk },
}

local ClassesConfig = {}

-- XP to go from `level` to `level + 1` is XpBase * XpGrowth^(level - 1). ClassService builds the
-- ProgressionKit.Tracks curve from these, so the numbers stay data. 120 rising 45% per level puts
-- level 10 at roughly 4,600 total XP, about 25 full rounds.
ClassesConfig.MaxLevel = 10
ClassesConfig.XpBase = 120
ClassesConfig.XpGrowth = 1.45
-- Health left after a catch granted by DownsBeforeCaughtAdd on a difficulty with no survivable
-- catches of its own (Hard), where there is no last tier value to reuse.
ClassesConfig.ExtraCatchHealthFraction = 0.25

-- How the class screen words each perk. "Mul" shows the change as a percent, "Percent" shows a
-- flat fraction as a percent, "Add" shows the number itself, "Flag" shows only the label.
ClassesConfig.PerkText = {
	WalkSpeedMul = { label = "walk speed", style = "Mul" },
	SprintSpeedMul = { label = "sprint speed", style = "Mul" },
	StaminaMaxMul = { label = "max stamina", style = "Mul" },
	StaminaRegenMul = { label = "stamina regen", style = "Mul" },
	NoiseMul = { label = "noise", style = "Mul" },
	CraftSpeedMul = { label = "craft speed", style = "Mul" },
	CarryCapacityAdd = { label = "carry capacity", style = "Add" },
	MaterialYieldAdd = { label = "bonus material chance", style = "Percent" },
	ReviveSpeedMul = { label = "revive speed", style = "Mul" },
	InteractSpeedMul = { label = "repair & unlock speed", style = "Mul" },
	HidingLeakMul = { label = "noticed while hiding", style = "Mul" },
	JoeSightRangeMul = { label = "Joe's sight range", style = "Mul" },
	DownsBeforeCaughtAdd = { label = "extra catch survived", style = "Add" },
	MaterialPingRadius = { label = "studs material ping", style = "Add" },
	StunDurationMul = { label = "stun duration", style = "Mul" },
	ThrowNoiseMul = { label = "throw loudness", style = "Mul" },
	DistractLingerMul = { label = "time Joe stays distracted", style = "Mul" },
	NutritionMul = { label = "food restored", style = "Mul" },
	RandomItemsAdd = { label = "random items each match", style = "Add" },
	JackpotChanceAdd = { label = "chance of a bonus item", style = "Percent" },
	RareRollsAdd = { label = "rare items can be rolled", style = "Flag" },
} :: { [string]: { label: string, style: "Mul" | "Percent" | "Add" | "Flag" } }

-- What the Gambler can roll at round start. Keys, fuses and other objective items are never in
-- here, so a lucky roll can't skip the gate chain.
ClassesConfig.RollTable = {
	{ item = "Apple", weight = 6, level = 1 },
	{ item = "Sandwich", weight = 5, level = 1 },
	{ item = "WaterBottle", weight = 5, level = 1 },
	{ item = "Lockpick", weight = 4, level = 1 },
	{ item = "NoiseMaker", weight = 4, level = 1 },
	{ item = "SmokeCan", weight = 3, level = 3 },
	{ item = "Medkit", weight = 3, level = 3 },
	{ item = "Crowbar", weight = 2, level = 1, rare = true },
	{ item = "Tracker", weight = 2, level = 1, rare = true },
	{ item = "Cutters", weight = 1, level = 5, rare = true },
	{ item = "Taser", weight = 1, level = 8, rare = true },
} :: { RollItem }

ClassesConfig.Classes = {
	{
		id = "Mechanic",
		name = "Mechanic",
		icon = "🔧",
		blurb = "Fixes, pries and picks faster than anyone. The default way into the house.",
		unlock = { kind = "Free", text = "Unlocked by default" },
		perks = {
			{ name = "Handy", price = 0, stats = { InteractSpeedMul = 1.25 }, perLevel = { InteractSpeedMul = 0.02 } },
			{ name = "Workbench", price = 400, stats = { CraftSpeedMul = 1.25 }, perLevel = { CraftSpeedMul = 0.02 } },
			{ name = "Toolbelt", price = 900, stats = {}, kit = { "Lockpick", "Crowbar" } },
		},
	},
	{
		id = "Runner",
		name = "Runner",
		icon = "🏃",
		blurb = "Outpaces Joe in a straight line and recovers faster between sprints.",
		unlock = { kind = "Currency", price = 1200, text = "1,200 Currency" },
		perks = {
			{ name = "Long Legs", price = 0, stats = { SprintSpeedMul = 1.10 }, perLevel = { SprintSpeedMul = 0.008 } },
			{ name = "Deep Breath", price = 600, stats = { StaminaMaxMul = 1.20 }, perLevel = { StaminaMaxMul = 0.01 } },
			{
				name = "Second Wind",
				price = 1200,
				stats = { StaminaRegenMul = 1.25 },
				perLevel = { StaminaRegenMul = 0.02 },
			},
		},
	},
	{
		id = "Ghost",
		name = "Ghost",
		icon = "👻",
		blurb = "Moves quietly and leaks almost nothing from a hiding spot.",
		unlock = { kind = "Currency", price = 2000, text = "2,000 Currency" },
		perks = {
			{ name = "Soft Steps", price = 0, stats = { NoiseMul = 0.65 }, perLevel = { NoiseMul = -0.015 } },
			{ name = "Still Breath", price = 800, stats = { HidingLeakMul = 0.5 }, perLevel = { HidingLeakMul = -0.03 } },
			{
				name = "Shadow",
				price = 1500,
				stats = { JoeSightRangeMul = 0.9 },
				perLevel = { JoeSightRangeMul = -0.005 },
			},
		},
	},
	{
		id = "Trickster",
		name = "Trickster",
		icon = "🎭",
		blurb = "Plays with Joe. Thrown things are louder, hold him longer, and the match starts with toys.",
		unlock = { kind = "Currency", price = 2400, text = "2,400 Currency" },
		perks = {
			{ name = "Loud Toys", price = 0, stats = { ThrowNoiseMul = 1.4 }, perLevel = { ThrowNoiseMul = 0.04 } },
			{
				name = "Show-Off",
				price = 900,
				stats = { DistractLingerMul = 1.5 },
				perLevel = { DistractLingerMul = 0.06 },
			},
			{ name = "Bag of Tricks", price = 1600, stats = {}, kit = { "NoiseMaker", "SmokeCan" } },
		},
	},
	{
		id = "Gambler",
		name = "Gambler",
		icon = "🎲",
		blurb = "Starts every match with random items. Better luck the more it levels.",
		unlock = { kind = "Currency", price = 3200, text = "3,200 Currency" },
		perks = {
			{ name = "Lucky Draw", price = 0, stats = { RandomItemsAdd = 3 } },
			{
				name = "Jackpot",
				price = 1000,
				stats = { JackpotChanceAdd = 0.15 },
				perLevel = { JackpotChanceAdd = 0.03 },
			},
			{ name = "High Roller", price = 1800, stats = { RareRollsAdd = 1 } },
		},
	},
	{
		id = "Scavenger",
		name = "Scavenger",
		icon = "🎒",
		blurb = "Carries more and finds more.",
		unlock = { kind = "Currency", price = 800, text = "800 Currency" },
		comingSoon = true,
		perks = {
			{ name = "Deep Pockets", price = 0, stats = { CarryCapacityAdd = 6 }, perLevel = { CarryCapacityAdd = 2 } },
			{ name = "Keen Eye", price = 500, stats = { MaterialPingRadius = 25 }, perLevel = { MaterialPingRadius = 3 } },
			{ name = "Lucky Find", price = 1000, stats = { MaterialYieldAdd = 0.15 }, perLevel = { MaterialYieldAdd = 0.01 } },
		},
	},
	{
		id = "Tinkerer",
		name = "Tinkerer",
		icon = "🛠",
		blurb = "Crafts fast. Sabotage lands harder.",
		unlock = { kind = "Currency", price = 2800, text = "2,800 Currency" },
		comingSoon = true,
		perks = {
			{ name = "Quick Hands", price = 0, stats = { CraftSpeedMul = 1.35 }, perLevel = { CraftSpeedMul = 0.03 } },
			{ name = "Fiddler", price = 800, stats = { InteractSpeedMul = 1.15 } },
			{ name = "Rigger", price = 1500, stats = { StunDurationMul = 1.25 }, perLevel = { StunDurationMul = 0.02 } },
		},
	},
	{
		id = "Medic",
		name = "Medic",
		icon = "🩹",
		blurb = "Picks teammates up quickly and survives one more grab than anyone else.",
		unlock = { kind = "Stat", stat = "Escapes", atLeast = 10, text = "Escape 10 times" },
		comingSoon = true,
		perks = {
			{ name = "Bedside", price = 0, stats = { ReviveSpeedMul = 1.6 }, perLevel = { ReviveSpeedMul = 0.05 } },
			{ name = "Tough", price = 1500, stats = { DownsBeforeCaughtAdd = 1 } },
			{ name = "Field Kit", price = 1000, stats = {}, kit = { "Medkit" } },
		},
	},
	{
		id = "Scout",
		name = "Scout",
		icon = "🔭",
		blurb = "Reads the house: longer material pings and a wider sense of where Joe is.",
		unlock = { kind = "Stat", stat = "SecretsFound", atLeast = 15, text = "Find 15 secrets" },
		comingSoon = true,
		perks = {
			{ name = "Far Sight", price = 0, stats = { MaterialPingRadius = 55 }, perLevel = { MaterialPingRadius = 5 } },
			{ name = "Light Feet", price = 800, stats = { WalkSpeedMul = 1.05 } },
			{ name = "Low Profile", price = 1200, stats = { JoeSightRangeMul = 0.95 } },
		},
	},
	{
		id = "Cook",
		name = "Cook",
		icon = "🍳",
		blurb = "Gets more out of every bite and stays fed longer.",
		unlock = { kind = "Currency", price = 1600, text = "1,600 Currency" },
		comingSoon = true,
		perks = {
			{ name = "Hearty", price = 0, stats = { NutritionMul = 1.5 }, perLevel = { NutritionMul = 0.04 } },
			{ name = "Full Belly", price = 600, stats = { StaminaMaxMul = 1.15 } },
			{ name = "Packed Lunch", price = 900, stats = {}, kit = { "Sandwich" } },
		},
	},
	{
		id = "Brawler",
		name = "Brawler",
		icon = "🥊",
		blurb = "Hits back. Stuns hold Joe longer.",
		unlock = { kind = "Stat", stat = "JoeStuns", atLeast = 5, text = "Stun Joe 5 times" },
		comingSoon = true,
		perks = {
			{ name = "Heavy Hands", price = 0, stats = { StunDurationMul = 1.3 }, perLevel = { StunDurationMul = 0.03 } },
			{ name = "Light Step", price = 700, stats = { SprintSpeedMul = 1.04 } },
			{ name = "Zapper", price = 2000, stats = {}, kit = { "Taser" } },
		},
	},
} :: { Class }

return ClassesConfig
