--!strict
local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local RoundConfig = require(ReplicatedStorage.Shared.Config.RoundConfig)

local QueueState = Packet("QueueState")
local RequestQueue = Packet("RequestQueue")

local ZONE_TAG = "JoeZone"
local QUEUE_ZONE_KIND = "Queue"
local SIGN_NAME = "QueueSign"
local REPAINT_SECONDS = 0.25

local QueueZoneController = {}

type Sign = { title: TextLabel, count: TextLabel, status: TextLabel, stage: number }
type StageState = { size: number, max: number, friendsOnly: boolean, unlocked: boolean }

local signs: { [BasePart]: Sign } = {}
local state = {
	inQueue = false,
	stage = 1,
	open = true,
	max = 4,
	needed = 2,
	deadline = nil :: number?,
	stages = {} :: { [number]: StageState },
}

local function stageState(stageId: number): StageState
	return state.stages[stageId] or { size = 0, max = state.max, friendsOnly = false, unlocked = stageId == 1 }
end

local function statusText(stageId: number): string
	if not state.open then
		return "Round in progress"
	end
	local info = stageState(stageId)
	if not info.unlocked then
		return string.format("Escape Stage %d to unlock", stageId - 1)
	end
	if not state.inQueue or state.stage ~= stageId then
		if info.size >= info.max then
			return "Full"
		end
		return if info.friendsOnly then "Friends only" else "Walk in to join"
	end
	local deadline = state.deadline
	if deadline then
		return string.format("Starting in %ds", math.max(0, math.ceil(deadline - os.clock())))
	end
	return string.format("Need %d players", state.needed)
end

local function paint()
	for _, sign in signs do
		local stage = RoundConfig.GetStage(sign.stage)
		sign.title.Text = string.format("Stage %d: %s", stage.id, stage.name)
		local info = stageState(sign.stage)
		sign.count.Text = if info.size == 0 then "Empty" else string.format("%d/%d", info.size, info.max)
		sign.status.Text = statusText(sign.stage)
	end
end

local function findSign(zone: BasePart): Sign?
	local gui = zone:FindFirstChild(SIGN_NAME)
	local frame = gui and gui:FindFirstChild("Frame")
	local title = frame and frame:FindFirstChild("Inside")
	local count = frame and frame:FindFirstChild("TextLabel")
	local status = frame and frame:FindFirstChild("Friends")
	if not (title and title:IsA("TextLabel") and count and count:IsA("TextLabel") and status and status:IsA("TextLabel")) then
		return nil
	end
	local stage = zone:GetAttribute("Stage")
	return {
		title = title,
		count = count,
		status = status,
		stage = if type(stage) == "number" and RoundConfig.Stages[stage] then stage else 1,
	}
end

local function addZone(instance: Instance)
	if not instance:IsA("BasePart") or instance:GetAttribute("ZoneKind") ~= QUEUE_ZONE_KIND or signs[instance] then
		return
	end
	local sign = findSign(instance)
	if not sign then
		return
	end
	signs[instance] = sign
	paint()
end

local function removeZone(instance: Instance)
	signs[instance :: BasePart] = nil
end

function QueueZoneController:Init() end

function QueueZoneController:Start()
	QueueState.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" then
			return
		end
		state.inQueue = data.inQueue == true
		state.stage = if type(data.stage) == "number" then data.stage else 1
		state.open = data.open ~= false
		state.max = if type(data.max) == "number" then data.max else state.max
		if type(data.stages) == "table" then
			table.clear(state.stages)
			for _, row in data.stages do
				if type(row) == "table" and type(row.id) == "number" then
					state.stages[row.id] = {
						size = if type(row.size) == "number" then row.size else 0,
						max = if type(row.max) == "number" then row.max else state.max,
						friendsOnly = row.friendsOnly == true,
						unlocked = row.unlocked == true,
					}
				end
			end
		end
		state.needed = if type(data.needed) == "number" then data.needed else state.needed
		state.deadline = if type(data.startsIn) == "number" then os.clock() + data.startsIn else nil
		paint()
	end)

	for _, instance in CollectionService:GetTagged(ZONE_TAG) do
		addZone(instance)
	end
	CollectionService:GetInstanceAddedSignal(ZONE_TAG):Connect(addZone)
	CollectionService:GetInstanceRemovedSignal(ZONE_TAG):Connect(removeZone)

	local nextPaint = 0
	RunService.Heartbeat:Connect(function()
		if state.deadline == nil then
			return
		end
		local now = os.clock()
		if now < nextPaint then
			return
		end
		nextPaint = now + REPAINT_SECONDS
		paint()
	end)

	RequestQueue:Fire({})
end

return QueueZoneController
