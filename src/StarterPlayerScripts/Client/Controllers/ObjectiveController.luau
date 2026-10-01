--!strict
local CollectionService = game:GetService("CollectionService")
local ContextActionService = game:GetService("ContextActionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Janitor = require(ReplicatedStorage.Packages.Janitor)
local PullRetry = require(ReplicatedStorage.Shared.Util.PullRetry)
local RoundConfig = require(ReplicatedStorage.Shared.Config.RoundConfig)
local RoundView = require(ReplicatedStorage.Shared.Util.RoundView)
local WorldLabel = require(ReplicatedStorage.Shared.Util.WorldLabel)

local ObjectiveSnapshot = Packet("ObjectiveSnapshot")
local RequestObjectives = Packet("RequestObjectives")
local EscapeState = Packet("EscapeState")
local DropSecret = Packet("DropSecret")
local RoundState = Packet("RoundState")
local RequestRoundState = Packet("RequestRoundState")

local EXIT_TAG = "JoeEscape"
local ROW_HEIGHT = 26
local NEEDS_HEIGHT = 18
local DROP_ACTION = "DropSecret"
local DROP_KEYS = { Enum.KeyCode.G, Enum.KeyCode.DPadDown }
local DONE_COLOR = WorldLabel.Good
local AVAILABLE_COLOR = WorldLabel.Face
local LOCKED_COLOR = Color3.fromRGB(140, 140, 150)
local FILL_TWEEN = TweenInfo.new(0.2, Enum.EasingStyle.Linear)

local ObjectiveController = {}

local player = Players.LocalPlayer
local gui: ScreenGui? = nil
local list: Frame? = nil
local escapeBar: Frame? = nil
local escapeFill: Frame? = nil
local exitHighlights = Janitor.new()
local answered = false
local roundAnswered = false
local inMatch = false
local lastSnapshot: { [string]: any }? = nil
local carryingSecret = false

local function makeGui(): ScreenGui
	local screen = Instance.new("ScreenGui")
	screen.Name = "Objectives"
	screen.ResetOnSpawn = false
	screen.IgnoreGuiInset = false
	screen.Enabled = false

	local panel = Instance.new("Frame")
	panel.Name = "List"
	panel.AnchorPoint = Vector2.new(1, 0)
	panel.Position = UDim2.new(1, -16, 0, 60)
	panel.Size = UDim2.fromOffset(300, 0)
	panel.AutomaticSize = Enum.AutomaticSize.Y
	panel.BackgroundColor3 = WorldLabel.Ink
	panel.BackgroundTransparency = 0.35
	panel.Parent = screen
	Instance.new("UICorner").Parent = panel
	local padding = Instance.new("UIPadding")
	padding.PaddingTop = UDim.new(0, 8)
	padding.PaddingBottom = UDim.new(0, 8)
	padding.PaddingLeft = UDim.new(0, 10)
	padding.PaddingRight = UDim.new(0, 10)
	padding.Parent = panel
	local layout = Instance.new("UIListLayout")
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Padding = UDim.new(0, 2)
	layout.Parent = panel
	list = panel

	local bar = Instance.new("Frame")
	bar.Name = "Escape"
	bar.AnchorPoint = Vector2.new(0.5, 1)
	bar.Position = UDim2.new(0.5, 0, 1, -120)
	bar.Size = UDim2.fromOffset(320, 18)
	bar.BackgroundColor3 = WorldLabel.Ink
	bar.BackgroundTransparency = 0.3
	bar.Visible = false
	bar.Parent = screen
	Instance.new("UICorner").Parent = bar
	local fill = Instance.new("Frame")
	fill.Name = "Fill"
	fill.Size = UDim2.fromScale(0, 1)
	fill.BackgroundColor3 = WorldLabel.Good
	fill.Parent = bar
	Instance.new("UICorner").Parent = fill
	local caption = Instance.new("Frame")
	caption.BackgroundTransparency = 1
	caption.Position = UDim2.fromOffset(0, -26)
	caption.Size = UDim2.new(1, 0, 0, 22)
	caption.Parent = bar
	WorldLabel.Text(caption, { text = "Escaping..." })
	escapeBar = bar
	escapeFill = fill

	screen.Parent = player:WaitForChild("PlayerGui")
	return screen
end

local function addRow(text: string, color: Color3, order: number, height: number?)
	local panel = list
	if not panel then
		return
	end
	local row = Instance.new("Frame")
	row.Name = "Row"
	row.BackgroundTransparency = 1
	row.Size = UDim2.new(1, 0, 0, height or ROW_HEIGHT)
	row.LayoutOrder = order
	row.Parent = panel
	local label = WorldLabel.Text(row, { text = text, color = color })
	label.TextXAlignment = Enum.TextXAlignment.Left
	for _, child in label:GetDescendants() do
		if child:IsA("TextLabel") then
			child.TextXAlignment = Enum.TextXAlignment.Left
		end
	end
end

-- Only the stage's exits light up; an exit with no Exit name is live in every stage.
local function isLive(exit: Instance, stage: RoundConfig.Stage?): boolean
	local name = exit:GetAttribute("Exit")
	return type(name) ~= "string" or (stage ~= nil and table.find(stage.exits, name) ~= nil)
end

local function setExitHighlights(open: boolean, stage: RoundConfig.Stage?)
	exitHighlights:Cleanup()
	if not open then
		return
	end
	for _, exit in CollectionService:GetTagged(EXIT_TAG) do
		if exit:IsA("BasePart") and exit:IsDescendantOf(workspace) and isLive(exit, stage) then
			local highlight = Instance.new("Highlight")
			highlight.FillColor = WorldLabel.Good
			highlight.OutlineColor = WorldLabel.Good
			highlight.FillTransparency = 0.6
			highlight.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
			highlight.Adornee = exit
			highlight.Parent = exit
			exitHighlights:Add(highlight, "Destroy")
		end
	end
end

local function dropHint(): string
	local input = UserInputService:GetLastInputType()
	if input == Enum.UserInputType.Touch then
		return "tap Drop to drop it"
	elseif string.find(input.Name, "Gamepad") then
		return "[D-pad down] to drop it"
	end
	return "[G] to drop it"
end

local function onDropAction(_: string, state: Enum.UserInputState): Enum.ContextActionResult
	if state == Enum.UserInputState.Begin then
		DropSecret:Fire({})
	end
	return Enum.ContextActionResult.Sink
end

local function setCarrying(carrying: boolean)
	if carrying == carryingSecret then
		return
	end
	carryingSecret = carrying
	if carrying then
		ContextActionService:BindAction(DROP_ACTION, onDropAction, true, table.unpack(DROP_KEYS))
		ContextActionService:SetTitle(DROP_ACTION, "Drop")
	else
		ContextActionService:UnbindAction(DROP_ACTION)
	end
end

local function render(data: { [string]: any })
	local screen = gui
	local panel = list
	if not screen or not panel then
		return
	end
	for _, child in panel:GetChildren() do
		if child.Name == "Row" then
			child:Destroy()
		end
	end

	local objectives = data.objectives
	local active = inMatch and data.active == true and type(objectives) == "table"
	screen.Enabled = active
	if not active then
		setCarrying(false)
		setExitHighlights(false)
		return
	end

	local stage = RoundConfig.Stages[if type(data.stage) == "number" then data.stage else 1]
	if stage then
		addRow(`Stage {stage.id}: {stage.name}`, WorldLabel.Accent, 0)
	end

	for index, row in objectives do
		if type(row) ~= "table" or type(row.name) ~= "string" then
			continue
		end
		local order = index * 2
		if row.state == "Done" then
			addRow("✓ " .. row.name, DONE_COLOR, order)
			continue
		end
		addRow(row.name, if row.state == "Available" then AVAILABLE_COLOR else LOCKED_COLOR, order)
		if type(row.needs) == "string" then
			addRow(`   needs: {row.needs}`, LOCKED_COLOR, order + 1, NEEDS_HEIGHT)
		end
	end

	local secret = if type(data.secret) == "table" then data.secret else {}
	setCarrying(secret.carrierUserId == player.UserId)
	if carryingSecret then
		addRow(`You carry Joe's secret! {dropHint()}`, WorldLabel.Good, 1000)
	elseif type(secret.carrierUserId) == "number" then
		local carrier = Players:GetPlayerByUserId(secret.carrierUserId)
		addRow(`{if carrier then carrier.DisplayName else "A teammate"} carries Joe's secret`, WorldLabel.Accent, 1000)
	elseif secret.taken == true and secret.delivered ~= true then
		addRow("Joe's secret was dropped! Pick it up", WorldLabel.Accent, 1000)
	end

	local exitsOpen = data.exitsOpen == true
	if exitsOpen then
		addRow("The exit is open! Get out", WorldLabel.Good, 1001)
	end
	setExitHighlights(exitsOpen, stage)
end

local function showEscape(data: { [string]: any })
	local bar = escapeBar
	local fill = escapeFill
	if not bar or not fill then
		return
	end
	local fraction = if type(data.progress) == "number" then math.clamp(data.progress, 0, 1) else 0
	bar.Visible = fraction > 0
	TweenService:Create(fill, FILL_TWEEN, { Size = UDim2.fromScale(fraction, 1) }):Play()
end

function ObjectiveController:Init() end

function ObjectiveController:Start()
	gui = makeGui()

	ObjectiveSnapshot.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" then
			return
		end
		answered = true
		lastSnapshot = data
		render(data)
	end)

	RoundState.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" then
			return
		end
		roundAnswered = true
		local nowInMatch = RoundView.InMatch(data, player.UserId)
		if nowInMatch == inMatch then
			return
		end
		inMatch = nowInMatch
		local snapshot = lastSnapshot
		if snapshot then
			render(snapshot)
		end
	end)

	UserInputService.LastInputTypeChanged:Connect(function()
		local snapshot = lastSnapshot
		if carryingSecret and snapshot then
			render(snapshot)
		end
	end)

	EscapeState.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" then
			return
		end
		showEscape(data)
	end)

	PullRetry.Run(RequestObjectives, function()
		return answered
	end, "RequestObjectives")
	PullRetry.Run(RequestRoundState, function()
		return roundAnswered
	end, "RequestRoundState")
end

return ObjectiveController
