--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Format = require(ReplicatedStorage.Shared.Util.Format)
local HudKit = require(ReplicatedStorage.Shared.Util.HudKit)
local PullRetry = require(ReplicatedStorage.Shared.Util.PullRetry)

local QuestSnapshot = Packet("QuestSnapshot")
local RequestQuestData = Packet("RequestQuestData")
local ClaimQuest = Packet("ClaimQuest")

local PANEL_NAME = "Quests"
local ROW_NAME = "Quest"
local DONE_FILL = Color3.fromRGB(150, 156, 172)
local OPEN_FILL = Color3.fromRGB(120, 235, 120)
local TAB_ACTIVE = 0
local TAB_IDLE = 0.55

type QuestRow = {
	id: number,
	text: string,
	progress: number,
	target: number,
	claimable: boolean,
	claimed: boolean,
	reward: number,
}

type Board = {
	quests: { QuestRow },
	complete: boolean,
	step: number?,
	total: number?,
	resetsAt: number?,
}

local QuestController = {}

local boards: { [string]: Board } = {}
local pendingClaims: { [number]: boolean } = {}
local shown = "Main"
local panel: Frame? = nil
local list: Instance? = nil
local template: Frame? = nil
local launcherNotice: GuiObject? = nil

local function setText(parent: Instance?, name: string, value: string)
	HudKit.SetLabel(parent, name, value)
end

local function buttonLabel(button: Instance?): TextLabel?
	local label = button and button:FindFirstChild("TextLabel")
	return if label and label:IsA("TextLabel") then label else nil
end

local function setButtonText(button: Instance?, value: string)
	local label = buttonLabel(button)
	if label then
		label.Text = value
	end
end

local function dim(button: Instance?, transparency: number)
	if button and button:IsA("GuiObject") then
		button.BackgroundTransparency = transparency
	end
	local label = buttonLabel(button)
	if label then
		label.TextTransparency = transparency * 0.6
	end
end

local function makeRow(quest: QuestRow, order: number): Frame?
	if not template then
		return nil
	end
	local row = template:Clone()
	row.Name = ROW_NAME
	row.LayoutOrder = order
	row.Visible = true

	setText(row, "Title", quest.text)
	setText(row, "Reward", `+{Format.Comma(quest.reward)}`)
	local bar = row:FindFirstChild("Bar")
	local fill = bar and bar:FindFirstChild("Fill")
	HudKit.SetFill(fill, quest.progress / math.max(quest.target, 1))
	if fill and fill:IsA("Frame") then
		fill.BackgroundColor3 = if quest.claimed then DONE_FILL else OPEN_FILL
	end
	setText(bar, "Progress", `{Format.Comma(quest.progress)}/{Format.Comma(quest.target)}`)

	local claim = row:FindFirstChild("Claim")
	if claim and claim:IsA("GuiObject") then
		claim.Visible = quest.claimable or quest.claimed
		if quest.claimed then
			setButtonText(claim, "Done")
			dim(claim, TAB_IDLE)
		elseif quest.claimable then
			setButtonText(claim, if pendingClaims[quest.id] then "..." else "Claim")
			HudKit.Button(claim, function()
				if pendingClaims[quest.id] then
					return
				end
				pendingClaims[quest.id] = true
				setButtonText(claim, "...")
				ClaimQuest:Fire({ id = quest.id })
			end)
		end
	end
	return row
end

local function resetText(): string
	local daily = boards.Daily
	local left = if daily and daily.resetsAt then math.max(0, daily.resetsAt - os.clock()) else 0
	return `New daily quests in {Format.ClockLong(left)}`
end

local function infoText(): string
	if shown == "Daily" then
		return resetText()
	end
	local main = boards.Main
	if main and main.step and main.total then
		return `Step {main.step} of {main.total}`
	end
	return ""
end

local function updateNotice()
	if not launcherNotice then
		return
	end
	local claimable = false
	for _, board in boards do
		for _, quest in board.quests do
			claimable = claimable or quest.claimable
		end
	end
	launcherNotice.Visible = claimable
end

local function render()
	if not panel then
		return
	end
	dim(panel:FindFirstChild("MainTab"), if shown == "Main" then TAB_ACTIVE else TAB_IDLE)
	dim(panel:FindFirstChild("DailyTab"), if shown == "Daily" then TAB_ACTIVE else TAB_IDLE)
	setText(panel, "Info", infoText())

	HudKit.ClearNamed(list, ROW_NAME)
	local board = boards[shown]
	local quests: { QuestRow } = if board then board.quests else {}
	for order, quest in quests do
		local row = makeRow(quest, order)
		if row then
			row.Parent = list
		end
	end

	local empty = panel:FindFirstChild("Empty")
	if empty and empty:IsA("GuiObject") then
		empty.Visible = #quests == 0
		if empty:IsA("TextLabel") then
			empty.Text = if not board
				then "Loading..."
				elseif shown == "Main" then "Every main quest is done!"
				else "All done for today!"
		end
	end
	updateNotice()
end

local function readQuests(raw: any): { QuestRow }
	local rows: { QuestRow } = {}
	if type(raw) ~= "table" then
		return rows
	end
	for _, quest in raw do
		if type(quest) == "table" and type(quest.id) == "number" and type(quest.text) == "string" then
			local rewards = quest.rewards
			table.insert(rows, {
				id = quest.id,
				text = quest.text,
				progress = tonumber(quest.progress) or 0,
				target = tonumber(quest.target) or 1,
				claimable = quest.claimable == true,
				claimed = quest.claimed == true,
				reward = if type(rewards) == "table" then tonumber(rewards.currency) or 0 else 0,
			})
		end
	end
	return rows
end

local function onSnapshot(data: any)
	if type(data) ~= "table" or (data.board ~= "Main" and data.board ~= "Daily") then
		return
	end
	local quests = readQuests(data.quests)
	for _, quest in quests do
		if not quest.claimable then
			pendingClaims[quest.id] = nil
		end
	end
	local resetsIn = tonumber(data.resetsIn)
	boards[data.board] = {
		quests = quests,
		complete = data.complete == true,
		step = tonumber(data.step),
		total = tonumber(data.total),
		resetsAt = if resetsIn then os.clock() + resetsIn else nil,
	}
	render()
end

local function show(board: string)
	shown = board
	render()
end

-- A dot on the launcher so a claimable reward is seen without opening the panel.
local function makeNotice(launcher: Instance?)
	local button = launcher and launcher:FindFirstChildWhichIsA("GuiButton")
	if not button then
		return
	end
	local dot = Instance.new("Frame")
	dot.Name = "Notice"
	dot.AnchorPoint = Vector2.new(0.5, 0.5)
	dot.Position = UDim2.fromScale(0.9, 0.1)
	dot.Size = UDim2.fromScale(0.26, 0.26)
	dot.SizeConstraint = Enum.SizeConstraint.RelativeYY
	dot.BackgroundColor3 = Color3.fromRGB(235, 60, 60)
	dot.Visible = false
	dot.ZIndex = button.ZIndex + 5
	local round = Instance.new("UICorner")
	round.CornerRadius = UDim.new(1, 0)
	round.Parent = dot
	local stroke = Instance.new("UIStroke")
	stroke.Thickness = 2
	stroke.Parent = dot
	dot.Parent = button
	launcherNotice = dot
end

local function tickClock()
	while true do
		task.wait(1)
		local daily = boards.Daily
		if panel and panel.Visible and shown == "Daily" then
			setText(panel, "Info", resetText())
		end
		if daily and daily.resetsAt and os.clock() >= daily.resetsAt then
			daily.resetsAt = nil
			task.delay(2, function()
				RequestQuestData:Fire({})
			end)
		end
	end
end

function QuestController:Init() end

function QuestController:Start()
	panel = HudKit.Panel(PANEL_NAME)
	if not panel then
		warn("[QuestController] Lobby.Quests not found")
		return
	end
	list = panel:FindFirstChild("ScrollingFrame")
	template = HudKit.TakeTemplate(list, ROW_NAME)
	HudKit.Button(panel:FindFirstChild("MainTab"), function()
		show("Main")
	end)
	HudKit.Button(panel:FindFirstChild("DailyTab"), function()
		show("Daily")
	end)
	panel:GetPropertyChangedSignal("Visible"):Connect(function()
		if panel and panel.Visible then
			RequestQuestData:Fire({})
		end
	end)
	local lobby = HudKit.Lobby()
	local buttons = lobby and lobby:FindFirstChild("Buttons")
	makeNotice(buttons and buttons:FindFirstChild(PANEL_NAME))
	render()

	QuestSnapshot.OnClientEvent:Connect(onSnapshot)
	PullRetry.Run(RequestQuestData, function()
		return boards.Main ~= nil and boards.Daily ~= nil
	end, "QuestController")
	task.spawn(tickClock)
end

return QuestController
