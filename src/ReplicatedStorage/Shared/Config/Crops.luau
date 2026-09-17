--!strict
-- Growth data for Farming items of kind Crop or BeeHive, keyed by Items id. produces is an Ingredients id.

export type Crop = {
	itemId: string,
	produces: string,
	growTime: number,
	yield: number,
	stages: number,
}

local Crops: { [string]: Crop } = {
	WheatCrop = { itemId = "WheatCrop", produces = "Wheat", growTime = 30, yield = 1, stages = 3 },
	TomatoCrop = { itemId = "TomatoCrop", produces = "Tomato", growTime = 45, yield = 1, stages = 3 },
	BeeHive = { itemId = "BeeHive", produces = "Honey", growTime = 120, yield = 1, stages = 1 },
}

return Crops
