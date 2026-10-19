--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Enums = require(ReplicatedStorage.Shared.Config.Enums)
local ImagesConfig = require(ReplicatedStorage.Shared.Config.ImagesConfig)

return {
	Name = "Master Key",
	Icon = ImagesConfig.Craft("UniversalKey"),
	Description = "Cut from the blank. Opens any one padlock or door.",
	Required = {
		KeyBlank = 1,
		Gear = 2,
		Fuse = 1,
	},
	Level = 4,
	CraftSeconds = 15,
	Use = Enums.ItemUse.UnlockDoor,
	Target = Enums.ItemTarget.Door,
	Charges = 1,
	Cooldown = 0,
	Stage = 3,
}
