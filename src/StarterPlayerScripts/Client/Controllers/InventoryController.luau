--!strict
--[[
	Drives StarterGui.Main.Inventory from CarrySnapshot. Display only — the server owns what
	the player is carrying; this draws it.

	The authored list ships ten sample `Slot` frames and six empty `DONTDELETE` grid spacers.
	The spacers are load-bearing layout, so clearing the list means destroying the Slots by
	name and leaving everything else alone.
--]]
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local CraftingConfig = require(ReplicatedStorage.Shared.Config.CraftingConfig)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local UIKit = require(ReplicatedStorage.Shared.Util.UIKit)

local CarrySnapshot = Packet("CarrySnapshot")

local SLOT_NAME = "Slot"

local InventoryController = {}

local log = Log.new("InventoryController")
local slotTemplate: Frame? = nil
local list: ScrollingFrame? = nil
local panel: Frame? = nil
local emptyLabel: TextLabel? = nil

local function clearSlots()
	local scroller = list
	if not scroller then
		return
	end
	for _, child in scroller:GetChildren() do
		if child.Name == SLOT_NAME and child:IsA("Frame") then
			child:Destroy()
		end
	end
end

local function addSlot(iconId: string, amount: number, order: number)
	local template, scroller = slotTemplate, list
	if not template or not scroller then
		return
	end

	local slot = template:Clone()
	slot.Name = SLOT_NAME
	slot.LayoutOrder = order
	slot.Visible = true

	local icon = slot:FindFirstChild("Icon")
	if icon and icon:IsA("ImageLabel") then
		UIKit.SetIcon(icon, iconId)
	end

	local amountLabel = slot:FindFirstChild("Amount")
	if amountLabel and amountLabel:IsA("TextLabel") then
		UIKit.SetText(amountLabel, `x{amount}`)
	end

	slot.Parent = scroller
end

local function render(materials: { [string]: number })
	clearSlots()

	local ids = {}
	for materialId in materials do
		table.insert(ids, materialId)
	end
	-- Stable order, so a pickup never reshuffles the grid under the player's cursor.
	table.sort(ids)

	local order = 0
	for _, materialId in ids do
		local material = CraftingConfig.GetMaterial(materialId)
		order += 1
		addSlot(if material then material.Icon else "", materials[materialId], order)
	end

	if emptyLabel then
		emptyLabel.Visible = order == 0
	end
end

function InventoryController:IsOpen(): boolean
	return panel ~= nil and panel.Visible
end

function InventoryController:SetOpen(open: boolean)
	if panel then
		panel.Visible = open
	end
end

function InventoryController:Toggle()
	self:SetOpen(not self:IsOpen())
end

local function bindButton(frame: Instance?, onClick: () -> ())
	local button = frame and frame:FindFirstChildWhichIsA("GuiButton")
	if button then
		button.Activated:Connect(onClick)
	end
end

function InventoryController:Init() end

function InventoryController:Start()
	local player = Players.LocalPlayer
	local playerGui = player:WaitForChild("PlayerGui", 30)
	local main = playerGui and playerGui:WaitForChild("Main", 30)
	local inventory = main and main:FindFirstChild("Inventory")
	if not inventory or not inventory:IsA("Frame") then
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

	local found = scroller:FindFirstChild(SLOT_NAME)
	if not found or not found:IsA("Frame") then
		log:Warn("no '%s' template in Main.Inventory.ScrollingFrame; controller idle", SLOT_NAME)
		return
	end
	-- Taken before the list is cleared: the authored slots are the only copy of the design.
	slotTemplate = found:Clone()

	local empty = inventory:FindFirstChild("Empty")
	if empty and empty:IsA("TextLabel") then
		emptyLabel = empty
	end

	clearSlots()
	if emptyLabel then
		emptyLabel.Visible = true
	end

	bindButton(inventory:FindFirstChild("Close"), function()
		self:SetOpen(false)
	end)

	local left = main and main:FindFirstChild("Left")
	bindButton(left and left:FindFirstChild("Inventory"), function()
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
