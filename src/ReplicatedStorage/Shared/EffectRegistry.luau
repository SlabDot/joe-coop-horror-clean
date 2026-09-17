--!strict
--[[
	EffectRegistry: data for every one-shot VFX/SFX. EffectController plays them; server code
	names them through EffectService, e.g. EffectService:PlayAt("DecorPlace", model).

	Sounds: SoundId 0 plays the `Library` sound from SoundService.SoundEffects instead, or
	nothing when there is no Library. Optional fields: Volume, PitchRange { min, max },
	Looped, RollOffMax (default 80).

	Effects: any of Sound (key into Sounds), Burst { rarity, count, spread, speed },
	Confetti { count, spread, speed }, Shake { magnitude, duration, radius }.
--]]

local EffectRegistry = {}

EffectRegistry.RarityColors = {
	Common    = Color3.fromRGB(180, 180, 180),
	Uncommon  = Color3.fromRGB(80, 200, 120),
	Rare      = Color3.fromRGB(70, 130, 255),
	Epic      = Color3.fromRGB(170, 90, 240),
	Legendary = Color3.fromRGB(255, 195, 40),
	Mythic    = Color3.fromRGB(255, 70, 70),
	Secret    = Color3.fromRGB(255, 120, 220),
}

EffectRegistry.DefaultParticleTexture = "rbxasset://textures/particles/sparkles_main.dds"

EffectRegistry.Sounds = {
	UIClick    = { SoundId = 0, Volume = 0.45, PitchRange = { 0.96, 1.06 } },
	UIOpen     = { SoundId = 0, Volume = 0.55 },
	UIClose    = { SoundId = 0, Volume = 0.55 },
	Purchase   = { SoundId = 0, Volume = 0.80, Library = "Purchase" },
	Build      = { SoundId = 0, Volume = 0.90, Library = "RockDebris" },
	Upgrade    = { SoundId = 0, Volume = 0.85, PitchRange = { 0.98, 1.10 } },
	DecorPlace = { SoundId = 0, Volume = 0.65, Library = "RockDebris" },
	CashPickup = { SoundId = 0, Volume = 0.55, PitchRange = { 0.90, 1.20 }, Library = "MoneyLand" },
	-- "Prize" is the fanfare that exists in SoundService.SoundEffects; there is no "Reward".
	Reward     = { SoundId = 0, Volume = 0.90, Library = "Prize" },
	Error      = { SoundId = 0, Volume = 0.60, Library = "ErrorSound" },
}

EffectRegistry.Effects = {
	Purchase = {
		Sound = "Purchase",
		Burst = { rarity = "Legendary", count = 50, spread = 7, speed = 18 },
		Shake = { magnitude = 0.5, duration = 0.25, radius = 60 },
	},
	DecorPlace = {
		Sound = "DecorPlace",
		Burst = { rarity = "Uncommon", count = 26, spread = 4, speed = 10 },
		Shake = { magnitude = 0.25, duration = 0.18, radius = 40 },
	},
	CashPickup = {
		Sound = "CashPickup",
		Burst = { rarity = "Legendary", count = 12, spread = 2.5, speed = 12 },
	},
	RewardClaim = {
		Sound = "Reward",
		Confetti = { count = 60, spread = 8, speed = 20 },
		Shake = { magnitude = 0.4, duration = 0.3, radius = 50 },
	},
}

return EffectRegistry
