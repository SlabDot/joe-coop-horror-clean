--!strict
-- Customer types (GDD §3, §9): spawn weight, pay and tip scaling, patience and recipe-tier bias. Placeholder numbers.

export type CustomerTypeId = "Normal" | "Regular" | "Foodie" | "Critic" | "Royal"

export type CustomerType = {
	id: CustomerTypeId,
	name: string,
	-- Special types spawn only on a rank specialChance roll, then are picked by weight among specials.
	special: boolean,
	weight: number,
	payMult: number,
	-- Tip as a fraction of the sale value, before skill and tip jar bonuses.
	tipMult: number,
	-- Seconds the customer waits for a seat, then again for food, before leaving unhappy.
	patience: number,
	-- Order weight multiplier per recipe tier; tiers not listed use 1.
	orderBias: { [string]: number },
}

local CustomerTypes: { [CustomerTypeId]: CustomerType } = {
	Normal = {
		id = "Normal",
		name = "Customer",
		special = false,
		weight = 1,
		payMult = 1,
		tipMult = 0.1,
		patience = 60,
		orderBias = {},
	},
	Regular = {
		id = "Regular",
		name = "Regular",
		special = true,
		weight = 60,
		payMult = 1.5,
		tipMult = 0.2,
		patience = 90,
		orderBias = { Basic = 1.5 },
	},
	Foodie = {
		id = "Foodie",
		name = "Foodie",
		special = true,
		weight = 30,
		payMult = 2,
		tipMult = 0.15,
		patience = 75,
		orderBias = { Basic = 0.5, Uncommon = 2, Rare = 2 },
	},
}

return CustomerTypes
