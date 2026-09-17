--!strict
-- Active order tickets from RestaurantSnapshot for the HUD ticket strip; Show/Hide toggle HUD.OrderTickets if present.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Signal = require(ReplicatedStorage.Packages.Signal)

local RestaurantSnapshot = Packet("RestaurantSnapshot", Packet.Any)

local STRIP_NAME = "OrderTickets"

export type OrderTicket = {
	customerUid: string,
	seatUid: string,
	recipeId: string,
	state: string,
	orderedAt: number,
}

local OrderTicketsController = {}
OrderTicketsController.Changed = Signal.new()

local tickets: { OrderTicket } = {}

local function strip(): GuiObject?
	local playerGui = Players.LocalPlayer:FindFirstChild("PlayerGui")
	local hud = playerGui and playerGui:FindFirstChild("HUD")
	local found = hud and hud:FindFirstChild(STRIP_NAME, true)
	return if found and found:IsA("GuiObject") then found else nil
end

function OrderTicketsController:SetTickets(nextTickets: { OrderTicket })
	tickets = nextTickets
	self.Changed:Fire(tickets)
end

function OrderTicketsController:UpsertTicket(ticket: OrderTicket)
	for i, existing in ipairs(tickets) do
		if existing.customerUid == ticket.customerUid then
			tickets[i] = ticket
			self.Changed:Fire(tickets)
			return
		end
	end
	table.insert(tickets, ticket)
	self.Changed:Fire(tickets)
end

function OrderTicketsController:RemoveTicket(customerUid: string)
	for i, existing in ipairs(tickets) do
		if existing.customerUid == customerUid then
			table.remove(tickets, i)
			self.Changed:Fire(tickets)
			return
		end
	end
end

function OrderTicketsController:GetTickets(): { OrderTicket }
	return tickets
end

function OrderTicketsController:Show()
	local gui = strip()
	if gui then
		gui.Visible = true
	end
end

function OrderTicketsController:Hide()
	local gui = strip()
	if gui then
		gui.Visible = false
	end
end

function OrderTicketsController:Init() end

function OrderTicketsController:Start()
	RestaurantSnapshot.OnClientEvent:Connect(function(data)
		if type(data) ~= "table" or type(data.tickets) ~= "table" then
			return
		end
		local nextTickets = {}
		for _, raw in ipairs(data.tickets) do
			if type(raw) == "table" and type(raw.customerUid) == "string" and type(raw.recipeId) == "string" then
				table.insert(nextTickets, {
					customerUid = raw.customerUid,
					seatUid = tostring(raw.seatUid),
					recipeId = raw.recipeId,
					state = tostring(raw.state),
					orderedAt = tonumber(raw.orderedAt) or 0,
				})
			end
		end
		self:SetTickets(nextTickets)
	end)
end

return OrderTicketsController
