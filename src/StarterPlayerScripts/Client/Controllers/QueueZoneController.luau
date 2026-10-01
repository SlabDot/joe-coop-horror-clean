--!strict
local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local RoundConfig = require(ReplicatedStorage.Shared.Config.RoundConfig)
local WorldLabel = require(ReplicatedStorage.Shared.Util.WorldLabel)

local QueueState = Packet("QueueState")
local RequestQueue = Packet("RequestQueue")

local ZONE_TAG = "JoeZone"
local QUEUE_ZONE_KIND = "Queue"
local SIGN_SIZE = UDim2.fromOffset(260, 90)
local SIGN_MAX_DISTANCE = 150
local REPAINT_SECONDS = 0.25

local QueueZoneController = {}

type Sign = { gui: BillboardGui, title: TextLabel, status: TextLabel, stage: number }
type StageState = { size: number, unlocked: boolean }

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
	return state.stages[stageId] or { size = 0, unlocked = stageId == 1 }
end

local function statusText(stageId: number): (string, string)
	local stage = RoundConfig.GetStage(stageId)
	local title = string.format("STAGE %d · %s", stage.id, string.upper(stage.name))
	if not state.open then
		return title, "Round in progress"
	end
	local info = stageState(stageId)
	if not info.unlocked then
		return title, string.format("Escape Stage %d to unlock", stageId - 1)
	end
	local count = string.format("%d/%d players", info.size, state.max)
	if not state.inQueue or state.stage ~= stageId then
		return title, "Step inside to join · " .. count
	end
	local deadline = state.deadline
	if deadline then
		local left = math.max(0, math.ceil(deadline - os.clock()))
		return string.format("STARTING IN %ds", left), count
	end
	return title, string.format("Waiting · %s · need %d", count, state.needed)
end

local function paint()
	for _, sign in signs do
		local title, status = statusText(sign.stage)
		WorldLabel.SetText(sign.title, title)
		WorldLabel.SetText(sign.status, status)
		local queuedHere = state.inQueue and state.stage == sign.stage
		local locked = not stageState(sign.stage).unlocked
		sign.title.TextColor3 = if queuedHere
			then WorldLabel.Good
			elseif locked then Color3.fromRGB(140, 140, 150)
			else WorldLabel.Accent
	end
end

local function isQueueZone(instance: Instance): boolean
	return instance:IsA("BasePart") and instance:GetAttribute("ZoneKind") == QUEUE_ZONE_KIND
end

local function addZone(instance: Instance)
	if not isQueueZone(instance) or signs[instance :: BasePart] then
		return
	end
	local zone = instance :: BasePart
	local board = WorldLabel.Billboard({
		name = "QueueSign",
		adornee = zone,
		size = SIGN_SIZE,
		offset = Vector3.new(0, zone.Size.Y / 2 + 2, 0),
		maxDistance = SIGN_MAX_DISTANCE,
		alwaysOnTop = false,
		lines = { { text = "QUEUE", weight = 0.55 }, { text = "", weight = 0.45 } },
	})
	board.gui.Parent = zone
	local stage = zone:GetAttribute("Stage")
	signs[zone] = {
		gui = board.gui,
		title = board.lines[1],
		status = board.lines[2],
		stage = if type(stage) == "number" and RoundConfig.Stages[stage] then stage else 1,
	}
	paint()
end

local function removeZone(instance: Instance)
	local sign = signs[instance :: BasePart]
	if not sign then
		return
	end
	sign.gui:Destroy()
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
