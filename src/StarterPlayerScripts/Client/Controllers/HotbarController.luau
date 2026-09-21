--!strict
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterGui = game:GetService("StarterGui")
local UserInputService = game:GetService("UserInputService")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local CraftingConfig = require(ReplicatedStorage.Shared.Config.CraftingConfig)
local HudKit = require(ReplicatedStorage.Shared.Util.HudKit)
local Log = require(ReplicatedStorage.Shared.Util.Log)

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

type Entry = {
	name: string,
	icon: string,
	charges: number,
	maxCharges: number,
	itemId: string?,
	tool: Tool?,
}

local HotbarController = {}

local log = Log.new("HotbarController")
local slots: { Slot } = {}
local selectedIndex: number? = nil
local crafted: { { itemId: string, charges: number } } = {}
local entries: { Entry } = {}

local function assetModel(folderName: string, childName: string): Instance?
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local folder = assets and assets:FindFirstChild(folderName)
	return folder and folder:FindFirstChild(childName)
end

local function previewSource(entry: Entry): Instance?
	local tool = entry.tool
	if tool then
		return tool:FindFirstChild("Handle") or tool
	end
	return if entry.itemId then assetModel("Items", entry.itemId) else nil
end

local function clearSlot(slot: Slot)
	if slot.icon then
		slot.icon.Image = ""
		HudKit.ClearViewport(slot.icon)
	end
	if slot.amount then
		slot.amount.Visible = false
	end
	HudKit.SetName(slot.frame, "")
	if slot.bar then
		slot.bar.Visible = false
	end
end

-- Icon art may not exist yet, so an iconless item falls back to a 3D preview.
local function fillSlot(slot: Slot, entry: Entry)
	if slot.icon then
		slot.icon.Image = entry.icon
		if entry.icon == "" then
			HudKit.ShowViewport(slot.icon, previewSource(entry))
		else
			HudKit.ClearViewport(slot.icon)
		end
	end

	if slot.amount then
		slot.amount.Visible = entry.charges > 1
		if entry.charges > 1 then
			slot.amount.Text = `x{entry.charges}`
		end
	end
	HudKit.SetName(slot.frame, entry.name, slot.amount)
	if slot.bar then
		slot.bar.Visible = entry.maxCharges > 1
	end
	if entry.maxCharges > 1 then
		HudKit.SetFill(slot.filler, entry.charges / entry.maxCharges)
	end
end

local function carriedTools(): { Tool }
	local player = Players.LocalPlayer
	local tools: { Tool } = {}
	local backpack = player and player:FindFirstChildOfClass("Backpack")
	if backpack then
		for _, child in backpack:GetChildren() do
			if child:IsA("Tool") then
				table.insert(tools, child)
			end
		end
	end
	local character = player and player.Character
	if character then
		for _, child in character:GetChildren() do
			if child:IsA("Tool") then
				table.insert(tools, child)
			end
		end
	end
	table.sort(tools, function(a, b)
		return a.Name < b.Name
	end)
	return tools
end

local function rebuild()
	table.clear(entries)

	for _, item in crafted do
		local recipe = CraftingConfig.GetRecipe(item.itemId)
		table.insert(entries, {
			name = if recipe then recipe.Name else item.itemId,
			icon = if recipe then recipe.Icon else "",
			charges = item.charges,
			maxCharges = if recipe then recipe.Charges else 1,
			itemId = item.itemId,
			tool = nil,
		})
	end

	for _, tool in carriedTools() do
		if #entries >= SLOT_COUNT then
			break
		end
		table.insert(entries, {
			name = tool.Name,
			icon = tool.TextureId,
			charges = 1,
			maxCharges = 1,
			itemId = nil,
			tool = tool,
		})
	end

	local player = Players.LocalPlayer
	local character = player and player.Character

	selectedIndex = nil
	for index, entry in entries do
		if entry.tool and entry.tool.Parent == character then
			selectedIndex = index
			break
		end
	end

	for index, slot in slots do
		local entry = entries[index]
		if entry then
			fillSlot(slot, entry)
		else
			clearSlot(slot)
		end
		HudKit.SetSelected(slot.frame, entry ~= nil and index == selectedIndex)
	end
end

function HotbarController:Use(index: number)
	local entry = entries[index]
	if not entry then
		return
	end

	local tool = entry.tool
	if tool then
		local player = Players.LocalPlayer
		local character = player and player.Character
		local humanoid = character and character:FindFirstChildOfClass("Humanoid")
		if not humanoid then
			return
		end
		if tool.Parent == character then
			humanoid:UnequipTools()
		else
			humanoid:EquipTool(tool)
		end
		return
	end

	if entry.itemId then
		selectedIndex = index
		for slotIndex, slot in slots do
			HudKit.SetSelected(slot.frame, entries[slotIndex] ~= nil and slotIndex == index)
		end
		UseItem:Fire({ itemId = entry.itemId })
	end
end

function HotbarController:Init() end

function HotbarController:Start()
	local hotbar = HudKit.Panel("Hotbar")
	if not hotbar then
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

		HudKit.Button(frame, function()
			self:Use(index)
		end)
	end

	if #slots == 0 then
		log:Warn("Main.Hotbar has no slots named 1-%d; controller idle", SLOT_COUNT)
		return
	end

	-- Main.Hotbar replaces the Roblox backpack bar, so both must never be on screen at once.
	pcall(function()
		StarterGui:SetCoreGuiEnabled(Enum.CoreGuiType.Backpack, false)
	end)

	CarrySnapshot.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" or type(data.items) ~= "table" then
			return
		end
		crafted = data.items
		rebuild()
	end)

	local player = Players.LocalPlayer
	local function watch(container: Instance)
		container.ChildAdded:Connect(rebuild)
		container.ChildRemoved:Connect(rebuild)
	end

	local backpack = player:WaitForChild("Backpack", 30)
	if backpack then
		watch(backpack)
	end
	if player.Character then
		watch(player.Character)
	end
	player.CharacterAdded:Connect(function(character)
		watch(character)
		rebuild()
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

	rebuild()
end

return HotbarController
