--!strict
-- Restaurant rank (GDD §11): points from placed items and skill levels, placed on the Ranks ladder.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local PacketGuard = require(ServerScriptService.Modules.PacketGuard)
local PlayerProfile = require(ServerScriptService.Modules.PlayerProfile)
local ProgressionKit = require(ServerScriptService.Modules.ProgressionKit)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local Items = require(ReplicatedStorage.Shared.Config.Items)
local Ranks = require(ReplicatedStorage.Shared.Config.Ranks)
local Economy = require(ReplicatedStorage.Shared.Util.Economy)

local RankSnapshot = Packet("RankSnapshot", Packet.Any)
local RequestProgressionData = Packet("RequestProgressionData", Packet.Any)

local REQUEST_GAP = 2

export type Rank = Ranks.Rank

local RankService = {}

local ladder: ProgressionKit.Ladder

local function placedItemPoints(player: Player): number
	local data = PlayerProfile.Get(player)
	local placed = data and data.Placed
	if type(placed) ~= "table" then
		return 0
	end
	local total = 0
	for _, entry in ipairs(placed) do
		if type(entry) == "table" and type(entry.id) == "string" then
			local item = Items[entry.id]
			if item then
				total += item.rankPoints
			end
		end
	end
	return total
end

local function skillLevelPoints(player: Player): number
	if not PlayerProfile.IsLoaded(player) then
		return 0
	end
	return Economy.RankPoints(0, Loader.SkillService:GetLevels(player))
end

function RankService:GetRankPoints(player: Player): number
	return ladder:GetPoints(player)
end

function RankService:GetRankIndex(player: Player): number
	return ladder:GetIndex(player)
end

function RankService:GetRank(player: Player): Rank
	return Economy.GetRank(self:GetRankIndex(player))
end

function RankService:Recompute(player: Player): number
	return (ladder:Recompute(player))
end

function RankService:GetPayload(player: Player): { [string]: any }
	local index = ladder:GetIndex(player)
	local rank = Economy.GetRank(index)
	local nextRank = Ranks[index + 1]
	return {
		rank = index,
		id = rank.id,
		name = rank.name,
		points = ladder:GetPoints(player),
		floorPoints = rank.points,
		nextPoints = if nextRank then nextRank.points else nil,
		customersPerHour = rank.customersPerHour,
		maxCustomers = rank.maxCustomers,
		total = #Ranks,
	}
end

function RankService:SendUpdate(player: Player)
	if PlayerProfile.IsLoaded(player) then
		RankSnapshot:FireClient(player, self:GetPayload(player))
	end
end

function RankService:Init()
	local thresholds = {}
	for i, rank in ipairs(Ranks) do
		thresholds[i] = rank.points
	end
	ladder = ProgressionKit.Ladder.new({
		name = "Rank",
		thresholds = thresholds,
		sources = {
			items = placedItemPoints,
			skills = skillLevelPoints,
		},
		onChanged = function(player, points, index, previous)
			local data = PlayerProfile.Get(player)
			if data then
				data.RankPoints = points
			end
			if previous ~= nil and previous ~= index then
				GameEvents.RankChanged:Fire(player, previous, index)
			end
			self:SendUpdate(player)
		end,
	})
end

function RankService:Start()
	local function recomputeSoon(player: Player)
		ladder:RecomputeSoon(player)
	end
	GameEvents.ItemPlaced:Connect(recomputeSoon)
	GameEvents.ItemRemoved:Connect(recomputeSoon)
	GameEvents.SkillLevelUp:Connect(recomputeSoon)

	PacketGuard.connect(RequestProgressionData, "RequestProgressionData.Rank", REQUEST_GAP, function(player)
		self:SendUpdate(player)
	end)
	PlayerProfile.OnLoaded(function(player)
		ladder:Recompute(player)
		self:SendUpdate(player)
	end)
	Players.PlayerRemoving:Connect(function(player)
		ladder:Forget(player)
	end)
end

return RankService
