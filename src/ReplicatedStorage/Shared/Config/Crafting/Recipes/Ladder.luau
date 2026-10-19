--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Enums = require(ReplicatedStorage.Shared.Config.Enums)
local ImagesConfig = require(ReplicatedStorage.Shared.Config.ImagesConfig)

return {
	Name = "Folding Ladder",
	Icon = ImagesConfig.Craft("Ladder"),
	Description = "Set it at a ladder spot to open a climb for the whole team.",
	Required = {
		Plank = 4,
		Scrap = 2,
		Tape = 2,
	},
	Level = 2,
	CraftSeconds = 8,
	Use = Enums.ItemUse.Reach,
	Target = Enums.ItemTarget.Self,
	Charges = 1,
	Cooldown = 0,
	Stage = 3,
}
