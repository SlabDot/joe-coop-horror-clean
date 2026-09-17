--!strict
-- The 7-day daily reward streak, read by DailyRewardService (grants) and
-- DailyRewardController (cards). Icon "" keeps the authored placeholder image.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Images = require(ReplicatedStorage.Shared.Config.ImagesConfig)

local Config = {}

Config.Cooldown = 20 * 3600
Config.StreakExpiry = 48 * 3600
Config.TotalDays = 7

Config.CashIcon = Images.Icon("Cash")

Config.RarityColors = {
	Common    = Color3.fromRGB(180, 180, 180),
	Rare      = Color3.fromRGB( 90, 160, 255),
	Epic      = Color3.fromRGB(175,  95, 255),
	Legendary = Color3.fromRGB(255, 170,  40),
	Mythic    = Color3.fromRGB(255,  80, 120),
	Secret    = Color3.fromRGB( 80, 255, 200),
}

Config.Days = {
	[1] = { Cash = 250,   Name = "Cash", Icon = Config.CashIcon, Rarity = "Common" },
	[2] = { Cash = 500,   Name = "Cash", Icon = Config.CashIcon, Rarity = "Common" },
	[3] = { Cash = 1000,  Name = "Cash", Icon = Config.CashIcon, Rarity = "Rare" },
	[4] = { Cash = 2500,  Name = "Cash", Icon = Config.CashIcon, Rarity = "Rare" },
	[5] = { Cash = 5000,  Name = "Cash", Icon = Config.CashIcon, Rarity = "Epic" },
	[6] = { Cash = 10000, Name = "Cash", Icon = Config.CashIcon, Rarity = "Legendary" },
	[7] = { Cash = 25000, Name = "Cash", Icon = Config.CashIcon, Rarity = "Mythic" },
}

-- Cash paid on `day`. The second parameter is ignored and kept for existing callers.
function Config.CashFor(day: number, _progress: number?): number
	local d = Config.Days[day]
	return (d and d.Cash) or 0
end

return Config
