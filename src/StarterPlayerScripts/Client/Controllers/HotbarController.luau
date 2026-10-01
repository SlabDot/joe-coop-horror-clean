--!strict
local ContextActionService = game:GetService("ContextActionService")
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
local Enums = require(ReplicatedStorage.Shared.Config.Enums)
local HudKit = require(ReplicatedStorage.Shared.Util.HudKit)
local ItemPreview = require(ReplicatedStorage.Shared.Util.ItemPreview)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local UIAnim = require(script.Parent:WaitForChild("UIAnim"))

local CarrySnapshot = Packet("CarrySnapshot")
local UseItem = Packet("UseItem")
local DropItem = Packet("DropItem")
local InteractResult = Packet("InteractResult")

local SLOT_COUNT = 5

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
	Busy = "Joe can't be stunned right now.",
	HoldPrompt = "Hold its prompt.",
}
local WHERE_TO_USE: { [string]: string } = {
	UnlockDoor = "Stand next to a locked door, boards or a padlock.",
	DisableTrap = "Stand next to Joe's trap, the vault, or something Joe uses.",
	Reach = "Set it up at a ladder spot: hold E there or press its key.",
	Stun = "Joe has to be within reach.",
	Heal = "Stand next to a hurt teammate.",
}
local UNTARGETED = { NoTarget = true, UnknownTarget = true, UseAtObjective = true, UseAtLadderSpot = true }
local NUMBER_KEYS: { Enum.KeyCode } = {
	Enum.KeyCode.One,
	Enum.KeyCode.Two,
	Enum.KeyCode.Three,
	Enum.KeyCode.Four,
	Enum.KeyCode.Five,
}
local NUMBER_ACTION = "HotbarNumber"
local CYCLE_ACTION = "HotbarCycle"
local GAMEPAD_USE_ACTION = "HotbarGamepadUse"
local GAMEPAD_DROP_ACTION = "HotbarGamepadDrop"
-- Medium (the default) priority keeps the hotbar below KeypadController's sink, so typing a code never uses items.
local INPUT_PRIORITY = Enum.ContextActionPriority.Medium.Value
local CYCLE_PREVIOUS = Enum.KeyCode.ButtonL1
local CYCLE_NEXT = Enum.KeyCode.ButtonR1
local GAMEPAD_USE = Enum.KeyCode.DPadLeft
-- DPadDown is ObjectiveController's secret drop.
local GAMEPAD_DROP = Enum.KeyCode.ButtonR3
-- A key released this soon after the server's reply is a tap, so the hold runs its full length.
local HOLD_END_PAD = 0.1

local SELECT_TWEEN = TweenInfo.new(0.18, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
local LIFT_TWEEN = TweenInfo.new(0.22, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
local FADE_TWEEN = TweenInfo.new(0.15, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
local SELECTED_SCALE = 1.1
local SELECTED_LIFT = 0.06
local SELECTED_SHINE_COLOR = Color3.fromRGB(255, 214, 92)
local SELECTED_SHINE_TRANSPARENCY = 0.35
local SELECTED_STROKE_COLOR = Color3.fromRGB(255, 214, 92)
local SELECTED_STROKE_TRANSPARENCY = 0
local SELECTED_STROKE_THICKNESS = 3
local EMPTY_CARD_TRANSPARENCY = 0.6
local EMPTY_NUMBER_TRANSPARENCY = 0.55
-- Same period as the decor driver's sunbursts, so a held slot drifts at the kit's pace.
local GLINT_TWEEN = TweenInfo.new(6, Enum.EasingStyle.Linear, Enum.EasingDirection.InOut, -1)
local TIP_SECONDS_AFTER_SELECT = 2.5
local DROP_CONFIRM_SECONDS = 2.5
local TIP_NAME = "HotbarTip"

type Slot = {
	index: number,
	frame: Frame,
	button: GuiButton?,
	card: GuiObject?,
	cardTransparency: number,
	stroke: UIStroke?,
	strokeColor: Color3,
	strokeTransparency: number,
	strokeThickness: number,
	holder: GuiObject?,
	holderHome: UDim2?,
	preview: ItemPreview.Preview?,
	icon: ImageLabel?,
	amount: TextLabel?,
	nameLabel: TextLabel?,
	number: TextLabel?,
	bar: Frame?,
	filler: Frame?,
	shine: ImageLabel?,
	glint: Tween?,
	shineColor: Color3,
	shineTransparency: number,
	selected: boolean,
	hovered: boolean,
}

type Entry = {
	name: string,
	description: string,
	icon: string,
	charges: number,
	maxCharges: number,
	droppable: boolean,
	itemId: string?,
	tool: Tool?,
}

type Tip = {
	frame: Frame,
	title: TextLabel?,
	body: TextLabel?,
	hint: TextLabel?,
}

local HotbarController = {}

HotbarController.ItemsChanged = Signal.new()

local log = Log.new("HotbarController")
local slots: { Slot } = {}
local crafted: { { itemId: string, charges: number } } = {}
local entries: { Entry } = {}
local selectedItemId: string? = nil
local lastCount = -1
local strip: Frame? = nil
local tip: Tip? = nil
local tipIndex: number? = nil
local tipToken = 0
local pendingDrop: { index: number, itemId: string, at: number }? = nil
local hidden = false
local lastUseKey: Enum.KeyCode? = nil
local holding: { prompt: ProximityPrompt, key: Enum.KeyCode? }? = nil
local holdToken = 0

local function isTouchOnly(): boolean
	return UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled
end

local function isGamepad(): boolean
	return string.find(UserInputService:GetLastInputType().Name, "Gamepad", 1, true) ~= nil
end

local function isTouch(): boolean
	return isTouchOnly() or UserInputService:GetLastInputType() == Enum.UserInputType.Touch
end

local function hintFor(index: number, entry: Entry): string
	local pending = pendingDrop
	if pending and pending.index == index and os.clock() - pending.at < DROP_CONFIRM_SECONDS then
		if isTouch() then
			return "Hold again to drop it"
		end
		return if isGamepad() then "R3 again to drop it" else "Right-click again to drop it"
	end
	if isTouch() then
		return if entry.droppable then "Tap to use · Hold to drop" else "Tap to use"
	end
	if isGamepad() then
		if entry.tool then
			return "L1/R1 to hold"
		end
		return if entry.droppable then "L1/R1 to pick · D-pad left to use · R3 to drop" else "L1/R1 to pick · D-pad left to use"
	end
	if entry.tool then
		return `Press {index} to hold`
	end
	return if entry.droppable then `Press {index} to use · Right-click to drop` else `Press {index} to use`
end

local function hideTip()
	tipIndex = nil
	local current = tip
	if current then
		current.frame.Visible = false
	end
end

local function showTip(index: number)
	local current = tip
	local entry = entries[index]
	if not current or not entry or hidden then
		hideTip()
		return
	end
	tipIndex = index
	if current.title then
		current.title.Text = entry.name
	end
	if current.body then
		current.body.Text = entry.description
	end
	if current.hint then
		current.hint.Text = hintFor(index, entry)
	end
	current.frame.Visible = true
end

local function flashTip(index: number)
	tipToken += 1
	local token = tipToken
	showTip(index)
	task.delay(TIP_SECONDS_AFTER_SELECT, function()
		if tipToken ~= token or tipIndex ~= index then
			return
		end
		local slot = slots[index]
		if not (slot and slot.hovered) then
			hideTip()
		end
	end)
end

local function refreshSpin(slot: Slot)
	local preview = slot.preview
	if preview then
		preview:SetSpinning((slot.selected or slot.hovered) and not UIAnim.IsReducedMotion())
	end
end

local function tweenStroke(slot: Slot, selected: boolean)
	local stroke = slot.stroke
	if not stroke then
		return
	end
	TweenService:Create(stroke, SELECT_TWEEN, {
		Color = if selected then SELECTED_STROKE_COLOR else slot.strokeColor,
		Transparency = if selected then SELECTED_STROKE_TRANSPARENCY else slot.strokeTransparency,
		Thickness = if selected then SELECTED_STROKE_THICKNESS else slot.strokeThickness,
	}):Play()
end

local function setEmptyLook(slot: Slot, empty: boolean)
	local card = slot.card
	if card then
		TweenService:Create(card, FADE_TWEEN, {
			BackgroundTransparency = if empty then EMPTY_CARD_TRANSPARENCY else slot.cardTransparency,
		}):Play()
	end
	if slot.number then
		slot.number.TextTransparency = if empty then EMPTY_NUMBER_TRANSPARENCY else 0
	end
end

local function clearSlot(slot: Slot)
	if slot.preview then
		slot.preview:Clear()
		slot.preview.Frame.Visible = false
	end
	if slot.icon then
		slot.icon.Image = ""
		slot.icon.Visible = false
	end
	if slot.amount then
		slot.amount.Visible = false
	end
	if slot.nameLabel then
		slot.nameLabel.Visible = false
	end
	if slot.bar then
		slot.bar.Visible = false
	end
	setEmptyLook(slot, true)
end

-- A model beats an authored icon, and an icon beats the preview's lettered fallback box.
local function fillVisual(slot: Slot, entry: Entry)
	local preview, icon = slot.preview, slot.icon
	local hasModel = if entry.itemId then ItemPreview.Template("Item", entry.itemId) ~= nil else entry.tool ~= nil
	local useIcon = icon ~= nil and entry.icon ~= "" and (not hasModel or preview == nil)

	if icon then
		icon.Visible = useIcon
		icon.Image = if useIcon then entry.icon else ""
	end
	if not preview then
		return
	end
	preview.Frame.Visible = not useIcon
	if useIcon then
		preview:Clear()
	elseif entry.itemId then
		preview:Show("Item", entry.itemId)
	elseif entry.tool then
		preview:ShowInstance(entry.tool, `Tool:{entry.tool.Name}`, entry.name)
	end
end

local function fillSlot(slot: Slot, entry: Entry)
	fillVisual(slot, entry)
	if slot.nameLabel then
		slot.nameLabel.Visible = true
		slot.nameLabel.Text = entry.name
	end
	if slot.amount then
		slot.amount.Visible = entry.maxCharges > 1
		slot.amount.Text = `x{entry.charges}`
	end
	if slot.bar then
		slot.bar.Visible = entry.maxCharges > 1
	end
	if entry.maxCharges > 1 then
		HudKit.SetFill(slot.filler, entry.charges / entry.maxCharges)
	end
	setEmptyLook(slot, false)
end

local function setSelected(slot: Slot, selected: boolean)
	if slot.selected == selected then
		return
	end
	slot.selected = selected

	UIAnim.Hold(slot.frame, selected, SELECTED_SCALE)
	tweenStroke(slot, selected)
	refreshSpin(slot)

	local holder, home = slot.holder, slot.holderHome
	if holder and home then
		TweenService:Create(holder, LIFT_TWEEN, {
			Position = if selected then home - UDim2.fromScale(0, SELECTED_LIFT) else home,
		}):Play()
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

local function selectedIndexNow(): number?
	local player = Players.LocalPlayer
	local character = player and player.Character

	for index, entry in entries do
		if entry.tool and entry.tool.Parent == character then
			return index
		end
	end
	if selectedItemId then
		for index, entry in entries do
			if entry.itemId == selectedItemId then
				return index
			end
		end
	end
	return nil
end

local function applySelection()
	local selected = selectedIndexNow()
	for index, slot in slots do
		setSelected(slot, entries[index] ~= nil and index == selected)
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

-- Mirrors CraftedItemService's DropItem rule only to word the hint; the server still decides.
local function isDroppable(recipe: CraftingConfig.Recipe?): boolean
	return not (recipe and recipe.Found and recipe.Use == Enums.ItemUse.Objective)
end

local function rebuild()
	table.clear(entries)

	for _, item in crafted do
		if type(item) ~= "table" or type(item.itemId) ~= "string" or type(item.charges) ~= "number" then
			continue
		end
		local recipe = CraftingConfig.GetRecipe(item.itemId)
		table.insert(entries, {
			name = if recipe then recipe.Name else item.itemId,
			description = if recipe then recipe.Description else "",
			icon = if recipe then recipe.Icon else "",
			charges = item.charges,
			maxCharges = if recipe then recipe.Charges else 1,
			droppable = isDroppable(recipe),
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
			description = tool.ToolTip,
			icon = tool.TextureId,
			charges = 1,
			maxCharges = 1,
			droppable = false,
			itemId = nil,
			tool = tool,
		})
	end

	local any = #entries > 0
	for index, slot in slots do
		local entry = entries[index]
		if entry then
			fillSlot(slot, entry)
		else
			clearSlot(slot)
			slot.hovered = false
			refreshSpin(slot)
		end
		slot.frame.Visible = any
	end

	applySelection()

	if tipIndex then
		showTip(tipIndex)
	end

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
function HotbarController:SetHidden(hide: boolean)
	if not strip then
		return
	end
	hidden = hide
	if hide then
		for _, slot in slots do
			slot.hovered = false
			refreshSpin(slot)
		end
		hideTip()
		UIAnim.Hide(strip)
	else
		UIAnim.Show(strip)
	end
end

function HotbarController:Use(index: number)
	local entry = entries[index]
	if not entry then
		return
	end
	pendingDrop = nil

	local tool = entry.tool
	if tool then
		local player = Players.LocalPlayer
		local character = player and player.Character
		local humanoid = character and character:FindFirstChildOfClass("Humanoid")
		if not humanoid then
			return
		end
		selectedItemId = nil
		if tool.Parent == character then
			humanoid:UnequipTools()
		else
			humanoid:EquipTool(tool)
		end
		applySelection()
		flashTip(index)
		return
	end

	if entry.itemId then
		selectedItemId = entry.itemId
		applySelection()
		local slot = slots[index]
		UIAnim.Pulse(slot and (slot.holder or slot.icon))
		flashTip(index)
		UseItem:Fire({ itemId = entry.itemId })
	end
end

-- Dropping destroys the item, so it takes a second right-click within a short window.
function HotbarController:Drop(index: number)
	local entry = entries[index]
	local itemId = entry and entry.itemId
	if not entry or not itemId then
		return
	end
	if not entry.droppable then
		Loader.NotificationController:Show(REASON_TEXT.CannotDrop, "error")
		return
	end
	local pending = pendingDrop
	if pending and pending.index == index and pending.itemId == itemId
		and os.clock() - pending.at < DROP_CONFIRM_SECONDS then
		pendingDrop = nil
		if selectedItemId == itemId then
			selectedItemId = nil
		end
		DropItem:Fire({ itemId = itemId })
		return
	end
	pendingDrop = { index = index, itemId = itemId, at = os.clock() }
	flashTip(index)
end

function HotbarController:Cycle(step: number)
	local count = #entries
	if count == 0 or hidden then
		return
	end
	local current = selectedIndexNow()
	local index = if current then (current - 1 + step) % count + 1 elseif step > 0 then 1 else count
	local entry = entries[index]
	local player = Players.LocalPlayer
	local character = player and player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	pendingDrop = nil
	if entry.tool then
		if not humanoid then
			return
		end
		selectedItemId = nil
		humanoid:EquipTool(entry.tool)
	else
		selectedItemId = entry.itemId
		if humanoid then
			humanoid:UnequipTools()
		end
	end
	applySelection()
	flashTip(index)
end

local function keyDown(key: Enum.KeyCode?): boolean
	if not key then
		return false
	end
	if key == GAMEPAD_USE then
		return UserInputService:IsGamepadButtonDown(Enum.UserInputType.Gamepad1, key)
	end
	return UserInputService:IsKeyDown(key)
end

local function endHold()
	local current = holding
	holding = nil
	if current then
		pcall(function()
			current.prompt:InputHoldEnd()
		end)
	end
end

-- The server answers a hotbar key at a timed prompt with that prompt, so the hold runs through the
-- prompt's own hold, which the server times.
local function holdPrompt(prompt: ProximityPrompt)
	endHold()
	holdToken += 1
	local token = holdToken
	holding = { prompt = prompt, key = if keyDown(lastUseKey) then lastUseKey else nil }
	local ok = pcall(function()
		prompt:InputHoldBegin()
	end)
	if not ok then
		holding = nil
		return
	end
	task.delay(prompt.HoldDuration + HOLD_END_PAD, function()
		if holdToken == token then
			endHold()
		end
	end)
end

local function releaseKey(key: Enum.KeyCode)
	local current = holding
	if current and current.key == key then
		endHold()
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

local function findTip(): Tip?
	local frame = HudKit.Panel(TIP_NAME)
	if not frame then
		log:Warn("Main.%s not found; hotbar tooltips are off", TIP_NAME)
		return nil
	end
	frame.Visible = false
	local function label(name: string): TextLabel?
		local found = frame:FindFirstChild(name)
		return if found and found:IsA("TextLabel") then found else nil
	end
	return { frame = frame, title = label("Title"), body = label("Body"), hint = label("Hint") }
end

local function buildSlot(index: number, frame: Frame): Slot
	local function child<T>(name: string, className: string): T?
		local found = frame:FindFirstChild(name)
		return if found and found:IsA(className) then (found :: any) :: T else nil
	end

	local card = child("Card", "GuiObject") :: GuiObject?
	local stroke = card and card:FindFirstChildOfClass("UIStroke")
	local holder = child("Preview", "GuiObject") :: GuiObject?
	local shine = child("Shine", "ImageLabel") :: ImageLabel?
	local bar = child("Bar", "Frame") :: Frame?
	local filler = bar and bar:FindFirstChild("Filler")
	local button = frame:FindFirstChildWhichIsA("GuiButton")

	return {
		index = index,
		frame = frame,
		button = button,
		card = card,
		cardTransparency = if card then card.BackgroundTransparency else 0,
		stroke = stroke,
		strokeColor = if stroke then stroke.Color else Color3.new(1, 1, 1),
		strokeTransparency = if stroke then stroke.Transparency else 1,
		strokeThickness = if stroke then stroke.Thickness else 1,
		holder = holder,
		holderHome = if holder then holder.Position else nil,
		preview = if holder then ItemPreview.new(holder, holder.ZIndex) else nil,
		icon = child("Icon", "ImageLabel"),
		amount = child("Amount", "TextLabel"),
		nameLabel = child("ItemName", "TextLabel"),
		number = child("Number", "TextLabel"),
		bar = bar,
		filler = if filler and filler:IsA("Frame") then filler else nil,
		shine = shine,
		glint = nil,
		shineColor = if shine then shine.ImageColor3 else Color3.new(1, 1, 1),
		shineTransparency = if shine then shine.ImageTransparency else 1,
		selected = false,
		hovered = false,
	}
end

local function wireSlot(self: any, slot: Slot)
	local button = slot.button
	if not button then
		return
	end
	button.Activated:Connect(function()
		lastUseKey = nil
		self:Use(slot.index)
	end)
	button.MouseButton2Click:Connect(function()
		self:Drop(slot.index)
	end)
	button.TouchLongPress:Connect(function(_, state: Enum.UserInputState)
		if state == Enum.UserInputState.Begin then
			self:Drop(slot.index)
		end
	end)
	button.MouseEnter:Connect(function()
		-- Touch fires MouseEnter on a tap but rarely MouseLeave, which would pin the tip and spin.
		if not entries[slot.index] or UserInputService:GetLastInputType() == Enum.UserInputType.Touch then
			return
		end
		slot.hovered = true
		refreshSpin(slot)
		showTip(slot.index)
	end)
	button.MouseLeave:Connect(function()
		slot.hovered = false
		refreshSpin(slot)
		if tipIndex == slot.index then
			hideTip()
		end
	end)
end

function HotbarController:Init() end

function HotbarController:Start()
	local hotbar = HudKit.Panel("Hotbar")
	if not hotbar then
		log:Warn("Main.Hotbar not found; controller idle")
		return
	end
	strip = hotbar
	tip = findTip()

	for index = 1, SLOT_COUNT do
		local frame = hotbar:FindFirstChild(tostring(index))
		if not frame or not frame:IsA("Frame") then
			continue
		end
		local slot = buildSlot(index, frame)
		slots[index] = slot
		clearSlot(slot)
		frame.Visible = false
		wireSlot(self, slot)
	end

	if #slots == 0 then
		log:Warn("Main.Hotbar has no slots named 1-%d; controller idle", SLOT_COUNT)
		return
	end

	-- Main.Hotbar replaces the Roblox backpack bar, so both must never be on screen at once.
	pcall(function()
		StarterGui:SetCoreGuiEnabled(Enum.CoreGuiType.Backpack, false)
	end)

	InteractResult.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" or data.kind ~= "UseItem" or data.ok == true then
			return
		end
		if type(data.uid) ~= "string" or type(data.reason) ~= "string" then
			return
		end
		local prompt = data.prompt
		if data.reason == "HoldPrompt" and typeof(prompt) == "Instance" and prompt:IsA("ProximityPrompt") then
			holdPrompt(prompt)
			return
		end
		local text = explain(data.uid, data.reason)
		if text then
			Loader.NotificationController:Show(text, "error")
		end
	end)

	CarrySnapshot.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" or type(data.items) ~= "table" then
			return
		end
		crafted = data.items
		rebuild()
	end)

	local player = Players.LocalPlayer
	local watched: { [Instance]: boolean } = setmetatable({}, { __mode = "k" }) :: any
	local function watch(container: Instance?)
		if not container or watched[container] then
			return
		end
		watched[container] = true
		container.ChildAdded:Connect(rebuild)
		container.ChildRemoved:Connect(rebuild)
	end

	watch(player:WaitForChild("Backpack", 30))
	watch(player.Character)
	-- Roblox gives every new character a fresh Backpack, so the old watch goes stale on respawn.
	player.CharacterAdded:Connect(function(character)
		watch(character)
		watch(player:WaitForChild("Backpack", 30))
		rebuild()
	end)

	ContextActionService:BindActionAtPriority(NUMBER_ACTION, function(_, state: Enum.UserInputState, input: InputObject)
		local index = table.find(NUMBER_KEYS, input.KeyCode)
		if state == Enum.UserInputState.End then
			releaseKey(input.KeyCode)
		end
		if state ~= Enum.UserInputState.Begin or not index or not entries[index] or hidden then
			return Enum.ContextActionResult.Pass
		end
		lastUseKey = input.KeyCode
		self:Use(index)
		return Enum.ContextActionResult.Sink
	end, false, INPUT_PRIORITY, table.unpack(NUMBER_KEYS))

	ContextActionService:BindActionAtPriority(CYCLE_ACTION, function(_, state: Enum.UserInputState, input: InputObject)
		if state ~= Enum.UserInputState.Begin or #entries == 0 or hidden then
			return Enum.ContextActionResult.Pass
		end
		self:Cycle(if input.KeyCode == CYCLE_PREVIOUS then -1 else 1)
		return Enum.ContextActionResult.Sink
	end, false, INPUT_PRIORITY, CYCLE_PREVIOUS, CYCLE_NEXT)

	ContextActionService:BindActionAtPriority(GAMEPAD_USE_ACTION, function(_, state: Enum.UserInputState)
		if state == Enum.UserInputState.End then
			releaseKey(GAMEPAD_USE)
		end
		local index = selectedIndexNow() or 1
		local entry = entries[index]
		if state ~= Enum.UserInputState.Begin or not entry or entry.tool or hidden then
			return Enum.ContextActionResult.Pass
		end
		lastUseKey = GAMEPAD_USE
		self:Use(index)
		return Enum.ContextActionResult.Sink
	end, false, INPUT_PRIORITY, GAMEPAD_USE)

	ContextActionService:BindActionAtPriority(GAMEPAD_DROP_ACTION, function(_, state: Enum.UserInputState)
		local index = selectedIndexNow()
		local entry = index and entries[index]
		if state ~= Enum.UserInputState.Begin or not index or not entry or not entry.itemId or hidden then
			return Enum.ContextActionResult.Pass
		end
		self:Drop(index)
		return Enum.ContextActionResult.Sink
	end, false, INPUT_PRIORITY, GAMEPAD_DROP)

	rebuild()
end

return HotbarController
