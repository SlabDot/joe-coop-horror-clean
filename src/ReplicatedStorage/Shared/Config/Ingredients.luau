--!strict
-- Every ingredient a recipe or processing building can use (GDD §13), keyed by id.

export type IngredientSource = "Base" | "Crop" | "Animal" | "Processed"

export type Ingredient = {
	id: string,
	name: string,
	source: IngredientSource,
	image: string,
}

local Ingredients: { [string]: Ingredient } = {
	Rice = { id = "Rice", name = "Rice", source = "Base", image = "" },
	Wheat = { id = "Wheat", name = "Wheat", source = "Crop", image = "" },
	Tomato = { id = "Tomato", name = "Tomato", source = "Crop", image = "" },
	Egg = { id = "Egg", name = "Egg", source = "Animal", image = "" },
	Chicken = { id = "Chicken", name = "Chicken", source = "Animal", image = "" },
	Milk = { id = "Milk", name = "Milk", source = "Animal", image = "" },
	Beef = { id = "Beef", name = "Beef", source = "Animal", image = "" },
	Cheese = { id = "Cheese", name = "Cheese", source = "Processed", image = "" },
	Honey = { id = "Honey", name = "Honey", source = "Animal", image = "" },
}

return Ingredients
