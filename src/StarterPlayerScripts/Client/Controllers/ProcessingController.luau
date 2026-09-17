--!strict
-- Processing building prompts: start the building's first recipe, or collect finished jobs, from ProcessingSnapshot.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Signal = require(ReplicatedStorage.Packages.Signal)
local Maps = require(ReplicatedStorage.Shared.Util.Maps)
local PullRetry = require(ReplicatedStorage.Shared.Util.PullRetry)
local TimerKit = require(ReplicatedStorage.Shared.Util.TimerKit)
local Ingredients = require(ReplicatedStorage.Shared.Config.Ingredients)

local ProcessingSnapshot = Packet("ProcessingSnapshot", Packet.Any)
local RequestProcessingData = Packet("RequestProcessingData", Packet.Any)
local StartProcessing = Packet("StartProcessing", Packet.Any)
local CollectProcessed = Packet("CollectProcessed", Packet.Any)
local ActionResult = Packet("ActionResult", Packet.Any)

local START_PROMPT = "ProcessStartPrompt"
local COLLECT_PROMPT = "ProcessCollectPrompt"
local WORK_POINT = "WorkPoint"
local REFRESH_SECONDS = 1

local FAILURES: { [string]: string } = {
	Locked = "Unlock animals first.",
	TooFar = "Get a little closer.",
	QueueFull = "This building's queue is full.",
	MissingIngredients = "Not enough ingredients in the fridge.",
	NotReady = "Nothing is finished yet.",
	FridgeFull = "Your fridge is full.",
}

export type BuildingView = {
	buildingId: string,
	queue: { { output: { [string]: number }, readyAt: number } },
	recipes: { { input: { [string]: number }, output: { [string]: number }, time: number } },
}

local ProcessingController = {}
ProcessingController.Changed = Signal.new()

local buildings: { [string]: BuildingView } = {}
local maxQueue = 1
local received = false
local handlers: { [ProximityPrompt]: () -> () } = {}

local function ingredientName(id: string): string
	local ingredient = Ingredients[id]
	return if ingredient then ingredient.name else id
end

local function firstKey(map: { [string]: number }): string?
	for key in pairs(map) do
		return key
	end
	return nil
end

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

local function setPrompt(host: Instance, name: string, actionText: string, enabled: boolean, onTrigger: () -> ())
	local existing = host:FindFirstChild(name)
	local prompt: ProximityPrompt
	if existing and existing:IsA("ProximityPrompt") then
		prompt = existing
	else
		prompt = Instance.new("ProximityPrompt")
		prompt.Name = name
		prompt.HoldDuration = 0
		prompt.RequiresLineOfSight = false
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
	prompt.Enabled = enabled
	handlers[prompt] = onTrigger
end

local function refresh()
	local now = TimerKit.Now()
	for uid, view in pairs(buildings) do
		local model = placedModel(uid)
		local primary = model and model.PrimaryPart
		if primary then
			local host: Instance = primary:FindFirstChild(WORK_POINT) or primary
			local finished = 0
			for _, job in ipairs(view.queue) do
				if now < job.readyAt then
					break
				end
				finished += 1
			end
			local recipe = view.recipes[1]
			local outputId = if recipe then firstKey(recipe.output) else nil
			setPrompt(host, START_PROMPT, if outputId then "Make " .. ingredientName(outputId) else "No recipes", outputId ~= nil and #view.queue < maxQueue, function()
				if outputId then
					StartProcessing:Fire({ uid = uid, outputId = outputId })
				end
			end)
			setPrompt(host, COLLECT_PROMPT, ("Collect (%d)"):format(finished), finished > 0, function()
				CollectProcessed:Fire({ uid = uid })
			end)
		end
	end
end

function ProcessingController:ApplySnapshot(nextBuildings: { [string]: BuildingView })
	buildings = nextBuildings
	refresh()
	self.Changed:Fire(buildings)
end

function ProcessingController:GetBuilding(uid: string): BuildingView?
	return buildings[uid]
end

function ProcessingController:StartJob(uid: string, outputId: string)
	StartProcessing:Fire({ uid = uid, outputId = outputId })
end

function ProcessingController:Collect(uid: string)
	CollectProcessed:Fire({ uid = uid })
end

function ProcessingController:Init() end

function ProcessingController:Start()
	ProcessingSnapshot.OnClientEvent:Connect(function(data)
		if type(data) ~= "table" or type(data.buildings) ~= "table" then
			return
		end
		maxQueue = tonumber(data.maxQueue) or maxQueue
		local nextBuildings = {}
		for uid, raw in pairs(data.buildings) do
			if type(uid) == "string" and type(raw) == "table" and type(raw.buildingId) == "string" then
				nextBuildings[uid] = {
					buildingId = raw.buildingId,
					queue = if type(raw.queue) == "table" then raw.queue else {},
					recipes = if type(raw.recipes) == "table" then raw.recipes else {},
				}
			end
		end
		received = true
		self:ApplySnapshot(nextBuildings)
	end)
	ActionResult.OnClientEvent:Connect(function(data)
		if type(data) ~= "table" or (data.action ~= "StartProcessing" and data.action ~= "CollectProcessed") or data.ok then
			return
		end
		local Notifications = Loader.NotificationController
		local message = FAILURES[tostring(data.reason)]
		if Notifications and message then
			Notifications:Show(message, "error")
		end
	end)
	PullRetry.Run(RequestProcessingData, function()
		return received
	end, "ProcessingController")

	while true do
		task.wait(REFRESH_SECONDS)
		refresh()
	end
end

return ProcessingController
