--!strict
local ContextActionService = game:GetService("ContextActionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local StarterGui = game:GetService("StarterGui")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Signal = require(ReplicatedStorage.Packages.Signal)
local CraftingConfig = require(ReplicatedStorage.Shared.Config.CraftingConfig)
local Enums = require(ReplicatedStorage.Shared.Config.Enums)
local HotbarConfig = require(ReplicatedStorage.Shared.Config.HotbarConfig)
local HudKit = require(ReplicatedStorage.Shared.Util.HudKit)
local InputMode = require(ReplicatedStorage.Shared.Util.InputMode)
local ItemPreview = require(ReplicatedStorage.Shared.Util.ItemPreview)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local UIAnim = require(script.Parent:WaitForChild("UIAnim"))

local CarrySnapshot = Packet("CarrySnapshot")
local UseItem = Packet("UseItem")
local DropItem = Packet("DropItem")
local HoldItem = Packet("HoldItem")
local InteractResult = Packet("InteractResult")

local SLOT_COUNT = CraftingConfig.Carry.ItemCapacity
local NUMBER_KEYS: { Enum.KeyCode } = {
	Enum.KeyCode.One,
	Enum.KeyCode.Two,
	Enum.KeyCode.Three,
	Enum.KeyCode.Four,
	Enum.KeyCode.Five,
	Enum.KeyCode.Six,
	Enum.KeyCode.Seven,
	Enum.KeyCode.Eight,
	Enum.KeyCode.Nine,
}
local USE_INPUTS = { Enum.UserInputType.MouseButton1 }
local USE_KEYS = { Enum.KeyCode.ButtonR2 }
-- G is taken by the secret drop and the legacy world-prop drop, D-pad down by the same two.
local DROP_KEYS = { Enum.KeyCode.Backspace, Enum.KeyCode.DPadLeft }
local CYCLE_PREVIOUS = Enum.KeyCode.ButtonL1
local CYCLE_NEXT = Enum.KeyCode.ButtonR1
local WHEEL_ACTION = "HotbarWheel"
-- A tap or click at a timed prompt still finishes the hold: it ends this long after the prompt's duration.
local HOLD_END_PAD = 0.1

local BG = Color3.fromRGB(8, 6, 7)
local CREAM = Color3.fromRGB(226, 216, 196)
local RED = Color3.fromRGB(205, 35, 35)
local FONT = Enum.Font.SpecialElite

local SLOT_MIN = 44
local SLOT_MAX = 84
local SLOT_SCREEN_SHARE = 0.085
local SLOT_GAP = 8
local TV_SAFE_BOTTOM = 0.035
local GLYPH_SIZE = 30
local LIFT = 6

local FILLED_BG = 0.3
local SELECTED_BG = 0.12
local EMPTY_BG = 0.78
local IDLE_STROKE = 0.72
local EMPTY_STROKE = 0.86
local SELECT_TWEEN = TweenInfo.new(0.14, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
local NAME_FADE = TweenInfo.new(0.35, Enum.EasingStyle.Sine, Enum.EasingDirection.Out)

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
	plate: Frame,
	stroke: UIStroke,
	icon: ImageLabel,
	preview: ItemPreview.Preview,
	number: TextLabel,
	pips: Frame,
	charge: Frame,
	selected: boolean,
	filled: boolean,
	suppressTap: boolean,
}

type Entry = {
	charges: number,
	maxCharges: number,
	itemId: string?,
	tool: Tool?,
}

type Charge = { itemId: string, startedAt: number }

local HotbarController = {}

HotbarController.ItemsChanged = Signal.new()

local log = Log.new("HotbarController")
local player = Players.LocalPlayer
local slots: { Slot } = {}
local carried: { { itemId: string, charges: number } } = {}
local entries: { Entry } = {}
local heldItemId: string? = nil
local lastCount = -1
local strip: Frame? = nil
local row: Frame? = nil
local nameLabel: TextLabel? = nil
local glyphs: { ImageLabel } = {}
local useButton: TextButton? = nil
local hidden = false
local holding: ProximityPrompt? = nil
local holdToken = 0
local nameToken = 0
local lastSwitch = 0
local charging: Charge? = nil
local chargeConnection: RBXScriptConnection? = nil
local useTouch: InputObject? = nil

local function recipeOf(entry: Entry?): CraftingConfig.Recipe?
	return if entry and entry.itemId then CraftingConfig.GetRecipe(entry.itemId) else nil
end

local function isThrowable(itemId: string?): boolean
	local recipe = itemId and CraftingConfig.GetRecipe(itemId)
	return recipe ~= nil and HotbarConfig.Throw.Uses[recipe.Use] == true
end

local function inputBlocked(allowMenu: boolean?): boolean
	if hidden or UserInputService:GetFocusedTextBox() then
		return true
	end
	local character = player.Character
	if not character or character:GetAttribute("CarryingProp") == true then
		return true
	end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if not humanoid or humanoid.Health <= 0 then
		return true
	end
	-- A breath check claims click and R2 too; holding your breath must not also throw the held item.
	local breath = Loader.BreathController
	if breath and breath:IsActive() then
		return true
	end
	return not allowMenu and UIAnim.AnyPanelOpen()
end

local function entryName(entry: Entry): string
	local recipe = recipeOf(entry)
	if recipe then
		return recipe.Name
	end
	return if entry.tool then entry.tool.Name else ""
end

local function showName(text: string)
	local label = nameLabel
	if not label then
		return
	end
	nameToken += 1
	local token = nameToken
	label.Text = text
	label.Visible = true
	TweenService:Create(label, SELECT_TWEEN, { TextTransparency = 0, TextStrokeTransparency = 0.4 }):Play()
	task.delay(HotbarConfig.NameShowSeconds, function()
		if nameToken ~= token then
			return
		end
		local fade = TweenService:Create(label, NAME_FADE, { TextTransparency = 1, TextStrokeTransparency = 1 })
		fade:Play()
		fade.Completed:Once(function()
			if nameToken == token then
				label.Visible = false
			end
		end)
	end)
end

local function setPips(slot: Slot, charges: number, maxCharges: number)
	for _, child in slot.pips:GetChildren() do
		if child:IsA("Frame") then
			child:Destroy()
		end
	end
	slot.pips.Visible = maxCharges > 1
	if maxCharges <= 1 then
		return
	end
	for index = 1, maxCharges do
		local pip = Instance.new("Frame")
		pip.Name = "Pip"
		pip.LayoutOrder = index
		pip.Size = UDim2.fromOffset(5, 5)
		pip.BorderSizePixel = 0
		pip.BackgroundColor3 = if index <= charges then CREAM else BG
		pip.BackgroundTransparency = if index <= charges then 0.05 else 0.3
		pip.ZIndex = 4
		local edge = Instance.new("UIStroke")
		edge.Color = CREAM
		edge.Transparency = 0.6
		edge.Parent = pip
		pip.Parent = slot.pips
	end
end

local function paint(slot: Slot)
	local bg = if slot.selected then SELECTED_BG elseif slot.filled then FILLED_BG else EMPTY_BG
	local strokeAlpha = if slot.selected then 0 elseif slot.filled then IDLE_STROKE else EMPTY_STROKE
	TweenService:Create(slot.plate, SELECT_TWEEN, {
		BackgroundTransparency = bg,
		Position = UDim2.new(0.5, 0, 0.5, if slot.selected then -LIFT else 0),
	}):Play()
	TweenService:Create(slot.stroke, SELECT_TWEEN, {
		Transparency = strokeAlpha,
		Thickness = if slot.selected then 2 else 1,
	}):Play()
	slot.number.TextColor3 = if slot.selected then RED else CREAM
	slot.number.TextTransparency = if slot.filled then 0.2 else 0.65
end

local function clearSlot(slot: Slot)
	slot.icon.Image = ""
	slot.preview:Clear()
	setPips(slot, 0, 0)
	slot.filled = false
	paint(slot)
end

local function fillSlot(slot: Slot, entry: Entry)
	local recipe = recipeOf(entry)
	local tool = entry.tool
	if recipe and recipe.Icon ~= "" then
		slot.icon.Image = recipe.Icon
		slot.preview:Clear()
	elseif entry.itemId then
		slot.icon.Image = ""
		slot.preview:Show("Item", entry.itemId)
	elseif tool and tool.TextureId ~= "" then
		slot.icon.Image = tool.TextureId
		slot.preview:Clear()
	elseif tool then
		slot.icon.Image = ""
		slot.preview:ShowInstance(tool, tool:GetFullName(), tool.Name)
	end
	setPips(slot, entry.charges, entry.maxCharges)
	slot.filled = true
	paint(slot)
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

local function useLabel(itemId: string?): string
	local recipe = itemId and CraftingConfig.GetRecipe(itemId)
	if not recipe then
		return "Use"
	end
	if recipe.Use == Enums.ItemUse.Eat then
		return "Eat"
	end
	return if isThrowable(itemId) then "Throw" else "Use"
end

local function refreshHints()
	local mode = InputMode.Current()
	for _, slot in slots do
		slot.number.Visible = mode == "Keyboard"
	end
	for _, glyph in glyphs do
		glyph.Visible = mode == "Gamepad" and #entries > 1
	end
	local button = useButton
	if button then
		button.Visible = mode == "Touch" and heldItemId ~= nil
		button.Text = useLabel(heldItemId)
	end
end

local function applySelection()
	local selected = selectedIndex()
	for index, slot in slots do
		local isSelected = entries[index] ~= nil and index == selected
		if slot.selected ~= isSelected then
			slot.selected = isSelected
			paint(slot)
		end
	end
	refreshHints()
end

local function setCharge(value: number?)
	player:SetAttribute("ThrowCharge", value)
	player:SetAttribute("ThrowCharging", if value then true else nil)
	local index = selectedIndex()
	for slotIndex, slot in slots do
		local fill = if value and slotIndex == index then value else 0
		slot.charge.Visible = fill > 0
		slot.charge.Size = UDim2.fromScale(1, fill)
	end
end

local function stopCharge()
	charging = nil
	if chargeConnection then
		chargeConnection:Disconnect()
		chargeConnection = nil
	end
	setCharge(nil)
end

local function chargePower(charge: Charge): number
	return math.clamp((os.clock() - charge.startedAt) / HotbarConfig.Throw.ChargeSeconds, 0, 1)
end

local function setHeld(itemId: string?)
	if heldItemId == itemId then
		return
	end
	stopCharge()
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
		if #entries >= SLOT_COUNT then
			break
		end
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
		local ok, err = pcall(function()
			if entry then
				fillSlot(slot, entry)
			else
				clearSlot(slot)
			end
		end)
		if not ok then
			log:Warn("slot %d failed to draw: %s", index, debug.traceback(tostring(err)))
		end
	end
	if row then
		row.Visible = #entries > 0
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
-- than leaving live buttons under a spectator camera.
function HotbarController:SetHidden(isHidden: boolean)
	hidden = isHidden
	if not strip then
		return
	end
	if isHidden then
		setHeld(nil)
		UIAnim.Hide(strip)
	else
		UIAnim.Show(strip)
	end
end

function HotbarController:HeldItem(): string?
	return heldItemId
end

local function hold(index: number, toggle: boolean)
	local entry = entries[index]
	if not entry then
		return
	end
	local now = os.clock()
	if now - lastSwitch < HotbarConfig.SwitchCooldown then
		return
	end
	lastSwitch = now
	local character = player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")

	local tool = entry.tool
	if tool then
		setHeld(nil)
		if humanoid then
			if tool.Parent == character and toggle then
				humanoid:UnequipTools()
			elseif tool.Parent ~= character then
				humanoid:EquipTool(tool)
			end
		end
		applySelection()
		showName(tool.Name)
		return
	end

	if humanoid then
		humanoid:UnequipTools()
	end
	local putAway = toggle and heldItemId == entry.itemId
	setHeld(if putAway then nil else entry.itemId)
	if not putAway then
		showName(entryName(entry))
	end
end

-- A number key takes the item into the hand, or puts it away when it already is.
function HotbarController:Select(index: number)
	hold(index, true)
end

function HotbarController:Cycle(step: number)
	local count = #entries
	if count == 0 then
		return
	end
	local index = (selectedIndex() or (if step > 0 then 0 else 1)) + step
	hold(((index - 1) % count) + 1, false)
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

local function pulseHeld(itemId: string)
	for index, entry in entries do
		if entry.itemId == itemId then
			local slot = slots[index]
			if slot then
				UIAnim.Pulse(slot.plate)
			end
			return
		end
	end
end

local function fireUse(itemId: string, power: number?)
	pulseHeld(itemId)
	UseItem:Fire({ itemId = itemId, power = power })
end

function HotbarController:UseHeld()
	local itemId = heldItemId
	if itemId then
		fireUse(itemId, nil)
	end
end

function HotbarController:DropHeld()
	local itemId = heldItemId
	if itemId then
		stopCharge()
		DropItem:Fire({ itemId = itemId })
	end
end

local function stepCharge()
	local charge = charging
	if not charge then
		return
	end
	if charge.itemId ~= heldItemId or inputBlocked() then
		stopCharge()
		return
	end
	setCharge(chargePower(charge))
end

local function pressUse()
	local itemId = heldItemId
	if not itemId then
		return
	end
	if not isThrowable(itemId) then
		fireUse(itemId, nil)
		return
	end
	if charging then
		return
	end
	charging = { itemId = itemId, startedAt = os.clock() }
	setCharge(0)
	if not chargeConnection then
		chargeConnection = RunService.RenderStepped:Connect(stepCharge)
	end
end

local function releaseUse()
	endHold()
	local charge = charging
	if not charge then
		return
	end
	local power = chargePower(charge)
	stopCharge()
	if charge.itemId == heldItemId and not inputBlocked() then
		fireUse(charge.itemId, power)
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

local function label(name: string, parent: Instance): TextLabel
	local text = Instance.new("TextLabel")
	text.Name = name
	text.BackgroundTransparency = 1
	text.Font = FONT
	text.TextColor3 = CREAM
	text.TextStrokeColor3 = Color3.new(0, 0, 0)
	text.TextStrokeTransparency = 0.5
	text.Parent = parent
	return text
end

local function buildSlot(parent: Frame, index: number): Slot
	local frame = Instance.new("Frame")
	frame.Name = tostring(index)
	frame.BackgroundTransparency = 1

	local plate = Instance.new("Frame")
	plate.Name = "Plate"
	plate.AnchorPoint = Vector2.new(0.5, 0.5)
	plate.Position = UDim2.fromScale(0.5, 0.5)
	plate.Size = UDim2.fromScale(1, 1)
	plate.BackgroundColor3 = BG
	plate.BackgroundTransparency = EMPTY_BG
	plate.BorderSizePixel = 0
	plate.ClipsDescendants = true
	plate:SetAttribute("NoHover", true)
	plate.Parent = frame
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 4)
	corner.Parent = plate
	local stroke = Instance.new("UIStroke")
	stroke.Color = CREAM
	stroke.Transparency = EMPTY_STROKE
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.Parent = plate

	local charge = Instance.new("Frame")
	charge.Name = "Charge"
	charge.AnchorPoint = Vector2.new(0, 1)
	charge.Position = UDim2.fromScale(0, 1)
	charge.Size = UDim2.fromScale(1, 0)
	charge.BackgroundColor3 = RED
	charge.BackgroundTransparency = 0.55
	charge.BorderSizePixel = 0
	charge.Visible = false
	charge.ZIndex = 1
	charge.Parent = plate

	local icon = Instance.new("ImageLabel")
	icon.Name = "Icon"
	icon.AnchorPoint = Vector2.new(0.5, 0.5)
	icon.Position = UDim2.fromScale(0.5, 0.5)
	icon.Size = UDim2.fromScale(0.74, 0.74)
	icon.BackgroundTransparency = 1
	icon.ScaleType = Enum.ScaleType.Fit
	icon.ZIndex = 2
	icon.Parent = plate
	local preview = ItemPreview.new(icon, 2)

	local number = label("Number", plate)
	number.Position = UDim2.fromOffset(4, 2)
	number.Size = UDim2.fromScale(0.3, 0.28)
	number.TextScaled = true
	number.TextXAlignment = Enum.TextXAlignment.Left
	number.Text = tostring(index)
	number.ZIndex = 3

	local pips = Instance.new("Frame")
	pips.Name = "Pips"
	pips.AnchorPoint = Vector2.new(0.5, 1)
	pips.Position = UDim2.new(0.5, 0, 1, -4)
	pips.Size = UDim2.new(1, 0, 0, 5)
	pips.BackgroundTransparency = 1
	pips.Visible = false
	pips.ZIndex = 4
	pips.Parent = plate
	local pipLayout = Instance.new("UIListLayout")
	pipLayout.FillDirection = Enum.FillDirection.Horizontal
	pipLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	pipLayout.Padding = UDim.new(0, 3)
	pipLayout.SortOrder = Enum.SortOrder.LayoutOrder
	pipLayout.Parent = pips

	local button = Instance.new("TextButton")
	button.Name = "Button"
	button.Size = UDim2.fromScale(1, 1)
	button.BackgroundTransparency = 1
	button.Text = ""
	button.Selectable = false
	button.ZIndex = 5
	button:SetAttribute("NoHover", true)
	button.Parent = plate

	frame.Parent = parent
	local slot: Slot = {
		frame = frame,
		plate = plate,
		stroke = stroke,
		icon = icon,
		preview = preview,
		number = number,
		pips = pips,
		charge = charge,
		selected = false,
		filled = false,
		suppressTap = false,
	}

	local pressToken = 0
	button.InputBegan:Connect(function(input)
		if input.UserInputType ~= Enum.UserInputType.Touch then
			return
		end
		slot.suppressTap = false
		pressToken += 1
		local token = pressToken
		task.delay(HotbarConfig.LongPressDropSeconds, function()
			local entry = entries[index]
			if pressToken ~= token or not entry or not entry.itemId or inputBlocked(true) then
				return
			end
			slot.suppressTap = true
			if heldItemId == entry.itemId then
				stopCharge()
			end
			UIAnim.Pulse(plate)
			DropItem:Fire({ itemId = entry.itemId })
		end)
	end)
	button.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.Touch then
			pressToken += 1
		end
	end)
	button.Activated:Connect(function()
		if slot.suppressTap then
			slot.suppressTap = false
			return
		end
		if not inputBlocked(true) then
			HotbarController:Select(index)
		end
	end)
	return slot
end

local function buildGlyph(parent: Frame, keyCode: Enum.KeyCode): ImageLabel
	local glyph = Instance.new("ImageLabel")
	glyph.Name = keyCode.Name
	glyph.AnchorPoint = Vector2.new(0.5, 0.5)
	glyph.Size = UDim2.fromOffset(GLYPH_SIZE, GLYPH_SIZE)
	glyph.BackgroundTransparency = 1
	glyph.ImageTransparency = 0.2
	glyph.Image = UserInputService:GetImageForKeyCode(keyCode)
	glyph.Visible = false
	glyph.Parent = parent
	if glyph.Image == "" then
		local fallback = label("Key", glyph)
		fallback.Size = UDim2.fromScale(1, 1)
		fallback.TextScaled = true
		fallback.Text = if keyCode == CYCLE_PREVIOUS then "L1" else "R1"
	end
	return glyph
end

local function buildUseButton(parent: Frame): TextButton
	local button = Instance.new("TextButton")
	button.Name = "UseHeld"
	button.AnchorPoint = Vector2.new(0, 0.5)
	button.BackgroundColor3 = BG
	button.BackgroundTransparency = 0.2
	button.TextColor3 = CREAM
	button.Font = FONT
	button.TextScaled = true
	button.Text = "Use"
	button.Visible = false
	button.Selectable = false
	button.AutoButtonColor = false
	button:SetAttribute("NoHover", true)
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0.5, 0)
	corner.Parent = button
	local stroke = Instance.new("UIStroke")
	stroke.Color = RED
	stroke.Thickness = 2
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.Parent = button
	local padding = Instance.new("UIPadding")
	padding.PaddingLeft = UDim.new(0.18, 0)
	padding.PaddingRight = UDim.new(0.18, 0)
	padding.PaddingTop = UDim.new(0.3, 0)
	padding.PaddingBottom = UDim.new(0.3, 0)
	padding.Parent = button
	button.Parent = parent
	button.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.Touch and not inputBlocked() then
			useTouch = input
			pressUse()
		end
	end)
	return button
end

local function layout()
	local container, bar = strip, row
	local main = HudKit.Main()
	if not container or not bar or not main or not main:IsA("ScreenGui") then
		return
	end
	local screenHeight = main.AbsoluteSize.Y
	local size = math.floor(math.clamp(screenHeight * SLOT_SCREEN_SHARE, SLOT_MIN, SLOT_MAX))
	local width = SLOT_COUNT * size + (SLOT_COUNT - 1) * SLOT_GAP
	local fromBottom = math.max(screenHeight * TV_SAFE_BOTTOM - (1 - container.Position.Y.Scale) * screenHeight, 0)
	bar.Size = UDim2.fromOffset(width, size)
	bar.Position = UDim2.new(0.5, 0, 1, -math.floor(fromBottom))
	for index, slot in slots do
		slot.frame.Size = UDim2.fromOffset(size, size)
		slot.frame.Position = UDim2.fromOffset((index - 1) * (size + SLOT_GAP), 0)
	end
	if glyphs[1] then
		glyphs[1].Position = UDim2.new(0, -GLYPH_SIZE / 2 - SLOT_GAP, 0.5, 0)
	end
	if glyphs[2] then
		glyphs[2].Position = UDim2.new(1, GLYPH_SIZE / 2 + SLOT_GAP, 0.5, 0)
	end
	if useButton then
		useButton.Size = UDim2.fromOffset(size, size)
		useButton.Position = UDim2.new(1, SLOT_GAP * 2, 0.5, 0)
	end
end

local function build(hotbar: Frame)
	for _, child in hotbar:GetChildren() do
		child:Destroy()
	end
	local bar = Instance.new("Frame")
	bar.Name = "Row"
	bar.AnchorPoint = Vector2.new(0.5, 1)
	bar.BackgroundTransparency = 1
	bar.Visible = false
	bar.Parent = hotbar
	row = bar

	for index = 1, SLOT_COUNT do
		slots[index] = buildSlot(bar, index)
	end
	glyphs = { buildGlyph(bar, CYCLE_PREVIOUS), buildGlyph(bar, CYCLE_NEXT) }
	useButton = buildUseButton(bar)

	local name = label("ItemName", bar)
	name.AnchorPoint = Vector2.new(0.5, 1)
	name.Position = UDim2.new(0.5, 0, 0, -LIFT - 6)
	name.Size = UDim2.new(0, 320, 0, 24)
	name.TextSize = 22
	name.TextTransparency = 1
	name.TextStrokeTransparency = 1
	name.Visible = false
	nameLabel = name

	layout()
	local main = HudKit.Main()
	if main and main:IsA("GuiBase2d") then
		main:GetPropertyChangedSignal("AbsoluteSize"):Connect(layout)
	end
end

local function onWheel(_: string, state: Enum.UserInputState, input: InputObject): Enum.ContextActionResult
	if state ~= Enum.UserInputState.Change or #entries == 0 or inputBlocked() or input.Position.Z == 0 then
		return Enum.ContextActionResult.Pass
	end
	HotbarController:Cycle(if input.Position.Z > 0 then -1 else 1)
	return Enum.ContextActionResult.Sink
end

local function onInputBegan(input: InputObject, processed: boolean)
	if processed or inputBlocked() then
		return
	end
	local index = table.find(NUMBER_KEYS, input.KeyCode)
	if index and index <= SLOT_COUNT then
		HotbarController:Select(index)
	elseif table.find(USE_INPUTS, input.UserInputType) or table.find(USE_KEYS, input.KeyCode) then
		if input.UserInputType == Enum.UserInputType.MouseButton1 and player:GetAttribute("AimingAtDoor") == true then
			return
		end
		pressUse()
	elseif table.find(DROP_KEYS, input.KeyCode) then
		HotbarController:DropHeld()
	elseif input.KeyCode == CYCLE_PREVIOUS then
		HotbarController:Cycle(-1)
	elseif input.KeyCode == CYCLE_NEXT then
		HotbarController:Cycle(1)
	end
end

local function onInputEnded(input: InputObject)
	-- Watched globally: a finger that slides off the Use button never ends on the button itself.
	if input == useTouch then
		useTouch = nil
		releaseUse()
	elseif table.find(USE_INPUTS, input.UserInputType) or table.find(USE_KEYS, input.KeyCode) then
		releaseUse()
	end
end

function HotbarController:Init() end

function HotbarController:Start()
	local hotbar = HudKit.Panel("Hotbar")
	if not hotbar then
		log:Warn("Main.Hotbar not found; controller idle")
		return
	end
	strip = hotbar
	local built = xpcall(build, function(err)
		log:Warn("hotbar build failed: %s", debug.traceback(tostring(err)))
	end, hotbar)
	if not built then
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

	local function onChild(child: Instance)
		if child:IsA("Tool") then
			rebuild()
		end
	end
	local function watch(container: Instance)
		container.ChildAdded:Connect(onChild)
		container.ChildRemoved:Connect(onChild)
	end
	local backpack = player:WaitForChild("Backpack", 30)
	if backpack then
		watch(backpack)
	end
	if player.Character then
		watch(player.Character)
	end
	player.CharacterAdded:Connect(function(character)
		setHeld(nil)
		watch(character)
		local newBackpack = player:WaitForChild("Backpack", 10)
		if newBackpack and newBackpack ~= backpack then
			backpack = newBackpack
			watch(newBackpack)
		end
		rebuild()
	end)

	UserInputService.InputBegan:Connect(onInputBegan)
	UserInputService.InputEnded:Connect(onInputEnded)
	ContextActionService:BindActionAtPriority(
		WHEEL_ACTION,
		onWheel,
		false,
		Enum.ContextActionPriority.High.Value,
		Enum.UserInputType.MouseWheel
	)
	InputMode.Changed(refreshHints)

	rebuild()
end

return HotbarController
