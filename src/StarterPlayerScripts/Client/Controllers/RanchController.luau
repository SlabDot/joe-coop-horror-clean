--!strict
-- Client animal visuals: RanchSnapshot drives each animal model's Ready attribute and its Collect prompt.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Signal = require(ReplicatedStorage.Packages.Signal)
local Maps = require(ReplicatedStorage.Shared.Util.Maps)
local PullRetry = require(ReplicatedStorage.Shared.Util.PullRetry)
local TimerKit = require(ReplicatedStorage.Shared.Util.TimerKit)
local Items = require(ReplicatedStorage.Shared.Config.Items)

local RanchSnapshot = Packet("RanchSnapshot", Packet.Any)
local RequestRanchData = Packet("RequestRanchData", Packet.Any)
local CollectAnimal = Packet("CollectAnimal", Packet.Any)
local ActionResult = Packet("ActionResult", Packet.Any)

local PROMPT_NAME = "CollectPrompt"
local REFRESH_SECONDS = 1

local FAILURES: { [string]: string } = {
	Locked = "Unlock animals first.",
	TooFar = "Get a little closer.",
	NotReady = "Not ready yet.",
	FridgeFull = "Your fridge is full.",
}

export type AnimalView = {
	animalId: string,
	lastProducedAt: number,
	readyAt: number,
}

local RanchController = {}
RanchController.Changed = Signal.new()

local animals: { [string]: AnimalView } = {}
local received = false

local function placedModel(uid: string): Model?
	local plot = Maps.FindOwnedPlot(Players.LocalPlayer.UserId)
	local placed = plot and plot:FindFirstChild("Placed")
	if not placed then
		return nil
	end
	for _, child in ipairs(placed:GetChildren()) do
		if child:IsA("Model") and child:GetAttribute("Uid") == uid then
			return child
		end
	end
	return nil
end

local function ensurePrompt(model: Model, uid: string, objectText: string): ProximityPrompt?
	local primary = model.PrimaryPart
	if not primary then
		return nil
	end
	local existing = primary:FindFirstChild(PROMPT_NAME)
	if existing and existing:IsA("ProximityPrompt") then
		return existing
	end
	local prompt = Instance.new("ProximityPrompt")
	prompt.Name = PROMPT_NAME
	prompt.ActionText = "Collect"
	prompt.ObjectText = objectText
	prompt.HoldDuration = 0
	prompt.RequiresLineOfSight = false
	prompt.Triggered:Connect(function()
		CollectAnimal:Fire({ uid = uid })
	end)
	prompt.Parent = primary
	return prompt
end

local function refresh()
	local now = TimerKit.Now()
	for uid, view in pairs(animals) do
		local model = placedModel(uid)
		if model then
			local ready = now >= view.readyAt
			model:SetAttribute("Ready", ready)
			local item = Items[view.animalId]
			local prompt = ensurePrompt(model, uid, if item then item.name else "Animal")
			if prompt then
				prompt.Enabled = ready
			end
		end
	end
end

function RanchController:ApplySnapshot(nextAnimals: { [string]: AnimalView })
	animals = nextAnimals
	refresh()
	self.Changed:Fire(animals)
end

function RanchController:GetAnimal(uid: string): AnimalView?
	return animals[uid]
end

function RanchController:Init() end

function RanchController:Start()
	RanchSnapshot.OnClientEvent:Connect(function(data)
		if type(data) ~= "table" or type(data.animals) ~= "table" then
			return
		end
		local nextAnimals = {}
		for uid, raw in pairs(data.animals) do
			local readyAt = type(raw) == "table" and tonumber(raw.readyAt)
			if type(uid) == "string" and readyAt and type(raw.animalId) == "string" then
				nextAnimals[uid] = {
					animalId = raw.animalId,
					lastProducedAt = tonumber(raw.lastProducedAt) or 0,
					readyAt = readyAt,
				}
			end
		end
		received = true
		self:ApplySnapshot(nextAnimals)
	end)
	ActionResult.OnClientEvent:Connect(function(data)
		if type(data) ~= "table" or data.action ~= "CollectAnimal" or data.ok then
			return
		end
		local Notifications = Loader.NotificationController
		local message = FAILURES[tostring(data.reason)]
		if Notifications and message then
			Notifications:Show(message, "error")
		end
	end)
	PullRetry.Run(RequestRanchData, function()
		return received
	end, "RanchController")

	while true do
		task.wait(REFRESH_SECONDS)
		refresh()
	end
end

return RanchController
