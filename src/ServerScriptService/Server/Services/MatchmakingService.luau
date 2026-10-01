--!strict
local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local PacketGuard = require(ServerScriptService.Modules.PacketGuard)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local RoundConfig = require(ReplicatedStorage.Shared.Config.RoundConfig)
local TimerKit = require(ReplicatedStorage.Shared.Util.TimerKit)

local QueueState = Packet("QueueState")
local RequestQueue = Packet("RequestQueue")
local JoinQueue = Packet("JoinQueue")
local LeaveQueue = Packet("LeaveQueue")
local Notify = Packet("Notify")

local TICK_SECONDS = 0.5
local ZONE_TAG = "JoeZone"
local QUEUE_ZONE_KIND = "Queue"
local STAGE_ATTRIBUTE = "Stage"
-- Seconds between "this stage is locked" notices for someone standing on a locked pad.
local LOCKED_NOTICE_SECONDS = 6

-- One queue per house stage. Only one house exists, so whichever queue fills first plays next.
type Queue = {
	players: { Player },
	fillTimer: TimerKit.Timer?,
	soloTimer: TimerKit.Timer?,
}

local MatchmakingService = {}

local log = Log.new("MatchmakingService")
local queues: { [number]: Queue } = {}
local queuedStage: { [Player]: number } = {}
local open = true
local zoneJoined: { [Player]: boolean } = {}
-- Set by Leave while standing in the zone, so the next tick doesn't re-queue them on the spot.
local optedOut: { [Player]: boolean } = {}
local lockedNoticeAt: { [Player]: number } = {}

for _, stage in RoundConfig.Stages do
	queues[stage.id] = { players = {} }
end

local function queueOf(stage: number): Queue
	return queues[stage] or queues[1]
end

local function stageList(player: Player): { { [string]: any } }
	local StageService = Loader.StageService
	local list = {}
	for _, stage in RoundConfig.Stages do
		table.insert(list, {
			id = stage.id,
			name = stage.name,
			size = #queueOf(stage.id).players,
			unlocked = StageService:IsUnlocked(player, stage.id),
		})
	end
	return list
end

local function snapshotFor(player: Player): { [string]: any }
	local stage = queuedStage[player] or Loader.StageService:HighestUnlocked(player)
	local queue = queueOf(stage)
	local timer = queue.fillTimer or queue.soloTimer
	return {
		inQueue = queuedStage[player] ~= nil,
		stage = stage,
		size = #queue.players,
		needed = RoundConfig.Party.MinPlayers,
		max = RoundConfig.Party.MaxPlayers,
		open = open,
		startsIn = if timer then TimerKit.Remaining(timer) else nil,
		highestStage = Loader.StageService:HighestEscaped(player),
		stages = stageList(player),
	}
end

local function queueZones(): { BasePart }
	local zones = {}
	for _, instance in CollectionService:GetTagged(ZONE_TAG) do
		if
			instance:IsA("BasePart")
			and instance:GetAttribute("ZoneKind") == QUEUE_ZONE_KIND
			and instance:IsDescendantOf(workspace)
		then
			table.insert(zones, instance)
		end
	end
	return zones
end

local function zoneStage(zone: BasePart): number
	local stage = zone:GetAttribute(STAGE_ATTRIBUTE)
	return if type(stage) == "number" and queues[stage] then stage else 1
end

local function isInside(zone: BasePart, point: Vector3): boolean
	local offset = zone.CFrame:PointToObjectSpace(point)
	local half = zone.Size / 2
	return math.abs(offset.X) <= half.X and math.abs(offset.Y) <= half.Y and math.abs(offset.Z) <= half.Z
end

local function zoneUnder(player: Player, zones: { BasePart }): BasePart?
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	if not root or not root:IsA("BasePart") or not humanoid or humanoid.Health <= 0 then
		return nil
	end
	for _, zone in zones do
		if isInside(zone, root.Position) then
			return zone
		end
	end
	return nil
end

local function broadcast()
	for _, player in Players:GetPlayers() do
		QueueState:FireClient(player, snapshotFor(player))
	end
end

local function refreshTimers(queue: Queue)
	local size = #queue.players
	if size >= RoundConfig.Party.MinPlayers then
		queue.soloTimer = nil
		if not queue.fillTimer then
			queue.fillTimer = TimerKit.Start(RoundConfig.Party.FillSeconds)
		end
		return
	end

	queue.fillTimer = nil
	if size == 1 and RoundConfig.Party.AllowSolo then
		if not queue.soloTimer then
			queue.soloTimer = TimerKit.Start(RoundConfig.Party.SoloFallbackSeconds)
		end
		return
	end
	queue.soloTimer = nil
end

local function isReady(queue: Queue): boolean
	local size = #queue.players
	if size >= RoundConfig.Party.MaxPlayers then
		return true
	elseif size >= RoundConfig.Party.MinPlayers then
		return queue.fillTimer ~= nil and TimerKit.IsDone(queue.fillTimer)
	elseif size == 1 and RoundConfig.Party.AllowSolo then
		return queue.soloTimer ~= nil and TimerKit.IsDone(queue.soloTimer)
	end
	return false
end

local function clearQueue(queue: Queue)
	for _, player in queue.players do
		queuedStage[player] = nil
		zoneJoined[player] = nil
	end
	table.clear(queue.players)
	queue.fillTimer = nil
	queue.soloTimer = nil
end

function MatchmakingService:QueueZones(): { BasePart }
	return queueZones()
end

function MatchmakingService:IsQueued(player: Player): boolean
	return queuedStage[player] ~= nil
end

function MatchmakingService:QueuedStage(player: Player): number?
	return queuedStage[player]
end

function MatchmakingService:QueueSize(stage: number?): number
	return #queueOf(stage or 1).players
end

-- With no stage, the player joins the highest stage they have unlocked.
function MatchmakingService:Add(player: Player, stage: number?): boolean
	if not open or queuedStage[player] or Loader.TutorialService:IsActive(player) then
		return false
	end
	local StageService = Loader.StageService
	local wanted = stage or StageService:HighestUnlocked(player)
	if not StageService:IsUnlocked(player, wanted) then
		return false
	end
	local queue = queueOf(wanted)
	if #queue.players >= RoundConfig.Party.MaxPlayers then
		return false
	end

	queuedStage[player] = wanted
	table.insert(queue.players, player)
	refreshTimers(queue)
	broadcast()
	return true
end

function MatchmakingService:Remove(player: Player): boolean
	local stage = queuedStage[player]
	queuedStage[player] = nil
	zoneJoined[player] = nil
	if not stage then
		return false
	end
	local queue = queueOf(stage)
	local index = table.find(queue.players, player)
	if index then
		table.remove(queue.players, index)
	end
	refreshTimers(queue)
	broadcast()
	return true
end

-- Closed while a round is running or ending; RoundService reopens it after the lobby cooldown.
function MatchmakingService:SetOpen(isOpen: boolean)
	if open == isOpen then
		return
	end
	open = isOpen
	if not isOpen then
		for _, queue in queues do
			clearQueue(queue)
		end
	end
	broadcast()
end

function MatchmakingService:IsOpen(): boolean
	return open
end

-- The party and stage to start with, or nil if no queue is ready. The highest stage that is
-- ready wins, so a full stage 3 party is never held up by a stage 1 solo timer.
function MatchmakingService:TakeReadyParty(): ({ Player }?, number?)
	if not open then
		return nil, nil
	end
	for stage = #RoundConfig.Stages, 1, -1 do
		local queue = queues[stage]
		if queue and isReady(queue) then
			local party = table.clone(queue.players)
			clearQueue(queue)
			broadcast()
			return party, stage
		end
	end
	return nil, nil
end

function MatchmakingService:_noticeLocked(player: Player, stage: number)
	local now = os.clock()
	if now - (lockedNoticeAt[player] or -math.huge) < LOCKED_NOTICE_SECONDS then
		return
	end
	lockedNoticeAt[player] = now
	Notify:FireClient(player, { text = `Escape Stage {stage - 1} to unlock Stage {stage}.`, kind = "error" })
end

-- Standing in a queue zone is the queue: walking in joins that zone's stage, walking out leaves.
-- Players who queued some other way (Play Again) are left alone when they are outside every zone.
function MatchmakingService:_syncQueueZones()
	local zones = queueZones()
	for _, player in Players:GetPlayers() do
		local zone = zoneUnder(player, zones)
		if not zone then
			optedOut[player] = nil
			if zoneJoined[player] then
				self:Remove(player)
			end
			continue
		end

		local stage = zoneStage(zone)
		if zoneJoined[player] and queuedStage[player] ~= stage then
			self:Remove(player)
		end
		if queuedStage[player] or optedOut[player] or not open then
			continue
		end
		if not Loader.StageService:IsUnlocked(player, stage) then
			self:_noticeLocked(player, stage)
		elseif self:Add(player, stage) then
			zoneJoined[player] = true
		end
	end
end

function MatchmakingService:Init() end

function MatchmakingService:Start()
	PacketGuard.connect(RequestQueue, "RequestQueue", 1, function(player)
		QueueState:FireClient(player, snapshotFor(player))
	end)

	JoinQueue.OnServerEvent:Connect(function(player, data: any)
		local stage = if type(data) == "table" and type(data.stage) == "number" then math.floor(data.stage) else nil
		self:Add(player, stage)
	end)

	LeaveQueue.OnServerEvent:Connect(function(player)
		if self:Remove(player) then
			optedOut[player] = true
		end
	end)

	Players.PlayerRemoving:Connect(function(player)
		self:Remove(player)
		optedOut[player] = nil
		lockedNoticeAt[player] = nil
	end)

	task.spawn(function()
		while true do
			task.wait(TICK_SECONDS)
			local ok, err = pcall(function()
				self:_syncQueueZones()
			end)
			if not ok then
				log:Error("queue zone sync failed: %s", tostring(err))
			end

			local RoundService = Loader.RoundService
			if not RoundService or not RoundService:CanStart() then
				continue
			end

			local party, stage = self:TakeReadyParty()
			if party and stage then
				log:Info("starting stage %d with %d player(s)", stage, #party)
				RoundService:StartRound(party, stage)
			end
		end
	end)
end

return MatchmakingService
