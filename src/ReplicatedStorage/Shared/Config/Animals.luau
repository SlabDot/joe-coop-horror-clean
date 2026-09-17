--!strict
-- Production data for Ranching items of kind Animal, keyed by Items id. produces keys are Ingredients ids.

export type Animal = {
	itemId: string,
	produces: { [string]: number },
	produceTime: number,
	feederId: string,
	feedBonus: number,
}

local Animals: { [string]: Animal } = {
	Chicken = {
		itemId = "Chicken",
		produces = { Egg = 1, Chicken = 1 },
		produceTime = 60,
		feederId = "ChickenFeeder",
		feedBonus = 1.5,
	},
	Cow = {
		itemId = "Cow",
		produces = { Milk = 1, Beef = 1 },
		produceTime = 90,
		feederId = "CowFeeder",
		feedBonus = 1.5,
	},
}

return Animals
