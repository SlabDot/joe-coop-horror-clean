--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Enums = require(ReplicatedStorage.Shared.Config.Enums)
local ImagesConfig = require(ReplicatedStorage.Shared.Config.ImagesConfig)

return {
	Name = "Industrial Fuse",
	Icon = ImagesConfig.Craft("Fuse"),
	Description = "Rated far above anything in a house this size.",
	Rarity = Enums.Rarity.Rare,
	Kind = Enums.MaterialKind.Base,
	StackSize = 2,
	Model = "Fuse",
	Noise = Enums.NoiseKind.Drop,
}
