--!strict
--[[
	ItemService (server) — consumable timed boosts. Buy with cash (BuyBoost) or
	Robux (Monetization -> GrantBoost). Active boosts multiply income
	(:GetBoostMultiplier) and persist as absolute expiry on
	profile.Data.ActiveBoosts = { [itemId] = expiresEpoch }.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)

local BuyBoostPacket = Packet("BuyBoost")
local BoostsChangedPacket = Packet("BoostsChanged")

-- Empty on purpose: the old boost catalog was removed and timed boosts return with
-- the M4 economy pass, so every lookup misses and nothing can be bought or granted.
local ITEM_BY_ID: { [string]: any } = {}

local ItemService = {}

local function dataReady(player: Player): boolean
	return player ~= nil and player:GetAttribute("DataLoaded") == true
end

function ItemService:_refs()
	return self.DataManager or Loader.DataManager, self.CashService or Loader.CashService
end

local function liveBoosts(data: any): ({ [string]: number }, boolean)
	if type(data.ActiveBoosts) ~= "table" then data.ActiveBoosts = {} end
	local now = os.time()
	local changed = false
	for id, expires in pairs(data.ActiveBoosts) do
		if type(expires) ~= "number" or expires <= now or not ITEM_BY_ID[id] then
			data.ActiveBoosts[id] = nil
			changed = true
		end
	end
	return data.ActiveBoosts, changed
end

local function snapshot(data: any): { [string]: number }
	local now = os.time()
	local out: { [string]: number } = {}
	local boosts = liveBoosts(data)
	for id, expires in pairs(boosts) do out[id] = math.max(0, expires - now) end
	return out
end

function ItemService:GetBoostMultiplier(player: Player): number
	local DataManager = self:_refs()
	if not DataManager then return 1 end
	local profile = DataManager:GetProfile(player)
	if not profile or not profile.Data then return 1 end
	local data = profile.Data
	local boosts, pruned = liveBoosts(data)
	local mult = 1
	for id in pairs(boosts) do
		local item = ITEM_BY_ID[id]
		if item and item.cashMultiplier then mult *= item.cashMultiplier end
	end
	if pruned then DataManager:SetValue(player, "ActiveBoosts", data.ActiveBoosts) end
	return mult
end

function ItemService:_activate(player: Player, item: any): boolean
	local DataManager = self:_refs()
	if not DataManager then return false end
	local profile = DataManager:GetProfile(player)
	if not profile or not profile.Data then return false end
	local data = profile.Data
	local boosts = liveBoosts(data)
	local base = math.max(os.time(), tonumber(boosts[item.id]) or 0)
	boosts[item.id] = base + (tonumber(item.duration) or 0)
	DataManager:SetValue(player, "ActiveBoosts", data.ActiveBoosts)
	BoostsChangedPacket:FireClient(player, { active = snapshot(data) })
	return true
end

function ItemService:GrantBoost(player: Player, itemId: string): boolean
	if type(itemId) ~= "string" then return false end
	local item = ITEM_BY_ID[itemId]
	if not item then return false end
	return self:_activate(player, item)
end

function ItemService:_onBuyBoost(player: Player, payload: any)
	if not dataReady(player) then return end
	if type(payload) ~= "table" then return end
	local itemId = payload.itemId
	if type(itemId) ~= "string" then return end
	local item = ITEM_BY_ID[itemId]
	if not item then return end
	local _, CashService = self:_refs()
	if not CashService then return end
	local cost = tonumber(item.cost) or 0
	if cost <= 0 then return end
	if not CashService:DeductCash(player, cost) then
		if typeof(CashService.PromptStore) == "function" then CashService:PromptStore(player) end
		return
	end
	-- Economy analytics: cash-bought boost/item sink, per item id (the item catalog is
	-- small and fixed — see the 100-sku note in AnalyticsService).
	do
		local Analytics = Loader.AnalyticsService
		if Analytics then
			pcall(function() Analytics:LogCashSink(player, cost, "Item:" .. tostring(itemId)) end)
		end
	end
	self:_activate(player, item)
end

function ItemService:Init()
	self.DataManager = Loader.DataManager
	self.CashService = Loader.CashService
end

function ItemService:Start()
	BuyBoostPacket.OnServerEvent:Connect(function(player, payload)
		local ok, err = pcall(function() self:_onBuyBoost(player, payload) end)
		if not ok then warn("[ItemService] BuyBoost error: " .. tostring(err)) end
	end)
end

return ItemService
