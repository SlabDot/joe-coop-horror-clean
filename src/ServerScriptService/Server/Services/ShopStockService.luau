--!strict
--[[
	ShopStockService (server) — per-player shop stock + restock.
	Holds an empty stock table until the M2 rotating shop fills it from
	Shared/Config/Items. Every id is unmanaged meanwhile, so HasStock/Consume
	always allow, and the restock timer still ticks so the client countdown works.

	PUBLIC API (Loader.ShopStockService):
		:HasStock(player, itemId)  -> boolean  (true for unmanaged ids)
		:Consume(player, itemId)   -> boolean  (false if out of stock)
		:GetSnapshot(player)       -> { stock = {[id]={cur,max}}, restockIn }
		:Push(player)              -> fire ShopStockUpdate to that player
		:ForceRestock(player)
--]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ServerScriptService = game:GetService("ServerScriptService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
local PacketGuard = require(ServerScriptService.Modules.PacketGuard)

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)

local ShopStockUpdate = Packet("ShopStockUpdate", Packet.Any)
local RequestShopStock = Packet("RequestShopStock", Packet.Any)
local RequestShopRestock = Packet("RequestShopRestock", Packet.Any)

local RESTOCK_INTERVAL = (GameConfig.Shops and GameConfig.Shops.RestockSeconds) or 300

local ShopStockService = {}

local stock: { [Player]: { [string]: { cur: number, max: number } } } = {}
local nextRestockAt: { [Player]: number } = {}

local function buildFor(player: Player)
	stock[player] = {}
	nextRestockAt[player] = os.time() + RESTOCK_INTERVAL
end

function ShopStockService:GetSnapshot(player: Player)
	local out = {}
	local s = stock[player]
	if s then
		for id, v in pairs(s) do
			out[id] = { cur = v.cur, max = v.max }
		end
	end
	local restockIn = math.max(0, (nextRestockAt[player] or os.time()) - os.time())
	return { stock = out, restockIn = restockIn }
end

function ShopStockService:Push(player: Player)
	if not player or not player.Parent then return end
	pcall(function()
		ShopStockUpdate:FireClient(player, self:GetSnapshot(player))
	end)
end

function ShopStockService:HasStock(player: Player, id: string): boolean
	local s = stock[player]
	if not s then return true end
	local v = s[id]
	if not v then return true end
	return v.cur > 0
end

function ShopStockService:Consume(player: Player, id: string): boolean
	local s = stock[player]
	if not s then return true end
	local v = s[id]
	if not v then return true end
	if v.cur <= 0 then return false end
	v.cur -= 1
	self:Push(player)
	return true
end

function ShopStockService:ForceRestock(player: Player)
	if not player then return end
	buildFor(player)
	self:Push(player)
end

function ShopStockService:Init() end

function ShopStockService:Start()
	local function onAdded(player: Player)
		buildFor(player)
		task.delay(2, function()
			if player.Parent then self:Push(player) end
		end)
	end
	Players.PlayerAdded:Connect(onAdded)
	for _, player in ipairs(Players:GetPlayers()) do
		onAdded(player)
	end

	Players.PlayerRemoving:Connect(function(player)
		stock[player] = nil
		nextRestockAt[player] = nil
	end)

	PacketGuard.connect(RequestShopStock, "RequestShopStock", 2, function(player)
		if not stock[player] then buildFor(player) end
		self:Push(player)
	end)

	-- Free restocks are a Studio test path only; live restocks come from the Robux
	-- product, so a client can't spam this for a free refresh.
	RequestShopRestock.OnServerEvent:Connect(function(player)
		if RunService:IsStudio() then
			self:ForceRestock(player)
		end
	end)

	task.spawn(function()
		while true do
			task.wait(1)
			local now = os.time()
			for _, player in ipairs(Players:GetPlayers()) do
				local due = nextRestockAt[player]
				if due and now >= due then
					buildFor(player)
					self:Push(player)
				end
			end
		end
	end)
end

return ShopStockService
