--!strict
-- Rotating shop layout (GDD §4, §22). Per-item appear chances and stock live in Items.shop.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Items = require(ReplicatedStorage.Shared.Config.Items)

export type ShopTab = {
	id: string,
	name: string,
	categories: { Items.ItemCategory },
}

export type ShopConfig = {
	restockSeconds: number,
	categoryUnlocks: { [string]: string },
	maxBuyQuantity: number,
	tabs: { ShopTab },
	categoryOrder: { Items.ItemCategory },
}

local Shop: ShopConfig = {
	restockSeconds = 300,
	-- Categories that stay locked until the LandService unlock is granted.
	categoryUnlocks = { Farming = "Farm", Ranching = "Animals" },
	maxBuyQuantity = 10,
	tabs = {
		{ id = "Appliances", name = "Appliances", categories = { "Appliance" } },
		{ id = "Furniture", name = "Furniture", categories = { "Furniture" } },
		{ id = "Decor", name = "Decor", categories = { "Decor" } },
		{ id = "Farming", name = "Farming", categories = { "Farming" } },
		{ id = "Ranching", name = "Ranching", categories = { "Ranching" } },
		{ id = "Structure", name = "Structure", categories = { "Structure" } },
	},
	categoryOrder = { "Appliance", "Furniture", "Decor", "Farming", "Ranching", "Structure" },
}

return Shop
