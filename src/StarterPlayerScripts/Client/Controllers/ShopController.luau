--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local ClientReady = require(ReplicatedStorage.Shared.Util.ClientReady)
local Format = require(ReplicatedStorage.Shared.Util.Format)
local HudKit = require(ReplicatedStorage.Shared.Util.HudKit)

local ShopSnapshot = Packet("ShopSnapshot")
local RequestShop = Packet("RequestShop")
local BuyShopItem = Packet("BuyShopItem")
local EquipCosmetic = Packet("EquipCosmetic")

local PANEL_NAME = "Shop"
local ITEM_NAME = "Item"
local TABS = { CosmeticsTab = "Cosmetics", EffectsTab = "Effects" }
local TAB_ACTIVE = 0
local TAB_IDLE = 0.55
local IDLE_TRANSPARENCY = 0.55

local ShopController = {}

local shopData: { [string]: any }? = nil
local shown = "Cosmetics"
local panel: Frame? = nil
local list: Instance? = nil
local template: Frame? = nil

local function setButton(button: Instance?, text: string, enabled: boolean, onClick: (() -> ())?)
	if not button or not button:IsA("GuiObject") then
		return
	end
	HudKit.SetLabel(button, "TextLabel", text)
	button.BackgroundTransparency = if enabled then 0 else IDLE_TRANSPARENCY
	if onClick then
		HudKit.Button(button, onClick)
	end
end

local function dim(tab: Instance?, transparency: number)
	if tab and tab:IsA("GuiObject") then
		tab.BackgroundTransparency = transparency
	end
end

local function makeItem(entry: { [string]: any }, order: number): Frame?
	if not template then
		return nil
	end
	local item = template:Clone()
	item.Name = ITEM_NAME
	item.LayoutOrder = order
	item.Visible = true
	HudKit.SetLabel(item, "Title", tostring(entry.name))
	HudKit.SetLabel(item:FindFirstChild("Slot"), "Kind", tostring(entry.slot or ""))

	local entryId = entry.id
	local slot = entry.slot
	local action = item:FindFirstChild("Action")
	if entry.owned then
		HudKit.SetLabel(item, "Price", "Owned")
		if entry.equipped then
			setButton(action, "Unequip", false, function()
				EquipCosmetic:Fire({ slot = slot, cosmeticId = "" })
			end)
		else
			setButton(action, "Equip", true, function()
				EquipCosmetic:Fire({ slot = slot, cosmeticId = entryId })
			end)
		end
	elseif entry.locked then
		HudKit.SetLabel(item, "Price", tostring(entry.requirement or ""))
		setButton(action, "Locked", false, nil)
	else
		HudKit.SetLabel(item, "Price", Format.Comma(tonumber(entry.price) or 0))
		setButton(action, "Buy", true, function()
			BuyShopItem:Fire({ entryId = entryId })
		end)
	end
	return item
end

local function render()
	if not panel then
		return
	end
	for tabName, category in TABS do
		dim(panel:FindFirstChild(tabName), if shown == category then TAB_ACTIVE else TAB_IDLE)
	end

	HudKit.ClearNamed(list, ITEM_NAME)
	local count = 0
	local data = shopData
	if data and type(data.categories) == "table" then
		for _, category in data.categories do
			if type(category) ~= "table" or category.id ~= shown or type(category.entries) ~= "table" then
				continue
			end
			for _, entry in category.entries do
				if type(entry) ~= "table" or type(entry.id) ~= "string" then
					continue
				end
				count += 1
				local item = makeItem(entry, count)
				if item then
					item.Parent = list
				end
			end
		end
	end

	local empty = panel:FindFirstChild("Empty")
	if empty and empty:IsA("TextLabel") then
		empty.Visible = count == 0
		empty.Text = if data then "Nothing here yet" else "Loading..."
	end
end

local function bindCoins()
	local playerData = ClientReady.GetPlayerData() :: Instance?
	local coins = playerData and playerData:WaitForChild("Currency", 10)
	if not coins or not coins:IsA("NumberValue") then
		return
	end
	local function update()
		HudKit.SetLabel(panel, "Info", `Coins: {Format.Comma(coins.Value)}`)
	end
	coins.Changed:Connect(update)
	update()
end

function ShopController:Init() end

function ShopController:Start()
	panel = HudKit.Panel(PANEL_NAME)
	if not panel then
		warn("[ShopController] Main.Shop not found")
		return
	end
	list = panel:FindFirstChild("ScrollingFrame")
	template = HudKit.TakeTemplate(list, ITEM_NAME)
	for tabName, category in TABS do
		HudKit.Button(panel:FindFirstChild(tabName), function()
			shown = category
			render()
		end)
	end
	panel:GetPropertyChangedSignal("Visible"):Connect(function()
		if panel and panel.Visible then
			RequestShop:Fire({})
		end
	end)
	render()

	ShopSnapshot.OnClientEvent:Connect(function(data: any)
		if type(data) == "table" then
			shopData = data
			render()
		end
	end)
	task.spawn(bindCoins)
end

return ShopController
