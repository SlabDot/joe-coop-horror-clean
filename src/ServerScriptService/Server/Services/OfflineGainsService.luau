--!strict
-- Offline earnings: on join, pays what the staffed truck would have earned while away (capped), as claimable PendingCash.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local PacketGuard = require(ServerScriptService.Modules.PacketGuard)
local PlayerProfile = require(ServerScriptService.Modules.PlayerProfile)
local Stations = require(ServerScriptService.Modules.Stations)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local Recipes = require(ReplicatedStorage.Shared.Config.Recipes)
local Ingredients = require(ReplicatedStorage.Shared.Config.Ingredients)
local Economy = require(ReplicatedStorage.Shared.Util.Economy)

local OfflineData = Packet("OfflineData", Packet.Any)
local ClaimOffline = Packet("ClaimOffline", Packet.Any)
local RequestOfflineData = Packet("RequestOfflineData", Packet.Any)
local OfflineSummary = Packet("OfflineSummary", Packet.Any)

local SECONDS_PER_HOUR = 3600
local REQUEST_GAP = 5
local CLAIM_GAP = 1
local OFFLINE_CUSTOMER = "Normal"
-- A waiter spends one job taking the order and one serving it.
local WAITER_JOBS_PER_CUSTOMER = 2

export type AutomatedRate = {
	cashPerSecond: number,
	servedPerSecond: number,
	-- Which stage limits throughput, for the welcome-back popup and tuning.
	bottleneck: string,
}

local OfflineGainsService = {}

local SEAT_KINDS: { [string]: boolean } = {}
for _, kind in ipairs(GameConfig.Restaurant.SeatKinds) do
	SEAT_KINDS[kind] = true
end

local function service(name: string): any
	return (Loader :: any)[name]
end

local function safeNumber(read: () -> any, fallback: number): number
	local ok, value = pcall(read)
	return if ok and type(value) == "number" then value else fallback
end

-- The fridge can't restock while nobody is playing, so offline only sells recipes made from free Base ingredients.
local function offlineRecipes(): { Recipes.Recipe }
	local list = {}
	for _, recipe in pairs(Recipes) do
		local free = true
		for ingredientId in pairs(recipe.ingredients) do
			local ingredient = Ingredients[ingredientId]
			if not ingredient or ingredient.source ~= "Base" then
				free = false
				break
			end
		end
		if free and not recipe.requires.appliance then
			table.insert(list, recipe)
		end
	end
	return list
end

local function staffRate(player: Player, role: string): number
	local ok, entry = pcall(function()
		return service("StaffService"):GetStaff(player, role)
	end)
	if not ok or type(entry) ~= "table" or entry.count < 1 then
		return 0
	end
	return Economy.JobsPerSecond(role, entry.level, entry.count)
end

local function limit(candidates: { { name: string, rate: number } }): (number, string)
	local best, name = math.huge, "None"
	for _, candidate in ipairs(candidates) do
		if candidate.rate < best then
			best, name = candidate.rate, candidate.name
		end
	end
	return math.max(0, best), name
end

function OfflineGainsService:GetAutomatedRate(player: Player): AutomatedRate
	local recipes = offlineRecipes()
	local cookingLevel = safeNumber(function()
		return service("SkillService"):GetLevel(player, "Cooking")
	end, 1)
	local serviceLevel = safeNumber(function()
		return service("SkillService"):GetLevel(player, "Service")
	end, 1)
	local rank = safeNumber(function()
		return service("RankService"):GetRankIndex(player)
	end, 1)

	local stoveSpeed, stoves, sinkThroughput, sinkCapacity, seats = 0, 0, 0, 0, 0
	for _, station in ipairs(Stations.List(player)) do
		local stats = station.item.stats
		if station.item.kind == "Stove" then
			stoves += 1
			stoveSpeed = math.max(stoveSpeed, stats.cookSpeed or 1)
		elseif station.item.kind == "Sink" or station.item.kind == "Dishwasher" then
			sinkThroughput += (stats.washSpeed or 1) / GameConfig.Restaurant.WashSecondsPerDish
			sinkCapacity = math.max(sinkCapacity, stats.dishCapacity or 1)
		elseif SEAT_KINDS[station.item.kind] then
			seats += math.max(1, stats.seats or 1)
		end
	end
	if #recipes == 0 or stoves == 0 or seats == 0 then
		return { cashPerSecond = 0, servedPerSecond = 0, bottleneck = "NoRestaurant" }
	end

	local cookSeconds, saleValue = 0, 0
	for _, recipe in ipairs(recipes) do
		cookSeconds += Economy.CookTime(recipe, cookingLevel, stoveSpeed)
		local sale = Economy.SaleValue(recipe, OFFLINE_CUSTOMER)
		saleValue += sale + Economy.Tip(sale, OFFLINE_CUSTOMER, serviceLevel)
	end
	cookSeconds /= #recipes
	saleValue /= #recipes

	local served, bottleneck = limit({
		{ name = "Arrivals", rate = Economy.ArrivalsPerSecond(rank) },
		{ name = "Chef", rate = math.min(staffRate(player, "Chef"), stoves / math.max(cookSeconds, 0.01)) },
		{ name = "Waiter", rate = staffRate(player, "Waiter") / WAITER_JOBS_PER_CUSTOMER },
		{ name = "Seats", rate = seats / (GameConfig.Restaurant.EatSeconds + cookSeconds) },
		{ name = "Cleaner", rate = math.min(staffRate(player, "Cleaner") * sinkCapacity, sinkThroughput) },
	})
	return { cashPerSecond = served * saleValue, servedPerSecond = served, bottleneck = bottleneck }
end

-- Adds this absence's earnings to any unclaimed PendingCash and shows the popup.
function OfflineGainsService:_compute(player: Player)
	local offline = GameConfig.Offline
	local data = PlayerProfile.Get(player)
	if not offline.Enabled or not data then
		return
	end
	local last = tonumber(data.LastTimeLeaved) or 0
	local seconds = os.time() - last
	if last <= 0 or seconds < offline.MinSecondsToShow then
		return
	end

	local rate: AutomatedRate = self:GetAutomatedRate(player)
	local amount = Economy.OfflineEarnings(rate.cashPerSecond, seconds)
	if type(data.GamePasses) == "table" and data.GamePasses.DoubleOffline == true then
		amount *= 2
	end
	if amount <= 0 then
		return
	end
	local counted = math.min(seconds, offline.MaxHours * SECONDS_PER_HOUR)
	local pending = (tonumber(data.PendingCash) or 0) + amount
	Loader.DataManager:SetValue(player, "PendingCash", pending)
	OfflineData:FireClient(player, { amount = pending })
	OfflineSummary:FireClient(player, {
		seconds = counted,
		cash = amount,
		served = math.floor(rate.servedPerSecond * counted * offline.Rate),
		bottleneck = rate.bottleneck,
	})
end

function OfflineGainsService:Claim(player: Player): number
	local data = PlayerProfile.Get(player)
	local amount = if data then math.floor(tonumber(data.PendingCash) or 0) else 0
	if amount <= 0 then
		return 0
	end
	Loader.DataManager:SetValue(player, "PendingCash", 0)
	Loader.CashService:AddCash(player, amount, false, false, "Offline")
	local Analytics = Loader.AnalyticsService
	if Analytics then
		pcall(function()
			Analytics:LogCashSource(player, amount, "Offline")
		end)
	end
	return amount
end

function OfflineGainsService:Init() end

function OfflineGainsService:Start()
	PacketGuard.connect(ClaimOffline, "ClaimOffline", CLAIM_GAP, function(player)
		self:Claim(player)
	end)
	PacketGuard.connect(RequestOfflineData, "RequestOfflineData", REQUEST_GAP, function(player)
		local data = PlayerProfile.Get(player)
		local pending = if data then tonumber(data.PendingCash) or 0 else 0
		if pending > 0 then
			OfflineData:FireClient(player, { amount = pending })
		end
	end)
	PlayerProfile.OnLoaded(function(player)
		self:_compute(player)
	end)
end

return OfflineGainsService
