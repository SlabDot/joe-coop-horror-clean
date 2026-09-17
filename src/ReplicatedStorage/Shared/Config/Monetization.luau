--!strict
-- Gamepasses and cash packs live in PremiumShopConfig. These tables stay, empty, because
-- MonetizationService, PlotService and TipJarService still read them.

local Monetization = {}

Monetization.Ships = {} :: { [string]: any }

Monetization.TipJars = {} :: { [number]: any }
Monetization.MAX_TIP_JAR_TIER = 0

Monetization.LuckyBlock = {
	Buys = {} :: { [number]: any },
	Prizes = {} :: { any },
}

return Monetization
