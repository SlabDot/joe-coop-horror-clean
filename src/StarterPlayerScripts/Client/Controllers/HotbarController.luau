--!strict
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local StarterGui = game:GetService("StarterGui")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Signal = require(ReplicatedStorage.Packages.Signal)
local CraftingConfig = require(ReplicatedStorage.Shared.Config.CraftingConfig)
local HudKit = require(ReplicatedStorage.Shared.Util.HudKit)
local ItemPreview = require(ReplicatedStorage.Shared.Util.ItemPreview)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local UIAnim = require(script.Parent:WaitForChild("UIAnim"))

local CarrySnapshot = Packet("CarrySnapshot")
local UseItem = Packet("UseItem")
local DropItem = Packet("DropItem")
local HoldItem = Packet("HoldItem")
local InteractResult = Packet("InteractResult")

local SLOT_COUNT = 5
local NUMBER_KEYS: { Enum.KeyCode } = {
	Enum.KeyCode.One,
	Enum.KeyCode.Two,
	Enum.KeyCode.Three,
	Enum.KeyCode.Four,
	Enum.KeyCode.Five,
}
local USE_INPUTS = { Enum.UserInputType.MouseButton1 }
local USE_KEYS = { Enum.KeyCode.ButtonR2 }
local DROP_KEYS = { Enum.KeyCode.Backspace, Enum.KeyCode.DPadLeft }
local CYCLE_PREVIOUS = Enum.KeyCode.ButtonL1
local CYCLE_NEXT = Enum.KeyCode.ButtonR1
-- A tap or click at a timed prompt still finishes the hold: it ends this long after the prompt's duration.
local HOLD_END_PAD = 0.1

local SELECT_TWEEN = TweenInfo.new(0.18, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
local LIFT_TWEEN = TweenInfo.new(0.22, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
local SELECTED_SCALE = 1.16
local SELECTED_LIFT = 0.08
local SELECTED_SHINE_COLOR = Color3.fromRGB(255, 214, 92)
local SELECTED_SHINE_TRANSPARENCY = 0
-- Same period as the decor driver's sunbursts, so a held slot drifts at the kit's pace.
local GLINT_TWEEN = TweenInfo.new(6, Enum.EasingStyle.Linear, Enum.EasingDirection.InOut, -1)

-- Why a use did nothing, in the player's words. Reasons the server already explained with its own
-- message (a wrong key, a sealed spot, full hands) are left out so nothing is said twice.
local REASON_TEXT: { [string]: string } = {
	OutOfReach = "Get closer.",
	OnCooldown = "Not ready yet.",
	NotHurt = "Nobody here is hurt.",
	NotHungry = "You're not hungry.",
	NotLocked = "That door isn't locked.",
	Locked = "That isn't open yet.",
	NotCarried = "You don't have that anymore.",
	CannotDrop = "Keys can't be dropped.",
	NoJoe = "Joe isn't here.",
	Immune = "Joe can't be stunned again yet.",
	RoundCap = "Joe can't be stunned again this round.",
	PlayerCap = "You've stunned Joe enough this round.",
	DisabledCap = "Joe has been stunned enough this round.",
	PointCooldown = "That was just sprung. Give it a minute.",
	PlayerCooldown = "Wait a moment before rigging again.",
	Busy = "Joe can't be stunned right now.",
}
local WHERE_TO_USE: { [string]: string } = {
	UnlockDoor = "Stand next to a locked door, boards or a padlock.",
	DisableTrap = "Stand next to Joe's trap, the vault, or something Joe uses.",
	Reach = "Use it at a ladder spot.",
	Stun = "Joe has to be within reach.",
	Heal = "Stand next to a hurt teammate.",
}
local UNTARGETED = { NoTarget = true, UnknownTarget = true, UseAtObjective = true, UseAtLadderSpot = true }

type Slot = {
	frame: Frame,
	icon: ImageLabel?,
	iconHome: UDim2?,
	preview: ItemPreview.Preview?,
	amount: TextLabel?,
	bar: Frame?,
	filler: Frame?,
	shine: ImageLabel?,
	glint: Tween?,
	shineColor: Color3,
	shineTransparency: number,
	selected: boolean,
}

type Entry = {
	charges: number,
	maxCharges: number,
	itemId: string?,
	tool: Tool?,
}

local HotbarController = {}

HotbarController.ItemsChanged = Signal.new()

local log = Log.new("HotbarController")
local player = Players.LocalPlayer
local slots: { Slot } = {}
local carried: { { itemId: string, charges: number } } = {}
local entries: { Entry } = {}
-- The crafted item in the player's hand: chosen with its number, used with a click.
local heldItemId: string? = nil
local lastCount = -1
local strip: Frame? = nil
local useButton: TextButton? = nil
local holding: ProximityPrompt? = nil
local holdToken = 0

local function clearSlot(slot: Slot)
	if slot.icon then
		slot.icon.Image = ""
	end
	if slot.preview then
		slot.preview:Clear()
	end
	if slot.amount then
		slot.amount.Visible = false
	end
	if slot.bar then
		slot.bar.Visible = false
	end
end

local function fillSlot(slot: Slot, entry: Entry)
	local tool = entry.tool
	if slot.icon then
		slot.icon.Image = if tool then tool.TextureId else ""
	end
	local preview = slot.preview
	if preview then
		if entry.itemId then
			preview:Show("Item", entry.itemId)
		elseif tool and tool.TextureId == "" then
			preview:ShowInstance(tool, tool:GetFullName(), tool.Name)
		else
			preview:Clear()
		end
	end
	if slot.amount then
		slot.amount.Visible = entry.charges > 1
		slot.amount.Text = `x{entry.charges}`
	end
	if slot.bar then
		slot.bar.Visible = entry.maxCharges > 1
	end
	if entry.maxCharges > 1 then
		HudKit.SetFill(slot.filler, entry.charges / entry.maxCharges)
	end
end

local function setSelected(slot: Slot, selected: boolean)
	if slot.selected == selected then
		return
	end
	slot.selected = selected
	UIAnim.Hold(slot.frame, selected, SELECTED_SCALE)

	local icon, home = slot.icon, slot.iconHome
	if icon and home then
		TweenService:Create(icon, LIFT_TWEEN, {
			Position = if selected then home - UDim2.fromScale(0, SELECTED_LIFT) else home,
		}):Play()
	end
	if slot.preview then
		slot.preview:SetSpinning(selected)
	end

	local shine = slot.shine
	if shine then
		TweenService:Create(shine, SELECT_TWEEN, {
			ImageColor3 = if selected then SELECTED_SHINE_COLOR else slot.shineColor,
			ImageTransparency = if selected then SELECTED_SHINE_TRANSPARENCY else slot.shineTransparency,
		}):Play()
		if slot.glint then
			slot.glint:Cancel()
			slot.glint = nil
			shine.Rotation = 0
		end
		if selected then
			local glint = TweenService:Create(shine, GLINT_TWEEN, { Rotation = 360 })
			slot.glint = glint
			glint:Play()
		end
	end
end

local function selectedIndex(): number?
	local character = player.Character
	for index, entry in entries do
		if entry.tool and entry.tool.Parent == character then
			return index
		end
		if heldItemId and entry.itemId == heldItemId then
			return index
		end
	end
	return nil
end

local function applySelection()
	local selected = selectedIndex()
	for index, slot in slots do
		setSelected(slot, entries[index] ~= nil and index == selected)
	end
	if useButton then
		useButton.Visible = heldItemId ~= nil and UserInputService.TouchEnabled
	end
end

local function setHeld(itemId: string?)
	if heldItemId == itemId then
		return
	end
	heldItemId = itemId
	HoldItem:Fire({ itemId = itemId })
	applySelection()
end

local function carriedTools(): { Tool }
	local tools: { Tool } = {}
	for _, container in { player:FindFirstChildOfClass("Backpack"), player.Character } do
		if container then
			for _, child in container:GetChildren() do
				if child:IsA("Tool") then
					table.insert(tools, child)
				end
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
	local stillHeld = false
	for _, item in carried do
		local recipe = CraftingConfig.GetRecipe(item.itemId)
		table.insert(entries, {
			charges = item.charges,
			maxCharges = if recipe then recipe.Charges else 1,
			itemId = item.itemId,
			tool = nil,
		})
		stillHeld = stillHeld or item.itemId == heldItemId
	end
	for _, tool in carriedTools() do
		if #entries >= SLOT_COUNT then
			break
		end
		table.insert(entries, { charges = 1, maxCharges = 1, itemId = nil, tool = tool })
	end

	for index, slot in slots do
		local entry = entries[index]
		if entry then
			fillSlot(slot, entry)
		else
			clearSlot(slot)
		end
		slot.frame.Visible = entry ~= nil
	end

	if heldItemId and not stillHeld then
		setHeld(nil)
	end
	applySelection()

	if #entries ~= lastCount then
		lastCount = #entries
		HotbarController.ItemsChanged:Fire(#entries)
	end
end

function HotbarController:HasItems(): boolean
	return #entries > 0
end

-- The dead cannot use what they were carrying: SpectateController tucks the strip away rather
-- than leaving five live buttons under a spectator camera.
function HotbarController:SetHidden(hidden: boolean)
	if not strip then
		return
	end
	if hidden then
		setHeld(nil)
		UIAnim.Hide(strip)
	else
		UIAnim.Show(strip)
	end
end

function HotbarController:HeldItem(): string?
	return heldItemId
end

-- A number key takes the item into the hand, or puts it away when it already is.
function HotbarController:Select(index: number)
	local entry = entries[index]
	if not entry then
		return
	end
	local character = player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")

	local tool = entry.tool
	if tool then
		setHeld(nil)
		if humanoid then
			if tool.Parent == character then
				humanoid:UnequipTools()
			else
				humanoid:EquipTool(tool)
			end
		end
		applySelection()
		return
	end

	if humanoid then
		humanoid:UnequipTools()
	end
	setHeld(if heldItemId == entry.itemId then nil else entry.itemId)
	local slot = slots[index]
	if heldItemId and slot then
		UIAnim.Pulse(slot.icon or slot.frame)
	end
end

function HotbarController:Cycle(step: number)
	local count = #entries
	if count == 0 then
		return
	end
	local index = (selectedIndex() or (if step > 0 then 0 else 1)) + step
	index = ((index - 1) % count) + 1
	self:Select(index)
end

local function endHold()
	local prompt = holding
	holding = nil
	if prompt then
		pcall(function()
			prompt:InputHoldEnd()
		end)
	end
end

-- The server answers a use at a timed prompt with the prompt itself, so the hold runs through
-- the prompt's own hold, which the server times. Releasing the use input ends it early.
local function holdPrompt(prompt: ProximityPrompt)
	endHold()
	holdToken += 1
	local token = holdToken
	local ok = pcall(function()
		prompt:InputHoldBegin()
	end)
	if not ok then
		return
	end
	holding = prompt
	task.delay(prompt.HoldDuration + HOLD_END_PAD, function()
		if holdToken == token then
			endHold()
		end
	end)
end

function HotbarController:UseHeld()
	local itemId = heldItemId
	if not itemId then
		return
	end
	for index, entry in entries do
		if entry.itemId == itemId then
			local slot = slots[index]
			UIAnim.Pulse(slot and (slot.icon or slot.frame))
			break
		end
	end
	UseItem:Fire({ itemId = itemId })
end

function HotbarController:DropHeld()
	local itemId = heldItemId
	if itemId then
		DropItem:Fire({ itemId = itemId })
	end
end

local function explain(itemId: string, reason: string): string?
	local text = REASON_TEXT[reason]
	if text then
		return text
	end
	if not UNTARGETED[reason] then
		return nil
	end
	local recipe = CraftingConfig.GetRecipe(itemId)
	if not recipe then
		return nil
	end
	-- A key's description already says where it goes.
	return WHERE_TO_USE[recipe.Use] or recipe.Description
end

local function buildSlot(frame: Frame): Slot
	local icon = frame:FindFirstChild("Icon")
	local amount = frame:FindFirstChild("Amount")
	local bar = frame:FindFirstChild("Bar")
	local filler = bar and bar:FindFirstChild("Filler")
	local shine = frame:FindFirstChild("Shine")
	local iconLabel = if icon and icon:IsA("ImageLabel") then icon else nil
	local shineLabel = if shine and shine:IsA("ImageLabel") then shine else nil
	-- The item itself, drawn inside the slot's own icon area.
	local preview = if iconLabel then ItemPreview.new(iconLabel) else nil
	if preview then
		preview.Frame.Size = UDim2.fromScale(1, 1)
		preview.Frame.BackgroundTransparency = 1
	end
	return {
		frame = frame,
		icon = iconLabel,
		iconHome = if iconLabel then iconLabel.Position else nil,
		preview = preview,
		amount = if amount and amount:IsA("TextLabel") then amount else nil,
		bar = if bar and bar:IsA("Frame") then bar else nil,
		filler = if filler and filler:IsA("Frame") then filler else nil,
		shine = shineLabel,
		glint = nil,
		shineColor = if shineLabel then shineLabel.ImageColor3 else Color3.new(1, 1, 1),
		shineTransparency = if shineLabel then shineLabel.ImageTransparency else 0,
		selected = false,
	}
end

local function buildUseButton(hotbar: Frame)
	local button = Instance.new("TextButton")
	button.Name = "UseHeld"
	button.AnchorPoint = Vector2.new(0.5, 1)
	button.Position = UDim2.new(0.5, 0, 0, -8)
	button.Size = UDim2.fromOffset(110, 40)
	button.BackgroundColor3 = Color3.fromRGB(16, 20, 32)
	button.BackgroundTransparency = 0.25
	button.TextColor3 = Color3.new(1, 1, 1)
	button.Font = Enum.Font.FredokaOne
	button.TextSize = 22
	button.Text = "Use"
	button.Visible = false
	Instance.new("UICorner").Parent = button
	button.Parent = hotbar
	button.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.Touch then
			HotbarController:UseHeld()
		end
	end)
	button.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.Touch then
			endHold()
		end
	end)
	useButton = button
end

function HotbarController:Init() end

function HotbarController:Start()
	local hotbar = HudKit.Panel("Hotbar")
	if not hotbar then
		log:Warn("Main.Hotbar not found; controller idle")
		return
	end
	strip = hotbar

	for index = 1, SLOT_COUNT do
		local frame = hotbar:FindFirstChild(tostring(index))
		if not frame or not frame:IsA("Frame") then
			continue
		end
		local slot = buildSlot(frame)
		slots[index] = slot
		clearSlot(slot)
		frame.Visible = false
		HudKit.Button(frame, function()
			self:Select(index)
		end)
	end
	if #slots == 0 then
		log:Warn("Main.Hotbar has no slots named 1-%d; controller idle", SLOT_COUNT)
		return
	end
	buildUseButton(hotbar)

	-- Main.Hotbar replaces the Roblox backpack bar, so both must never be on screen at once.
	pcall(function()
		StarterGui:SetCoreGuiEnabled(Enum.CoreGuiType.Backpack, false)
	end)

	CarrySnapshot.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" or type(data.items) ~= "table" then
			return
		end
		carried = data.items
		rebuild()
	end)

	InteractResult.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" or data.kind ~= "UseItem" or data.ok == true then
			return
		end
		local prompt = data.prompt
		if data.reason == "HoldPrompt" and typeof(prompt) == "Instance" and prompt:IsA("ProximityPrompt") then
			holdPrompt(prompt)
			return
		end
		if type(data.uid) ~= "string" or type(data.reason) ~= "string" then
			return
		end
		local text = explain(data.uid, data.reason)
		if text then
			Loader.NotificationController:Show(text, "error")
		end
	end)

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
		heldItemId = nil
		watch(character)
		local newBackpack = player:WaitForChild("Backpack", 10)
		if newBackpack and newBackpack ~= backpack then
			backpack = newBackpack
			watch(newBackpack)
		end
		rebuild()
	end)

	UserInputService.InputBegan:Connect(function(input, processed)
		if processed then
			return
		end
		local index = table.find(NUMBER_KEYS, input.KeyCode)
		if index then
			self:Select(index)
		elseif table.find(USE_INPUTS, input.UserInputType) or table.find(USE_KEYS, input.KeyCode) then
			self:UseHeld()
		elseif table.find(DROP_KEYS, input.KeyCode) then
			self:DropHeld()
		elseif input.KeyCode == CYCLE_PREVIOUS then
			self:Cycle(-1)
		elseif input.KeyCode == CYCLE_NEXT then
			self:Cycle(1)
		end
	end)
	UserInputService.InputEnded:Connect(function(input)
		if table.find(USE_INPUTS, input.UserInputType) or table.find(USE_KEYS, input.KeyCode) then
			endHold()
		end
	end)

	rebuild()
end

return HotbarController
