--!strict
-- Client crop visuals: FarmSnapshot drives each crop model's GrowthStage/Ready attributes and its Harvest prompt.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Signal = require(ReplicatedStorage.Packages.Signal)
local Maps = require(ReplicatedStorage.Shared.Util.Maps)
local PullRetry = require(ReplicatedStorage.Shared.Util.PullRetry)
local TimerKit = require(ReplicatedStorage.Shared.Util.TimerKit)
local Items = require(ReplicatedStorage.Shared.Config.Items)

local FarmSnapshot = Packet("FarmSnapshot", Packet.Any)
local RequestFarmData = Packet("RequestFarmData", Packet.Any)
local HarvestCrop = Packet("HarvestCrop", Packet.Any)

local PROMPT_NAME = "HarvestPrompt"
local HARVEST_POINT = "HarvestPoint"
local REFRESH_SECONDS = 1

export type CropView = {
	cropId: string,
	plantedAt: number,
	readyAt: number,
	stages: number,
}

local FarmController = {}
FarmController.Changed = Signal.new()

local crops: { [string]: CropView } = {}
local promptsEnabled = true
local received = false

local function cropModel(uid: string): Model?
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

local function ensurePrompt(model: Model, uid: string, cropId: string?): ProximityPrompt?
	local primary = model.PrimaryPart
	if not primary then
		return nil
	end
	local host: Instance = primary:FindFirstChild(HARVEST_POINT) or primary
	local existing = host:FindFirstChild(PROMPT_NAME)
	if existing and existing:IsA("ProximityPrompt") then
		return existing
	end
	local prompt = Instance.new("ProximityPrompt")
	prompt.Name = PROMPT_NAME
	prompt.ActionText = "Harvest"
	local item = if cropId then Items[cropId] else nil
	prompt.ObjectText = if item then item.name else "Crop"
	prompt.HoldDuration = 0
	prompt.RequiresLineOfSight = false
	prompt.Triggered:Connect(function()
		HarvestCrop:Fire({ uid = uid })
	end)
	prompt.Parent = host
	return prompt
end

local function refresh()
	local now = TimerKit.Now()
	for uid, view in pairs(crops) do
		local timer = { startedAt = view.plantedAt, duration = view.readyAt - view.plantedAt }
		FarmController:SetCropStage(uid, TimerKit.Stage(timer, view.stages, now), TimerKit.IsDone(timer, now))
	end
end

function FarmController:ApplySnapshot(nextCrops: { [string]: CropView })
	crops = nextCrops
	refresh()
	self.Changed:Fire(crops)
end

function FarmController:SetCropStage(uid: string, stage: number, ready: boolean)
	local model = cropModel(uid)
	if not model then
		return
	end
	model:SetAttribute("GrowthStage", stage)
	model:SetAttribute("Ready", ready)
	local view = crops[uid]
	local prompt = ensurePrompt(model, uid, if view then view.cropId else nil)
	if prompt then
		prompt.Enabled = ready and promptsEnabled
	end
end

function FarmController:SetPromptsEnabled(enabled: boolean)
	promptsEnabled = enabled
	refresh()
end

function FarmController:GetCrop(uid: string): CropView?
	return crops[uid]
end

function FarmController:Init() end

function FarmController:Start()
	FarmSnapshot.OnClientEvent:Connect(function(data)
		if type(data) ~= "table" or type(data.crops) ~= "table" then
			return
		end
		local nextCrops = {}
		for uid, raw in pairs(data.crops) do
			local plantedAt, readyAt = tonumber(raw.plantedAt), tonumber(raw.readyAt)
			if type(uid) == "string" and type(raw.cropId) == "string" and plantedAt and readyAt then
				nextCrops[uid] = {
					cropId = raw.cropId,
					plantedAt = plantedAt,
					readyAt = readyAt,
					stages = tonumber(raw.stages) or 1,
				}
			end
		end
		received = true
		self:ApplySnapshot(nextCrops)
	end)
	PullRetry.Run(RequestFarmData, function()
		return received
	end, "FarmController")

	while true do
		task.wait(REFRESH_SECONDS)
		refresh()
	end
end

return FarmController
