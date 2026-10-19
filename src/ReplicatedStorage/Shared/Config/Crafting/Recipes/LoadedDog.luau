--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Enums = require(ReplicatedStorage.Shared.Config.Enums)
local ImagesConfig = require(ReplicatedStorage.Shared.Config.ImagesConfig)

return {
	Name = "Loaded Dog",
	Icon = ImagesConfig.Craft("HotDog"),
	Description = "Everything on it. Hard to eat quietly.",
	Required = {},
	RequiredItems = {},
	Found = true,
	Level = 1,
	CraftSeconds = 0,
	Use = Enums.ItemUse.Eat,
	Target = Enums.ItemTarget.Self,
	Nutrition = 40,
	Charges = 1,
	Cooldown = 1,
}
