--!strict
-- Skill XP curve and per-level effects (GDD §10). All numbers are placeholders until BALANCE.md sets them.

export type SkillId = "Cooking" | "Service" | "Cleaning" | "Farming" | "Ranching"

-- Effect values are fractions added per level above 1 (0.02 = +2% per level), clamped to effectCaps.
export type SkillDef = {
	id: SkillId,
	name: string,
	effectsPerLevel: { [string]: number },
	effectCaps: { [string]: number },
}

export type SkillsConfig = {
	MaxLevel: number,
	-- XP needed to go from level L to L + 1 is floor(XpBase * XpGrowth ^ (L - 1)).
	XpBase: number,
	XpGrowth: number,
	RankPointsPerLevel: number,
	-- Per-action XP (cooking XP comes from Recipes.xp): Serve -> Service, CleanDish -> Cleaning,
	-- HarvestUnit -> Farming, AnimalProduct -> Ranching.
	ActionXp: { Serve: number, CleanDish: number, HarvestUnit: number, AnimalProduct: number },
	-- Share of the XP the owner gets when staff do the cooking or cleaning.
	StaffXpMultiplier: number,
	Order: { SkillId },
	Skills: { [SkillId]: SkillDef },
}

local Skills: SkillsConfig = {
	MaxLevel = 50,
	XpBase = 100,
	XpGrowth = 1.2,
	RankPointsPerLevel = 10,
	ActionXp = { Serve = 5, CleanDish = 2, HarvestUnit = 2, AnimalProduct = 3 },
	StaffXpMultiplier = 0.5,
	Order = { "Cooking", "Service", "Cleaning", "Farming", "Ranching" },
	Skills = {
		Cooking = {
			id = "Cooking",
			name = "Cooking",
			effectsPerLevel = { cookSpeed = 0.02 },
			effectCaps = { cookSpeed = 0.75 },
		},
		Service = {
			id = "Service",
			name = "Service",
			effectsPerLevel = { serveSpeed = 0.02, tipBonus = 0.01 },
			effectCaps = { serveSpeed = 0.75, tipBonus = 0.5 },
		},
		Cleaning = {
			id = "Cleaning",
			name = "Cleaning",
			effectsPerLevel = { washSpeed = 0.02 },
			effectCaps = { washSpeed = 0.75 },
		},
		Farming = {
			id = "Farming",
			name = "Farming",
			effectsPerLevel = { growSpeed = 0.02, yieldBonus = 0.01 },
			effectCaps = { growSpeed = 0.75, yieldBonus = 0.5 },
		},
		Ranching = {
			id = "Ranching",
			name = "Ranching",
			effectsPerLevel = { produceSpeed = 0.02 },
			effectCaps = { produceSpeed = 0.75 },
		},
	},
}

return Skills
