--!strict
-- The 7-day daily reward streak, read by DailyRewardService (grants) and
-- DailyRewardController (cards). Icon "" keeps the authored placeholder image.
-- Amounts are the docs/BALANCE.md "Daily reward (days 1-7)" row.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Images = require(ReplicatedStorage.Shared.Config.ImagesConfig)

local Config = {}

Config.Cooldown = 20 * 3600
Config.StreakExpiry = 48 * 3600
Config.TotalDays = 7

Config.CurrencyIcon = Images.Icon("Currency")

Config.RarityColors = {
	Common    = Color3.fromRGB(180, 180, 180),
	Rare      = Color3.fromRGB( 90, 160, 255),
	Epic      = Color3.fromRGB(175,  95, 255),
	Legendary = Color3.fromRGB(255, 170,  40),
	Mythic    = Color3.fromRGB(255,  80, 120),
	Secret    = Color3.fromRGB( 80, 255, 200),
}

Config.Days = {
	[1] = { Currency = 100,  Name = "Scrap", Icon = Config.CurrencyIcon, Rarity = "Common" },
	[2] = { Currency = 150,  Name = "Scrap", Icon = Config.CurrencyIcon, Rarity = "Common" },
	[3] = { Currency = 250,  Name = "Scrap", Icon = Config.CurrencyIcon, Rarity = "Rare" },
	[4] = { Currency = 400,  Name = "Scrap", Icon = Config.CurrencyIcon, Rarity = "Rare" },
	[5] = { Currency = 600,  Name = "Scrap", Icon = Config.CurrencyIcon, Rarity = "Epic" },
	[6] = { Currency = 900,  Name = "Scrap", Icon = Config.CurrencyIcon, Rarity = "Legendary" },
	[7] = { Currency = 1500, Name = "Scrap", Icon = Config.CurrencyIcon, Rarity = "Mythic" },
}

-- Currency paid on `day`. The second parameter is ignored and kept for existing callers.
function Config.CurrencyFor(day: number, _progress: number?): number
	local d = Config.Days[day]
	return (d and d.Currency) or 0
end

return Config
