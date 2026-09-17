--!strict
-- Gamepasses and Robux products. Id 0 = not created yet: skipped, and FakePurchases grants
-- it in Studio. DataManager syncs pass ownership into profile.GamePasses under each DataKey,
-- so never rename a DataKey once a pass is selling.

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local DevProducts = require(ReplicatedStorage.Shared.Config.DevProducts)
local P = DevProducts.Pending

local PremiumShopConfig = {}

-- Display is the store card copy. Keep Blurb to about three words: a card is ~152px wide.
-- Robux prices come from MarketplaceService at runtime.
PremiumShopConfig.GamePasses = {
	VIP = { Id = 0, DataKey = "VIP", CashMultiplier = 2,
		Display = { Name = "V.I.P", Blurb = "2x cash + VIP tag" } },
	DoubleBananas = { Id = 0, DataKey = "DoubleBananas", CashMultiplier = 2,
		Display = { Name = "2x Cash", Blurb = "Double all cash" } },
	DoubleMonkey = { Id = 0, DataKey = "DoubleMonkey", PeopleMultiplier = 2,
		Display = { Name = "2x Customers", Blurb = "Twice the customers" } },
	AutoCollect = { Id = 0, DataKey = "AutoCollect",
		Display = { Name = "Auto Collect", Blurb = "Tips collect themselves" } },
	DoubleOffline = { Id = 0, DataKey = "DoubleOffline",
		Display = { Name = "2x Offline", Blurb = "Double offline earnings" } },
}

PremiumShopConfig.Products = {
	Cash_Tiny = { Id = P.Cash_Tiny, Grant = { Cash = 25000 } },
	Cash_Small = { Id = P.Cash_Small, Grant = { Cash = 300000 } },
	Cash_Large = { Id = P.Cash_Large, Grant = { Cash = 4000000 } },
	Cash_Giant = { Id = P.Cash_Giant, Grant = { Cash = 60000000 } },
	Offline5x = { Id = P.Offline5x, Kind = "offlineMultiply", Mult = 5 },
	-- Robux is the price shown while the product has no Id; OldRobux is the struck-through
	-- "was" price. Neither is ever charged.
	StarterPack = { Id = P.StarterPack, Robux = 99, OldRobux = 299, Grant = { Cash = 50000 } },
}

PremiumShopConfig.EggProducts = {} :: { [string]: number }
PremiumShopConfig.EggBundles = {} :: { [string]: { [number]: number } }
PremiumShopConfig.AttractionProducts = {} :: { [string]: number }
PremiumShopConfig.DecorProducts = {} :: { [string]: number }

PremiumShopConfig.ItemProducts = {
	CashBoost2x = 0,
	CashBoost3x = 0,
	CashBoost5x = 0,
} :: { [string]: number }

-- Keys must match ItemProducts.
PremiumShopConfig.ItemDisplay = {
	CashBoost2x = { Name = "2x Cash", Blurb = "Double cash for 15 minutes" },
	CashBoost3x = { Name = "3x Cash", Blurb = "Triple cash for 10 minutes" },
	CashBoost5x = { Name = "5x Cash", Blurb = "5x cash for 5 minutes" },
} :: { [string]: { Name: string, Blurb: string } }

return PremiumShopConfig
