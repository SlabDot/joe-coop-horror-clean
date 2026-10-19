--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Enums = require(ReplicatedStorage.Shared.Config.Enums)
local ImagesConfig = require(ReplicatedStorage.Shared.Config.ImagesConfig)

return {
	Name = "Keycard",
	Icon = ImagesConfig.Craft("Keycard"),
	Description = "Swipes open the basement vault.",
	Required = {},
	Level = 4,
	CraftSeconds = 0,
	Use = Enums.ItemUse.Objective,
	Target = Enums.ItemTarget.None,
	Charges = 1,
	Cooldown = 0,
	Found = true,
}
