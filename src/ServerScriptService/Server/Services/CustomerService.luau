--!strict
-- Customer bookkeeping for the restaurant sim: who sits where and in what state, mirrored to the owner's client.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local TimerKit = require(ReplicatedStorage.Shared.Util.TimerKit)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local Economy = require(ReplicatedStorage.Shared.Util.Economy)

local CustomerSpawned = Packet("CustomerSpawned", Packet.Any)
local CustomerStateChanged = Packet("CustomerStateChanged", Packet.Any)
local CustomerDespawned = Packet("CustomerDespawned", Packet.Any)

export type CustomerType = GameEvents.CustomerType

-- Seated: waiting to order. Ordered: waiting for food. Eating: served, pays when eatEndsAt passes.
export type CustomerState = "Seated" | "Ordered" | "Eating"

export type Customer = {
	uid: string,
	customerType: CustomerType,
	seatUid: string,
	recipeId: string?,
	state: CustomerState,
	arrivedAt: number,
	patienceEndsAt: number,
	eatEndsAt: number?,
}

local CustomerService = {}

local customers: { [Player]: { [string]: Customer } } = {}
local rolls = Random.new()
local nextId = 0

local function rankIndex(player: Player): number
	local ok, index = pcall(function()
		return Loader.RankService:GetRankIndex(player)
	end)
	return if ok and type(index) == "number" then index else 1
end

function CustomerService:PickCustomerType(player: Player): CustomerType
	return Economy.PickCustomerType(rankIndex(player), rolls:NextNumber(), rolls:NextNumber()) :: CustomerType
end

function CustomerService:View(customer: Customer): { [string]: any }
	return {
		uid = customer.uid,
		customerType = customer.customerType,
		seatUid = customer.seatUid,
		recipeId = customer.recipeId,
		state = customer.state,
		patienceEndsAt = customer.patienceEndsAt,
		eatEndsAt = customer.eatEndsAt,
	}
end

function CustomerService:Spawn(player: Player, customerType: CustomerType, seatUid: string): Customer
	nextId += 1
	local now = TimerKit.Now()
	local customer: Customer = {
		uid = ("c%d"):format(nextId),
		customerType = customerType,
		seatUid = seatUid,
		state = "Seated",
		arrivedAt = now,
		patienceEndsAt = now + Economy.Patience(customerType),
	}
	local playerCustomers = customers[player] or {}
	customers[player] = playerCustomers
	playerCustomers[customer.uid] = customer
	GameEvents.CustomerArrived:Fire(player, customerType)
	CustomerSpawned:FireClient(player, self:View(customer))
	return customer
end

function CustomerService:SetState(
	player: Player,
	uid: string,
	state: CustomerState,
	recipeId: string?,
	patienceEndsAt: number?,
	eatEndsAt: number?
)
	local customer = self:GetCustomer(player, uid)
	if not customer then
		return
	end
	customer.state = state
	customer.recipeId = recipeId or customer.recipeId
	customer.patienceEndsAt = patienceEndsAt or customer.patienceEndsAt
	customer.eatEndsAt = eatEndsAt
	CustomerStateChanged:FireClient(player, self:View(customer))
end

function CustomerService:Despawn(player: Player, uid: string, reason: string)
	local playerCustomers = customers[player]
	if not playerCustomers or not playerCustomers[uid] then
		return
	end
	playerCustomers[uid] = nil
	if player.Parent then
		CustomerDespawned:FireClient(player, { uid = uid, reason = reason })
	end
end

function CustomerService:DespawnAll(player: Player, reason: string)
	for uid in pairs(customers[player] or {}) do
		self:Despawn(player, uid, reason)
	end
end

function CustomerService:GetCustomer(player: Player, uid: string): Customer?
	local playerCustomers = customers[player]
	return playerCustomers and playerCustomers[uid]
end

function CustomerService:GetCustomers(player: Player): { [string]: Customer }
	return customers[player] or {}
end

function CustomerService:GetAtSeat(player: Player, seatUid: string): Customer?
	for _, customer in pairs(customers[player] or {}) do
		if customer.seatUid == seatUid then
			return customer
		end
	end
	return nil
end

function CustomerService:GetCount(player: Player): number
	local count = 0
	for _ in pairs(customers[player] or {}) do
		count += 1
	end
	return count
end

function CustomerService:Init() end

function CustomerService:Start()
	Players.PlayerRemoving:Connect(function(player)
		customers[player] = nil
	end)
end

return CustomerService
