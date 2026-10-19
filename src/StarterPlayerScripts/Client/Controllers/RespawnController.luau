--!strict
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Format = require(ReplicatedStorage.Shared.Util.Format)
local HudKit = require(ReplicatedStorage.Shared.Util.HudKit)
local ImagesConfig = require(ReplicatedStorage.Shared.Config.ImagesConfig)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local ResultsConfig = require(ReplicatedStorage.Shared.Config.ResultsConfig)
local RoundConfig = require(ReplicatedStorage.Shared.Config.RoundConfig)
local RoundView = require(ReplicatedStorage.Shared.Util.RoundView)
local TimerKit = require(ReplicatedStorage.Shared.Util.TimerKit)
local UIKit = require(ReplicatedStorage.Shared.Util.UIKit)
local UIAnim = require(script.Parent:WaitForChild("UIAnim"))
local WorldLabel = require(ReplicatedStorage.Shared.Util.WorldLabel)

local RoundResult = Packet("RoundResult")
local RoundState = Packet("RoundState")
local QueueState = Packet("QueueState")
local RequestQueue = Packet("RequestQueue")
local JoinQueue = Packet("JoinQueue")

-- Slower in than out: the screen arrives as a statement and leaves as a hand-off.
local BACKDROP_IN = TweenInfo.new(0.35, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
local BACKDROP_OUT = TweenInfo.new(0.2, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
local COUNTDOWN_PULSE_FROM = 5
-- The authored card has free space above the title and below the timer, in card scale.
local STAGE_LINE_Y = 0.05
local UNLOCK_LINE_Y = 0.93
local EXTRA_LINE_HEIGHT = 0.08
-- The card has no free space for the payout, so it sits in a column beside the card, in card scale.
local BREAKDOWN_GAP = 0.03
local BREAKDOWN_WIDTH = 0.55
local BREAKDOWN_PADDING = 0.06
local MAX_PAYOUT_LINES = 12
local MAX_LABEL_LENGTH = 32
local MAX_AMOUNT = 1e9
-- Payout lines plus the total and XP rows.
local ROW_HEIGHT = 1 / (MAX_PAYOUT_LINES + 2)

type PayoutLine = { label: string, amount: number }
type Payout = { lines: { PayoutLine }, currency: number, xp: number }

local RespawnController = {}

local log = Log.new("RespawnController")
local panel: Frame? = nil
local holder: Frame? = nil
local titleLabel: TextLabel? = nil
local quoteLabel: TextLabel? = nil
local timerLabel: TextLabel? = nil
local playAgain: Frame? = nil
local revive: Frame? = nil
local buttonRow: Frame? = nil
local backdropAlpha = 0

local endingTimer: TimerKit.Timer? = nil
local lastTick = -1
local wantsQueue = false
local queueSize = 0
local queued = false
local hiddenHud: { GuiObject } = {}

local stageLine: TextLabel? = nil
local unlockLine: TextLabel? = nil
local breakdown: Frame? = nil
local rowStyle: TextLabel? = nil
local playedStage: number? = nil
local trackedMatch: any = nil
local highestEscaped: number? = nil
local highestAtStart: number? = nil
local unlockedStages: { [number]: boolean } = {}

local function labelOf(parent: Instance?, name: string): TextLabel?
	local found = parent and parent:FindFirstChild(name)
	return if found and found:IsA("TextLabel") then found else nil
end

local function frameOf(parent: Instance?, name: string): Frame?
	local found = parent and parent:FindFirstChild(name)
	return if found and found:IsA("Frame") then found else nil
end

local function resultKey(outcome: string?, status: string?): string
	if status == "Escaped" then
		return "Escaped"
	end
	if outcome == "Escaped" then
		return "TeamEscaped"
	end
	if outcome == "TimeUp" then
		return "TimeUp"
	end
	return "Caught"
end

local function extraLine(template: TextLabel, name: string, y: number): TextLabel
	local line = template:Clone()
	line.Name = name
	line.Position = UDim2.fromScale(template.Position.X.Scale, y)
	line.Size = UDim2.fromScale(template.Size.X.Scale, EXTRA_LINE_HEIGHT)
	line.Text = ""
	line.Parent = template.Parent
	return line
end

local function amountOf(value: any): number?
	if type(value) ~= "number" or value ~= value or math.abs(value) > MAX_AMOUNT then
		return nil
	end
	return math.floor(value)
end

local function payoutOf(data: { [any]: any }): Payout?
	local currency, xp = amountOf(data.currency), amountOf(data.xp)
	if not currency or not xp then
		return nil
	end
	local lines: { PayoutLine } = {}
	if type(data.lines) == "table" then
		for _, line in ipairs(data.lines) do
			if #lines >= MAX_PAYOUT_LINES then
				break
			end
			local amount = if type(line) == "table" then amountOf(line.amount) else nil
			if amount and type(line.label) == "string" then
				table.insert(lines, { label = string.sub(line.label, 1, MAX_LABEL_LENGTH), amount = amount })
			end
		end
	end
	return { lines = lines, currency = currency, xp = xp }
end

local function signed(amount: number): string
	return (if amount < 0 then "-" else "+") .. Format.Comma(math.abs(amount))
end

local function styledLabel(template: TextLabel, parent: Instance, text: string, xAlign: Enum.TextXAlignment): TextLabel
	local label = template:Clone()
	label.AnchorPoint = Vector2.new(if xAlign == Enum.TextXAlignment.Right then 1 else 0, 0.5)
	label.TextXAlignment = xAlign
	label.TextScaled = true
	label.Text = text
	label.Parent = parent
	return label
end

local function addRow(order: number, label: string, amount: string, icon: string?, color: Color3?)
	local frame, style = breakdown, rowStyle
	if not frame or not style then
		return
	end
	local row = Instance.new("Frame")
	row.Name = "Row"
	row.BackgroundTransparency = 1
	row.LayoutOrder = order
	row.Size = UDim2.fromScale(1, ROW_HEIGHT)

	local name = styledLabel(style, row, label, Enum.TextXAlignment.Left)
	name.Position = UDim2.fromScale(0, 0.5)
	name.Size = UDim2.fromScale(0.62, 1)

	local value = styledLabel(style, row, amount, Enum.TextXAlignment.Right)
	value.Position = UDim2.fromScale(if icon then 0.86 else 1, 0.5)
	value.Size = UDim2.fromScale(0.34, 1)

	if icon then
		local image = Instance.new("ImageLabel")
		image.BackgroundTransparency = 1
		image.AnchorPoint = Vector2.new(1, 0.5)
		image.Position = UDim2.fromScale(1, 0.5)
		image.Size = UDim2.fromScale(0.12, 0.8)
		image.Image = icon
		image.ScaleType = Enum.ScaleType.Fit
		image.Parent = row
	end
	if color then
		name.TextColor3 = color
		value.TextColor3 = color
	end
	row.Parent = frame
end

local function paintPayout(payout: Payout?)
	local frame = breakdown
	if not frame then
		return
	end
	HudKit.ClearNamed(frame, "Row")
	frame.Visible = payout ~= nil
	if not payout then
		return
	end
	local icon = ImagesConfig.Icon("Currency")
	for index, line in payout.lines do
		addRow(index, line.label, signed(line.amount), icon)
	end
	addRow(MAX_PAYOUT_LINES + 1, "Total", signed(payout.currency), icon, WorldLabel.Accent)
	addRow(MAX_PAYOUT_LINES + 2, "XP", signed(payout.xp) .. " XP", nil, WorldLabel.Good)
end

local function buildBreakdown(card: Frame, style: TextLabel): Frame
	local frame = Instance.new("Frame")
	frame.Name = "Breakdown"
	frame.AnchorPoint = Vector2.new(0, 0.5)
	frame.Position = UDim2.fromScale(1 + BREAKDOWN_GAP, 0.5)
	frame.Size = UDim2.fromScale(BREAKDOWN_WIDTH, 1)
	frame.BackgroundColor3 = card.BackgroundColor3
	frame.BackgroundTransparency = card.BackgroundTransparency
	frame.BorderSizePixel = 0
	frame.Visible = false
	for _, child in card:GetChildren() do
		if child:IsA("UICorner") or child:IsA("UIStroke") or child:IsA("UIGradient") then
			child:Clone().Parent = frame
		end
	end

	local padding = Instance.new("UIPadding")
	padding.PaddingTop = UDim.new(BREAKDOWN_PADDING, 0)
	padding.PaddingBottom = UDim.new(BREAKDOWN_PADDING, 0)
	padding.PaddingLeft = UDim.new(BREAKDOWN_PADDING, 0)
	padding.PaddingRight = UDim.new(BREAKDOWN_PADDING, 0)
	padding.Parent = frame

	local layout = Instance.new("UIListLayout")
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.VerticalAlignment = Enum.VerticalAlignment.Center
	layout.Parent = frame

	local template = style:Clone()
	template.Name = "Text"
	template.Text = ""
	rowStyle = template
	frame.Parent = card
	return frame
end

local function unlockText(): string
	local now, before = highestEscaped, highestAtStart
	if not now or not before or now <= before then
		return ""
	end
	local nextStage = RoundConfig.Stages[now + 1]
	if not nextStage then
		return "Every stage escaped!"
	end
	return string.format("Stage %d unlocked: %s!", nextStage.id, nextStage.name)
end

local function paintStage()
	if stageLine then
		local stage = playedStage and RoundConfig.Stages[playedStage]
		UIKit.SetText(stageLine, if stage then string.format("STAGE %d · %s", stage.id, string.upper(stage.name)) else "")
	end
	if unlockLine then
		UIKit.SetText(unlockLine, unlockText())
	end
end

local function replayRequest(): { stage: number? }
	local stage = playedStage
	return if stage and unlockedStages[stage] then { stage = stage } else {}
end

local function paintPlayAgain()
	if not playAgain then
		return
	end
	local text = if queued then ResultsConfig.PlayAgain.Queued else ResultsConfig.PlayAgain.Label
	HudKit.LabelAt(playAgain, 1, string.format(text, queueSize))
end

local function paintTimer()
	local label = timerLabel
	if not label then
		return
	end
	local timer = endingTimer
	local left = if timer then math.ceil(TimerKit.Remaining(timer)) else 0
	if left <= 0 then
		UIKit.SetText(label, ResultsConfig.Timer.Done)
		return
	end
	UIKit.SetText(label, string.format(ResultsConfig.Timer.Text, left))

	if left ~= lastTick then
		lastTick = left
		if left <= COUNTDOWN_PULSE_FROM then
			UIAnim.Pulse(label, 1.14)
		end
	end
end

-- Chrome (hunger, leave, spectate) already stands down while any panel is up, and the menus are
-- closed by the panel lock, so only the always-on HUD like the side buttons and hotbar is hidden here.
local function hideHud()
	local frame = panel
	local screen = frame and frame.Parent
	if not screen then
		return
	end
	for _, child in screen:GetChildren() do
		if
			child ~= frame
			and child:IsA("GuiObject")
			and child.Visible
			and not child:GetAttribute(UIAnim.CHROME_ATTRIBUTE)
			and not UIAnim.IsClosing(child)
		then
			table.insert(hiddenHud, child)
			UIAnim.Hide(child)
		end
	end
end

local function restoreHud()
	for _, child in hiddenHud do
		if child.Parent then
			UIAnim.Show(child)
		end
	end
	table.clear(hiddenHud)
end

function RespawnController:IsOpen(): boolean
	return panel ~= nil and panel.Visible
end

function RespawnController:Show(outcome: string?, status: string?, payout: Payout?)
	local frame, card = panel, holder
	if not frame or not card then
		return
	end

	local result = ResultsConfig.Results[resultKey(outcome, status)]
	if result then
		UIKit.SetText(titleLabel, result.title)
		UIKit.SetText(quoteLabel, result.quote)
	end
	paintTimer()
	paintPlayAgain()
	paintStage()
	paintPayout(payout)

	if frame.Visible then
		return
	end

	-- Modal: whatever the player had open goes away first (closing after the card opened
	-- would drop the backdrop out from under it), and nothing can be opened behind it.
	Loader.HUDController:SetPanelsLocked(true)
	hideHud()

	frame.BackgroundTransparency = 1
	frame.Visible = true
	TweenService:Create(frame, BACKDROP_IN, { BackgroundTransparency = backdropAlpha }):Play()

	-- The card carries the whole entrance, so the generic cascade is off: its parts land
	-- in reading order instead, title first.
	UIAnim.Open(card, { stagger = false })
	UIAnim.Stamp(titleLabel, 1.55, 0.10)
	UIAnim.Stamp(quoteLabel, 0.82, 0.26)
	UIAnim.Stagger(buttonRow, { delay = 0.36, step = 0.08, from = 0.72 })
	UIAnim.Stamp(timerLabel, 0.85, 0.52)
	UIAnim.Stagger(breakdown, { delay = 0.44, step = 0.05, from = 0.6 })

	RequestQueue:Fire({})
end

function RespawnController:Hide()
	local frame, card = panel, holder
	if not frame or not frame.Visible then
		return
	end
	Loader.HUDController:SetPanelsLocked(false)
	restoreHud()
	TweenService:Create(frame, BACKDROP_OUT, { BackgroundTransparency = 1 }):Play()
	if card then
		UIAnim.Close(card, function()
			frame.Visible = false
			frame.BackgroundTransparency = backdropAlpha
			-- A cascade interrupted by the close would leave its buttons shrunk.
			UIAnim.SettleStagger(buttonRow)
			UIAnim.SettleStagger(breakdown)
		end)
		return
	end
	frame.Visible = false
	frame.BackgroundTransparency = backdropAlpha
end

function RespawnController:Init() end

function RespawnController:Start()
	local respawn = HudKit.Panel("Respawn")
	if not respawn then
		log:Warn("Main.Respawn not found; controller idle")
		return
	end
	panel = respawn
	respawn.Visible = false
	backdropAlpha = respawn.BackgroundTransparency

	local card = respawn:FindFirstChild("Holder")
	if card and card:IsA("Frame") then
		holder = card
		-- Registered before anything animates, so UIAnim returns the card to the authored spot.
		UIAnim.Register(card)
		titleLabel = labelOf(card, "Title")
		quoteLabel = labelOf(card, "Quote")
		timerLabel = labelOf(card, "Timer")
		if quoteLabel then
			stageLine = extraLine(quoteLabel, "StageLine", STAGE_LINE_Y)
			local unlock = extraLine(quoteLabel, "UnlockLine", UNLOCK_LINE_Y)
			unlock.TextColor3 = WorldLabel.Good
			unlockLine = unlock
			breakdown = buildBreakdown(card, quoteLabel)
		end

		buttonRow = frameOf(card, "Frame")
		playAgain = frameOf(buttonRow, "PlayAgain")
		revive = frameOf(buttonRow, "Revive")
	end

	if revive then
		revive.Visible = ResultsConfig.Revive.Enabled
		HudKit.LabelAt(revive, 1, ResultsConfig.Revive.Label)
		HudKit.LabelAt(revive, 2, tostring(ResultsConfig.Revive.Cost))
	end

	HudKit.Button(playAgain, function()
		if queued then
			return
		end
		-- The queue is closed until the round hands everyone back to the lobby, so the press is
		-- an intent: it is sent now and re-sent the moment the queue reopens.
		wantsQueue = true
		paintPlayAgain()
		JoinQueue:Fire(replayRequest())
	end)

	RoundResult.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" then
			return
		end
		wantsQueue = false
		lastTick = -1
		self:Show(data.outcome, data.status, payoutOf(data))
	end)

	RoundState.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" then
			return
		end
		local inMatch = RoundView.InMatch(data, Players.LocalPlayer.UserId)
		if inMatch and data.phase ~= "Lobby" and type(data.stage) == "number" then
			playedStage = data.stage
			if data.matchId ~= trackedMatch then
				trackedMatch = data.matchId
				highestAtStart = highestEscaped
			end
		end
		if data.phase == "Ending" then
			if type(data.startedAt) == "number" and type(data.duration) == "number" then
				endingTimer = { startedAt = data.startedAt, duration = data.duration }
			end
			paintTimer()
			return
		end
		endingTimer = nil
		self:Hide()
	end)

	QueueState.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" then
			return
		end
		queueSize = if type(data.size) == "number" then data.size else 0
		queued = data.inQueue == true
		if type(data.highestStage) == "number" then
			highestEscaped = data.highestStage
		end
		if type(data.stages) == "table" then
			table.clear(unlockedStages)
			for _, row in data.stages do
				if type(row) == "table" and type(row.id) == "number" then
					unlockedStages[row.id] = row.unlocked == true
				end
			end
		end
		if queued then
			wantsQueue = false
		elseif wantsQueue and data.open == true then
			JoinQueue:Fire(replayRequest())
		end
		paintPlayAgain()
		paintStage()
	end)

	local nextTick = 0
	RunService.Heartbeat:Connect(function()
		if not self:IsOpen() then
			return
		end
		local now = os.clock()
		if now < nextTick then
			return
		end
		nextTick = now + 0.25
		paintTimer()
	end)
end

return RespawnController
