--!strict
--[[
	FriendBoostService (server) — ported onto the ModuleLoader framework (NOT Knit).
	Counts how many of each player's Roblox friends are currently in the same
	server and exposes a stacking earnings multiplier (+5% per friend present).

	CashService:GetMultiplier already folds this in defensively via
	`Loader.FriendBoostService:GetMultiplier(player)` — no CashService change is
	required (it was already wired).

	Pushes FriendBoostUpdate { FriendCount = n } to each player on join / friend
	change, and answers the RequestFriendBoostData pull endpoint (the client
	controller fires it once its OnClientEvent listener is connected, which
	closes the load-order race where a PlayerAdded push could arrive first).

	Adapted from the reference skating FriendBoostService.

	PUBLIC API (Loader.FriendBoostService):
		:GetMultiplier(player)  -> number   (1 + 0.05 * friendsInServer)
		:GetFriendCount(player) -> number
		:RecalculateAll()       -> ()
--]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local PacketGuard = require(ServerScriptService.Modules.PacketGuard)

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)

local FriendBoostUpdate = Packet("FriendBoostUpdate")
local RequestFriendBoostData = Packet("RequestFriendBoostData")

local BOOST_PER_FRIEND = 0.05

local FriendBoostService = {}

-- [player] = friendCount
local friendCounts: { [Player]: number } = {}

local function pushTo(player: Player)
	if not player or not player.Parent then return end
	pcall(function()
		FriendBoostUpdate:FireClient(player, { FriendCount = friendCounts[player] or 0 })
	end)
end

function FriendBoostService:RecalculateAll()
	local players = Players:GetPlayers()
	for _, player in ipairs(players) do
		local count = 0
		for _, other in ipairs(players) do
			if other ~= player then
				local ok, isFriend = pcall(function()
					return player:IsFriendsWith(other.UserId)
				end)
				if ok and isFriend then
					count += 1
				end
			end
		end
		friendCounts[player] = count
		pushTo(player)
	end
end

function FriendBoostService:GetFriendCount(player: Player): number
	return friendCounts[player] or 0
end

function FriendBoostService:GetMultiplier(player: Player): number
	return 1 + (friendCounts[player] or 0) * BOOST_PER_FRIEND
end

function FriendBoostService:Init()
end

function FriendBoostService:Start()
	-- Pull endpoint: client asks once its listener is up. Wait for DataLoaded so
	-- a fast-clicking fresh joiner still gets a consistent push.
	-- ⚠ RATE LIMITED, and this one matters more than most: RecalculateAll is an
	-- O(players²) sweep of IsFriendsWith WEB CALLS over everyone in the server, and
	-- each packet also spawns a thread that can sit in the 30s wait below. Unguarded,
	-- one modified client holding this endpoint down trips the engine-wide friends-API
	-- throttle and silently zeroes EVERY player's friend boost. A real client fires it
	-- once, when its listener comes up. See ServerScriptService.Modules.PacketGuard.
	PacketGuard.connect(RequestFriendBoostData, "RequestFriendBoostData", 10, function(player)
		task.spawn(function()
			local t = 0
			while player.Parent and not player:GetAttribute("DataLoaded") and t < 30 do
				task.wait(0.1)
				t += 0.1
			end
			if not player.Parent then return end
			self:RecalculateAll()
		end)
	end)

	Players.PlayerAdded:Connect(function()
		task.defer(function()
			self:RecalculateAll()
		end)
	end)

	Players.PlayerRemoving:Connect(function(player)
		friendCounts[player] = nil
		task.defer(function()
			self:RecalculateAll()
		end)
	end)

	self:RecalculateAll()
end

return FriendBoostService
