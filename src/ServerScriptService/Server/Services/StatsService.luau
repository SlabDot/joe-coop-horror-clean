--!strict
-- Lifetime counters in profile Stats and discovered recipes, fed by GameEvents; awards the stat badges.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local PacketGuard = require(ServerScriptService.Modules.PacketGuard)
local PlayerProfile = require(ServerScriptService.Modules.PlayerProfile)
local Badges = require(ServerScriptService.Modules.Badges)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local Crops = require(ReplicatedStorage.Shared.Config.Crops)

local StatsSnapshot = Packet("StatsSnapshot", Packet.Any)
local RequestStatsData = Packet("RequestStatsData", Packet.Any)
local RecipeDiscovered = Packet("RecipeDiscovered", Packet.Any)

local REQUEST_GAP = 2

type BadgeRule = { id: number, stat: string, atLeast: number }

local StatsService = {}

local attemptedBadges: { [Player]: { [string]: boolean } } = {}

local function isAmount(value: any): boolean
	return type(value) == "number" and value == value and value > 0 and value < math.huge
end

local function statsOf(player: Player): { [string]: any }?
	local data = PlayerProfile.Get(player)
	return if data and type(data.Stats) == "table" then data.Stats else nil
end

local function increment(player: Player, stat: string, amount: number, key: string?): boolean
	if not isAmount(amount) then
		return false
	end
	local stats = statsOf(player)
	if not stats then
		return false
	end
	if key ~= nil then
		local bucket = stats[stat]
		if type(bucket) ~= "table" then
			return false
		end
		bucket[key] = (tonumber(bucket[key]) or 0) + amount
		return true
	end
	if type(stats[stat]) ~= "number" then
		return false
	end
	stats[stat] += amount
	return true
end

function StatsService:Get(player: Player, stat: string, key: string?): number
	local stats = statsOf(player)
	local value = stats and stats[stat]
	if key ~= nil then
		return if type(value) == "table" then tonumber(value[key]) or 0 else 0
	end
	return tonumber(value) or 0
end

function StatsService:Increment(player: Player, stat: string, amount: number, key: string?): boolean
	return increment(player, stat, amount, key)
end

function StatsService:GetAll(player: Player): { [string]: any }
	return statsOf(player) or {}
end

function StatsService:CountDiscovered(player: Player): number
	local data = PlayerProfile.Get(player)
	local discovered = data and data.RecipesDiscovered
	if type(discovered) ~= "table" then
		return 0
	end
	local count = 0
	for _ in pairs(discovered) do
		count += 1
	end
	return count
end

-- Returns true only the first time this player cooks the recipe.
function StatsService:DiscoverRecipe(player: Player, recipeId: string): boolean
	local data = PlayerProfile.Get(player)
	local discovered = data and data.RecipesDiscovered
	if type(discovered) ~= "table" or discovered[recipeId] then
		return false
	end
	discovered[recipeId] = true
	RecipeDiscovered:FireClient(player, { recipeId = recipeId })
	return true
end

-- A badge rule's stat is a Stats counter, "RecipesDiscovered" or "Day".
function StatsService:GetBadgeValue(player: Player, stat: string): number
	if stat == "RecipesDiscovered" then
		return self:CountDiscovered(player)
	elseif stat == "Day" then
		local data = PlayerProfile.Get(player)
		return tonumber(data and data.Day) or 0
	end
	return self:Get(player, stat)
end

function StatsService:CheckBadges(player: Player)
	if not PlayerProfile.IsLoaded(player) then
		return
	end
	local attempted = attemptedBadges[player] or {}
	attemptedBadges[player] = attempted
	local rules = GameConfig.Badges :: { [string]: BadgeRule }
	for key, rule in pairs(rules) do
		if rule.id > 0 and not attempted[key] and self:GetBadgeValue(player, rule.stat) >= rule.atLeast then
			attempted[key] = true
			task.spawn(function()
				local ok, err = pcall(function()
					Badges:AwardBadge(player, rule.id)
				end)
				if not ok then
					warn(("[StatsService] badge %s failed for %s: %s"):format(key, player.Name, tostring(err)))
				end
			end)
		end
	end
end

function StatsService:SendUpdate(player: Player)
	if PlayerProfile.IsLoaded(player) then
		StatsSnapshot:FireClient(player, { stats = self:GetAll(player), discovered = self:CountDiscovered(player) })
	end
end

function StatsService:Init() end

function StatsService:Start()
	GameEvents.CustomerServed:Connect(function(player, customerType)
		increment(player, "Served", 1)
		increment(player, "ServedByCustomerType", 1, customerType)
		self:CheckBadges(player)
	end)
	GameEvents.MealCooked:Connect(function(player, recipeId, tier)
		increment(player, "Cooked", 1)
		increment(player, "CookedByTier", 1, tier)
		increment(player, "CookedById", 1, recipeId)
		if self:DiscoverRecipe(player, recipeId) then
			self:CheckBadges(player)
		end
	end)
	GameEvents.DishCleaned:Connect(function(player, count)
		increment(player, "Cleaned", count)
	end)
	GameEvents.CropHarvested:Connect(function(player, cropId, count)
		local crop = Crops[cropId]
		increment(player, "HarvestedById", count, if crop then crop.produces else cropId)
	end)
	GameEvents.AnimalProduced:Connect(function(player, productId, count)
		increment(player, "ProducedById", count, productId)
	end)
	GameEvents.ItemPlaced:Connect(function(player)
		increment(player, "Placed", 1)
	end)
	GameEvents.ItemBought:Connect(function(player)
		increment(player, "Bought", 1)
	end)

	PacketGuard.connect(RequestStatsData, "RequestStatsData", REQUEST_GAP, function(player)
		self:SendUpdate(player)
	end)
	PlayerProfile.OnLoaded(function(player)
		self:CheckBadges(player)
	end)
	Players.PlayerRemoving:Connect(function(player)
		attemptedBadges[player] = nil
	end)
end

return StatsService
