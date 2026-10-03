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
local SetQueueSettings = Packet("SetQueueSettings")
local Notify = Packet("Notify")

local TICK_SECONDS = 0.5
local ZONE_TAG = "JoeZone"
local QUEUE_ZONE_KIND = "Queue"
local STAGE_ATTRIBUTE = "Stage"
-- Seconds between "can't join" notices for someone standing at a pad they can't enter.
local NOTICE_SECONDS = 6
-- A player put outside a pad can't be pulled back in for this long, so stepping off the exit
-- spot toward the pad doesn't rejoin them by accident.
local REJOIN_COOLDOWN_SECONDS = 2
local ENTRY_NAME = "JoinPad"
local EXIT_NAME = "ExitPoint"
local STAND_HEIGHT = 3
local SETTINGS_MIN_GAP = 0.2

-- One queue per house stage. Only one house exists, so whichever queue fills first plays next.
-- The first player in is the host and sets how many may join and whether only their friends can.
type Queue = {
	players: { Player },
	fillTimer: TimerKit.Timer?,
	soloTimer: TimerKit.Timer?,
	host: Player?,
	maxPlayers: number,
	friendsOnly: boolean,
	-- The host pressed Start: go with whoever is in, without waiting for the fill timers.
	startNow: boolean?,
}

local MatchmakingService = {}

local log = Log.new("MatchmakingService")
local queues: { [number]: Queue } = {}
local queuedStage: { [Player]: number } = {}
local open = true
local zoneJoined: { [Player]: boolean } = {}
local noticeAt: { [Player]: number } = {}
local ejectedAt: { [Player]: number } = {}
local settingsAt: { [Player]: number } = {}
local friendsCache: { [string]: boolean } = {}

for _, stage in RoundConfig.Stages do
	queues[stage.id] = { players = {}, maxPlayers = RoundConfig.Party.MaxPlayers, friendsOnly = false }
end

local function resetSettings(queue: Queue)
	queue.host = nil
	queue.maxPlayers = RoundConfig.Party.MaxPlayers
	queue.friendsOnly = false
	queue.startNow = nil
end

-- IsFriendsWith is a web call, so each pair is asked once per server.
local function areFriends(a: Player, b: Player): boolean
	local low, high = math.min(a.UserId, b.UserId), math.max(a.UserId, b.UserId)
	local key = `{low}:{high}`
	local cached = friendsCache[key]
	if cached ~= nil then
		return cached
	end
	local ok, result = pcall(function()
		return a:IsFriendsWith(b.UserId)
	end)
	if not ok then
		return false
	end
	friendsCache[key] = result
	return result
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
			max = queueOf(stage.id).maxPlayers,
			friendsOnly = queueOf(stage.id).friendsOnly,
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
		isHost = queuedStage[player] ~= nil and queue.host == player,
		maxPlayers = queue.maxPlayers,
		friendsOnly = queue.friendsOnly,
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

local function livingRoot(player: Player): BasePart?
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	if not root or not root:IsA("BasePart") or not humanoid or humanoid.Health <= 0 then
		return nil
	end
	return root
end

local function sibling(zone: BasePart, name: string): BasePart?
	local found = zone.Parent and zone.Parent:FindFirstChild(name)
	return if found and found:IsA("BasePart") then found else nil
end

local function zoneAt(zones: { BasePart }, point: Vector3): BasePart?
	for _, zone in zones do
		if isInside(zone, point) then
			return zone
		end
	end
	return nil
end

local function entryAt(zones: { BasePart }, point: Vector3): BasePart?
	for _, zone in zones do
		local entry = sibling(zone, ENTRY_NAME)
		if entry and isInside(entry, point) then
			return zone
		end
	end
	return nil
end

local function moveCharacter(player: Player, target: CFrame)
	local character = player.Character
	if character then
		character:PivotTo(target + Vector3.new(0, STAND_HEIGHT, 0))
	end
end

local function insideSpot(zone: BasePart): CFrame
	local floor = zone.Position - Vector3.new(0, zone.Size.Y / 2, 0)
	local exit = sibling(zone, EXIT_NAME)
	local facing = if exit then Vector3.new(exit.Position.X, floor.Y, exit.Position.Z) else floor + zone.CFrame.LookVector
	return CFrame.lookAt(floor, facing)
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
	if size == 0 then
		return false
	elseif queue.startNow and (size >= RoundConfig.Party.MinPlayers or RoundConfig.Party.AllowSolo) then
		return true
	elseif size >= queue.maxPlayers then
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
	resetSettings(queue)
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

-- Why the player can't join that stage's queue right now, or nil if they can.
function MatchmakingService:_joinProblem(player: Player, stage: number): string?
	if not open then
		return "A round is in progress. Wait for it to end."
	end
	if not Loader.StageService:IsUnlocked(player, stage) then
		return `Escape Stage {stage - 1} to unlock Stage {stage}.`
	end
	local queue = queueOf(stage)
	if #queue.players >= queue.maxPlayers then
		return `Stage {stage} is full.`
	end
	local host = queue.host
	if queue.friendsOnly and host and host ~= player and not areFriends(host, player) then
		return "This group is friends only."
	end
	return nil
end

-- With no stage, the player joins the highest stage they have unlocked.
function MatchmakingService:Add(player: Player, stage: number?): boolean
	if queuedStage[player] or Loader.TutorialService:IsActive(player) then
		return false
	end
	local wanted = stage or Loader.StageService:HighestUnlocked(player)
	if self:_joinProblem(player, wanted) then
		return false
	end
	local queue = queueOf(wanted)
	if #queue.players == 0 then
		resetSettings(queue)
		queue.host = player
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
	if queue.host == player then
		queue.host = queue.players[1]
		if not queue.host then
			resetSettings(queue)
		end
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

function MatchmakingService:_notice(player: Player, text: string)
	local now = os.clock()
	if now - (noticeAt[player] or -math.huge) < NOTICE_SECONDS then
		return
	end
	noticeAt[player] = now
	Notify:FireClient(player, { text = text, kind = "error" })
end

function MatchmakingService:_eject(player: Player, zone: BasePart)
	local exit = sibling(zone, EXIT_NAME)
	if not exit then
		log:Warn("%s has no %s; %s stays inside", zone:GetFullName(), EXIT_NAME, player.Name)
		return
	end
	ejectedAt[player] = os.clock()
	moveCharacter(player, exit.CFrame)
end

function MatchmakingService:_tryEnter(player: Player, zone: BasePart)
	if os.clock() - (ejectedAt[player] or -math.huge) < REJOIN_COOLDOWN_SECONDS then
		return
	end
	if Loader.TutorialService:IsActive(player) then
		return
	end
	local stage = zoneStage(zone)
	local problem = self:_joinProblem(player, stage)
	if problem then
		self:_notice(player, problem)
		return
	end
	self:Remove(player)
	if self:Add(player, stage) then
		zoneJoined[player] = true
		moveCharacter(player, insideSpot(zone))
	end
end

function MatchmakingService:_applySettings(player: Player, data: any)
	local stage = queuedStage[player]
	local queue = if stage then queueOf(stage) else nil
	if not queue or queue.host ~= player or type(data) ~= "table" then
		return
	end
	local now = os.clock()
	if now - (settingsAt[player] or -math.huge) < SETTINGS_MIN_GAP then
		return
	end
	settingsAt[player] = now
	local wanted = data.maxPlayers
	if type(wanted) == "number" and wanted == wanted then
		queue.maxPlayers = math.clamp(math.floor(wanted), math.max(1, #queue.players), RoundConfig.Party.MaxPlayers)
	end
	if type(data.friendsOnly) == "boolean" then
		queue.friendsOnly = data.friendsOnly
	end
	if data.start == true then
		queue.startNow = true
	end
	broadcast()
end

-- A pad is a walled box: walking into its entry puts a player inside and queues them, and only
-- queued players may stay inside. Anyone else in there (left, or their queue was cleared) is put
-- back out. Players who queued some other way (Play Again) are left alone outside the pads.
function MatchmakingService:_syncQueueZones()
	local zones = queueZones()
	for _, player in Players:GetPlayers() do
		local root = livingRoot(player)
		if not root then
			continue
		end
		local zone = zoneAt(zones, root.Position)
		if zone then
			if queuedStage[player] ~= zoneStage(zone) and not Loader.RoundService:IsInRound(player) then
				self:Remove(player)
				self:_eject(player, zone)
			end
			continue
		end
		if zoneJoined[player] then
			self:Remove(player)
		end
		local entered = entryAt(zones, root.Position)
		if entered then
			self:_tryEnter(player, entered)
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

	SetQueueSettings.OnServerEvent:Connect(function(player, data: any)
		self:_applySettings(player, data)
	end)

	LeaveQueue.OnServerEvent:Connect(function(player)
		self:Remove(player)
		local root = livingRoot(player)
		local zone = root and zoneAt(queueZones(), root.Position)
		if zone then
			self:_eject(player, zone)
		end
	end)

	Players.PlayerRemoving:Connect(function(player)
		self:Remove(player)
		noticeAt[player] = nil
		ejectedAt[player] = nil
		settingsAt[player] = nil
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
