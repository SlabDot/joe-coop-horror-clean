--!strict
--[[
	MonetizationService (server) — ModuleLoader. Gamepass ownership + cash
	multiplier, MarketplaceService.ProcessReceipt for all dev products (cash packs,
	offline multiplier, items, tip jar tiers, boost tiers), and client prompt
	requests. Mock ids (0) are inert: prompts -> "Coming soon!" Notify, receipts
	ignored.
--]]

local Players = game:GetService("Players")
local MarketplaceService = game:GetService("MarketplaceService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local PremiumConfig = require(ReplicatedStorage.Shared.Config.PremiumShopConfig)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local Monetization = require(ReplicatedStorage.Shared.Config.Monetization)

-- DEV: grant Robux items for free when they have no real dev-product id yet.
local FAKE_PURCHASES = (GameConfig.Monetization and GameConfig.Monetization.FakePurchases) == true

local MonetizationService = {}
MonetizationService._owns = {} :: { [number]: { [string]: boolean } }

local productIdToKey: { [number]: string } = {}
local productIdToItem: { [number]: string } = {}
local productIdToTipJarTier: { [number]: number } = {}

local PromptProductPacket
local PromptGamepassPacket
local NotifyPacket

local function notify(player: Player, text: string, kind: string?)
	if NotifyPacket then NotifyPacket:FireClient(player, { text = text, kind = kind }) end
end

-- Persist a gamepass perk into profile.Data.GamePasses[DataKey] so perk consumers
-- that read the saved profile see ownership immediately and forever. We only ever
-- WRITE true here — gamepasses can't be revoked, so this never needs to clear, and
-- never clobbers a freshly-granted pass.
function MonetizationService:_persistPass(player: Player, dataKey: string?)
	if not dataKey then return end
	local DataManager = self.DataManager or Loader.DataManager
	if not DataManager then return end
	local passes = DataManager:GetValue(player, "GamePasses")
	if type(passes) ~= "table" then passes = {} end
	if passes[dataKey] == true then return end
	passes[dataKey] = true
	DataManager:SetValue(player, "GamePasses", passes)
end

function MonetizationService:_refresh(player: Player)
	if not player then return end
	local owned = {}
	-- DEV (FakePurchases): gamepasses are granted via the fake-buy path and stored in
	-- the profile. Derive ownership ONLY from the profile here — never re-query
	-- Marketplace and never re-persist — so an admin /reset (which wipes
	-- profile.GamePasses) actually clears them instead of them snapping back to the
	-- tester's real ownership. Prod path below queries Marketplace as normal.
	if FAKE_PURCHASES then
		-- _refresh fires on PlayerAdded; the profile may not be loaded yet. Wait for
		-- DataLoaded so persisted fake-buys from a prior session are reflected.
		if not player:GetAttribute("DataLoaded") then
			local t = 0
			while player.Parent and not player:GetAttribute("DataLoaded") and t < 15 do
				task.wait(0.1); t += 0.1
			end
			if not player.Parent then return end
		end
		local DataManager = self.DataManager or Loader.DataManager
		local passes = DataManager and DataManager:GetValue(player, "GamePasses")
		if type(passes) ~= "table" then passes = {} end
		for passKey, pass in pairs(PremiumConfig.GamePasses) do
			owned[passKey] = passes[pass.DataKey] == true
		end
		self._owns[player.UserId] = owned
		return
	end
	for passKey, pass in pairs(PremiumConfig.GamePasses) do
		if pass.Id and pass.Id > 0 then
			local ok, result = pcall(function()
				return MarketplaceService:UserOwnsGamePassAsync(player.UserId, pass.Id)
			end)
			owned[passKey] = (ok and result) == true
		else
			owned[passKey] = false
		end
		-- Mirror real ownership into the saved profile so perks gated on
		-- profile.Data.GamePasses activate on join and after a mid-session buy.
		if owned[passKey] then self:_persistPass(player, pass.DataKey) end
	end
	self._owns[player.UserId] = owned
end

function MonetizationService:OwnsGamepass(player: Player, key: string): boolean
	if not player then return false end
	local owned = self._owns[player.UserId]
	return owned ~= nil and owned[key] == true
end

function MonetizationService:GetGamepassCashMult(player: Player): number
	local mult = 1
	if not player then return mult end
	local owned = self._owns[player.UserId]
	if not owned then return mult end
	for passKey, pass in pairs(PremiumConfig.GamePasses) do
		if owned[passKey] and pass.CashMultiplier then mult *= pass.CashMultiplier end
	end
	return mult
end

function MonetizationService:_grantProduct(player: Player, key: string): boolean
	local product = PremiumConfig.Products[key]
	if not product then return false end
	local CashService = self.CashService or Loader.CashService
	local DataManager = self.DataManager or Loader.DataManager
	if product.Grant and product.Grant.Cash and CashService then
		CashService:AddCash(player, product.Grant.Cash, false)
		-- Economy analytics: cash bought with Robux. Flagged IAP (not Gameplay) so the
		-- dashboard can separate "earned the economy" from "bought past it" — the two
		-- must never be summed into one income figure when tuning.
		local Analytics = Loader.AnalyticsService
		if Analytics then
			pcall(function() Analytics:LogCashSource(player, product.Grant.Cash, "RobuxCash:" .. tostring(key)) end)
		end
	end
	-- "Get x5 More!" — credit `Mult`× the pending offline cash and claim it now, then
	-- tell the client to close the OfflineEarnings popup (amount = 0 hides it).
	if product.Kind == "offlineMultiply" and DataManager then
		local mult = tonumber(product.Mult) or 2
		local pending = DataManager:GetValue(player, "PendingCash") or 0
		if pending > 0 then
			local granted = math.floor(pending * mult)
			if CashService then CashService:AddCash(player, granted, false) end
			-- Logged under Offline (it IS the offline stream) but with the ":x5" detail so
			-- the boosted claims can be told apart from ordinary ones.
			do
				local Analytics = Loader.AnalyticsService
				if Analytics then
					pcall(function() Analytics:LogCashSource(player, granted, "Offline:x" .. tostring(mult)) end)
				end
			end
			DataManager:SetValue(player, "PendingCash", 0)
			pcall(function() Packet("OfflineData"):FireClient(player, { amount = 0 }) end)
		end
	end
	return true
end

-- Grant a tip-jar tier (own + persist + refresh the jar visuals on the plot). Only
-- moves the tier UP, so re-buying or an out-of-order receipt can't downgrade.
function MonetizationService:_grantTipJar(player: Player, tier: number): boolean
	local DataManager = self.DataManager or Loader.DataManager
	if not DataManager then return false end
	local current = tonumber(DataManager:GetValue(player, "TipJarTier")) or 0
	if tier > current then
		DataManager:SetValue(player, "TipJarTier", tier)
	end
	local TipJarService = Loader.TipJarService
	if TipJarService and typeof(TipJarService.Refresh) == "function" then
		pcall(function() TipJarService:Refresh(player) end)
	end
	local info = Monetization.TipJars and Monetization.TipJars[tier]
	notify(player, "Unlocked " .. ((info and info.displayName) or "Tip Jar") .. "!", "success")
	return true
end

-- Prompt the Robux purchase for a tip-jar tier. Real id → MarketplaceService prompt;
-- mock id (0) → dev free-grant under FakePurchases; otherwise "Coming soon".
function MonetizationService:PromptTipJar(player: Player, tier: number)
	local info = Monetization.TipJars and Monetization.TipJars[tier]
	if not info then notify(player, "Coming soon!", "info"); return end
	local pid = tonumber(info.id) or 0
	if pid > 0 then
		local ok, err = pcall(function() MarketplaceService:PromptProductPurchase(player, pid) end)
		if not ok then warn("[MonetizationService] tip jar prompt failed: " .. tostring(err)) notify(player, "Something went wrong.", "error") end
	elseif FAKE_PURCHASES then
		self:_grantTipJar(player, tier)
	else
		notify(player, "Coming soon!", "info")
	end
end

function MonetizationService:_grantItem(player: Player, itemId: string): boolean
	local ItemService = self.ItemService or Loader.ItemService
	if ItemService and ItemService.GrantBoost then
		return ItemService:GrantBoost(player, itemId) ~= false
	end
	return false
end

function MonetizationService:_processReceipt(receiptInfo: any)
	local player = Players:GetPlayerByUserId(receiptInfo.PlayerId)
	if not player then return Enum.ProductPurchaseDecision.NotProcessedYet end
	local pid = receiptInfo.ProductId
	local granted = false
	local ok, err = pcall(function()
		if productIdToKey[pid] then granted = self:_grantProduct(player, productIdToKey[pid])
		elseif productIdToTipJarTier[pid] then granted = self:_grantTipJar(player, productIdToTipJarTier[pid])
		elseif productIdToItem[pid] then granted = self:_grantItem(player, productIdToItem[pid])
		else
			-- Progressive Cash/People boost tiers.
			local BoostService = self.BoostService or Loader.BoostService
			if BoostService and typeof(BoostService.GrantByProductId) == "function" then
				granted = BoostService:GrantByProductId(player, pid)
			end
		end
	end)
	if not ok then warn("[MonetizationService] grant error: " .. tostring(err)) return Enum.ProductPurchaseDecision.NotProcessedYet end
	if granted then return Enum.ProductPurchaseDecision.PurchaseGranted end
	return Enum.ProductPurchaseDecision.NotProcessedYet
end

-- Which dev product a PromptProduct payload means. Kind-tagged shapes are matched
-- first; a bare `key` is the fallback, because a kind-tagged payload can also carry a
-- `key` and would otherwise be misread as a consumable.
function MonetizationService:_resolveProductId(data: any): number
	if type(data) ~= "table" then return 0 end
	if data.kind == "item" and data.id then
		return (PremiumConfig.ItemProducts or {})[data.id] or 0
	end
	if data.key then
		local product = PremiumConfig.Products[data.key]
		return (product and product.Id) or 0
	end
	return 0
end

-- DEV "fake purchase": grant a Robux product for free when it has no real
-- dev-product id yet. Mirrors the receipt grant routing in _processReceipt.
function MonetizationService:_fakeGrant(player: Player, data: any): boolean
	if type(data) ~= "table" then return false end
	if data.kind == "item" and data.id then return self:_grantItem(player, data.id) end
	if data.key then return self:_grantProduct(player, data.key) end
	return false
end

-- Progressive boost purchase: the product to prompt depends on the player's
-- CURRENT tier, so it can't go through the static _resolveProductId map.
function MonetizationService:_onPromptBoost(player: Player, boostName: string)
	local BoostService = self.BoostService or Loader.BoostService
	if not BoostService then notify(player, "Something went wrong.", "error"); return end
	local tier = BoostService:GetNextTier(player, boostName)
	if not tier then notify(player, "Already maxed out!", "info"); return end
	-- DEV: when FakePurchases is on, grant the next tier free even if it has a real
	-- product id, so the whole upgrade loop is testable in Studio.
	if FAKE_PURCHASES then
		local applied = BoostService:ApplyTier(player, boostName, tier.Multiplier)
		if applied then
			notify(player, ("%dx boost! (dev free)"):format(tier.Multiplier), "success")
		else
			notify(player, "Already maxed out!", "info")
		end
	elseif tier.DevProductId and tier.DevProductId > 0 then
		local ok, err = pcall(function() MarketplaceService:PromptProductPurchase(player, tier.DevProductId) end)
		if not ok then warn("[MonetizationService] boost prompt failed: " .. tostring(err)) notify(player, "Something went wrong.", "error") end
	else
		notify(player, "Coming soon!", "info")
	end
end

function MonetizationService:_onPromptProduct(player: Player, data: any)
	if type(data) == "table" and data.kind == "boost" and data.boost then
		return self:_onPromptBoost(player, data.boost)
	end
	local productId = self:_resolveProductId(data)
	if productId and productId > 0 then
		local ok, err = pcall(function() MarketplaceService:PromptProductPurchase(player, productId) end)
		if not ok then warn("[MonetizationService] product prompt failed: " .. tostring(err)) notify(player, "Something went wrong.", "error") end
	elseif FAKE_PURCHASES then
		-- No real product id yet → simulate a successful purchase so the whole shop
		-- is exercisable before dev products are published.
		local ok, granted = pcall(function() return self:_fakeGrant(player, data) end)
		if ok and granted then
			notify(player, "Purchased! (dev free)", "success")
		else
			notify(player, "Coming soon!", "info")
		end
	else
		notify(player, "Coming soon!", "info")
	end
end

function MonetizationService:_onPromptGamepass(player: Player, data: any)
	local key = type(data) == "table" and data.key or nil
	local pass = key and PremiumConfig.GamePasses[key]
	local id = (pass and pass.Id) or 0
	-- ⚠️ FakePurchases is checked BEFORE the id, not after: Studio cannot complete a
	-- real Robux purchase, so checking the id first made the dev grant unreachable for
	-- every pass that has one. FakePurchases is false in production.
	if FAKE_PURCHASES and key and pass then
		local owned = self._owns[player.UserId]
		if not owned then owned = {}; self._owns[player.UserId] = owned end
		owned[key] = true
		self:_persistPass(player, pass.DataKey)
		notify(player, "Unlocked! (dev free)", "success")
		return
	end
	if id > 0 then
		local ok, err = pcall(function() MarketplaceService:PromptGamePassPurchase(player, id) end)
		if not ok then warn("[MonetizationService] gamepass prompt failed: " .. tostring(err)) notify(player, "Something went wrong.", "error") end
	else
		notify(player, "Coming soon!", "info")
	end
end

function MonetizationService:_buildReverseMaps()
	for key, product in pairs(PremiumConfig.Products) do
		if product.Id and product.Id > 0 then productIdToKey[product.Id] = key end
	end
	for itemId, pid in pairs(PremiumConfig.ItemProducts or {}) do
		if pid and pid > 0 then productIdToItem[pid] = itemId end
	end
	for tier, info in pairs(Monetization.TipJars or {}) do
		local pid = tonumber(info.id) or 0
		if pid > 0 then productIdToTipJarTier[pid] = tier end
	end
end

function MonetizationService:Init()
	self.DataManager = Loader.DataManager
	self.CashService = Loader.CashService
	self.ItemService = Loader.ItemService
	self.BoostService = Loader.BoostService
end

function MonetizationService:Start()
	self:_buildReverseMaps()
	PromptProductPacket = Packet("PromptProduct")
	PromptGamepassPacket = Packet("PromptGamepass")
	NotifyPacket = Packet("Notify")
	MarketplaceService.ProcessReceipt = function(receiptInfo)
		return self:_processReceipt(receiptInfo)
	end
	PromptProductPacket.OnServerEvent:Connect(function(player, data)
		local ok, err = pcall(function() self:_onPromptProduct(player, data) end)
		if not ok then warn("[MonetizationService] PromptProduct error: " .. tostring(err)) end
	end)
	PromptGamepassPacket.OnServerEvent:Connect(function(player, data)
		local ok, err = pcall(function() self:_onPromptGamepass(player, data) end)
		if not ok then warn("[MonetizationService] PromptGamepass error: " .. tostring(err)) end
	end)
	MarketplaceService.PromptGamePassPurchaseFinished:Connect(function(player, _gamePassId, wasPurchased)
		if wasPurchased then task.spawn(function() self:_refresh(player) end) end
	end)
	for _, player in ipairs(Players:GetPlayers()) do
		task.spawn(function() self:_refresh(player) end)
	end
	Players.PlayerAdded:Connect(function(player)
		task.spawn(function() self:_refresh(player) end)
	end)
	Players.PlayerRemoving:Connect(function(player)
		self._owns[player.UserId] = nil
	end)
end

return MonetizationService
