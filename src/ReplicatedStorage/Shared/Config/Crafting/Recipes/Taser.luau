--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Enums = require(ReplicatedStorage.Shared.Config.Enums)
local ImagesConfig = require(ReplicatedStorage.Shared.Config.ImagesConfig)

return {
	Name = "Improvised Taser",
	Icon = ImagesConfig.Craft("Taser"),
	Description = "Stops Joe where he stands. Once.",
	Required = {
		Battery = 2,
		Wire = 3,
		Circuit = 1,
	},
	Level = 3,
	CraftSeconds = 10,
	Use = Enums.ItemUse.Stun,
	Target = Enums.ItemTarget.Joe,
	Charges = 1,
	Cooldown = 30,
	RevealedBy = { "NoiseMaker" },
}
