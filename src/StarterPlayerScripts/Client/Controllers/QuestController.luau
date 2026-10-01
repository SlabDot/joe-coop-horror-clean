--!strict
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Format = require(ReplicatedStorage.Shared.Util.Format)
local PullRetry = require(ReplicatedStorage.Shared.Util.PullRetry)
local WorldLabel = require(ReplicatedStorage.Shared.Util.WorldLabel)

local QuestSnapshot = Packet("QuestSnapshot")
local RequestQuestData = Packet("RequestQuestData")
local ClaimQuest = Packet("ClaimQuest")

local ICON_ORDER = 4
local PANEL_WIDTH = 460
local ROW_HEIGHT = 64
local MUTED = Color3.fromRGB(150, 156, 172)
local BAR_BACK = Color3.fromRGB(40, 46, 64)
local BUTTON_IDLE = Color3.fromRGB(70, 76, 96)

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

local player = Players.LocalPlayer
local boards: { [string]: Board } = {}
local screen: ScreenGui? = nil
local mainHeader: TextLabel? = nil
local dailyHeader: TextLabel? = nil
local mainList: Frame? = nil
local dailyList: Frame? = nil
local icon: any = nil
local pendingClaims: { [number]: boolean } = {}

local function text(parent: Instance, value: string, size: UDim2, position: UDim2, color: Color3): TextLabel
	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.Size = size
	label.Position = position
	label.Font = WorldLabel.Font
	label.TextScaled = true
	label.TextColor3 = color
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.Text = value
	label.Parent = parent
	return label
end

local function corner(parent: Instance, radius: number)
	local ui = Instance.new("UICorner")
	ui.CornerRadius = UDim.new(0, radius)
	ui.Parent = parent
end

local function list(parent: Instance, order: number): Frame
	local frame = Instance.new("Frame")
	frame.BackgroundTransparency = 1
	frame.AutomaticSize = Enum.AutomaticSize.Y
	frame.Size = UDim2.fromScale(1, 0)
	frame.LayoutOrder = order
	frame.Parent = parent
	local layout = Instance.new("UIListLayout")
	layout.Padding = UDim.new(0, 6)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = frame
	return frame
end

local function header(parent: Instance, order: number): TextLabel
	local label = text(parent, "", UDim2.new(1, 0, 0, 24), UDim2.new(), WorldLabel.Accent)
	label.LayoutOrder = order
	return label
end

local function setOpen(open: boolean)
	if screen then
		screen.Enabled = open
	end
	if open then
		RequestQuestData:Fire({})
	end
end

local function makeGui()
	local gui = Instance.new("ScreenGui")
	gui.Name = "Quests"
	gui.ResetOnSpawn = false
	gui.DisplayOrder = 6
	gui.Enabled = false

	local panel = Instance.new("Frame")
	panel.Name = "Panel"
	panel.AnchorPoint = Vector2.new(0.5, 0.5)
	panel.Position = UDim2.fromScale(0.5, 0.5)
	panel.Size = UDim2.new(0.9, 0, 0, 0)
	panel.AutomaticSize = Enum.AutomaticSize.Y
	panel.BackgroundColor3 = WorldLabel.Ink
	panel.BackgroundTransparency = 0.1
	panel.Parent = gui
	corner(panel, 12)

	local limit = Instance.new("UISizeConstraint")
	limit.MaxSize = Vector2.new(PANEL_WIDTH, math.huge)
	limit.Parent = panel

	local padding = Instance.new("UIPadding")
	padding.PaddingTop = UDim.new(0, 14)
	padding.PaddingBottom = UDim.new(0, 14)
	padding.PaddingLeft = UDim.new(0, 14)
	padding.PaddingRight = UDim.new(0, 14)
	padding.Parent = panel

	local layout = Instance.new("UIListLayout")
	layout.Padding = UDim.new(0, 8)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = panel

	local titleBar = Instance.new("Frame")
	titleBar.BackgroundTransparency = 1
	titleBar.Size = UDim2.new(1, 0, 0, 34)
	titleBar.LayoutOrder = 0
	titleBar.Parent = panel
	text(titleBar, "Quests", UDim2.new(1, -40, 1, 0), UDim2.new(), WorldLabel.Face)

	local close = Instance.new("TextButton")
	close.AnchorPoint = Vector2.new(1, 0)
	close.Position = UDim2.fromScale(1, 0)
	close.Size = UDim2.fromOffset(34, 34)
	close.BackgroundColor3 = BUTTON_IDLE
	close.Font = WorldLabel.Font
	close.TextScaled = true
	close.TextColor3 = WorldLabel.Face
	close.Text = "X"
	close.Parent = titleBar
	corner(close, 8)
	close.Activated:Connect(function()
		if icon then
			pcall(function()
				icon:deselect()
			end)
		end
		setOpen(false)
	end)

	mainHeader = header(panel, 1)
	mainList = list(panel, 2)
	dailyHeader = header(panel, 3)
	dailyList = list(panel, 4)

	gui.Parent = player:WaitForChild("PlayerGui")
	screen = gui
end

local function makeRow(quest: QuestRow, order: number): Frame
	local row = Instance.new("Frame")
	row.BackgroundColor3 = Color3.fromRGB(28, 33, 48)
	row.Size = UDim2.new(1, 0, 0, ROW_HEIGHT)
	row.LayoutOrder = order
	corner(row, 8)

	local done = quest.claimed
	text(row, quest.text, UDim2.new(0.68, -10, 0, 22), UDim2.fromOffset(10, 8), if done then MUTED else WorldLabel.Face)

	local bar = Instance.new("Frame")
	bar.BackgroundColor3 = BAR_BACK
	bar.BorderSizePixel = 0
	bar.Position = UDim2.fromOffset(10, 38)
	bar.Size = UDim2.new(0.5, -10, 0, 12)
	bar.Parent = row
	corner(bar, 6)

	local fill = Instance.new("Frame")
	fill.BackgroundColor3 = if done then MUTED else WorldLabel.Good
	fill.BorderSizePixel = 0
	fill.Size = UDim2.fromScale(math.clamp(quest.progress / math.max(quest.target, 1), 0, 1), 1)
	fill.Parent = bar
	corner(fill, 6)

	local count = text(
		row,
		`{Format.Comma(quest.progress)}/{Format.Comma(quest.target)}`,
		UDim2.new(0.18, 0, 0, 16),
		UDim2.new(0.5, 6, 0, 36),
		MUTED
	)
	count.TextXAlignment = Enum.TextXAlignment.Left

	local button = Instance.new("TextButton")
	button.AnchorPoint = Vector2.new(1, 0.5)
	button.Position = UDim2.new(1, -10, 0.5, 0)
	button.Size = UDim2.new(0.3, -10, 0, 40)
	button.Font = WorldLabel.Font
	button.TextScaled = true
	button.TextColor3 = WorldLabel.Face
	button.Parent = row
	corner(button, 8)

	if done then
		button.Text = "Done"
		button.BackgroundColor3 = BUTTON_IDLE
		button.AutoButtonColor = false
	elseif quest.claimable then
		button.Text = if pendingClaims[quest.id] then "..." else `Claim +{Format.Comma(quest.reward)}`
		button.BackgroundColor3 = Color3.fromRGB(46, 160, 82)
		button.Activated:Connect(function()
			if pendingClaims[quest.id] then
				return
			end
			pendingClaims[quest.id] = true
			button.Text = "..."
			ClaimQuest:Fire({ id = quest.id })
		end)
	else
		button.Text = `+{Format.Comma(quest.reward)}`
		button.BackgroundColor3 = BUTTON_IDLE
		button.AutoButtonColor = false
	end
	return row
end

local function fillList(frame: Frame?, quests: { QuestRow }, emptyText: string)
	if not frame then
		return
	end
	for _, child in frame:GetChildren() do
		if child:IsA("GuiObject") then
			child:Destroy()
		end
	end
	if #quests == 0 then
		local empty = text(frame, emptyText, UDim2.new(1, 0, 0, 22), UDim2.new(), MUTED)
		empty.LayoutOrder = 1
		return
	end
	for index, quest in quests do
		makeRow(quest, index).Parent = frame
	end
end

local function updateDailyHeader()
	local daily = boards.Daily
	if not dailyHeader then
		return
	end
	local left = if daily and daily.resetsAt then math.max(0, daily.resetsAt - os.clock()) else 0
	dailyHeader.Text = `Daily quests - new in {Format.ClockLong(left)}`
end

local function updateIcon()
	if not icon then
		return
	end
	local claimable = false
	for _, board in boards do
		for _, quest in board.quests do
			claimable = claimable or quest.claimable
		end
	end
	pcall(function()
		icon:clearNotices()
		if claimable then
			icon:notify()
		end
	end)
end

local function render()
	local main = boards.Main
	if mainHeader then
		mainHeader.Text = if main and main.step and main.total
			then `Main quest - step {main.step} of {main.total}`
			else "Main quest"
	end
	fillList(mainList, if main then main.quests else {}, "Every main quest is done. Nice work!")
	updateDailyHeader()
	fillList(dailyList, if boards.Daily then boards.Daily.quests else {}, "Loading...")
	updateIcon()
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

local function addIcon()
	local packages = ReplicatedStorage:FindFirstChild("Packages")
	local topbar = packages and packages:FindFirstChild("TopbarPlus")
	if not topbar then
		return
	end
	local ok, Icon = pcall(require, topbar)
	if not ok or not Icon then
		return
	end
	pcall(function()
		local created = (Icon :: any).new()
		created:setName("QuestsIcon")
		created:setLabel("Quests")
		created:setOrder(ICON_ORDER)
		created:setRight()
		created:bindEvent("selected", function()
			setOpen(true)
		end)
		created:bindEvent("deselected", function()
			setOpen(false)
		end)
		icon = created
	end)
end

local function tickClock()
	while true do
		task.wait(1)
		local daily = boards.Daily
		if screen and screen.Enabled then
			updateDailyHeader()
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
	makeGui()
	addIcon()
	QuestSnapshot.OnClientEvent:Connect(onSnapshot)
	PullRetry.Run(RequestQuestData, function()
		return boards.Main ~= nil and boards.Daily ~= nil
	end, "QuestController")
	task.spawn(tickClock)
end

return QuestController
