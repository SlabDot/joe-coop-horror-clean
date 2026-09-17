--!strict
-- The restaurant sim (GDD §3): seats from placed furniture, arrivals by rank, orders, cooking, serving, paying, dishes.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local PacketGuard = require(ServerScriptService.Modules.PacketGuard)
local PlayerProfile = require(ServerScriptService.Modules.PlayerProfile)
local Stations = require(ServerScriptService.Modules.Stations)
local TimerKit = require(ReplicatedStorage.Shared.Util.TimerKit)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local Recipes = require(ReplicatedStorage.Shared.Config.Recipes)
local Economy = require(ReplicatedStorage.Shared.Util.Economy)

local RestaurantSnapshot = Packet("RestaurantSnapshot", Packet.Any)
local RequestRestaurantData = Packet("RequestRestaurantData", Packet.Any)
local TakeOrder = Packet("TakeOrder", Packet.Any)
local CookRecipe = Packet("CookRecipe", Packet.Any)
local PickUpPlate = Packet("PickUpPlate", Packet.Any)
local ServeSeat = Packet("ServeSeat", Packet.Any)
local CollectDishes = Packet("CollectDishes", Packet.Any)
local WashDishes = Packet("WashDishes", Packet.Any)
local CollectRegister = Packet("CollectRegister", Packet.Any)
local CollectTipJar = Packet("CollectTipJar", Packet.Any)
local CarryUpdate = Packet("CarryUpdate", Packet.Any)
local ActionResult = Packet("ActionResult", Packet.Any)
local EarnPopup = Packet("EarnPopup", Packet.Any)

local ACTION_GAP = 0.15
local REQUEST_GAP = 2
local PUSH_DELAY = 0.25
local MAX_UID_LENGTH = 64
local SEAT_SEPARATOR = "#"

export type CustomerType = GameEvents.CustomerType

export type Seat = {
	uid: string,
	itemUid: string,
	index: number,
	tableUid: string?,
}

export type TicketState = "Waiting" | "Cooking" | "Ready"

export type Ticket = {
	customerUid: string,
	seatUid: string,
	recipeId: string,
	stoveUid: string?,
	state: TicketState,
	orderedAt: number,
}

export type Carry = {
	kind: "Plate" | "Dishes",
	recipeId: string?,
	count: number,
}

type Sim = {
	seats: { [string]: Seat },
	tickets: { [string]: Ticket },
	arrivalBudget: number,
	register: number,
	tipJar: number,
	carry: Carry?,
}

local RestaurantService = {}

local SEAT_KINDS: { [string]: boolean } = {}
for _, kind in ipairs(GameConfig.Restaurant.SeatKinds) do
	SEAT_KINDS[kind] = true
end

local sims: { [Player]: Sim } = {}
local pushScheduled: { [Player]: boolean } = {}
local orderRandom = Random.new()

local function skillLevel(player: Player, skill: string): number
	local ok, level = pcall(function()
		return Loader.SkillService:GetLevel(player, skill)
	end)
	return if ok and type(level) == "number" then level else 1
end

local function rankIndex(player: Player): number
	local ok, index = pcall(function()
		return Loader.RankService:GetRankIndex(player)
	end)
	return if ok and type(index) == "number" then index else 1
end

local function tipJarMultiplier(player: Player): number
	local best = 1
	for _, station in ipairs(Stations.List(player, "TipJar")) do
		best = math.max(best, station.item.stats.tipMult or 1)
	end
	return best
end

local function sortedAttachments(model: Model?, name: string): { Attachment }
	local found = {}
	local primary = model and model.PrimaryPart
	if not primary then
		return found
	end
	for _, child in ipairs(primary:GetChildren()) do
		if child:IsA("Attachment") and child.Name == name then
			table.insert(found, child)
		end
	end
	-- Server and client must number a booth's seats the same way, so order by position.
	table.sort(found, function(a, b)
		local pa, pb = a.WorldPosition, b.WorldPosition
		return if pa.X ~= pb.X then pa.X < pb.X else pa.Z < pb.Z
	end)
	return found
end

function RestaurantService:StartSim(player: Player)
	sims[player] = { seats = {}, tickets = {}, arrivalBudget = 0, register = 0, tipJar = 0, carry = nil }
	self:RebuildSeats(player)
	CarryUpdate:FireClient(player, { holding = nil })
end

-- Unclaimed register cash is banked on the way out so leaving never loses a sale.
function RestaurantService:StopSim(player: Player)
	local sim = sims[player]
	sims[player] = nil
	pushScheduled[player] = nil
	if not sim then
		return
	end
	local owed = math.floor(sim.register + sim.tipJar)
	if owed > 0 then
		pcall(function()
			Loader.CashService:AddCash(player, owed, true, true, "Sale")
		end)
	end
	Loader.CustomerService:DespawnAll(player, "Closed")
end

function RestaurantService:RebuildSeats(player: Player)
	local sim = sims[player]
	if not sim then
		return
	end
	local tops: { { uid: string, position: Vector3 } } = {}
	for _, station in ipairs(Stations.List(player)) do
		if station.item.kind == "Table" or station.item.kind == "Counter" then
			local model = Stations.Model(player, station.uid)
			local top = sortedAttachments(model, "TableTop")[1]
			if top then
				table.insert(tops, { uid = station.uid, position = top.WorldPosition })
			end
		end
	end

	local nextSeats: { [string]: Seat } = {}
	for _, station in ipairs(Stations.List(player)) do
		if SEAT_KINDS[station.item.kind] then
			local attachments = sortedAttachments((Stations.Model(player, station.uid)), "Seat")
			local count = if #attachments > 0 then #attachments else math.max(1, station.item.stats.seats or 1)
			for index = 1, count do
				local uid = station.uid .. SEAT_SEPARATOR .. index
				local tableUid: string? = nil
				local attachment = attachments[index]
				if attachment then
					local bestDistance = GameConfig.Restaurant.SeatGroupRadius
					for _, top in ipairs(tops) do
						local distance = (top.position - attachment.WorldPosition).Magnitude
						if distance <= bestDistance then
							bestDistance = distance
							tableUid = top.uid
						end
					end
				end
				nextSeats[uid] = { uid = uid, itemUid = station.uid, index = index, tableUid = tableUid }
			end
		end
	end

	for uid in pairs(sim.seats) do
		if not nextSeats[uid] then
			local customer = Loader.CustomerService:GetAtSeat(player, uid)
			if customer then
				self:_removeCustomer(player, customer.uid, "SeatRemoved")
			end
			Loader.DishService:ClearSpot(player, uid)
		end
	end
	sim.seats = nextSeats
	self:_push(player)
end

function RestaurantService:RegisterItem(player: Player, _uid: string, _itemId: string, _model: Model?)
	self:RebuildSeats(player)
end

function RestaurantService:UnregisterItem(player: Player, _uid: string)
	self:RebuildSeats(player)
end

function RestaurantService:IsItemInUse(player: Player, uid: string): boolean
	local sim = sims[player]
	if sim then
		for seatUid, seat in pairs(sim.seats) do
			if seat.itemUid == uid and Loader.CustomerService:GetAtSeat(player, seatUid) then
				return true
			end
		end
	end
	return Loader.KitchenService:GetJob(player, uid) ~= nil or Loader.DishService:IsWashing(player, uid)
end

function RestaurantService:GetMenu(player: Player): { string }
	return Loader.KitchenService:GetMenu(player)
end

function RestaurantService:_freeSeats(player: Player, sim: Sim): { Seat }
	local free = {}
	for uid, seat in pairs(sim.seats) do
		if not Loader.CustomerService:GetAtSeat(player, uid) and not Loader.DishService:HasDirtyDishes(player, uid) then
			table.insert(free, seat)
		end
	end
	return free
end

function RestaurantService:GetFreeSeatCount(player: Player): number
	local sim = sims[player]
	return if sim then #self:_freeSeats(player, sim) else 0
end

function RestaurantService:GetTicket(player: Player, customerUid: string): Ticket?
	local sim = sims[player]
	return sim and sim.tickets[customerUid]
end

function RestaurantService:_removeCustomer(player: Player, customerUid: string, reason: string)
	local sim = sims[player]
	if sim then
		sim.tickets[customerUid] = nil
	end
	Loader.CustomerService:Despawn(player, customerUid, reason)
end

function RestaurantService:_pickRecipe(player: Player, customerType: CustomerType): string?
	local menu = Loader.KitchenService:GetMenu(player)
	local total = 0
	local weights = {}
	for i, recipeId in ipairs(menu) do
		weights[i] = Economy.OrderWeight(Recipes[recipeId], customerType)
		total += weights[i]
	end
	if total <= 0 then
		return nil
	end
	local cursor = orderRandom:NextNumber() * total
	for i, recipeId in ipairs(menu) do
		cursor -= weights[i]
		if cursor < 0 then
			return recipeId
		end
	end
	return menu[#menu]
end

function RestaurantService:_oldestTicket(sim: Sim, state: TicketState, recipeId: string?): Ticket?
	local oldest: Ticket? = nil
	for _, ticket in pairs(sim.tickets) do
		if ticket.state == state and (recipeId == nil or ticket.recipeId == recipeId) then
			if not oldest or ticket.orderedAt < oldest.orderedAt then
				oldest = ticket
			end
		end
	end
	return oldest
end

function RestaurantService:TakeOrder(player: Player, customerUid: string, _byStaff: boolean?): (boolean, string?)
	local sim = sims[player]
	local customer = Loader.CustomerService:GetCustomer(player, customerUid)
	if not sim or not customer or customer.state ~= "Seated" then
		return false, "NoOrder"
	end
	local recipeId = self:_pickRecipe(player, customer.customerType)
	if not recipeId then
		return false, "EmptyMenu"
	end
	local now = TimerKit.Now()
	sim.tickets[customerUid] = {
		customerUid = customerUid,
		seatUid = customer.seatUid,
		recipeId = recipeId,
		state = "Waiting",
		orderedAt = now,
	}
	Loader.CustomerService:SetState(player, customerUid, "Ordered", recipeId, now + Economy.Patience(customer.customerType))
	self:_push(player)
	return true
end

-- Cooks the oldest waiting order (optionally only one for recipeId); with no orders, cooks recipeId ahead of time.
function RestaurantService:CookOrder(player: Player, stoveUid: string, recipeId: string?, byStaff: boolean?): (boolean, string?)
	local sim = sims[player]
	if not sim then
		return false, "NotReady"
	end
	local ticket = self:_oldestTicket(sim, "Waiting", recipeId)
	local cookRecipe = if ticket then ticket.recipeId else recipeId
	if not cookRecipe then
		return false, "NoOrders"
	end
	local ok, reason = Loader.KitchenService:StartCook(player, stoveUid, cookRecipe, byStaff)
	if not ok then
		return false, reason
	end
	if ticket then
		ticket.state = "Cooking"
		ticket.stoveUid = stoveUid
	end
	self:_push(player)
	return true
end

function RestaurantService:GetCarry(player: Player): Carry?
	local sim = sims[player]
	return sim and sim.carry
end

function RestaurantService:SetCarry(player: Player, carry: Carry?)
	local sim = sims[player]
	if not sim then
		return
	end
	sim.carry = carry
	CarryUpdate:FireClient(player, { holding = carry })
	self:_push(player)
end

function RestaurantService:PickUpPlate(player: Player, stoveUid: string): (boolean, string?)
	local sim = sims[player]
	if not sim then
		return false, "NotReady"
	end
	if sim.carry then
		return false, "HandsFull"
	end
	local recipeId = Loader.KitchenService:PickUpPlate(player, stoveUid)
	if not recipeId then
		return false, "NotReady"
	end
	for _, ticket in pairs(sim.tickets) do
		if ticket.stoveUid == stoveUid then
			ticket.stoveUid = nil
		end
	end
	self:SetCarry(player, { kind = "Plate", recipeId = recipeId, count = 1 })
	return true
end

function RestaurantService:_serve(player: Player, sim: Sim, seatUid: string, recipeId: string?): (boolean, string?)
	local customer = Loader.CustomerService:GetAtSeat(player, seatUid)
	if not customer or customer.state ~= "Ordered" then
		return false, "NobodyWaiting"
	end
	if customer.recipeId ~= recipeId then
		return false, "WrongOrder"
	end
	sim.tickets[customer.uid] = nil
	local now = TimerKit.Now()
	Loader.CustomerService:SetState(player, customer.uid, "Eating", nil, customer.patienceEndsAt, now + GameConfig.Restaurant.EatSeconds)
	self:_push(player)
	return true
end

function RestaurantService:ServeSeat(player: Player, seatUid: string, _byStaff: boolean?): (boolean, string?)
	local sim = sims[player]
	local carry = sim and sim.carry
	if not sim or not carry or carry.kind ~= "Plate" then
		return false, "NoPlate"
	end
	local ok, reason = self:_serve(player, sim, seatUid, carry.recipeId)
	if ok then
		self:SetCarry(player, nil)
	end
	return ok, reason
end

-- Picks up dirty dishes from a seat, or from every seat grouped to a table or on one furniture item.
function RestaurantService:CollectDishesAt(player: Player, uid: string): (boolean, string?)
	local sim = sims[player]
	if not sim then
		return false, "NotReady"
	end
	local carry = sim.carry
	if carry and carry.kind ~= "Dishes" then
		return false, "HandsFull"
	end
	local held = if carry then carry.count else 0
	local room = GameConfig.Restaurant.CarryDishes - held
	if room <= 0 then
		return false, "HandsFull"
	end
	local collected = 0
	for seatUid, seat in pairs(sim.seats) do
		if collected >= room then
			break
		end
		if seat.uid == uid or seat.tableUid == uid or seat.itemUid == uid then
			collected += Loader.DishService:CollectDishes(player, seatUid, room - collected)
		end
	end
	if collected == 0 then
		return false, "NoDishes"
	end
	self:SetCarry(player, { kind = "Dishes", count = held + collected })
	return true
end

function RestaurantService:WashAt(player: Player, sinkUid: string): (boolean, string?)
	local sim = sims[player]
	local carry = sim and sim.carry
	if not sim or not carry or carry.kind ~= "Dishes" then
		return false, "NoDishes"
	end
	local accepted, reason = Loader.DishService:WashDishes(player, sinkUid, carry.count)
	if accepted <= 0 then
		return false, reason
	end
	local left = carry.count - accepted
	self:SetCarry(player, if left > 0 then { kind = "Dishes", count = left } else nil)
	return true
end

function RestaurantService:_payout(player: Player, amount: number, source: string): number
	local whole = math.floor(amount)
	if whole <= 0 then
		return 0
	end
	local ok, final = Loader.CashService:AddCash(player, whole, true, false, source)
	if not ok then
		return 0
	end
	EarnPopup:FireClient(player, { amount = final, currency = "Cash", source = source })
	return final
end

function RestaurantService:CollectRegister(player: Player, _registerUid: string): number
	local sim = sims[player]
	if not sim or sim.register < 1 then
		return 0
	end
	local amount = sim.register
	sim.register = 0
	self:_push(player)
	return self:_payout(player, amount, "Sale")
end

function RestaurantService:CollectTipJar(player: Player, _tipJarUid: string): number
	local sim = sims[player]
	if not sim or sim.tipJar < 1 then
		return 0
	end
	local amount = sim.tipJar
	sim.tipJar = 0
	self:_push(player)
	return self:_payout(player, amount, "Tip")
end

function RestaurantService:_pay(player: Player, sim: Sim, customer: any)
	local recipe = if customer.recipeId then Recipes[customer.recipeId] else nil
	if recipe then
		local sale = Economy.SaleValue(recipe, customer.customerType)
		local tip = Economy.Tip(sale, customer.customerType, skillLevel(player, "Service"), tipJarMultiplier(player))
		sim.register += sale
		if #Stations.List(player, "TipJar") > 0 then
			sim.tipJar += tip
		else
			sim.register += tip
		end
		GameEvents.CustomerServed:Fire(player, customer.customerType, customer.recipeId, sale)
	end
	Loader.DishService:AddDirtyDishes(player, customer.seatUid, 1)
	Loader.CustomerService:Despawn(player, customer.uid, "Paid")
end

function RestaurantService:StaffTakeOrder(player: Player): (boolean, string?)
	for uid, customer in pairs(Loader.CustomerService:GetCustomers(player)) do
		if customer.state == "Seated" and self:TakeOrder(player, uid, true) then
			return true, customer.seatUid
		end
	end
	return false
end

function RestaurantService:StaffCook(player: Player): (boolean, string?)
	local sim = sims[player]
	local stoveUid = Loader.KitchenService:GetFreeStove(player)
	local ticket = sim and self:_oldestTicket(sim, "Waiting")
	if not sim or not stoveUid or not ticket then
		return false
	end
	return self:CookOrder(player, stoveUid, ticket.recipeId, true), stoveUid
end

function RestaurantService:StaffServe(player: Player): (boolean, string?)
	local sim = sims[player]
	if not sim then
		return false
	end
	for stoveUid, job in pairs(Loader.KitchenService:GetJobs(player)) do
		if job.ready then
			for _, customer in pairs(Loader.CustomerService:GetCustomers(player)) do
				if customer.state == "Ordered" and customer.recipeId == job.recipeId then
					local recipeId = Loader.KitchenService:PickUpPlate(player, stoveUid)
					if recipeId and self:_serve(player, sim, customer.seatUid, recipeId) then
						return true, customer.seatUid
					end
					return false
				end
			end
		end
	end
	return false
end

function RestaurantService:StaffClean(player: Player): (boolean, string?)
	local DishService = Loader.DishService
	local sinkUid, capacity = DishService:GetFreeSink(player)
	if not sinkUid or DishService:GetDirtyCount(player) == 0 then
		return false
	end
	local collected = 0
	for spotUid in pairs(DishService:GetDirtySpots(player)) do
		collected += DishService:CollectDishes(player, spotUid, capacity - collected)
		if collected >= capacity then
			break
		end
	end
	return DishService:WashDishes(player, sinkUid, collected, true) > 0, sinkUid
end

function RestaurantService:_tick(player: Player, sim: Sim, dt: number)
	local now = TimerKit.Now()
	local CustomerService = Loader.CustomerService
	for uid, customer in pairs(CustomerService:GetCustomers(player)) do
		if customer.state == "Eating" then
			if customer.eatEndsAt and now >= customer.eatEndsAt then
				self:_pay(player, sim, customer)
				self:_push(player)
			end
		elseif now >= customer.patienceEndsAt then
			GameEvents.CustomerLeftUnhappy:Fire(player, if customer.state == "Seated" then "NoOrderTaken" else "NoFood")
			self:_removeCustomer(player, uid, "Impatient")
			self:_push(player)
		end
	end

	local rank = rankIndex(player)
	local freeSeats = self:_freeSeats(player, sim)
	local canArrive = #freeSeats > 0
		and CustomerService:GetCount(player) < Economy.MaxCustomers(rank)
		and #Stations.List(player, "Stove") > 0
		and #Loader.KitchenService:GetMenu(player) > 0
	if not canArrive then
		sim.arrivalBudget = 0
		return
	end
	sim.arrivalBudget = math.min(sim.arrivalBudget + Economy.ArrivalsPerSecond(rank) * dt, 1)
	if sim.arrivalBudget >= 1 then
		sim.arrivalBudget -= 1
		local seat = freeSeats[orderRandom:NextInteger(1, #freeSeats)]
		CustomerService:Spawn(player, CustomerService:PickCustomerType(player), seat.uid)
		self:_push(player)
	end
end

function RestaurantService:GetSnapshot(player: Player): { [string]: any }
	local sim = sims[player]
	if not sim then
		return {}
	end
	local CustomerService = Loader.CustomerService
	local DishService = Loader.DishService
	local dirtySpots = DishService:GetDirtySpots(player)
	local seats = {}
	for uid, seat in pairs(sim.seats) do
		local customer = CustomerService:GetAtSeat(player, uid)
		seats[uid] = {
			itemUid = seat.itemUid,
			index = seat.index,
			tableUid = seat.tableUid,
			customerUid = if customer then customer.uid else nil,
			dirty = dirtySpots[uid] or 0,
		}
	end
	local tickets = {}
	for _, ticket in pairs(sim.tickets) do
		table.insert(tickets, {
			customerUid = ticket.customerUid,
			seatUid = ticket.seatUid,
			recipeId = ticket.recipeId,
			state = ticket.state,
			orderedAt = ticket.orderedAt,
		})
	end
	table.sort(tickets, function(a, b)
		return a.orderedAt < b.orderedAt
	end)
	local stoves = {}
	for uid, job in pairs(Loader.KitchenService:GetJobs(player)) do
		stoves[uid] = { recipeId = job.recipeId, readyAt = job.startedAt + job.duration, ready = job.ready }
	end
	local sinks = {}
	for uid, batch in pairs(DishService:GetWashing(player)) do
		sinks[uid] = { count = batch.count, readyAt = batch.startedAt + batch.duration }
	end
	local customers = {}
	for uid, customer in pairs(CustomerService:GetCustomers(player)) do
		customers[uid] = CustomerService:View(customer)
	end
	return {
		seats = seats,
		tickets = tickets,
		stoves = stoves,
		sinks = sinks,
		customers = customers,
		register = math.floor(sim.register),
		tipJar = math.floor(sim.tipJar),
		carrying = sim.carry,
		menu = Loader.KitchenService:GetMenu(player),
		now = TimerKit.Now(),
	}
end

function RestaurantService:_push(player: Player)
	if pushScheduled[player] then
		return
	end
	pushScheduled[player] = true
	task.delay(PUSH_DELAY, function()
		pushScheduled[player] = nil
		if sims[player] and player.Parent then
			RestaurantSnapshot:FireClient(player, self:GetSnapshot(player))
		end
	end)
end

function RestaurantService:_nearOrderPoint(player: Player, seatUid: string): boolean
	local stands = Stations.List(player, "OrderStand")
	for _, stand in ipairs(stands) do
		if Stations.InRange(player, stand.uid, "OrderPoint") then
			return true
		end
	end
	local itemUid = string.split(seatUid, SEAT_SEPARATOR)[1]
	return #stands == 0 and Stations.InRange(player, itemUid, "Seat")
end

local function ownsStation(player: Player, uid: string, kinds: { [string]: boolean }): boolean
	local station = Stations.Get(player, uid)
	return station ~= nil and kinds[station.item.kind] == true
end

function RestaurantService:Init() end

function RestaurantService:Start()
	local function bind(packet: any, action: string, field: string, run: (Player, string, any) -> (boolean, string?))
		packet.OnServerEvent:Connect(function(player: Player, data: any)
			if type(data) ~= "table" or not PacketGuard.allow(player, action, ACTION_GAP) then
				return
			end
			local target = data[field]
			if type(target) ~= "string" or #target > MAX_UID_LENGTH or not sims[player] then
				return
			end
			local ok, reason = run(player, target, data)
			ActionResult:FireClient(player, { action = action, ok = ok, reason = reason, target = target })
		end)
	end

	bind(TakeOrder, "TakeOrder", "customerUid", function(player, customerUid)
		local customer = Loader.CustomerService:GetCustomer(player, customerUid)
		if not customer then
			return false, "NoOrder"
		elseif not self:_nearOrderPoint(player, customer.seatUid) then
			return false, "TooFar"
		end
		return self:TakeOrder(player, customerUid)
	end)
	bind(CookRecipe, "CookRecipe", "stationUid", function(player, stoveUid, data)
		if not ownsStation(player, stoveUid, { Stove = true }) then
			return false, "NotAStove"
		elseif not Stations.InRange(player, stoveUid, "CookPoint") then
			return false, "TooFar"
		end
		return self:CookOrder(player, stoveUid, if type(data.recipeId) == "string" then data.recipeId else nil)
	end)
	bind(PickUpPlate, "PickUpPlate", "stationUid", function(player, stoveUid)
		if not ownsStation(player, stoveUid, { Stove = true }) then
			return false, "NotAStove"
		elseif not Stations.InRange(player, stoveUid, "CookPoint") then
			return false, "TooFar"
		end
		return self:PickUpPlate(player, stoveUid)
	end)
	bind(ServeSeat, "ServeSeat", "seatUid", function(player, seatUid)
		local seat = sims[player].seats[seatUid]
		if not seat then
			return false, "NoSeat"
		elseif not Stations.InRange(player, seat.itemUid, "Seat") then
			return false, "TooFar"
		end
		return self:ServeSeat(player, seatUid)
	end)
	bind(CollectDishes, "CollectDishes", "tableUid", function(player, uid)
		local itemUid = string.split(uid, SEAT_SEPARATOR)[1]
		if not Stations.Get(player, itemUid) then
			return false, "NotYours"
		elseif not Stations.InRange(player, itemUid, "TableTop") then
			return false, "TooFar"
		end
		return self:CollectDishesAt(player, uid)
	end)
	bind(WashDishes, "WashDishes", "stationUid", function(player, sinkUid)
		if not ownsStation(player, sinkUid, { Sink = true, Dishwasher = true }) then
			return false, "NotASink"
		elseif not Stations.InRange(player, sinkUid, "WashPoint") then
			return false, "TooFar"
		end
		return self:WashAt(player, sinkUid)
	end)
	bind(CollectRegister, "CollectRegister", "registerUid", function(player, registerUid)
		if not ownsStation(player, registerUid, { Register = true }) then
			return false, "NotARegister"
		elseif not Stations.InRange(player, registerUid, "PayPoint") then
			return false, "TooFar"
		end
		local amount = self:CollectRegister(player, registerUid)
		return amount > 0, if amount > 0 then nil else "Empty"
	end)
	bind(CollectTipJar, "CollectTipJar", "tipJarUid", function(player, tipJarUid)
		if not ownsStation(player, tipJarUid, { TipJar = true }) then
			return false, "NotATipJar"
		elseif not Stations.InRange(player, tipJarUid) then
			return false, "TooFar"
		end
		local amount = self:CollectTipJar(player, tipJarUid)
		return amount > 0, if amount > 0 then nil else "Empty"
	end)
	PacketGuard.connect(RequestRestaurantData, "RequestRestaurantData", REQUEST_GAP, function(player)
		if sims[player] then
			RestaurantSnapshot:FireClient(player, self:GetSnapshot(player))
		end
	end)

	Loader.KitchenService.JobChanged:Connect(function(player: Player, stoveUid: string, job: any)
		local sim = sims[player]
		if not sim then
			return
		end
		if job and job.ready then
			for _, ticket in pairs(sim.tickets) do
				if ticket.stoveUid == stoveUid and ticket.state == "Cooking" then
					ticket.state = "Ready"
				end
			end
		end
		self:_push(player)
	end)
	Loader.DishService.Changed:Connect(function(player: Player)
		self:_push(player)
	end)
	local function rebuildSoon(player: Player)
		task.defer(function()
			self:RebuildSeats(player)
		end)
	end
	GameEvents.ItemPlaced:Connect(rebuildSoon)
	GameEvents.ItemRemoved:Connect(rebuildSoon)

	PlayerProfile.OnLoaded(function(player)
		self:StartSim(player)
	end)
	Players.PlayerRemoving:Connect(function(player)
		self:StopSim(player)
	end)

	local tick = GameConfig.Restaurant.TickSeconds
	while true do
		task.wait(tick)
		for player, sim in pairs(sims) do
			local ok, err = pcall(function()
				self:_tick(player, sim, tick)
			end)
			if not ok then
				warn(("[RestaurantService] tick failed for %s: %s"):format(player.Name, tostring(err)))
			end
		end
	end
end

return RestaurantService
