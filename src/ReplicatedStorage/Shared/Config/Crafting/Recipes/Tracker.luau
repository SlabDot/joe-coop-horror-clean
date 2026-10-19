--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Enums = require(ReplicatedStorage.Shared.Config.Enums)
local ImagesConfig = require(ReplicatedStorage.Shared.Config.ImagesConfig)

return {
	Name = "Signal Tracker",
	Icon = ImagesConfig.Craft("Tracker"),
	Description = "Shows Joe's room for a moment. Knowing is half of surviving.",
	Required = {
		Circuit = 1,
		Battery = 1,
		Wire = 2,
	},
	Level = 3,
	CraftSeconds = 9,
	Use = Enums.ItemUse.Reveal,
	Target = Enums.ItemTarget.Self,
	Charges = 1,
	Cooldown = 60,
	RevealedBy = { "Taser" },
}
