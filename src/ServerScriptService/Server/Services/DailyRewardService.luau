--!strict
--[[
	DailyRewardService.luau — ModuleLoader framework (NOT Knit).
	7-day daily reward streak. Every day grants currency that scales by day
	(DailyRewardsConfig.CurrencyFor).

	* Streak semantics: DataManager field DailyRewards.Streak is the number of
	  days ALREADY claimed (ProfileTemplate default 0). The next claimable day
	  is Streak + 1. After claiming day 7, Streak == 7 and the system is done.
	* Cooldown gates the next day, with an expiry that resets the streak if the
	  player misses too long (both in DailyRewardsConfig).

	Data: Loader.DataManager — DailyRewards = { Streak, LastClaimed }.
	Currency: Loader.CurrencyService — :Grant.
	Packets:
		DailyRewardUpdate      server -> client
		ClaimDailyReward       client -> server
		RequestDailyRewardData client -> server
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local PacketGuard = require(ServerScriptService.Modules.PacketGuard)
local Players = game:GetService("Players")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)

local DailyRewardsConfig = require(ReplicatedStorage.Shared.Config.DailyRewardsConfig)
local Log = require(ReplicatedStorage.Shared.Util.Log)

local log = Log.new("DailyRewardService")

local DailyRewardUpdatePacket = Packet("DailyRewardUpdate", Packet.Any)
local ClaimDailyRewardPacket = Packet("ClaimDailyReward", Packet.Any)
local RequestDailyRewardDataPacket = Packet("RequestDailyRewardData", Packet.Any)
local NotifyPacket = Packet("Notify", Packet.Any)

local COOLDOWN = DailyRewardsConfig.Cooldown          -- before the next day is claimable
local STREAK_EXPIRY = DailyRewardsConfig.StreakExpiry -- miss too long -> streak resets
local TOTAL_DAYS = DailyRewardsConfig.TotalDays

local REWARDS = DailyRewardsConfig.Days

local DailyRewardService = {}

local DataManager
local CurrencyService

function DailyRewardService:GetRewardData(player: Player)
	if not DataManager then return nil end

	local streak = DataManager:GetValue(player, "DailyRewards.Streak")
	local lastClaimed = DataManager:GetValue(player, "DailyRewards.LastClaimed")

	if type(streak) ~= "number" then streak = 0 end
	if type(lastClaimed) ~= "number" then lastClaimed = 0 end

	local now = os.time()
	local elapsed = now - lastClaimed

	-- Expire the streak if the player missed too long (but never if completed).
	if lastClaimed > 0 and streak < TOTAL_DAYS and elapsed >= STREAK_EXPIRY then
		streak = 0
		DataManager:SetValue(player, "DailyRewards.Streak", 0)
		DataManager:SetValue(player, "DailyRewards.LastClaimed", 0)
		lastClaimed = 0
		elapsed = 0
	end

	local completed = streak >= TOTAL_DAYS
	local nextDay = streak + 1
	local canClaim = false
	local timeRemaining = 0

	if completed then
		canClaim = false
	elseif lastClaimed == 0 then
		-- Never claimed -> day 1 ready.
		canClaim = true
	elseif elapsed >= COOLDOWN then
		canClaim = true
	else
		timeRemaining = COOLDOWN - elapsed
	end

	return {
		Streak = streak,        -- days already claimed
		NextDay = nextDay,      -- 1..7, the day a claim would grant
		LastClaimed = lastClaimed,
		CanClaim = canClaim,
		TimeRemaining = timeRemaining,
		Completed = completed,
		ServerTime = now,
		TotalDays = TOTAL_DAYS,
	}
end

function DailyRewardService:SendUpdate(player: Player)
	if not player or not player.Parent then return end
	local data = self:GetRewardData(player)
	if not data then return end
	DailyRewardUpdatePacket:FireClient(player, data)
end

function DailyRewardService:ClaimReward(player: Player): boolean
	if not player or not player.Parent then return false end
	if not player:GetAttribute("DataLoaded") then return false end

	local data = self:GetRewardData(player)
	if not data then return false end

	if data.Completed then
		warn("[DailyRewardService] " .. player.Name .. " already completed all daily rewards")
		return false
	end
	if not data.CanClaim then
		return false
	end

	local day = data.NextDay
	local reward = REWARDS[day]
	if not reward then
		warn("[DailyRewardService] No reward config for day " .. tostring(day))
		return false
	end

	local amount = DailyRewardsConfig.CurrencyFor(day)
	if amount > 0 then
		CurrencyService:Grant(player, "Currency", amount, "Daily")
		-- Economy analytics: retention reward, kept out of the gameplay income streams.
		do
			local Analytics = Loader.AnalyticsService
			if Analytics then
				pcall(function() Analytics:LogCurrencySource(player, amount, "Daily") end)
			end
		end
	end

	-- Advance streak + stamp claim time.
	DataManager:SetValue(player, "DailyRewards.Streak", day)
	DataManager:SetValue(player, "DailyRewards.LastClaimed", os.time())

	local rewardName = (amount > 0) and (tostring(amount) .. " Scrap") or reward.Name

	NotifyPacket:FireClient(player, {
		text = "Day " .. day .. "! " .. tostring(rewardName),
		kind = "reward",
	})

	self:SendUpdate(player)
	log:Info("%s claimed Day %d: %s", player.Name, day, tostring(rewardName))
	return true
end

function DailyRewardService:GetRewards()
	return REWARDS
end

function DailyRewardService:Init()
	DataManager = Loader.DataManager
	CurrencyService = Loader.CurrencyService
end

local function waitForData(player: Player): boolean
	local t = 0
	while player.Parent and not player:GetAttribute("DataLoaded") and t < 30 do
		task.wait(0.1)
		t += 0.1
	end
	return player.Parent ~= nil and player:GetAttribute("DataLoaded") == true
end

function DailyRewardService:Start()
	-- Pull endpoint: client asks once its listener is connected (load-order safe).
	-- ⚠ RATE LIMITED (PacketGuard). Beyond the usual reason (a pull endpoint the
	-- client hits once), this handler spawns a THREAD PER PACKET that can sit in a
	-- 30s DataLoaded wait — so spam here accumulates live threads, not just work.
	PacketGuard.connect(RequestDailyRewardDataPacket, "RequestDailyRewardData", 5, function(player)
		task.spawn(function()
			if waitForData(player) then
				self:SendUpdate(player)
			end
		end)
	end)

	ClaimDailyRewardPacket.OnServerEvent:Connect(function(player)
		self:ClaimReward(player)
	end)

	local function onPlayer(player: Player)
		task.spawn(function()
			if waitForData(player) then
				task.wait(1) -- let the client controller wire up
				self:SendUpdate(player)
			end
		end)
	end

	Players.PlayerAdded:Connect(onPlayer)
	for _, player in Players:GetPlayers() do
		onPlayer(player)
	end
end

return DailyRewardService
