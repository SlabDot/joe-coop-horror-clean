--!strict
-- Customer rigs for the owner's restaurant: placed at their seat from sim packets, with an order and patience label.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Janitor = require(ReplicatedStorage.Packages.Janitor)
local Maps = require(ReplicatedStorage.Shared.Util.Maps)
local TimerKit = require(ReplicatedStorage.Shared.Util.TimerKit)
local CustomerTypes = require(ReplicatedStorage.Shared.Config.CustomerTypes)
local Recipes = require(ReplicatedStorage.Shared.Config.Recipes)

local CustomerSpawned = Packet("CustomerSpawned", Packet.Any)
local CustomerStateChanged = Packet("CustomerStateChanged", Packet.Any)
local CustomerDespawned = Packet("CustomerDespawned", Packet.Any)
local RestaurantSnapshot = Packet("RestaurantSnapshot", Packet.Any)

-- Optional rig at ReplicatedStorage.Assets.CustomerRig; a plain placeholder block is used until it exists.
local RIG_NAME = "CustomerRig"
local FOLDER_NAME = "LocalCustomers"
local LABEL_REFRESH_SECONDS = 0.5
local PLACEHOLDER_SIZE = Vector3.new(2, 5, 1)

export type CustomerState = "Seated" | "Ordered" | "Eating"

export type CustomerView = {
	uid: string,
	customerType: string,
	seatUid: string,
	recipeId: string?,
	state: CustomerState,
	patienceEndsAt: number,
	eatEndsAt: number?,
}

type Entry = {
	view: CustomerView,
	rig: Model,
	label: TextLabel,
	janitor: any,
}

local CustomerController = {}

local entries: { [string]: Entry } = {}

local function toView(raw: any): CustomerView?
	if type(raw) ~= "table" or type(raw.uid) ~= "string" or type(raw.seatUid) ~= "string" then
		return nil
	end
	local state = raw.state
	if state ~= "Seated" and state ~= "Ordered" and state ~= "Eating" then
		return nil
	end
	return {
		uid = raw.uid,
		customerType = tostring(raw.customerType),
		seatUid = raw.seatUid,
		recipeId = if type(raw.recipeId) == "string" then raw.recipeId else nil,
		state = state,
		patienceEndsAt = tonumber(raw.patienceEndsAt) or 0,
		eatEndsAt = tonumber(raw.eatEndsAt),
	}
end

local function rigFolder(): Folder
	local existing = Workspace:FindFirstChild(FOLDER_NAME)
	if existing and existing:IsA("Folder") then
		return existing
	end
	local folder = Instance.new("Folder")
	folder.Name = FOLDER_NAME
	folder.Parent = Workspace
	return folder
end

local function seatCFrame(seatUid: string): CFrame?
	local itemUid, indexText = string.match(seatUid, "^(.*)#(%d+)$")
	local plot = Maps.FindOwnedPlot(Players.LocalPlayer.UserId)
	local placed = plot and plot:FindFirstChild("Placed")
	if not itemUid or not placed then
		return nil
	end
	for _, child in ipairs(placed:GetChildren()) do
		if child:IsA("Model") and child:GetAttribute("Uid") == itemUid then
			local seats: { Attachment } = {}
			local primary = child.PrimaryPart
			if primary then
				for _, attachment in ipairs(primary:GetChildren()) do
					if attachment:IsA("Attachment") and attachment.Name == "Seat" then
						table.insert(seats, attachment)
					end
				end
			end
			table.sort(seats, function(a: Attachment, b: Attachment)
				local pa, pb = a.WorldPosition, b.WorldPosition
				return if pa.X ~= pb.X then pa.X < pb.X else pa.Z < pb.Z
			end)
			local seat = seats[tonumber(indexText) or 1]
			return if seat then seat.WorldCFrame else child:GetPivot()
		end
	end
	return nil
end

local function makeRig(uid: string): (Model, TextLabel)
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local template = assets and assets:FindFirstChild(RIG_NAME)
	local rig: Model
	if template and template:IsA("Model") then
		rig = template:Clone()
	else
		rig = Instance.new("Model")
		local body = Instance.new("Part")
		body.Name = "Body"
		body.Size = PLACEHOLDER_SIZE
		body.Parent = rig
		rig.PrimaryPart = body
	end
	rig.Name = "Customer_" .. uid
	for _, descendant in ipairs(rig:GetDescendants()) do
		if descendant:IsA("BasePart") then
			descendant.Anchored = true
			descendant.CanCollide = false
			descendant.CanQuery = false
			descendant.CanTouch = false
		end
	end

	local billboard = Instance.new("BillboardGui")
	billboard.Size = UDim2.fromOffset(200, 40)
	billboard.StudsOffset = Vector3.new(0, PLACEHOLDER_SIZE.Y * 0.5 + 1.5, 0)
	billboard.AlwaysOnTop = true
	local primary = rig.PrimaryPart
	if primary then
		billboard.Adornee = primary
	end
	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.Size = UDim2.fromScale(1, 1)
	label.TextScaled = true
	label.TextColor3 = Color3.new(1, 1, 1)
	label.TextStrokeTransparency = 0
	label.Parent = billboard
	billboard.Parent = rig
	return rig, label
end

local function labelText(view: CustomerView, now: number): string
	local def = (CustomerTypes :: any)[view.customerType]
	local name = if def then def.name else "Customer"
	if view.state == "Eating" then
		return name .. " is eating"
	end
	local secondsLeft = math.max(0, math.ceil(view.patienceEndsAt - now))
	if view.state == "Ordered" then
		local recipe = if view.recipeId then Recipes[view.recipeId] else nil
		return ("%s wants %s (%ds)"):format(name, if recipe then recipe.name else "food", secondsLeft)
	end
	return ("%s is ready to order (%ds)"):format(name, secondsLeft)
end

function CustomerController:SpawnCustomer(view: CustomerView)
	if entries[view.uid] then
		self:SetState(view)
		return
	end
	local rig, label = makeRig(view.uid)
	local cframe = seatCFrame(view.seatUid)
	if cframe then
		rig:PivotTo(cframe + Vector3.new(0, PLACEHOLDER_SIZE.Y * 0.5, 0))
	end
	rig.Parent = rigFolder()
	local janitor = Janitor.new()
	janitor:Add(rig, "Destroy")
	entries[view.uid] = { view = view, rig = rig, label = label, janitor = janitor }
	label.Text = labelText(view, TimerKit.Now())
end

function CustomerController:SetState(view: CustomerView)
	local entry = entries[view.uid]
	if not entry then
		self:SpawnCustomer(view)
		return
	end
	entry.view = view
	entry.label.Text = labelText(view, TimerKit.Now())
end

function CustomerController:DespawnCustomer(uid: string, _reason: string?)
	local entry = entries[uid]
	if entry then
		entry.janitor:Destroy()
		entries[uid] = nil
	end
end

function CustomerController:GetRig(uid: string): Model?
	local entry = entries[uid]
	return entry and entry.rig
end

function CustomerController:GetActiveCount(): number
	local count = 0
	for _ in pairs(entries) do
		count += 1
	end
	return count
end

function CustomerController:ClearAll()
	for uid in pairs(entries) do
		self:DespawnCustomer(uid)
	end
end

function CustomerController:Init() end

function CustomerController:Start()
	CustomerSpawned.OnClientEvent:Connect(function(data)
		local view = toView(data)
		if view then
			self:SpawnCustomer(view)
		end
	end)
	CustomerStateChanged.OnClientEvent:Connect(function(data)
		local view = toView(data)
		if view then
			self:SetState(view)
		end
	end)
	CustomerDespawned.OnClientEvent:Connect(function(data)
		if type(data) == "table" and type(data.uid) == "string" then
			self:DespawnCustomer(data.uid, data.reason)
		end
	end)
	-- Snapshots repair anything a dropped packet missed and cover joining with customers already seated.
	RestaurantSnapshot.OnClientEvent:Connect(function(data)
		if type(data) ~= "table" or type(data.customers) ~= "table" then
			return
		end
		local present: { [string]: boolean } = {}
		for _, raw in pairs(data.customers) do
			local view = toView(raw)
			if view then
				present[view.uid] = true
				self:SetState(view)
			end
		end
		for uid in pairs(entries) do
			if not present[uid] then
				self:DespawnCustomer(uid, "Sync")
			end
		end
	end)

	while true do
		task.wait(LABEL_REFRESH_SECONDS)
		local now = TimerKit.Now()
		for _, entry in pairs(entries) do
			entry.label.Text = labelText(entry.view, now)
		end
	end
end

return CustomerController
