--!strict
--[[
	BoostService (server) — permanent boost tiers (CashBoost / PeopleBoost),
	ported onto the ModuleLoader framework. Tiers come from
	ReplicatedStorage.Shared.Config.BoostConfig (dev-product id -> {Multiplier, Price}).
	CashService:GetMultiplier folds in :GetCashMultiplier.

	profile.Data.CashBoost / .PeopleBoost are the current permanent multipliers
	(default 1). MonetizationService can call :GrantByProductId on a receipt.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
local BoostConfig = require(ReplicatedStorage.Shared.Config.BoostConfig)

local BoostService = {}

function BoostService:_dm()
	self.DataManager = self.DataManager or Loader.DataManager
	return self.DataManager
end

-- Mirror the current boost multipliers onto player attributes so the client
-- (Doubles buttons) can show the next purchasable tier without a round-trip.
function BoostService:_syncAttributes(player: Player)
	player:SetAttribute("CashBoost", self:GetCashMultiplier(player))
	player:SetAttribute("PeopleBoost", self:GetPeopleMultiplier(player))
end

function BoostService:GetCashMultiplier(player: Player): number
	local dm = self:_dm()
	local v = dm and dm:GetValue(player, "CashBoost")
	return (typeof(v) == "number" and v > 0) and v or 1
end

function BoostService:GetPeopleMultiplier(player: Player): number
	local dm = self:_dm()
	local v = dm and dm:GetValue(player, "PeopleBoost")
	return (typeof(v) == "number" and v > 0) and v or 1
end

-- The next purchasable tier for a boost ("CashBoost"/"PeopleBoost").
function BoostService:GetNextTier(player: Player, boostName: string)
	local dm = self:_dm()
	local current = (dm and dm:GetValue(player, boostName)) or 1
	if BoostConfig.GetNextTier then
		return BoostConfig.GetNextTier(boostName, current)
	end
	return nil
end

-- Apply a tier multiplier (only ever raises it). Returns true if changed.
function BoostService:ApplyTier(player: Player, boostName: string, multiplier: number): boolean
	if boostName ~= "CashBoost" and boostName ~= "PeopleBoost" then return false end
	if typeof(multiplier) ~= "number" then return false end
	local dm = self:_dm()
	if not dm then return false end
	local current = dm:GetValue(player, boostName) or 1
	if multiplier > current then
		dm:SetValue(player, boostName, multiplier)
		self:_syncAttributes(player)
		return true
	end
	return false
end

-- Grant from a developer-product receipt (MonetizationService can route here).
function BoostService:GrantByProductId(player: Player, productId: number): boolean
	if not BoostConfig.FindByProductId then return false end
	local boostName, tier = BoostConfig.FindByProductId(productId)
	if boostName and tier then
		return self:ApplyTier(player, boostName, tier.Multiplier)
	end
	return false
end

function BoostService:Init()
	self.DataManager = Loader.DataManager
end

-- Push the saved multipliers onto attributes once a player's data is ready.
local function syncSoon(self, player: Player)
	task.spawn(function()
		for _ = 1, 100 do
			if player.Parent == nil then return end
			if player:GetAttribute("DataLoaded") then
				self:_syncAttributes(player)
				return
			end
			task.wait(0.1)
		end
	end)
end

function BoostService:Start()
	Players.PlayerAdded:Connect(function(p) syncSoon(self, p) end)
	for _, p in ipairs(Players:GetPlayers()) do syncSoon(self, p) end
end

return BoostService
