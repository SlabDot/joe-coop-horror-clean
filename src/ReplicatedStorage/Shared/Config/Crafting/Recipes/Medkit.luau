--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Enums = require(ReplicatedStorage.Shared.Config.Enums)

return {
	Name = "Field Medkit",
	Icon = "",
	Description = "Patch up a teammate: undoes one of their catches and the wound it left.",
	Required = {
		Tape = 3,
		Solvent = 1,
		Glass = 1,
	},
	Level = 2,
	CraftSeconds = 7,
	Use = Enums.ItemUse.Heal,
	Target = Enums.ItemTarget.Player,
	Charges = 1,
	Cooldown = 0,
}
