--!strict

export type Skin = {
	head: Color3?,
	torso: Color3?,
	arms: Color3?,
	legs: Color3?,
	material: Enum.Material?,
	hideClothing: boolean?,
}

local CosmeticsConfig = {}

CosmeticsConfig.AssetFolder = "Cosmetics"

CosmeticsConfig.AppearanceWaitSeconds = 6

CosmeticsConfig.TrailTop = Vector3.new(0, -1.7, 0.35)
CosmeticsConfig.TrailBottom = Vector3.new(0, -2.8, 0.35)

CosmeticsConfig.DeathEffectSeconds = 4
CosmeticsConfig.DefaultEmitCount = 25

-- Hat accessories replace the avatar's own hats so the two never clip; hair stays.
CosmeticsConfig.HatReplacesTypes = { Enum.AccessoryType.Hat }

CosmeticsConfig.Skins = {
	SkinIntruder = {
		head = Color3.fromRGB(32, 32, 36),
		torso = Color3.fromRGB(24, 24, 28),
		arms = Color3.fromRGB(28, 28, 32),
		legs = Color3.fromRGB(40, 40, 46),
		material = Enum.Material.Fabric,
		hideClothing = true,
	},
	SkinNightCrew = {
		torso = Color3.fromRGB(30, 45, 80),
		arms = Color3.fromRGB(30, 45, 80),
		legs = Color3.fromRGB(22, 30, 52),
		material = Enum.Material.Fabric,
		hideClothing = true,
	},
	SkinMeterReader = {
		torso = Color3.fromRGB(255, 140, 20),
		arms = Color3.fromRGB(70, 90, 120),
		legs = Color3.fromRGB(45, 60, 90),
		material = Enum.Material.Fabric,
		hideClothing = true,
	},
	SkinNeighbour = {
		torso = Color3.fromRGB(60, 100, 140),
		arms = Color3.fromRGB(230, 200, 90),
		legs = Color3.fromRGB(40, 50, 75),
		material = Enum.Material.Fabric,
		hideClothing = true,
	},
} :: { [string]: Skin }

return CosmeticsConfig
