--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Enums = require(ReplicatedStorage.Shared.Config.Enums)
local ImagesConfig = require(ReplicatedStorage.Shared.Config.ImagesConfig)

return {
	Name = "Bread",
	Icon = ImagesConfig.Craft("Bread"),
	Description = "Stale, but it is food and Joe is not looking.",
	Required = {},
	RequiredItems = {},
	Found = true,
	Level = 1,
	CraftSeconds = 0,
	Use = Enums.ItemUse.Eat,
	Target = Enums.ItemTarget.Self,
	Nutrition = 25,
	Charges = 1,
	Cooldown = 1,
}
