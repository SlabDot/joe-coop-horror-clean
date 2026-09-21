--!strict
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

local TICK_SECONDS = 0.5

local MatchmakingService = {}

local log = Log.new("MatchmakingService")
local queued: { Player } = {}
local inQueue: { [Player]: boolean } = {}
local fillTimer: TimerKit.Timer? = nil
local soloTimer: TimerKit.Timer? = nil
local open = true

local function indexOf(player: Player): number?
	return table.find(queued, player)
end

local function snapshotFor(player: Player): { [string]: any }
	local timer = fillTimer or soloTimer
	return {
		inQueue = inQueue[player] == true,
		size = #queued,
		needed = RoundConfig.Party.MinPlayers,
		max = RoundConfig.Party.MaxPlayers,
		open = open,
		startsIn = if timer then TimerKit.Remaining(timer) else nil,
	}
end

local function broadcast()
	for _, player in Players:GetPlayers() do
		QueueState:FireClient(player, snapshotFor(player))
	end
end

-- Both countdowns are restarted from scratch whenever the queue's shape changes, so a player
-- joining at the last second cannot inherit a nearly-expired fill window.
local function refreshTimers()
	local size = #queued
	if size >= RoundConfig.Party.MinPlayers then
		soloTimer = nil
		if not fillTimer then
			fillTimer = TimerKit.Start(RoundConfig.Party.FillSeconds)
		end
		return
	end

	fillTimer = nil
	if size == 1 and RoundConfig.Party.AllowSolo then
		if not soloTimer then
			soloTimer = TimerKit.Start(RoundConfig.Party.SoloFallbackSeconds)
		end
		return
	end
	soloTimer = nil
end

function MatchmakingService:IsQueued(player: Player): boolean
	return inQueue[player] == true
end

function MatchmakingService:QueueSize(): number
	return #queued
end

function MatchmakingService:Add(player: Player): boolean
	if not open or inQueue[player] then
		return false
	end
	if #queued >= RoundConfig.Party.MaxPlayers then
		return false
	end

	inQueue[player] = true
	table.insert(queued, player)
	refreshTimers()
	broadcast()
	return true
end

function MatchmakingService:Remove(player: Player): boolean
	local index = indexOf(player)
	if not index then
		inQueue[player] = nil
		return false
	end

	table.remove(queued, index)
	inQueue[player] = nil
	refreshTimers()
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
		table.clear(queued)
		table.clear(inQueue)
		fillTimer = nil
		soloTimer = nil
	end
	broadcast()
end

function MatchmakingService:IsOpen(): boolean
	return open
end

-- The party to start with, or nil if the queue is not ready. Full party starts immediately;
-- otherwise a countdown has to have expired.
function MatchmakingService:TakeReadyParty(): { Player }?
	if not open then
		return nil
	end

	local size = #queued
	local ready = false
	if size >= RoundConfig.Party.MaxPlayers then
		ready = true
	elseif size >= RoundConfig.Party.MinPlayers then
		ready = fillTimer ~= nil and TimerKit.IsDone(fillTimer)
	elseif size == 1 and RoundConfig.Party.AllowSolo then
		ready = soloTimer ~= nil and TimerKit.IsDone(soloTimer)
	end

	if not ready then
		return nil
	end

	local party = table.clone(queued)
	table.clear(queued)
	table.clear(inQueue)
	fillTimer = nil
	soloTimer = nil
	broadcast()
	return party
end

function MatchmakingService:Init() end

function MatchmakingService:Start()
	PacketGuard.connect(RequestQueue, "RequestQueue", 1, function(player)
		QueueState:FireClient(player, snapshotFor(player))
	end)

	JoinQueue.OnServerEvent:Connect(function(player)
		self:Add(player)
	end)

	LeaveQueue.OnServerEvent:Connect(function(player)
		self:Remove(player)
	end)

	Players.PlayerRemoving:Connect(function(player)
		self:Remove(player)
	end)

	task.spawn(function()
		while true do
			task.wait(TICK_SECONDS)

			local RoundService = Loader.RoundService
			if not RoundService or not RoundService:CanStart() then
				continue
			end

			local party = self:TakeReadyParty()
			if party then
				log:Info("starting a round with %d player(s)", #party)
				RoundService:StartRound(party)
			end
		end
	end)
end

return MatchmakingService
