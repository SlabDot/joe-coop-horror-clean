--!strict
--[[
	Drives StarterGui.Main.Hotbar from CarrySnapshot and sends UseItem intents.

	The authored bar has five slots named "1".."5", each with an Icon, a Number, a hidden
	Amount and a hidden Bar. Slots past CraftingConfig.Carry.ItemCapacity render empty rather
	than being destroyed, so the capacity stays a tunable the bar follows without Studio work.

	A slot's Bar is the authored charge readout — its Filler carries a UIGradient named
	"Durability" — so it shows only for an item whose recipe grants more than one charge.
--]]
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local CraftingConfig = require(ReplicatedStorage.Shared.Config.CraftingConfig)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local UIKit = require(ReplicatedStorage.Shared.Util.UIKit)

local CarrySnapshot = Packet("CarrySnapshot")
local UseItem = Packet("UseItem")

local SLOT_COUNT = 5
local NUMBER_KEYS: { Enum.KeyCode } = {
	Enum.KeyCode.One,
	Enum.KeyCode.Two,
	Enum.KeyCode.Three,
	Enum.KeyCode.Four,
	Enum.KeyCode.Five,
}

type Slot = {
	frame: Frame,
	icon: ImageLabel?,
	amount: TextLabel?,
	bar: Frame?,
	filler: Frame?,
}

local HotbarController = {}

local log = Log.new("HotbarController")
local slots: { Slot } = {}
local carried: { { itemId: string, charges: number } } = {}

local function clearSlot(slot: Slot)
	if slot.icon then
		slot.icon.Image = ""
	end
	if slot.amount then
		slot.amount.Visible = false
	end
	if slot.bar then
		slot.bar.Visible = false
	end
end

local function fillSlot(slot: Slot, itemId: string, charges: number)
	local recipe = CraftingConfig.GetRecipe(itemId)
	if slot.icon then
		UIKit.SetIcon(slot.icon, if recipe then recipe.Icon else "")
	end
	if slot.amount then
		-- A single-charge item reads cleaner with no counter at all.
		slot.amount.Visible = charges > 1
		if charges > 1 then
			UIKit.SetText(slot.amount, `x{charges}`)
		end
	end
	-- Charges left out of what the recipe grants. A one-charge item has nothing to show.
	local maxCharges = if recipe then recipe.Charges else 1
	if slot.bar then
		slot.bar.Visible = maxCharges > 1
	end
	if slot.filler and maxCharges > 1 then
		slot.filler.Size = UDim2.fromScale(math.clamp(charges / maxCharges, 0, 1), 1)
	end
end

local function render()
	for index, slot in slots do
		local item = carried[index]
		if item then
			fillSlot(slot, item.itemId, item.charges)
		else
			clearSlot(slot)
		end
	end
end

function HotbarController:Use(index: number)
	local item = carried[index]
	if not item then
		return
	end
	UseItem:Fire({ itemId = item.itemId })
end

function HotbarController:Init() end

function HotbarController:Start()
	local player = Players.LocalPlayer
	local playerGui = player:WaitForChild("PlayerGui", 30)
	local main = playerGui and playerGui:WaitForChild("Main", 30)
	local hotbar = main and main:FindFirstChild("Hotbar")
	if not hotbar or not hotbar:IsA("Frame") then
		log:Warn("Main.Hotbar not found; controller idle")
		return
	end

	for index = 1, SLOT_COUNT do
		local frame = hotbar:FindFirstChild(tostring(index))
		if not frame or not frame:IsA("Frame") then
			continue
		end

		local icon = frame:FindFirstChild("Icon")
		local amount = frame:FindFirstChild("Amount")
		local bar = frame:FindFirstChild("Bar")
		local filler = bar and bar:FindFirstChild("Filler")
		local slot: Slot = {
			frame = frame,
			icon = if icon and icon:IsA("ImageLabel") then icon else nil,
			amount = if amount and amount:IsA("TextLabel") then amount else nil,
			bar = if bar and bar:IsA("Frame") then bar else nil,
			filler = if filler and filler:IsA("Frame") then filler else nil,
		}
		slots[index] = slot
		clearSlot(slot)

		local button = frame:FindFirstChildWhichIsA("GuiButton")
		if button then
			button.Activated:Connect(function()
				self:Use(index)
			end)
		end
	end

	if #slots == 0 then
		log:Warn("Main.Hotbar has no slots named 1-%d; controller idle", SLOT_COUNT)
		return
	end

	CarrySnapshot.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" or type(data.items) ~= "table" then
			return
		end
		carried = data.items
		render()
	end)

	UserInputService.InputBegan:Connect(function(input, processed)
		if processed or input.UserInputType ~= Enum.UserInputType.Keyboard then
			return
		end
		local index = table.find(NUMBER_KEYS, input.KeyCode)
		if index then
			self:Use(index)
		end
	end)
end

return HotbarController
