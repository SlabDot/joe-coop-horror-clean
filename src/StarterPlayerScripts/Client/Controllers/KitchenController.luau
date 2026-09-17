--!strict
-- Station prompts for the restaurant sim: reads RestaurantSnapshot and sends kitchen intents from placed models.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Signal = require(ReplicatedStorage.Packages.Signal)
local Maps = require(ReplicatedStorage.Shared.Util.Maps)
local PullRetry = require(ReplicatedStorage.Shared.Util.PullRetry)
local Format = require(ReplicatedStorage.Shared.Util.Format)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local Items = require(ReplicatedStorage.Shared.Config.Items)
local Recipes = require(ReplicatedStorage.Shared.Config.Recipes)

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
local ActionResult = Packet("ActionResult", Packet.Any)
local EarnPopup = Packet("EarnPopup", Packet.Any)

local PROMPT_PREFIX = "KitchenPrompt"
local REFRESH_SECONDS = 0.5
local SEAT_SEPARATOR = "#"

local KITCHEN_ACTIONS: { [string]: boolean } = {
	TakeOrder = true,
	CookRecipe = true,
	PickUpPlate = true,
	ServeSeat = true,
	CollectDishes = true,
	WashDishes = true,
	CollectRegister = true,
	CollectTipJar = true,
}

local FAILURES: { [string]: string } = {
	TooFar = "Get a little closer.",
	HandsFull = "Your hands are full.",
	NoPlate = "Pick up a plate first.",
	WrongOrder = "That's not what they ordered.",
	NoOrders = "No orders to cook.",
	StoveBusy = "That stove is busy.",
	MissingIngredients = "Not enough ingredients in the fridge.",
	LevelTooLow = "Your Cooking level is too low for that.",
	NoDishes = "No dirty dishes here.",
	SinkBusy = "That sink is busy.",
	NotReady = "Not ready yet.",
	EmptyMenu = "Nothing on the menu yet.",
	Empty = "Nothing to collect.",
}

export type Snapshot = { [string]: any }

local KitchenController = {}
KitchenController.Changed = Signal.new()

local SEAT_KINDS: { [string]: boolean } = {}
for _, kind in ipairs(GameConfig.Restaurant.SeatKinds) do
	SEAT_KINDS[kind] = true
end

local snapshot: Snapshot? = nil
local promptsEnabled = true
local handlers: { [ProximityPrompt]: () -> () } = {}

local function notify(text: string, kind: string)
	local Notifications = Loader.NotificationController
	if Notifications then
		Notifications:Show(text, kind)
	end
end

local function recipeName(recipeId: any): string
	local recipe = if type(recipeId) == "string" then Recipes[recipeId] else nil
	return if recipe then recipe.name else "order"
end

local function placedModels(): { [string]: Model }
	local models = {}
	local plot = Maps.FindOwnedPlot(Players.LocalPlayer.UserId)
	local placed = plot and plot:FindFirstChild("Placed")
	if not placed then
		return models
	end
	for _, child in ipairs(placed:GetChildren()) do
		local uid = child:GetAttribute("Uid")
		if child:IsA("Model") and type(uid) == "string" then
			models[uid] = child
		end
	end
	return models
end

-- Must match RestaurantService's seat numbering.
local function sortedAttachments(model: Model, name: string): { Attachment }
	local found = {}
	local primary = model.PrimaryPart
	if not primary then
		return found
	end
	for _, child in ipairs(primary:GetChildren()) do
		if child:IsA("Attachment") and child.Name == name then
			table.insert(found, child)
		end
	end
	table.sort(found, function(a, b)
		local pa, pb = a.WorldPosition, b.WorldPosition
		return if pa.X ~= pb.X then pa.X < pb.X else pa.Z < pb.Z
	end)
	return found
end

local function hostFor(model: Model, attachmentName: string): Instance?
	local primary = model.PrimaryPart
	if not primary then
		return nil
	end
	local attachment = primary:FindFirstChild(attachmentName)
	return if attachment and attachment:IsA("Attachment") then attachment else primary
end

local function setPrompt(host: Instance?, key: string, actionText: string, objectText: string, enabled: boolean, onTrigger: () -> ())
	if not host then
		return
	end
	local name = PROMPT_PREFIX .. key
	local existing = host:FindFirstChild(name)
	local prompt: ProximityPrompt
	if existing and existing:IsA("ProximityPrompt") then
		prompt = existing
	else
		prompt = Instance.new("ProximityPrompt")
		prompt.Name = name
		prompt.HoldDuration = 0
		prompt.RequiresLineOfSight = false
		prompt.MaxActivationDistance = GameConfig.Kitchen.InteractDistance
		prompt.Triggered:Connect(function()
			local handler = handlers[prompt]
			if handler then
				handler()
			end
		end)
		prompt.Destroying:Connect(function()
			handlers[prompt] = nil
		end)
		prompt.Parent = host
	end
	prompt.ActionText = actionText
	prompt.ObjectText = objectText
	prompt.Enabled = enabled and promptsEnabled
	handlers[prompt] = onTrigger
end

local function noop() end

local function refreshStove(uid: string, model: Model, item: Items.Item, data: Snapshot)
	local job = data.stoves and data.stoves[uid]
	local host = hostFor(model, "CookPoint")
	if type(job) == "table" and job.ready then
		setPrompt(host, "", "Pick up " .. recipeName(job.recipeId), item.name, true, function()
			PickUpPlate:Fire({ stationUid = uid })
		end)
	elseif type(job) == "table" then
		setPrompt(host, "", "Cooking " .. recipeName(job.recipeId), item.name, false, noop)
	else
		setPrompt(host, "", "Cook next order", item.name, true, function()
			CookRecipe:Fire({ stationUid = uid })
		end)
	end
end

local function refreshSeats(uid: string, model: Model, item: Items.Item, data: Snapshot)
	local attachments = sortedAttachments(model, "Seat")
	for index = 1, math.max(#attachments, 1) do
		local seatUid = uid .. SEAT_SEPARATOR .. index
		local seat = data.seats and data.seats[seatUid]
		local host: Instance? = attachments[index] or model.PrimaryPart
		local customer = if type(seat) == "table" and seat.customerUid and data.customers
			then data.customers[seat.customerUid]
			else nil
		local key = tostring(index)
		if type(customer) == "table" and customer.state == "Seated" then
			local customerUid = customer.uid
			setPrompt(host, key, "Take order", item.name, true, function()
				TakeOrder:Fire({ customerUid = customerUid })
			end)
		elseif type(customer) == "table" and customer.state == "Ordered" then
			setPrompt(host, key, "Serve " .. recipeName(customer.recipeId), item.name, true, function()
				ServeSeat:Fire({ seatUid = seatUid })
			end)
		elseif type(seat) == "table" and (tonumber(seat.dirty) or 0) > 0 then
			setPrompt(host, key, "Collect dishes", item.name, true, function()
				CollectDishes:Fire({ tableUid = seatUid })
			end)
		else
			setPrompt(host, key, "Seat", item.name, false, noop)
		end
	end
end

local function tableIsDirty(uid: string, data: Snapshot): boolean
	for _, seat in pairs(data.seats or {}) do
		if type(seat) == "table" and seat.tableUid == uid and (tonumber(seat.dirty) or 0) > 0 then
			return true
		end
	end
	return false
end

local function refresh()
	local data = snapshot
	if not data then
		return
	end
	local carrying = data.carrying
	for uid, model in pairs(placedModels()) do
		local item = Items[model:GetAttribute("ItemId") :: any]
		if not item then
			continue
		end
		local kind = item.kind
		if kind == "Stove" then
			refreshStove(uid, model, item, data)
		elseif SEAT_KINDS[kind] then
			refreshSeats(uid, model, item, data)
		elseif kind == "Table" or kind == "Counter" then
			setPrompt(hostFor(model, "TableTop"), "", "Collect dishes", item.name, tableIsDirty(uid, data), function()
				CollectDishes:Fire({ tableUid = uid })
			end)
		elseif kind == "Sink" or kind == "Dishwasher" then
			local busy = data.sinks and data.sinks[uid] ~= nil
			local hasDishes = type(carrying) == "table" and carrying.kind == "Dishes"
			setPrompt(hostFor(model, "WashPoint"), "", if busy then "Washing..." else "Wash dishes", item.name, hasDishes and not busy, function()
				WashDishes:Fire({ stationUid = uid })
			end)
		elseif kind == "Register" then
			local register = tonumber(data.register) or 0
			setPrompt(hostFor(model, "PayPoint"), "", "Collect $" .. Format.Comma(register), item.name, register > 0, function()
				CollectRegister:Fire({ registerUid = uid })
			end)
		elseif kind == "TipJar" then
			local tips = tonumber(data.tipJar) or 0
			setPrompt(model.PrimaryPart, "", "Collect $" .. Format.Comma(tips) .. " tips", item.name, tips > 0, function()
				CollectTipJar:Fire({ tipJarUid = uid })
			end)
		end
	end
end

function KitchenController:ApplySnapshot(data: Snapshot)
	snapshot = data
	refresh()
	self.Changed:Fire(data)
end

function KitchenController:GetSnapshot(): Snapshot?
	return snapshot
end

function KitchenController:ShowActionResult(result: { [string]: any })
	if result.ok then
		return
	end
	local message = FAILURES[tostring(result.reason)]
	if message then
		notify(message, "error")
	end
end

function KitchenController:SetPromptsEnabled(enabled: boolean)
	promptsEnabled = enabled
	refresh()
end

function KitchenController:Init() end

function KitchenController:Start()
	RestaurantSnapshot.OnClientEvent:Connect(function(data)
		if type(data) == "table" then
			self:ApplySnapshot(data)
		end
	end)
	ActionResult.OnClientEvent:Connect(function(data)
		if type(data) == "table" and KITCHEN_ACTIONS[tostring(data.action)] then
			self:ShowActionResult(data)
		end
	end)
	EarnPopup.OnClientEvent:Connect(function(data)
		local amount = if type(data) == "table" then tonumber(data.amount) else nil
		if amount and amount > 0 then
			notify("+$" .. Format.Comma(amount), "success")
		end
	end)
	PullRetry.Run(RequestRestaurantData, function()
		return snapshot ~= nil
	end, "KitchenController")

	while true do
		task.wait(REFRESH_SECONDS)
		refresh()
	end
end

return KitchenController
