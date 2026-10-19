--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Enums = require(ReplicatedStorage.Shared.Config.Enums)
local ImagesConfig = require(ReplicatedStorage.Shared.Config.ImagesConfig)

return {
	Name = "Blue Key",
	Icon = ImagesConfig.Craft("BlueKey"),
	Description = "Opens the blue padlock on the basement hatch.",
	Required = {},
	Level = 4,
	CraftSeconds = 0,
	Use = Enums.ItemUse.Objective,
	Target = Enums.ItemTarget.None,
	Charges = 1,
	Cooldown = 0,
	Found = true,
}
