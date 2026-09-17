--!strict
-- Cash and Diamonds through one WalletKit wallet: Cash delegates to CashService, Diamonds live in the profile.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local PlayerProfile = require(ServerScriptService.Modules.PlayerProfile)
local WalletKit = require(ServerScriptService.Modules.WalletKit)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)

local CurrencyUpdate = Packet("CurrencyUpdate", Packet.Any)

local PUSH_DELAY = 0.1

export type Currency = GameEvents.Currency

local CurrencyService = {}

local wallet: WalletKit.Wallet
local pushScheduled: { [Player]: boolean } = {}

local function diamondBalance(player: Player): number?
	local data = PlayerProfile.Get(player)
	return if data then tonumber(data.Diamonds) or 0 else nil
end

function CurrencyService:GetWallet(): WalletKit.Wallet
	return wallet
end

function CurrencyService:Get(player: Player, currency: Currency): number
	return wallet:Get(player, currency)
end

function CurrencyService:CanAfford(player: Player, currency: Currency, amount: number): boolean
	return wallet:CanAfford(player, { [currency] = amount })
end

function CurrencyService:Grant(player: Player, currency: Currency, amount: number, source: string): boolean
	return wallet:Grant(player, currency, amount, source)
end

function CurrencyService:Spend(player: Player, currency: Currency, amount: number, reason: string): boolean
	return (wallet:Spend(player, { [currency] = amount }, reason))
end

function CurrencyService:SpendCost(player: Player, cost: WalletKit.Cost, reason: string): (boolean, string?)
	return wallet:Spend(player, cost, reason)
end

function CurrencyService:GetDiamonds(player: Player): number
	return self:Get(player, "Diamonds")
end

function CurrencyService:AddDiamonds(player: Player, amount: number, source: string): boolean
	return self:Grant(player, "Diamonds", amount, source)
end

function CurrencyService:SpendDiamonds(player: Player, amount: number, reason: string): boolean
	return self:Spend(player, "Diamonds", amount, reason)
end

function CurrencyService:PushUpdate(player: Player)
	if pushScheduled[player] then
		return
	end
	pushScheduled[player] = true
	task.delay(PUSH_DELAY, function()
		pushScheduled[player] = nil
		if PlayerProfile.IsLoaded(player) then
			CurrencyUpdate:FireClient(player, { cash = self:Get(player, "Cash"), diamonds = self:Get(player, "Diamonds") })
		end
	end)
end

function CurrencyService:Init()
	wallet = WalletKit.new({
		name = "Currency",
		currencies = {
			Cash = {
				get = function(player)
					return if PlayerProfile.IsLoaded(player) then Loader.CashService:GetCash(player) else nil
				end,
				add = function(player, amount, source)
					return Loader.CashService:AddCash(player, amount, false, false, source) == true
				end,
				remove = function(player, amount)
					return Loader.CashService:DeductCash(player, amount) == true
				end,
			},
			Diamonds = {
				get = diamondBalance,
				add = function(player, amount, source)
					if diamondBalance(player) == nil then
						return false
					end
					Loader.DataManager:AdjustValue(player, "Diamonds", amount)
					GameEvents.DiamondsEarned:Fire(player, amount, source)
					return true
				end,
				remove = function(player, amount)
					local balance = diamondBalance(player)
					if balance == nil or balance < amount then
						return false
					end
					Loader.DataManager:AdjustValue(player, "Diamonds", -amount)
					return true
				end,
			},
		},
	})
end

function CurrencyService:Start()
	Loader.DataManager.Changed:Connect(function(player: Player, path: string)
		if path == "Cash" or path == "Diamonds" then
			self:PushUpdate(player)
		end
	end)
	PlayerProfile.OnLoaded(function(player)
		self:PushUpdate(player)
	end)
	Players.PlayerRemoving:Connect(function(player)
		pushScheduled[player] = nil
	end)
end

return CurrencyService
