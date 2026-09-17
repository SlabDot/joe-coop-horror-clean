--!strict
-- Rotating shop (GDD §4, §22): StockKit stock from Items.shop, purchases through CurrencyService into Inventory.Items.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local PacketGuard = require(ServerScriptService.Modules.PacketGuard)
local PlayerProfile = require(ServerScriptService.Modules.PlayerProfile)
local StockKit = require(ServerScriptService.Modules.StockKit)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local Items = require(ReplicatedStorage.Shared.Config.Items)
local Shop = require(ReplicatedStorage.Shared.Config.Shop)

local ShopSnapshot = Packet("ShopSnapshot", Packet.Any)
local RequestShopData = Packet("RequestShopData", Packet.Any)
local BuyItem = Packet("BuyItem", Packet.Any)
local InventorySnapshot = Packet("InventorySnapshot", Packet.Any)
local RequestInventoryData = Packet("RequestInventoryData", Packet.Any)
local ActionResult = Packet("ActionResult", Packet.Any)
local Notify = Packet("Notify", Packet.Any)

local REQUEST_GAP = 2
local BUY_GAP = 0.2
local RESTOCK_CHECK_SECONDS = 1

export type StockEntry = StockKit.StockEntry

export type ShopSnapshot = {
	stock: { [string]: StockEntry },
	restockAt: number,
	now: number,
	locked: { [string]: boolean },
}

local ShopService = {}

local stock: StockKit.Stock

local function isCategoryLocked(player: Player, category: string): boolean
	local unlockId = Shop.categoryUnlocks[category]
	if not unlockId then
		return false
	end
	local ok, unlocked = pcall(function()
		return Loader.LandService:IsUnlocked(player, unlockId)
	end)
	return not (ok and unlocked == true)
end

local function inventoryOf(player: Player): { [string]: number }?
	local data = PlayerProfile.Get(player)
	local inventory = data and data.Inventory
	return if type(inventory) == "table" and type(inventory.Items) == "table" then inventory.Items else nil
end

function ShopService:GetSnapshot(player: Player): ShopSnapshot
	local locked = {}
	for category in pairs(Shop.categoryUnlocks) do
		if isCategoryLocked(player, category) then
			locked[category] = true
		end
	end
	return { stock = stock:GetStock(player), restockAt = stock:GetRestockAt(player), now = os.time(), locked = locked }
end

function ShopService:GetStock(player: Player, itemId: string): StockEntry?
	return stock:GetStock(player)[itemId]
end

function ShopService:GetRestockAt(player: Player): number
	return stock:GetRestockAt(player)
end

function ShopService:Restock(player: Player)
	stock:Restock(player)
end

function ShopService:GetInventory(player: Player): { [string]: number }
	return inventoryOf(player) or {}
end

function ShopService:GetItemCount(player: Player, itemId: string): number
	local inventory = inventoryOf(player)
	return if inventory then tonumber(inventory[itemId]) or 0 else 0
end

-- Adds bought or rewarded items to the unplaced inventory.
function ShopService:GiveItem(player: Player, itemId: string, count: number): boolean
	local inventory = inventoryOf(player)
	if not inventory or not Items[itemId] or type(count) ~= "number" or count < 1 then
		return false
	end
	local Inventory = Loader.InventoryService
	for _ = 1, math.floor(count) do
		Inventory:Give(player, "item", itemId)
	end
	self:SendInventory(player)
	return true
end

-- Removes items from the unplaced inventory (placement consumes them). Returns false if there aren't enough.
function ShopService:TakeItem(player: Player, itemId: string, count: number): boolean
	local inventory = inventoryOf(player)
	local have = if inventory then tonumber(inventory[itemId]) or 0 else 0
	if not inventory or type(count) ~= "number" or count < 1 or have < count then
		return false
	end
	local Inventory = Loader.InventoryService
	for _ = 1, math.floor(count) do
		Inventory:Consume(player, "item", itemId)
	end
	self:SendInventory(player)
	return true
end

function ShopService:BuyItem(player: Player, itemId: string, quantity: number?): (boolean, string?)
	local qty = quantity or 1
	if qty ~= math.floor(qty) or qty < 1 or qty > Shop.maxBuyQuantity then
		return false, "InvalidRequest"
	end
	local item = Items[itemId]
	if not item then
		return false, "UnknownItem"
	end
	if not PlayerProfile.IsLoaded(player) then
		return false, "NotLoaded"
	end
	if isCategoryLocked(player, item.category) then
		return false, "Locked"
	end
	local entry = stock:GetStock(player)[itemId]
	if not entry or entry.left < qty then
		return false, "OutOfStock"
	end
	local paid, reason = Loader.CurrencyService:SpendCost(player, { [item.currency] = item.price * qty }, "Shop")
	if not paid then
		return false, reason
	end
	stock:Take(player, itemId, qty)
	self:GiveItem(player, itemId, qty)
	for _ = 1, qty do
		GameEvents.ItemBought:Fire(player, itemId, item.currency)
	end
	self:SendUpdate(player)
	return true
end

function ShopService:SendUpdate(player: Player)
	if PlayerProfile.IsLoaded(player) then
		ShopSnapshot:FireClient(player, self:GetSnapshot(player))
	end
end

function ShopService:SendInventory(player: Player)
	if PlayerProfile.IsLoaded(player) then
		InventorySnapshot:FireClient(player, { items = self:GetInventory(player) })
	end
end

function ShopService:Init()
	local entries: { StockKit.Entry } = {}
	for id, item in pairs(Items) do
		table.insert(entries, {
			id = id,
			appearChance = item.shop.appearChance,
			stockMin = item.shop.stockMin,
			stockMax = item.shop.stockMax,
			alwaysInStock = item.shop.alwaysInStock,
		})
	end
	stock = StockKit.new({
		name = "Shop",
		entries = entries,
		restockSeconds = Shop.restockSeconds,
		getState = function(player)
			local data = PlayerProfile.Get(player)
			return data and data.ShopStock
		end,
		onRestock = function(player, firstRoll)
			if not firstRoll then
				Notify:FireClient(player, { text = "The shop has new stock!", kind = "info" })
			end
			self:SendUpdate(player)
		end,
	})
end

function ShopService:Start()
	PacketGuard.connect(RequestShopData, "RequestShopData", REQUEST_GAP, function(player)
		self:SendUpdate(player)
	end)
	PacketGuard.connect(RequestInventoryData, "RequestInventoryData", REQUEST_GAP, function(player)
		self:SendInventory(player)
	end)
	BuyItem.OnServerEvent:Connect(function(player: Player, data: any)
		if type(data) ~= "table" or type(data.itemId) ~= "string" then
			return
		end
		if data.qty ~= nil and type(data.qty) ~= "number" then
			return
		end
		if not PacketGuard.allow(player, "BuyItem", BUY_GAP) then
			return
		end
		local ok, reason = self:BuyItem(player, data.itemId, data.qty)
		ActionResult:FireClient(player, { action = "Buy", ok = ok, reason = reason, itemId = data.itemId })
	end)

	PlayerProfile.OnLoaded(function(player)
		if not stock:Refresh(player) then
			self:SendUpdate(player)
		end
		self:SendInventory(player)
	end)

	while true do
		task.wait(RESTOCK_CHECK_SECONDS)
		for _, player in ipairs(Players:GetPlayers()) do
			if PlayerProfile.IsLoaded(player) then
				stock:Refresh(player)
			end
		end
	end
end

return ShopService
