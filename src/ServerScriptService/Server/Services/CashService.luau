--!strict
--[[
	CashService (server) — ModuleLoader port/rewrite.
	Single source of truth for granting / spending soft currency. Applies the
	stacking earnings multiplier (premium, boosts, friends, event multiplier)
	when asked.

	API (matches the contract the other services rely on):
		:GetCash(player)                         -> number
		:GetMultiplier(player)                   -> number
		:AddCash(player, amount, applyMult?, silent?, source?) -> ok, finalAmount
		:DeductCash(player, amount)              -> bool
		:CanAfford(player, amount)               -> bool

	All optional cross-service multipliers are read defensively — missing
	services simply contribute x1.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local OpenCashStorePacket = Packet("OpenCashStore", Packet.Any)

local CashService = {}

-- Monetization funnel: when a player tries to buy something they can't afford,
-- pop the Robux cash store right in their face so they can top up. Debounced so a
-- burst of failed checks doesn't spam the screen.
local PROMPT_STORE_COOLDOWN = 2.5
local lastStorePrompt: { [Player]: number } = {}

function CashService:PromptStore(player: Player)
	if not player or not player.Parent then return end
	local now = os.clock()
	if lastStorePrompt[player] and (now - lastStorePrompt[player]) < PROMPT_STORE_COOLDOWN then
		return
	end
	lastStorePrompt[player] = now
	pcall(function() OpenCashStorePacket:FireClient(player, {}) end)
end

-- Dev/test "unlimited money" (GameConfig.Debug.UnlimitedMoney): grant a huge
-- balance on data-load and treat every spend as free.
local UNLIMITED_AMOUNT = 1e12
local function unlimitedMoney(): boolean
	return GameConfig.Debug ~= nil and GameConfig.Debug.UnlimitedMoney == true
end

local DataManager: any
local BoostService: any
local FriendBoostService: any
local MonetizationService: any

local BASE_MULTIPLIER = 1

local function ready(player: Player): boolean
	return player ~= nil and player.Parent ~= nil and player:GetAttribute("DataLoaded") == true
end

local function getMultiplier(player: Player): number
	if not ready(player) then return BASE_MULTIPLIER end
	DataManager = DataManager or Loader.DataManager
	local m = BASE_MULTIPLIER

	-- Persistent stacking cash boost (set by other services / products).
	if DataManager then
		local cashBoost = DataManager:GetValue(player, "CashBoost")
		if typeof(cashBoost) == "number" and cashBoost > 1 then
			m *= cashBoost
		end
	end

	-- Premium membership.
	if player.MembershipType == Enum.MembershipType.Premium then
		m *= 1.25
	end

	-- Timed boosts (active item boosts).
	BoostService = BoostService or Loader.BoostService
	if BoostService and typeof(BoostService.GetCashMultiplier) == "function" then
		local ok, val = pcall(function() return BoostService:GetCashMultiplier(player) end)
		if ok and typeof(val) == "number" and val > 0 then m *= val end
	end

	-- Friend boost.
	FriendBoostService = FriendBoostService or Loader.FriendBoostService
	if FriendBoostService and typeof(FriendBoostService.GetMultiplier) == "function" then
		local ok, val = pcall(function() return FriendBoostService:GetMultiplier(player) end)
		if ok and typeof(val) == "number" and val > 0 then m *= val end
	end

	-- Admin/event server-wide multiplier.
	local eventBoost = workspace:GetAttribute("EventCashMultiplier")
	if typeof(eventBoost) == "number" and eventBoost > 1 then
		m *= eventBoost
	end

	return m
end

function CashService:GetCash(player: Player): number
	DataManager = DataManager or Loader.DataManager
	if not DataManager then return 0 end
	return DataManager:GetValue(player, "Cash") or 0
end

function CashService:GetMultiplier(player: Player): number
	return getMultiplier(player)
end

function CashService:AddCash(player: Player, amount: number, applyMultiplier: boolean?, silent: boolean?, source: string?)
	if not ready(player) then return false end
	if typeof(amount) ~= "number" or amount <= 0 then return false end
	DataManager = DataManager or Loader.DataManager
	if not DataManager then return false end

	local final = math.floor(amount)
	if applyMultiplier then
		final = math.floor(amount * getMultiplier(player))
	end

	if silent then player:SetAttribute("SilentCash", true) end
	DataManager:AdjustValue(player, "Cash", final)
	if silent then player:SetAttribute("SilentCash", false) end
	GameEvents.CashEarned:Fire(player, final, source or "Unknown")

	return true, final
end

function CashService:DeductCash(player: Player, amount: number): boolean
	if not ready(player) then return false end
	if typeof(amount) ~= "number" or amount <= 0 then return false end
	if unlimitedMoney() then return true end -- spends are free while unlimited
	if self:GetCash(player) < amount then return false end
	DataManager = DataManager or Loader.DataManager
	if not DataManager then return false end
	DataManager:AdjustValue(player, "Cash", -math.floor(amount))
	return true
end

function CashService:CanAfford(player: Player, amount: number): boolean
	if unlimitedMoney() then return true end
	return self:GetCash(player) >= amount
end

-- Tops a player up to the unlimited balance once their data has loaded.
function CashService:_grantUnlimited(player: Player)
	if not unlimitedMoney() then return end
	task.spawn(function()
		while player.Parent and player:GetAttribute("DataLoaded") ~= true do
			task.wait(0.1)
		end
		if not player.Parent then return end
		DataManager = DataManager or Loader.DataManager
		if DataManager and (self:GetCash(player) < UNLIMITED_AMOUNT) then
			DataManager:SetValue(player, "Cash", UNLIMITED_AMOUNT)
		end
	end)
end

function CashService:Init()
	DataManager = Loader.DataManager
end

function CashService:Start()
	DataManager = DataManager or Loader.DataManager
	BoostService = Loader.BoostService
	FriendBoostService = Loader.FriendBoostService
	MonetizationService = Loader.MonetizationService

	if unlimitedMoney() then
		Players.PlayerAdded:Connect(function(player)
			self:_grantUnlimited(player)
		end)
		for _, player in ipairs(Players:GetPlayers()) do
			self:_grantUnlimited(player)
		end
	end

	-- Drop the store-prompt cooldown stamp when a player leaves.
	Players.PlayerRemoving:Connect(function(player)
		lastStorePrompt[player] = nil
	end)
end

return CashService
