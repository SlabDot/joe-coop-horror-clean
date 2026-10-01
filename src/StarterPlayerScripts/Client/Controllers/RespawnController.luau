--!strict
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local HudKit = require(ReplicatedStorage.Shared.Util.HudKit)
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
			and not UIAnim.IsOpen(child)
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

function RespawnController:Show(outcome: string?, status: string?)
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
		self:Show(data.outcome, data.status)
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
