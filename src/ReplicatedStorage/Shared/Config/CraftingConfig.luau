--!strict

export type Rarity = "Common" | "Uncommon" | "Rare" | "Secret"

export type Material = {
	id: string,
	name: string,
	rarity: Rarity,
	stackSize: number,
	model: string,
	noise: string,
}

export type ItemUse =
	"UnlockDoor"
	| "DisableTrap"
	| "Distract"
	| "Stun"
	| "Reach"
	| "Reveal"
	| "Heal"
	| "Objective"

export type Recipe = {
	id: string,
	name: string,
	cost: { [string]: number },
	craftSeconds: number,
	use: ItemUse,
	charges: number,
	cooldown: number,
	-- Recipes above this discovery tier are hidden until the player has seen one of `revealedBy`.
	revealedBy: { string }?,
}

local CraftingConfig = {}

-- A player carries this many material units total, and this many crafted items.
CraftingConfig.Carry = {
	MaterialCapacity = 12,
	ItemCapacity = 3,
	-- Dropping the whole stack on being downed is what makes a down cost the team something.
	DropFractionOnDown = 0.5,
}

-- Spawn nodes are tagged in the map; MaterialService fills them at round start by rarity weight.
-- Counts are per round for a 4-player house.
CraftingConfig.Spawning = {
	TotalNodes = 70,
	RarityWeights = {
		Common = 55,
		Uncommon = 28,
		Rare = 13,
		Secret = 4,
	},
	-- Rare and Secret nodes are forced into rooms the room graph flags as deep, so the good
	-- materials are never in the entry hall.
	DeepRoomOnly = { "Rare", "Secret" },
	-- Materials do not respawn inside a match; scarcity is what makes exploration mandatory.
	RespawnSeconds = 0,
	MaxRefillsPerNode = 0,
	-- Guaranteed minimum of each rarity regardless of the weighted roll, so a round is never uncraftable.
	Guaranteed = { Common = 24, Uncommon = 14, Rare = 7, Secret = 3 },
}

CraftingConfig.Materials = {
	Scrap = { id = "Scrap", name = "Scrap Metal", rarity = "Common", stackSize = 12, model = "Scrap", noise = "Drop" },
	Tape = { id = "Tape", name = "Duct Tape", rarity = "Common", stackSize = 8, model = "Tape", noise = "Drop" },
	Wire = { id = "Wire", name = "Copper Wire", rarity = "Common", stackSize = 10, model = "Wire", noise = "Drop" },
	Plank = { id = "Plank", name = "Wood Plank", rarity = "Common", stackSize = 6, model = "Plank", noise = "Drop" },
	Battery = { id = "Battery", name = "Battery", rarity = "Uncommon", stackSize = 4, model = "Battery", noise = "Drop" },
	Spring = { id = "Spring", name = "Spring", rarity = "Uncommon", stackSize = 6, model = "Spring", noise = "Drop" },
	Glass = { id = "Glass", name = "Glass Shard", rarity = "Uncommon", stackSize = 6, model = "Glass", noise = "Break" },
	Solvent = { id = "Solvent", name = "Solvent", rarity = "Uncommon", stackSize = 3, model = "Solvent", noise = "Drop" },
	Gear = { id = "Gear", name = "Machined Gear", rarity = "Rare", stackSize = 3, model = "Gear", noise = "Drop" },
	Circuit = { id = "Circuit", name = "Circuit Board", rarity = "Rare", stackSize = 3, model = "Circuit", noise = "Drop" },
	Fuse = { id = "Fuse", name = "Industrial Fuse", rarity = "Rare", stackSize = 2, model = "Fuse", noise = "Drop" },
	KeyBlank = { id = "KeyBlank", name = "Key Blank", rarity = "Secret", stackSize = 1, model = "KeyBlank", noise = "Drop" },
} :: { [string]: Material }

-- Crafting happens anywhere, with no station: a workbench would pull the whole team into one room.
-- craftSeconds is time spent not watching for Joe, and a craft cancelled early refunds its materials. Every craft raises a "Craft" noise (JoeConfig.Hearing.Craft).
CraftingConfig.Recipes = {
	{
		id = "Crowbar",
		name = "Crowbar",
		cost = { Scrap = 3, Tape = 1 },
		craftSeconds = 4,
		use = "UnlockDoor",
		charges = 3,
		cooldown = 2,
	},
	{
		id = "Lockpick",
		name = "Lockpick",
		cost = { Wire = 2, Spring = 1 },
		craftSeconds = 5,
		use = "UnlockDoor",
		charges = 1,
		cooldown = 0,
	},
	{
		id = "Ladder",
		name = "Folding Ladder",
		cost = { Plank = 4, Scrap = 2, Tape = 2 },
		craftSeconds = 8,
		use = "Reach",
		charges = 1,
		cooldown = 0,
	},
	{
		id = "NoiseMaker",
		name = "Noise Maker",
		cost = { Scrap = 2, Battery = 1, Wire = 1 },
		craftSeconds = 5,
		use = "Distract",
		charges = 2,
		cooldown = 45,
	},
	{
		id = "SmokeCan",
		name = "Smoke Can",
		cost = { Solvent = 1, Tape = 2, Scrap = 1 },
		craftSeconds = 6,
		use = "Distract",
		charges = 1,
		cooldown = 45,
	},
	{
		id = "Taser",
		name = "Improvised Taser",
		cost = { Battery = 2, Wire = 3, Circuit = 1 },
		craftSeconds = 10,
		use = "Stun",
		charges = 1,
		cooldown = 30,
		revealedBy = { "NoiseMaker" },
	},
	{
		id = "Cutters",
		name = "Wire Cutters",
		cost = { Scrap = 2, Spring = 2, Gear = 1 },
		craftSeconds = 7,
		use = "DisableTrap",
		charges = 4,
		cooldown = 1,
	},
	{
		id = "Medkit",
		name = "Field Medkit",
		cost = { Tape = 3, Solvent = 1, Glass = 1 },
		craftSeconds = 7,
		use = "Heal",
		charges = 1,
		cooldown = 0,
	},
	{
		id = "Tracker",
		name = "Signal Tracker",
		cost = { Circuit = 1, Battery = 1, Wire = 2 },
		craftSeconds = 9,
		use = "Reveal",
		charges = 1,
		cooldown = 60,
		revealedBy = { "Taser" },
	},
	{
		id = "FuseCoupler",
		name = "Fuse Coupler",
		cost = { Fuse = 1, Gear = 1, Wire = 2 },
		craftSeconds = 12,
		use = "Objective",
		charges = 1,
		cooldown = 0,
		revealedBy = { "Cutters" },
	},
	{
		id = "MasterKey",
		name = "Master Key",
		cost = { KeyBlank = 1, Gear = 2, Fuse = 1 },
		craftSeconds = 15,
		use = "UnlockDoor",
		charges = 99,
		cooldown = 0,
		revealedBy = { "FuseCoupler" },
	},
} :: { Recipe }

return CraftingConfig
