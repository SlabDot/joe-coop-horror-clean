--!strict
-- Client mirror of the rotating shop and item inventory: ItemShop restock timer, Buy intents and purchase toasts.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Signal = require(ReplicatedStorage.Packages.Signal)
local UIKit = require(ReplicatedStorage.Shared.Util.UIKit)
local PullRetry = require(ReplicatedStorage.Shared.Util.PullRetry)
local Items = require(ReplicatedStorage.Shared.Config.Items)

local ShopSnapshot = Packet("ShopSnapshot", Packet.Any)
local RequestShopData = Packet("RequestShopData", Packet.Any)
local BuyItem = Packet("BuyItem", Packet.Any)
local InventorySnapshot = Packet("InventorySnapshot", Packet.Any)
local RequestInventoryData = Packet("RequestInventoryData", Packet.Any)
local ActionResult = Packet("ActionResult", Packet.Any)

local PANEL_NAME = "ItemShop"
local PANEL_WAIT = 30

local BUY_FAILURES: { [string]: string } = {
	CantAfford = "You can't afford that yet.",
	OutOfStock = "Sold out until the next restock.",
	Locked = "Unlock that area first.",
	NotLoaded = "Still loading, try again in a moment.",
}

export type StockEntry = { left: number, max: number }

local ShopController = {}
ShopController.Changed = Signal.new()
ShopController.InventoryChanged = Signal.new()

local stock: { [string]: StockEntry } = {}
local locked: { [string]: boolean } = {}
local inventory: { [string]: number } = {}
local restockAt = 0
local clockOffset = 0
local shopReceived = false
local inventoryReceived = false

local function notify(text: string, kind: string)
	local Notifications = Loader.NotificationController
	if Notifications then
		Notifications:Show(text, kind)
	end
end

function ShopController:GetStock(): { [string]: StockEntry }
	return stock
end

function ShopController:GetEntry(itemId: string): StockEntry?
	return stock[itemId]
end

function ShopController:IsLocked(category: string): boolean
	return locked[category] == true
end

function ShopController:GetRestockIn(): number
	return math.max(0, restockAt - (os.time() + clockOffset))
end

function ShopController:GetInventory(): { [string]: number }
	return inventory
end

function ShopController:GetCount(itemId: string): number
	return inventory[itemId] or 0
end

function ShopController:Buy(itemId: string, quantity: number?)
	BuyItem:Fire({ itemId = itemId, qty = quantity or 1 })
end

function ShopController:Init() end

function ShopController:Start()
	ShopSnapshot.OnClientEvent:Connect(function(data)
		if type(data) ~= "table" or type(data.stock) ~= "table" then
			return
		end
		local nextStock = {}
		for id, entry in pairs(data.stock) do
			if type(id) == "string" and type(entry) == "table" then
				nextStock[id] = { left = tonumber(entry.left) or 0, max = tonumber(entry.max) or 0 }
			end
		end
		stock = nextStock
		locked = if type(data.locked) == "table" then data.locked else {}
		restockAt = tonumber(data.restockAt) or 0
		clockOffset = (tonumber(data.now) or os.time()) - os.time()
		shopReceived = true
		self.Changed:Fire()
	end)

	InventorySnapshot.OnClientEvent:Connect(function(data)
		if type(data) ~= "table" or type(data.items) ~= "table" then
			return
		end
		local nextInventory = {}
		for id, count in pairs(data.items) do
			if type(id) == "string" and type(count) == "number" then
				nextInventory[id] = count
			end
		end
		inventory = nextInventory
		inventoryReceived = true
		self.InventoryChanged:Fire()
	end)

	ActionResult.OnClientEvent:Connect(function(data)
		if type(data) ~= "table" or data.action ~= "Buy" then
			return
		end
		local item = if type(data.itemId) == "string" then Items[data.itemId] else nil
		if data.ok then
			notify(("Bought %s!"):format(if item then item.name else "item"), "success")
		else
			notify(BUY_FAILURES[tostring(data.reason)] or "Couldn't buy that.", "error")
		end
	end)

	PullRetry.Run(RequestShopData, function()
		return shopReceived
	end, "ShopController")
	PullRetry.Run(RequestInventoryData, function()
		return inventoryReceived
	end, "ShopController")

	local playerGui = Players.LocalPlayer:WaitForChild("PlayerGui", PANEL_WAIT)
	local panel = playerGui and UIKit.Panel(playerGui, PANEL_NAME, PANEL_WAIT)
	local timerLabel = panel and UIKit.ResolveLabel(panel.Header, { "RestockTimer" })
	if not timerLabel then
		return
	end
	while true do
		local remaining = self:GetRestockIn()
		UIKit.SetText(
			timerLabel,
			if remaining > 0
				then ("Restock In: %02d:%02d"):format(math.floor(remaining / 60), remaining % 60)
				else "Restocking..."
		)
		task.wait(1)
	end
end

return ShopController
