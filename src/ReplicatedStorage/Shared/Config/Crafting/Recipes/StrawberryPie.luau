--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Enums = require(ReplicatedStorage.Shared.Config.Enums)
local ImagesConfig = require(ReplicatedStorage.Shared.Config.ImagesConfig)

return {
	Name = "Strawberry Pie",
	Icon = ImagesConfig.Craft("StrawberryPie"),
	Description = "Three slices, if you share.",
	Required = {},
	RequiredItems = {},
	Found = true,
	Level = 1,
	CraftSeconds = 0,
	Use = Enums.ItemUse.Eat,
	Target = Enums.ItemTarget.Self,
	Nutrition = 20,
	Charges = 3,
	Cooldown = 1,
}
