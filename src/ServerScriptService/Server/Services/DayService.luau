--!strict
-- In-game day counter: one day per GameConfig.Day.LengthSeconds of lifetime playtime.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local PacketGuard = require(ServerScriptService.Modules.PacketGuard)
local PlayerProfile = require(ServerScriptService.Modules.PlayerProfile)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)

local DaySnapshot = Packet("DaySnapshot", Packet.Any)
local RequestProgressionData = Packet("RequestProgressionData", Packet.Any)
local Notify = Packet("Notify", Packet.Any)

local REQUEST_GAP = 2

local DayService = {}

-- Banked playtime is only committed on leave, so the live value adds the current session.
local function lifetimeSeconds(data: any): number
	local banked = math.max(0, tonumber(data.Playtime) or 0)
	local joined = tonumber(data.LastTimeJoined) or 0
	return if joined > 0 then banked + math.max(0, os.time() - joined) else banked
end

function DayService:GetDay(player: Player): number
	local data = PlayerProfile.Get(player)
	if not data then
		return 1
	end
	return math.floor(lifetimeSeconds(data) / GameConfig.Day.LengthSeconds) + 1
end

function DayService:GetDayProgress(player: Player): number
	local data = PlayerProfile.Get(player)
	if not data then
		return 0
	end
	local length = GameConfig.Day.LengthSeconds
	return (lifetimeSeconds(data) % length) / length
end

-- Admin/testing: banks the rest of the current day as playtime, so the day advances immediately.
function DayService:AdvanceDay(player: Player): number
	local data = PlayerProfile.Get(player)
	if not data then
		return 1
	end
	local length = GameConfig.Day.LengthSeconds
	data.Playtime = math.max(0, tonumber(data.Playtime) or 0) + (length - lifetimeSeconds(data) % length)
	self:Check(player)
	return self:GetDay(player)
end

function DayService:Check(player: Player)
	local data = PlayerProfile.Get(player)
	if not data then
		return
	end
	local day = self:GetDay(player)
	if day <= (tonumber(data.Day) or 1) then
		return
	end
	data.Day = day
	GameEvents.DayAdvanced:Fire(player, day)
	Notify:FireClient(player, { text = ("Day %d begins!"):format(day), kind = "info" })
	self:SendUpdate(player)
	local StatsService = Loader.StatsService
	if StatsService then
		StatsService:CheckBadges(player)
	end
end

function DayService:SendUpdate(player: Player)
	if PlayerProfile.IsLoaded(player) then
		DaySnapshot:FireClient(player, {
			day = self:GetDay(player),
			dayProgress = self:GetDayProgress(player),
			lengthSeconds = GameConfig.Day.LengthSeconds,
		})
	end
end

function DayService:Init() end

function DayService:Start()
	PacketGuard.connect(RequestProgressionData, "RequestProgressionData.Day", REQUEST_GAP, function(player)
		self:SendUpdate(player)
	end)
	PlayerProfile.OnLoaded(function(player)
		self:Check(player)
		self:SendUpdate(player)
	end)

	while true do
		task.wait(GameConfig.Day.TickSeconds)
		for _, player in ipairs(Players:GetPlayers()) do
			local ok, err = pcall(function()
				self:Check(player)
			end)
			if not ok then
				warn(("[DayService] check failed for %s: %s"):format(player.Name, tostring(err)))
			end
		end
	end
end

return DayService
