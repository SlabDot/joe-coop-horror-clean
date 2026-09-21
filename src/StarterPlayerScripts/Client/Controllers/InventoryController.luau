--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local CraftingConfig = require(ReplicatedStorage.Shared.Config.CraftingConfig)
local HudKit = require(ReplicatedStorage.Shared.Util.HudKit)
local Log = require(ReplicatedStorage.Shared.Util.Log)

local CarrySnapshot = Packet("CarrySnapshot")

local SLOT_NAME = "Slot"

local InventoryController = {}

local log = Log.new("InventoryController")
local panel: Frame? = nil
local list: ScrollingFrame? = nil
local slotTemplate: Frame? = nil
local emptyLabel: TextLabel? = nil

local function materialModel(material: CraftingConfig.Material?): Instance?
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local folder = assets and assets:FindFirstChild("Materials")
	return if material and folder then folder:FindFirstChild(material.Model) else nil
end

local function render(materials: { [string]: number })
	local scroller, template = list, slotTemplate
	if not scroller or not template then
		return
	end
	HudKit.ClearNamed(scroller, SLOT_NAME)

	local ids = HudKit.SortedKeys(materials)
	for order, materialId in ids do
		local material = CraftingConfig.GetMaterial(materialId)
		local slot = template:Clone()
		slot.Name = SLOT_NAME
		slot.LayoutOrder = order
		slot.Visible = true
		local icon = slot:FindFirstChild("Icon")
		local iconId = if material then material.Icon else ""
		HudKit.SetIcon(slot, "Icon", iconId)
		if iconId == "" and icon and icon:IsA("GuiObject") then
			HudKit.ShowViewport(icon, materialModel(material))
		end
		HudKit.SetLabel(slot, "Amount", `x{materials[materialId]}`)
		local amount = slot:FindFirstChild("Amount")
		HudKit.SetName(slot, if material then material.Name else materialId, if amount and amount:IsA("TextLabel") then amount else nil)
		slot.Parent = scroller
	end

	if emptyLabel then
		emptyLabel.Visible = #ids == 0
	end
end

function InventoryController:IsOpen(): boolean
	return HudKit.IsOpen(panel)
end

function InventoryController:SetOpen(open: boolean)
	HudKit.SetOpen(panel, open)
end

function InventoryController:Toggle()
	self:SetOpen(not self:IsOpen())
end

function InventoryController:Init() end

function InventoryController:Start()
	local inventory = HudKit.Panel("Inventory")
	if not inventory then
		log:Warn("Main.Inventory not found; controller idle")
		return
	end
	panel = inventory

	local scroller = inventory:FindFirstChild("ScrollingFrame")
	if not scroller or not scroller:IsA("ScrollingFrame") then
		log:Warn("Main.Inventory.ScrollingFrame not found; controller idle")
		return
	end
	list = scroller

	slotTemplate = HudKit.TakeTemplate(scroller, SLOT_NAME)
	if not slotTemplate then
		log:Warn("no '%s' template in Main.Inventory.ScrollingFrame; controller idle", SLOT_NAME)
		return
	end

	local empty = inventory:FindFirstChild("Empty")
	if empty and empty:IsA("TextLabel") then
		empty.Visible = true
		emptyLabel = empty
	end

	HudKit.Button(inventory:FindFirstChild("Close"), function()
		self:SetOpen(false)
	end)

	local main = HudKit.Main()
	local left = main and main:FindFirstChild("Left")
	HudKit.Button(left and left:FindFirstChild("Inventory"), function()
		self:Toggle()
	end)

	CarrySnapshot.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" or type(data.materials) ~= "table" then
			return
		end
		render(data.materials)
	end)
end

return InventoryController
