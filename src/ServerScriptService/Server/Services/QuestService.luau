--!strict
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local PacketGuard = require(ServerScriptService.Modules.PacketGuard)
local PlayerProfile = require(ServerScriptService.Modules.PlayerProfile)
local QuestKit = require(ServerScriptService.Modules.QuestKit)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local QuestsConfig = require(ReplicatedStorage.Shared.Config.QuestsConfig)
local Log = require(ReplicatedStorage.Shared.Util.Log)

local QuestSnapshot = Packet("QuestSnapshot")
local RequestQuestData = Packet("RequestQuestData")
local ClaimQuest = Packet("ClaimQuest")
local Notify = Packet("Notify")

local MAIN_BOARD = "Main"
local DAILY_BOARD = "Daily"
local MAIN_KEY = "Quests"
local DAILY_KEY = "DailyQuests"
local SECONDS_PER_DAY = 86400
local DAY_CHECK_SECONDS = 30
local REFUSED_RESYNC_GAP = 1
local REWARD_SOURCE = "Quest"
local COUNT_KINDS = {
	"Match",
	"Escape",
	"Objective",
	"SecretFound",
	"SecretTaken",
	"SecretDelivered",
	"Material",
	"Craft",
	"ItemUsed",
	"Stun",
	"Hide",
	"Revive",
	"Shortcut",
	"Earn",
}

local QuestService = {}

local log = Log.new("QuestService")
local mainBoard: QuestKit.Board
local dailyBoard: QuestKit.Board
local rolledDay = -1
local todaysIds: { number } = {}

local function utcDay(): number
	return os.time() // SECONDS_PER_DAY
end

local function secondsUntilReset(): number
	return SECONDS_PER_DAY - os.time() % SECONDS_PER_DAY
end

local function rollDay(day: number): { number }
	local ids: { number } = {}
	for _, quest in QuestsConfig.Daily.Pool do
		table.insert(ids, quest.id)
	end
	local rng = Random.new(day * QuestsConfig.Daily.Seed)
	for i = #ids, 2, -1 do
		local j = rng:NextInteger(1, i)
		ids[i], ids[j] = ids[j], ids[i]
	end
	local picked: { number } = {}
	for i = 1, math.min(QuestsConfig.Daily.PerDay, #ids) do
		table.insert(picked, ids[i])
	end
	return picked
end

local function todays(): { number }
	local day = utcDay()
	if day ~= rolledDay then
		rolledDay = day
		todaysIds = rollDay(day)
	end
	return todaysIds
end

local function profileTable(player: Player, key: string): any
	local data = PlayerProfile.Get(player)
	local state = data and data[key]
	return if type(state) == "table" then state else nil
end

-- Set mode shows every unclaimed quest, so pool quests not rolled today are stored as claimed.
local function dailyState(player: Player): any
	local state = profileTable(player, DAILY_KEY)
	if not state then
		return nil
	end
	local day = utcDay()
	if state.Day == day then
		return state
	end
	local ids = todays()
	local claimed = {}
	for _, quest in QuestsConfig.Daily.Pool do
		if not table.find(ids, quest.id) then
			claimed[tostring(quest.id)] = true
		end
	end
	state.Day = day
	state.Progress = {}
	state.Claimed = claimed
	if type(state.Pending) ~= "table" then
		state.Pending = {}
	end
	return state
end

local function rewardsView(quest: any): { currency: number }
	local rewards = quest.rewards
	return { currency = if type(rewards) == "table" then tonumber(rewards.currency) or 0 else 0 }
end

local function questView(quest: any, progress: number, claimed: boolean): { [string]: any }
	return {
		id = quest.id,
		text = quest.text,
		progress = math.min(progress, quest.target),
		target = quest.target,
		claimable = not claimed and progress >= quest.target,
		claimed = claimed,
		rewards = rewardsView(quest),
	}
end

function QuestService:SendSnapshot(player: Player)
	if not PlayerProfile.IsLoaded(player) then
		return
	end
	local mainState = profileTable(player, MAIN_KEY)
	local mainQuests = {}
	for _, view in mainBoard:GetViews(player) do
		table.insert(mainQuests, questView(view.quest, view.progress, false))
	end
	QuestSnapshot:FireClient(player, {
		board = MAIN_BOARD,
		complete = mainBoard:IsComplete(player),
		step = math.min(if mainState then tonumber(mainState.Index) or 1 else 1, mainBoard:Count()),
		total = mainBoard:Count(),
		quests = mainQuests,
	})

	local state = dailyState(player)
	local dailyQuests = {}
	for _, id in todays() do
		local quest = dailyBoard:GetQuest(id)
		if quest and state then
			local key = tostring(id)
			table.insert(dailyQuests, questView(quest, state.Progress[key] or 0, state.Claimed[key] == true))
		end
	end
	QuestSnapshot:FireClient(player, {
		board = DAILY_BOARD,
		complete = dailyBoard:IsComplete(player),
		resetsIn = secondsUntilReset(),
		quests = dailyQuests,
	})
end

function QuestService:Claim(player: Player, id: number): (boolean, string?)
	local board = if mainBoard:GetQuest(id) then mainBoard elseif dailyBoard:GetQuest(id) then dailyBoard else nil
	if not board then
		return false, "UnknownQuest"
	end
	return board:Claim(player, id)
end

local function currentStageId(): number
	local StageService = Loader.StageService
	return if StageService then StageService:Current().id else 1
end

local function highestEscaped(player: Player): number
	local StageService = Loader.StageService
	return if StageService then StageService:HighestEscaped(player) else 0
end

local function grantCurrency(player: Player, amount: any): boolean
	local value = tonumber(amount)
	if not value or value <= 0 then
		return true
	end
	return Loader.CurrencyService:Grant(player, "Currency", math.floor(value), REWARD_SOURCE) == true
end

local function newBoard(name: string, mode: QuestKit.Mode, quests: { any }, getState: (Player) -> any): QuestKit.Board
	local board = QuestKit.new({
		name = name,
		mode = mode,
		quests = quests :: any,
		getState = getState,
		onChanged = function(player)
			QuestService:SendSnapshot(player)
		end,
		onCompleted = function(player, quest)
			Notify:FireClient(player, { text = `Quest complete: {(quest :: any).text}`, kind = "success" })
		end,
		onClaimed = function(player, quest)
			GameEvents.QuestCompleted:Fire(player, quest.id :: number)
			mainBoard:RetryPending(player)
			dailyBoard:RetryPending(player)
		end,
	})
	board:DefineReward("currency", grantCurrency)
	for _, kind in COUNT_KINDS do
		board:DefineKind(kind)
	end
	board:DefineKind("ReachStage", {
		read = function(player)
			return highestEscaped(player)
		end,
	})
	return board
end

local function bind(board: QuestKit.Board)
	board:Track(GameEvents.PlayerJoinedRound, "Match", function(player)
		return player, 1, nil
	end)
	board:Track(GameEvents.PlayerEscaped, "Escape", function(player)
		return player, 1, { stage = currentStageId() }
	end)
	board:Track(GameEvents.ObjectiveCompleted, "Objective", function(player, objectiveId)
		return player, 1, { objective = objectiveId }
	end)
	board:Track(GameEvents.SecretFound, "SecretFound", function(player, secretId)
		return player, 1, { secret = secretId }
	end)
	board:Track(GameEvents.SecretTaken, "SecretTaken", function(player)
		return player, 1, nil
	end)
	board:Track(GameEvents.SecretDelivered, "SecretDelivered", function(player)
		return player, 1, nil
	end)
	board:Track(GameEvents.MaterialCollected, "Material", function(player, materialId, rarity)
		return player, 1, { material = materialId, rarity = rarity }
	end)
	board:Track(GameEvents.ObjectCrafted, "Craft", function(player, recipeId)
		return player, 1, { recipe = recipeId }
	end)
	board:Track(GameEvents.ObjectUsed, "ItemUsed", function(player, itemId)
		return player, 1, { item = itemId }
	end)
	board:Track(GameEvents.JoeStunned, "Stun", function(player, cause)
		return player, 1, { cause = cause }
	end)
	board:Track(GameEvents.PlayerHidden, "Hide", function(player, spotId, hidden)
		return if hidden then player else nil, 1, { spot = spotId }
	end)
	board:Track(GameEvents.PlayerRevived, "Revive", function(_target, reviver)
		return reviver, 1, nil
	end)
	board:Track(GameEvents.ShortcutUsed, "Shortcut", function(player, shortcutId)
		return player, 1, { shortcut = shortcutId }
	end)
	board:Track(GameEvents.CurrencyEarned, "Earn", function(player, amount, source)
		if source == REWARD_SOURCE then
			return nil, nil, nil
		end
		return player, amount, { source = source }
	end)
	board:RefreshOn(GameEvents.StageUnlocked, "ReachStage", function(player)
		return player
	end)
	for _, problem in board:Validate() do
		log:Warn("%s board: %s", board.name, problem)
	end
end

local function onLoaded(player: Player)
	dailyState(player)
	mainBoard:Refresh(player)
	dailyBoard:Refresh(player)
	mainBoard:RetryPending(player)
	dailyBoard:RetryPending(player)
	QuestService:SendSnapshot(player)
end

local function watchDayRollover()
	while true do
		task.wait(DAY_CHECK_SECONDS)
		if utcDay() ~= rolledDay then
			todays()
			for _, player in Players:GetPlayers() do
				if PlayerProfile.IsLoaded(player) then
					QuestService:SendSnapshot(player)
				end
			end
		end
	end
end

function QuestService:Init()
	todays()
	mainBoard = newBoard(MAIN_BOARD, "Chain", QuestsConfig.Main, function(player)
		return profileTable(player, MAIN_KEY)
	end)
	dailyBoard = newBoard(DAILY_BOARD, "Set", QuestsConfig.Daily.Pool, dailyState)
end

function QuestService:Start()
	bind(mainBoard)
	bind(dailyBoard)

	PacketGuard.connect(RequestQuestData, "RequestQuestData", 1, function(player)
		self:SendSnapshot(player)
	end)
	ClaimQuest.OnServerEvent:Connect(function(player: Player, data: any)
		if type(data) ~= "table" or type(data.id) ~= "number" or data.id ~= data.id then
			return
		end
		local ok, reason = self:Claim(player, data.id)
		if not ok then
			log:Debug("%s claim %s refused: %s", player.Name, tostring(data.id), tostring(reason))
			if PacketGuard.allow(player, "ClaimQuestRefused", REFUSED_RESYNC_GAP) then
				self:SendSnapshot(player)
			end
		end
	end)
	PlayerProfile.OnLoaded(onLoaded)
	task.spawn(watchDayRollover)
end

return QuestService
