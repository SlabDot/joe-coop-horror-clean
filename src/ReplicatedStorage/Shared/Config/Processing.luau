--!strict
-- Conversions run by Ranching items of kind Processing, keyed by Items id. Inputs and outputs are Ingredients ids.

export type ProcessingRecipe = {
	input: { [string]: number },
	output: { [string]: number },
	time: number,
}

export type ProcessingBuilding = {
	itemId: string,
	recipes: { ProcessingRecipe },
}

local Processing: { [string]: ProcessingBuilding } = {
	AnimalShack = {
		itemId = "AnimalShack",
		recipes = {
			{ input = { Milk = 2 }, output = { Cheese = 1 }, time = 60 },
		},
	},
	AnimalBarn = {
		itemId = "AnimalBarn",
		recipes = {
			{ input = { Milk = 2 }, output = { Cheese = 1 }, time = 40 },
		},
	},
}

return Processing
