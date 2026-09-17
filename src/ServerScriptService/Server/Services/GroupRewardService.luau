--!strict
--[[
	GroupRewardService (server) — ported onto the ModuleLoader framework (NOT Knit).
	Grants a one-time cash reward to players who are members of the
	game's Roblox group. On the client's CHECK click it fires GroupRewardCheck;
	we verify group membership (pcall'd Player:IsInGroup), confirm the profile
	flag isn't already set, grant the reward, persist GroupRewardClaimed = true,
	and reply with GroupRewardResult.

	The client GroupRewardController reads `data.Status`
	("granted" | "already_claimed" | "not_in_group" | "error"); we also include
	`ok` + `reward` to satisfy the PacketSync GroupRewardResult { ok, reward }
	doc, so both contracts are honoured.

	GROUP_ID is a 0 PLACEHOLDER — with id 0 the membership check returns false
	for everyone, so no reward is granted until a real group id is filled in.
	Reported.

	PUBLIC API (Loader.GroupRewardService):
		:HasClaimed(player) -> boolean
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
local PacketGuard = require(ServerScriptService.Modules.PacketGuard)

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)

local GroupRewardCheck = Packet("GroupRewardCheck")
local GroupRewardResult = Packet("GroupRewardResult")
local Notify = Packet("Notify")

-- All tunables live in GameConfig.Social so group id / reward amounts are edited
-- in ONE place. GroupId 0 keeps the feature disabled until a real id is set.
local SOCIAL = GameConfig.Social or {}
local GROUP_REWARD = SOCIAL.GroupReward or {}
local GROUP_ID = SOCIAL.GroupId or 0
local PROFILE_KEY = GROUP_REWARD.ProfileKey or "GroupRewardClaimed"
-- Reward rows; single source of truth shared with the client. Only cash rows are granted.
local REWARDS = GROUP_REWARD.Rewards or {}

local GroupRewardService = {}

local DataManager: any
local CashService: any

local function notify(player: Player, text: string, kind: string?)
	pcall(function()
		Notify:FireClient(player, { text = text, kind = kind or "info" })
	end)
end

local function sendResult(player: Player, status: string, granted: boolean, reward: any?)
	pcall(function()
		GroupRewardResult:FireClient(player, {
			Status = status,
			ok = granted,
			reward = reward,
		})
	end)
end

local function isInGroup(player: Player): boolean
	if GROUP_ID <= 0 then return false end
	local ok, inGroup = pcall(function()
		return player:IsInGroup(GROUP_ID)
	end)
	if not ok then
		warn("[GroupRewardService] IsInGroup failed: " .. tostring(inGroup))
		return false
	end
	return inGroup == true
end

function GroupRewardService:HasClaimed(player: Player): boolean
	DataManager = DataManager or Loader.DataManager
	if not DataManager then return false end
	return DataManager:GetValue(player, PROFILE_KEY) == true
end

function GroupRewardService:_grant(player: Player)
	CashService = CashService or Loader.CashService
	for _, r in ipairs(REWARDS) do
		if r.kind == "cash" and (r.amount or 0) > 0 then
			do
				-- Economy analytics: group-join reward.
				local Analytics = Loader.AnalyticsService
				if Analytics then
					pcall(function() Analytics:LogCashSource(player, r.amount, "Group") end)
				end
			end
			if CashService and typeof(CashService.AddCash) == "function" then
				CashService:AddCash(player, r.amount, false) -- no earnings multiplier on rewards
			elseif DataManager then
				DataManager:AdjustValue(player, "Cash", r.amount)
			end
		end
	end
end

function GroupRewardService:_onCheck(player: Player)
	if not player or not player.Parent then return end

	-- Wait for data so a fresh joiner who clicks fast gets a consistent r/w.
	local t = 0
	while player.Parent and not player:GetAttribute("DataLoaded") and t < 30 do
		task.wait(0.1)
		t += 0.1
	end
	if not player.Parent then return end

	DataManager = DataManager or Loader.DataManager
	if not DataManager then
		sendResult(player, "error", false)
		return
	end

	if self:HasClaimed(player) then
		notify(player, "You already claimed the group reward!", "info")
		sendResult(player, "already_claimed", false)
		return
	end

	if not isInGroup(player) then
		notify(player, "Join the group first to claim!", "error")
		sendResult(player, "not_in_group", false)
		return
	end

	self:_grant(player)
	DataManager:SetValue(player, PROFILE_KEY, true)

	notify(player, "Group reward claimed!", "success")
	sendResult(player, "granted", true, REWARDS)
end

function GroupRewardService:Init()
	DataManager = Loader.DataManager
end

function GroupRewardService:Start()
	DataManager = DataManager or Loader.DataManager
	CashService = Loader.CashService

	-- ⚠ RATE LIMITED: _onCheck runs `Player:IsInGroup`, a WEB CALL, and spawns a
	-- thread per packet. A real client checks once (and again when the player presses
	-- the button), so 3s is invisible to them and stops the endpoint being used to
	-- burn the server's group-API budget. See ServerScriptService.Modules.PacketGuard.
	PacketGuard.connect(GroupRewardCheck, "GroupRewardCheck", 3, function(player)
		task.spawn(function()
			self:_onCheck(player)
		end)
	end)
end

return GroupRewardService
