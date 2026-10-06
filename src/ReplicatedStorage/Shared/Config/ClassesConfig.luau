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
}

-- An item handed out at round start once the class reaches `level`.
export type KitItem = {
	item: string,
	level: number,
}

-- An entry in the Gambler's roll table, drawn by `weight` once the class reaches `level`.
export type RollItem = {
	item: string,
	weight: number,
	level: number,
}

export type Class = {
	id: string,
	name: string,
	blurb: string,
	unlock: Unlock,
	base: Perks,
	-- Each level past 1 adds this to the matching base perk, up to MaxLevel.
	perLevel: Perks,
	kit: { KitItem }?,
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
-- Buying a level with currency instead of XP. The price of going from `level` to `level + 1` is
-- UpgradeCostBase * UpgradeCostGrowth^(level - 1), so level 10 costs about 5,000 more in total.
ClassesConfig.UpgradeCostBase = 150
ClassesConfig.UpgradeCostGrowth = 1.35

-- How the class screen words each perk. "Mul" shows the change as a percent, "Percent" shows a
-- flat fraction as a percent, "Add" shows the number itself.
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
} :: { [string]: { label: string, style: "Mul" | "Percent" | "Add" } }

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
	{ item = "Crowbar", weight = 2, level = 5 },
	{ item = "Tracker", weight = 2, level = 5 },
	{ item = "Cutters", weight = 1, level = 7 },
	{ item = "Taser", weight = 1, level = 9 },
} :: { RollItem }

ClassesConfig.Classes = {
	{
		id = "Mechanic",
		name = "Mechanic",
		blurb = "Fixes, pries and picks faster than anyone. The default way into the house.",
		unlock = { kind = "Free", text = "Unlocked by default" },
		base = { InteractSpeedMul = 1.25, CraftSpeedMul = 1.15 },
		perLevel = { InteractSpeedMul = 0.025, CraftSpeedMul = 0.015 },
		kit = { { item = "Lockpick", level = 4 }, { item = "Crowbar", level = 8 } },
	},
	{
		id = "Scavenger",
		name = "Scavenger",
		blurb = "Carries more and finds more. The default way into the house.",
		unlock = { kind = "Currency", price = 800, text = "800 Currency" },
		base = { CarryCapacityAdd = 6, MaterialYieldAdd = 0.15, MaterialPingRadius = 25 },
		perLevel = { CarryCapacityAdd = 2, MaterialYieldAdd = 0.01, MaterialPingRadius = 3 },
	},
	{
		id = "Runner",
		name = "Runner",
		blurb = "Outpaces Joe in a straight line and recovers faster between sprints.",
		unlock = { kind = "Currency", price = 1200, text = "1,200 Currency" },
		base = { SprintSpeedMul = 1.10, StaminaMaxMul = 1.20, StaminaRegenMul = 1.25 },
		perLevel = { SprintSpeedMul = 0.008, StaminaRegenMul = 0.03 },
	},
	{
		id = "Ghost",
		name = "Ghost",
		blurb = "Moves quietly and leaks almost nothing from a hiding spot.",
		unlock = { kind = "Currency", price = 2000, text = "2,000 Currency" },
		base = { NoiseMul = 0.65, HidingLeakMul = 0.5, JoeSightRangeMul = 0.9 },
		perLevel = { NoiseMul = -0.015, HidingLeakMul = -0.03 },
	},
	{
		id = "Tinkerer",
		name = "Tinkerer",
		blurb = "Crafts fast and holds an extra item. Sabotage lands harder.",
		unlock = { kind = "Currency", price = 2800, text = "2,800 Currency" },
		base = { CraftSpeedMul = 1.35, InteractSpeedMul = 1.15, StunDurationMul = 1.25 },
		perLevel = { CraftSpeedMul = 0.03, StunDurationMul = 0.02 },
	},
	{
		id = "Medic",
		name = "Medic",
		blurb = "Picks teammates up quickly and survives one more grab than anyone else.",
		unlock = { kind = "Stat", stat = "Escapes", atLeast = 10, text = "Escape 10 times" },
		base = { ReviveSpeedMul = 1.6, DownsBeforeCaughtAdd = 1 },
		perLevel = { ReviveSpeedMul = 0.05 },
	},
	{
		id = "Scout",
		name = "Scout",
		blurb = "Reads the house: longer material pings and a wider sense of where Joe is.",
		unlock = { kind = "Stat", stat = "SecretsFound", atLeast = 15, text = "Find 15 secrets" },
		base = { MaterialPingRadius = 55, WalkSpeedMul = 1.05, JoeSightRangeMul = 0.95 },
		perLevel = { MaterialPingRadius = 5 },
	},
	{
		id = "Trickster",
		name = "Trickster",
		blurb = "Plays with Joe. Thrown things are louder, hold him longer, and the match starts with toys.",
		unlock = { kind = "Currency", price = 2400, text = "2,400 Currency" },
		base = { ThrowNoiseMul = 1.4, DistractLingerMul = 1.5 },
		perLevel = { ThrowNoiseMul = 0.04, DistractLingerMul = 0.06 },
		kit = { { item = "NoiseMaker", level = 1 }, { item = "SmokeCan", level = 5 }, { item = "NoiseMaker", level = 9 } },
	},
	{
		id = "Gambler",
		name = "Gambler",
		blurb = "Starts every match with three random items. Sometimes four. Better luck as it levels.",
		unlock = { kind = "Currency", price = 3200, text = "3,200 Currency" },
		base = { RandomItemsAdd = 3, JackpotChanceAdd = 0.1 },
		perLevel = { JackpotChanceAdd = 0.03 },
	},
	{
		id = "Cook",
		name = "Cook",
		blurb = "Gets more out of every bite and stays fed longer. Starts with a snack.",
		unlock = { kind = "Currency", price = 1600, text = "1,600 Currency" },
		base = { NutritionMul = 1.5, StaminaMaxMul = 1.15 },
		perLevel = { NutritionMul = 0.04, StaminaMaxMul = 0.01 },
		kit = { { item = "Sandwich", level = 1 }, { item = "Apple", level = 6 } },
	},
	{
		id = "Brawler",
		name = "Brawler",
		blurb = "Hits back. Stuns hold Joe longer, and at higher levels the match starts with a Taser.",
		unlock = { kind = "Stat", stat = "JoeStuns", atLeast = 5, text = "Stun Joe 5 times" },
		base = { StunDurationMul = 1.3, SprintSpeedMul = 1.04 },
		perLevel = { StunDurationMul = 0.03 },
		kit = { { item = "Taser", level = 6 } },
	},
} :: { Class }

return ClassesConfig
