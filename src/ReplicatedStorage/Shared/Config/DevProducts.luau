--!strict
-- Developer product ids for this experience, in one table so adding a product is one edit.
-- 0 = not created yet: the button shows "Coming soon", and FakePurchases grants it in Studio.
-- Verify ids with MarketplaceService:GetDeveloperProductsAsync(). GetProductInfo resolves ids
-- from any experience, so it cannot prove an id belongs to this one.

local DevProducts = {}

DevProducts.Pending = {
	Cash_Tiny = 0,
	Cash_Small = 0,
	Cash_Large = 0,
	Cash_Giant = 0,
	Offline5x = 0,
	StarterPack = 0,
	CashBoost2x = 0,
	CashBoost4x = 0,
	CashBoost6x = 0,
	CashBoost8x = 0,
	PeopleBoost2x = 0,
	PeopleBoost4x = 0,
	PeopleBoost6x = 0,
	PeopleBoost8x = 0,
} :: { [string]: number }

-- Dashboard name by id, so a GetDeveloperProductsAsync dump can be diffed against source.
DevProducts.Names = {} :: { [number]: string }

function DevProducts.IsOurs(id: number?): boolean
	return id ~= nil and id > 0 and DevProducts.Names[id] ~= nil
end

return DevProducts
