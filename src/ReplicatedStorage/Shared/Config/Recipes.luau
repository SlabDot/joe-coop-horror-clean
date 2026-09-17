--!strict
-- Every recipe a customer can order (GDD §12), keyed by id. Ingredient ids come from Ingredients.

export type RecipeTier = "Basic" | "Uncommon" | "Rare" | "Premium" | "Gourmet" | "Special"

export type RecipeRequirements = {
	cookingLevel: number?,
	appliance: string?,
}

export type Recipe = {
	id: string,
	name: string,
	tier: RecipeTier,
	ingredients: { [string]: number },
	cookTime: number,
	sellPrice: number,
	xp: { [string]: number },
	requires: RecipeRequirements,
	event: string?,
}

local Recipes: { [string]: Recipe } = {
	Rice = {
		id = "Rice",
		name = "Rice",
		tier = "Basic",
		ingredients = { Rice = 1 },
		cookTime = 5,
		sellPrice = 10,
		xp = { Cooking = 5 },
		requires = {},
	},
	Bread = {
		id = "Bread",
		name = "Bread",
		tier = "Basic",
		ingredients = { Wheat = 2 },
		cookTime = 6,
		sellPrice = 15,
		xp = { Cooking = 6 },
		requires = {},
	},
	TomatoSoup = {
		id = "TomatoSoup",
		name = "Tomato Soup",
		tier = "Basic",
		ingredients = { Tomato = 2 },
		cookTime = 8,
		sellPrice = 20,
		xp = { Cooking = 8 },
		requires = {},
	},
}

return Recipes
