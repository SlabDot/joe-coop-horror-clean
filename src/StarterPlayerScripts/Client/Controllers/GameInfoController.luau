--!strict
local ContextActionService = game:GetService("ContextActionService")
local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
local GameInfoConfig = require(ReplicatedStorage.Shared.Config.GameInfoConfig)
local InputMode = require(ReplicatedStorage.Shared.Util.InputMode)
local UIKit = require(ReplicatedStorage.Shared.Util.UIKit)
local WorldLabel = require(ReplicatedStorage.Shared.Util.WorldLabel)
local UIAnim = require(script.Parent:WaitForChild("UIAnim"))

local PANEL_NAME = "GameInfo"
local CLOSE_ACTION = "GameInfoClose"
-- Above the hotbar and hiding bindings, so B closes the menu instead of leaving a hiding spot behind it.
local CLOSE_PRIORITY = Enum.ContextActionPriority.High.Value + 50
local DISPLAY_ORDER = 50
local PANEL_SIZE = UDim2.fromScale(0.62, 0.8)
local MAX_SIZE = Vector2.new(760, 560)
local MIN_SIZE = Vector2.new(320, 240)
local HEADER_HEIGHT = 44
local TAB_HEIGHT = 34
local PADDING = 12
local BODY_SIZE = 16
local HEADING_SIZE = 20
local KEY_SIZE = 28
local BODY_FONT = Enum.Font.GothamMedium
local PANEL_COLOR = WorldLabel.Ink
local EDGE_COLOR = Color3.fromRGB(58, 62, 78)
local TAB_COLOR = Color3.fromRGB(30, 34, 46)
local TAB_ACTIVE_COLOR = Color3.fromRGB(54, 50, 42)
local BODY_COLOR = Color3.fromRGB(215, 215, 222)
local MUTED_COLOR = Color3.fromRGB(150, 150, 162)
local HEADING_COLOR = WorldLabel.Accent

local GameInfoController = {}

local player = Players.LocalPlayer
local screen: ScreenGui? = nil
local frame: Frame? = nil
local scroller: ScrollingFrame? = nil
local exitButton: TextButton? = nil
local tabButtons: { [string]: TextButton } = {}
local activeTab = GameInfoConfig.Tabs[1].id
local renderedMode: InputMode.Mode? = nil
local wasOpen = false

local function corner(parent: Instance, radius: number)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, radius)
	c.Parent = parent
end

local function stroke(parent: Instance)
	local s = Instance.new("UIStroke")
	s.Color = EDGE_COLOR
	s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	s.Parent = parent
end

local function textLabel(parent: Instance, text: string, order: number, size: number, color: Color3, font: Enum.Font)
	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.Size = UDim2.fromScale(1, 0)
	label.AutomaticSize = Enum.AutomaticSize.Y
	label.TextWrapped = true
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.TextSize = size
	label.TextColor3 = color
	label.Font = font
	label.LayoutOrder = order
	UIKit.SetText(label, text)
	label.Parent = parent
	return label
end

local function heading(parent: Instance, text: string, order: number)
	local label = textLabel(parent, text, order, HEADING_SIZE, HEADING_COLOR, WorldLabel.Font)
	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, 6)
	pad.Parent = label
end

local function bodyLine(parent: Instance, text: string, order: number)
	local numbered = string.match(text, "^%d") ~= nil
	textLabel(parent, if numbered then text else "• " .. text, order, BODY_SIZE, BODY_COLOR, BODY_FONT)
end

local function keyChip(parent: Instance, text: string, order: number)
	local chip = Instance.new("TextLabel")
	chip.AutomaticSize = Enum.AutomaticSize.X
	chip.Size = UDim2.fromOffset(KEY_SIZE, KEY_SIZE)
	chip.BackgroundColor3 = TAB_COLOR
	chip.TextColor3 = WorldLabel.Face
	chip.TextSize = BODY_SIZE
	chip.Font = WorldLabel.Font
	chip.LayoutOrder = order
	UIKit.SetText(chip, text)
	corner(chip, 6)
	stroke(chip)
	local pad = Instance.new("UIPadding")
	pad.PaddingLeft = UDim.new(0, 8)
	pad.PaddingRight = UDim.new(0, 8)
	pad.Parent = chip
	chip.Parent = parent
end

local function gamepadIcon(parent: Instance, keyCode: Enum.KeyCode, order: number)
	local ok, image = pcall(function()
		return UserInputService:GetImageForKeyCode(keyCode)
	end)
	if not ok or type(image) ~= "string" or image == "" then
		keyChip(parent, keyCode.Name, order)
		return
	end
	local icon = Instance.new("ImageLabel")
	icon.BackgroundTransparency = 1
	icon.Size = UDim2.fromOffset(KEY_SIZE, KEY_SIZE)
	icon.ScaleType = Enum.ScaleType.Fit
	icon.Image = image
	icon.LayoutOrder = order
	icon.Parent = parent
end

local function controlRow(parent: Instance, control: GameInfoConfig.Control, mode: InputMode.Mode, order: number)
	local row = Instance.new("Frame")
	row.BackgroundTransparency = 1
	row.Size = UDim2.new(1, 0, 0, KEY_SIZE)
	row.AutomaticSize = Enum.AutomaticSize.Y
	row.LayoutOrder = order

	local action = textLabel(row, control.action, 0, BODY_SIZE, BODY_COLOR, BODY_FONT)
	action.Size = UDim2.new(0.45, -8, 0, KEY_SIZE)
	action.TextYAlignment = Enum.TextYAlignment.Center

	local keys = Instance.new("Frame")
	keys.BackgroundTransparency = 1
	keys.Position = UDim2.fromScale(0.45, 0)
	keys.Size = UDim2.new(0.55, 0, 0, KEY_SIZE)
	keys.AutomaticSize = Enum.AutomaticSize.Y
	keys.Parent = row
	local layout = Instance.new("UIListLayout")
	layout.FillDirection = Enum.FillDirection.Horizontal
	layout.Wraps = true
	layout.Padding = UDim.new(0, 6)
	layout.VerticalAlignment = Enum.VerticalAlignment.Center
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = keys

	if mode == "Touch" then
		local touch = textLabel(keys, control.touch, 1, BODY_SIZE, MUTED_COLOR, BODY_FONT)
		touch.Size = UDim2.new(1, 0, 0, KEY_SIZE)
	elseif mode == "Gamepad" then
		for index, keyCode in control.gamepad do
			gamepadIcon(keys, keyCode, index)
		end
		if #control.gamepad == 0 then
			local text = textLabel(keys, control.gamepadText or "-", 1, BODY_SIZE, MUTED_COLOR, BODY_FONT)
			text.Size = UDim2.new(1, 0, 0, KEY_SIZE)
		end
	else
		for index, key in control.keyboard do
			keyChip(keys, key, index)
		end
	end

	row.Parent = parent
end

local function clearList(list: ScrollingFrame)
	for _, child in list:GetChildren() do
		if child:IsA("GuiObject") then
			child:Destroy()
		end
	end
end

local function renderSections(list: ScrollingFrame, sections: { GameInfoConfig.Section })
	local order = 0
	for _, section in sections do
		order += 1
		heading(list, section.heading, order)
		for _, line in section.lines do
			order += 1
			bodyLine(list, line, order)
		end
	end
end

local function renderControls(list: ScrollingFrame)
	local mode = InputMode.Current()
	local notes = GameInfoConfig.ControlsNote :: { [string]: string }
	textLabel(list, notes[mode] or mode, 1, BODY_SIZE, MUTED_COLOR, BODY_FONT)
	for index, control in GameInfoConfig.Controls do
		controlRow(list, control, mode, index + 1)
	end
end

local function renderUpdates(list: ScrollingFrame)
	local order = 0
	for _, update in GameInfoConfig.Updates do
		order += 1
		heading(list, `{update.date}  ·  {update.title}`, order)
		for _, line in update.lines do
			order += 1
			bodyLine(list, line, order)
		end
	end
end

local function linkSelection()
	local list = scroller
	local active = tabButtons[activeTab]
	if not list or not active then
		return
	end
	list.NextSelectionUp = active
	if exitButton then
		exitButton.NextSelectionDown = active
	end
end

local function render()
	local list = scroller
	if not list then
		return
	end
	clearList(list)
	renderedMode = InputMode.Current()
	if activeTab == "Controls" then
		renderControls(list)
	elseif activeTab == "Updates" then
		renderUpdates(list)
	else
		renderSections(list, GameInfoConfig.HowToPlay)
	end
	list.CanvasPosition = Vector2.zero

	for id, button in tabButtons do
		local isActive = id == activeTab
		button.BackgroundColor3 = if isActive then TAB_ACTIVE_COLOR else TAB_COLOR
		button.TextColor3 = if isActive then HEADING_COLOR else MUTED_COLOR
	end
	linkSelection()
end

local function selectTab(id: string)
	if id == activeTab then
		return
	end
	activeTab = id
	render()
	if scroller then
		UIAnim.Stagger(scroller, { delay = 0 })
	end
end

local function isOpen(): boolean
	return frame ~= nil and UIAnim.IsOpen(frame)
end

local function selectForGamepad()
	if InputMode.Current() ~= "Gamepad" or not isOpen() then
		return
	end
	local selected = GuiService.SelectedObject
	if selected and screen and selected:IsDescendantOf(screen) then
		return
	end
	GuiService.SelectedObject = tabButtons[activeTab]
end

local function closeFromInput(_: string, state: Enum.UserInputState): Enum.ContextActionResult
	if state ~= Enum.UserInputState.Begin then
		return Enum.ContextActionResult.Sink
	end
	local hud = Loader.HUDController
	if hud and typeof(hud.ClosePanel) == "function" then
		local ok, err = pcall(hud.ClosePanel, hud, PANEL_NAME)
		if not ok then
			warn("[GameInfoController] close failed: " .. tostring(err))
		end
	end
	return Enum.ContextActionResult.Sink
end

local function onOpenChanged()
	local open = isOpen()
	if open == wasOpen then
		return
	end
	wasOpen = open
	if open then
		if activeTab == "Controls" and renderedMode ~= InputMode.Current() then
			render()
		end
		ContextActionService:BindActionAtPriority(
			CLOSE_ACTION,
			closeFromInput,
			false,
			CLOSE_PRIORITY,
			Enum.KeyCode.ButtonB,
			Enum.KeyCode.Escape
		)
		selectForGamepad()
		return
	end
	ContextActionService:UnbindAction(CLOSE_ACTION)
	local selected = GuiService.SelectedObject
	if selected and screen and selected:IsDescendantOf(screen) then
		GuiService.SelectedObject = nil
	end
end

local function makeTab(parent: Instance, tab: { id: string, name: string }, order: number): TextButton
	local button = Instance.new("TextButton")
	button.Name = tab.id
	button.AutoButtonColor = true
	button.Size = UDim2.new(1 / #GameInfoConfig.Tabs, -6, 1, 0)
	button.BackgroundColor3 = TAB_COLOR
	button.TextColor3 = MUTED_COLOR
	button.TextSize = BODY_SIZE
	button.Font = WorldLabel.Font
	button.Text = tab.name
	button.LayoutOrder = order
	corner(button, 8)
	stroke(button)
	button.Activated:Connect(function()
		selectTab(tab.id)
	end)
	button.Parent = parent
	return button
end

local function build(playerGui: Instance)
	local gui = Instance.new("ScreenGui")
	gui.Name = PANEL_NAME
	gui.ResetOnSpawn = false
	gui.DisplayOrder = DISPLAY_ORDER
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling

	local window = Instance.new("Frame")
	window.Name = "Frame"
	window.AnchorPoint = Vector2.new(0.5, 0.5)
	window.Position = UDim2.fromScale(0.5, 0.5)
	window.Size = PANEL_SIZE
	window.BackgroundColor3 = PANEL_COLOR
	window.BackgroundTransparency = 0.05
	window.Visible = false
	window.SelectionGroup = true
	window.SelectionBehaviorUp = Enum.SelectionBehavior.Stop
	window.SelectionBehaviorDown = Enum.SelectionBehavior.Stop
	window.SelectionBehaviorLeft = Enum.SelectionBehavior.Stop
	window.SelectionBehaviorRight = Enum.SelectionBehavior.Stop
	window.Parent = gui
	corner(window, 12)
	stroke(window)
	local limits = Instance.new("UISizeConstraint")
	limits.MaxSize = MAX_SIZE
	limits.MinSize = MIN_SIZE
	limits.Parent = window

	local header = Instance.new("Frame")
	header.Name = "Header"
	header.BackgroundTransparency = 1
	header.Size = UDim2.new(1, 0, 0, HEADER_HEIGHT)
	header.Parent = window

	local title = textLabel(header, GameInfoConfig.Title, 0, HEADING_SIZE + 4, WorldLabel.Face, WorldLabel.Font)
	title.AutomaticSize = Enum.AutomaticSize.None
	title.Position = UDim2.fromOffset(PADDING + 4, 0)
	title.Size = UDim2.new(1, -(HEADER_HEIGHT + PADDING * 2), 1, 0)

	local exit = Instance.new("TextButton")
	exit.Name = "ButtonExit"
	exit.AnchorPoint = Vector2.new(1, 0.5)
	exit.Position = UDim2.new(1, -PADDING / 2, 0.5, 0)
	exit.Size = UDim2.fromOffset(HEADER_HEIGHT - 8, HEADER_HEIGHT - 8)
	exit.BackgroundColor3 = TAB_COLOR
	exit.TextColor3 = WorldLabel.Face
	exit.TextSize = HEADING_SIZE
	exit.Font = WorldLabel.Font
	exit.Text = "X"
	corner(exit, 8)
	stroke(exit)
	exit.Parent = header
	exitButton = exit

	local tabs = Instance.new("Frame")
	tabs.Name = "Tabs"
	tabs.BackgroundTransparency = 1
	tabs.Position = UDim2.fromOffset(PADDING, HEADER_HEIGHT)
	tabs.Size = UDim2.new(1, -PADDING * 2, 0, TAB_HEIGHT)
	tabs.Parent = window
	local tabLayout = Instance.new("UIListLayout")
	tabLayout.FillDirection = Enum.FillDirection.Horizontal
	tabLayout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	tabLayout.Padding = UDim.new(0, 6)
	tabLayout.SortOrder = Enum.SortOrder.LayoutOrder
	tabLayout.Parent = tabs

	local content = Instance.new("Frame")
	content.Name = "Content"
	content.BackgroundTransparency = 1
	content.ClipsDescendants = true
	content.Position = UDim2.fromOffset(PADDING, HEADER_HEIGHT + TAB_HEIGHT + PADDING)
	content.Size = UDim2.new(1, -PADDING * 2, 1, -(HEADER_HEIGHT + TAB_HEIGHT + PADDING * 2))
	content.Parent = window

	local list = Instance.new("ScrollingFrame")
	list.Name = "ScrollingFrame"
	list.BackgroundTransparency = 1
	list.BorderSizePixel = 0
	list.Size = UDim2.fromScale(1, 1)
	list.CanvasSize = UDim2.new()
	list.AutomaticCanvasSize = Enum.AutomaticSize.Y
	list.ScrollingDirection = Enum.ScrollingDirection.Y
	list.ScrollBarThickness = 6
	list.ScrollBarImageColor3 = EDGE_COLOR
	list.ClipsDescendants = true
	-- Selectable so a controller can land on the text and scroll it; nothing inside is a button.
	list.Selectable = true
	list.Parent = content
	local listLayout = Instance.new("UIListLayout")
	listLayout.Padding = UDim.new(0, 6)
	listLayout.SortOrder = Enum.SortOrder.LayoutOrder
	listLayout.Parent = list
	local listPad = Instance.new("UIPadding")
	listPad.PaddingRight = UDim.new(0, 12)
	listPad.PaddingBottom = UDim.new(0, 8)
	listPad.Parent = list

	local ordered: { TextButton } = {}
	for index, tab in GameInfoConfig.Tabs do
		local button = makeTab(tabs, tab, index)
		tabButtons[tab.id] = button
		table.insert(ordered, button)
	end
	for index, button in ordered do
		button.NextSelectionLeft = ordered[index - 1]
		button.NextSelectionRight = ordered[index + 1]
		button.NextSelectionUp = exit
		button.NextSelectionDown = list
	end

	screen = gui
	frame = window
	scroller = list
	render()

	window:GetPropertyChangedSignal("Visible"):Connect(onOpenChanged)
	window:GetAttributeChangedSignal("UIAnimClosing"):Connect(onOpenChanged)
	gui.Parent = playerGui
end

function GameInfoController:Init() end

function GameInfoController:Start()
	local playerGui = player:WaitForChild("PlayerGui", 30)
	if not playerGui then
		warn("[GameInfoController] PlayerGui not found; panel not built")
		return
	end
	build(playerGui)

	InputMode.Changed(function()
		if not isOpen() then
			return
		end
		if activeTab == "Controls" then
			render()
		end
		selectForGamepad()
	end)
end

return GameInfoController
