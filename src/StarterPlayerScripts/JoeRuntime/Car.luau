--!nonstrict
--!optimize 2

-- // Roblox Services

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

-- // Imports

local CarCurve =
	require(ReplicatedStorage:WaitForChild("SharedModules"):WaitForChild("JoeCarCurve"))

-- // Types

type CarSegment = {
	CFrame: CFrame,
	Duration: number,
	Pitch: number?,
}

type DriveTimeline = {
	id: number,
	part: BasePart,
	sound: Sound?,
	origin: CFrame,
	segments: { CarSegment },
	startedAt: number,
}

type CarQueue = {
	segments: { CarSegment },
	sound: Sound?,
	done: boolean,
	active: boolean,
	tween: Tween?,
}

-- // Variables

local queues: { [BasePart]: CarQueue } = {}
local carModel, carPart = nil, nil
local initialCFrame = nil
local latestEvent = nil
local hasEvent = false
local nextBind = 0
local activeTimeline: DriveTimeline? = nil
local lastEventId = -1
local renderConnection: RBXScriptConnection? = nil
local carSounds: { [string]: Sound } = {}
local carTracks: { [string]: AnimationTrack } = {}
local currentCarTrack: AnimationTrack? = nil
local lastCueId = -1
local INTERPOLATION_DELAY = 0.1

-- // Local Methods

local function stopQueue(part: BasePart)
	local queue = queues[part]
	if not queue then
		return
	end
	queue.done = true
	if queue.tween then
		queue.tween:Cancel()
		queue.tween = nil
	end
	queues[part] = nil
end

local function stopTimeline(reset: boolean)
	local timeline = activeTimeline
	if timeline and timeline.sound then
		timeline.sound:Stop()
	end
	activeTimeline = nil
	if reset and carPart and carPart.Parent and initialCFrame then
		carPart.CFrame = initialCFrame
	end
end

local function playCue(data: any)
	if type(data) ~= "table" or type(data.id) ~= "number" or data.id <= lastCueId then
		return
	end
	local name = data.name
	if type(name) ~= "string" or string.sub(name, 1, 4) ~= "car/" then
		return
	end
	lastCueId = data.id
	local sound = carSounds[string.sub(name, 5)]
	if not sound then
		return
	end
	local looped = data.looped
	if looped == false then
		sound:Stop()
	elseif looped == true then
		sound.Looped = true
		if not sound.IsPlaying then
			sound:Play()
		end
	else
		sound.Looped = false
		sound:Stop()
		sound.TimePosition = 0
		sound:Play()
	end
end

local function playCarTrack(name: string)
	local track = carTracks[name]
	if not track or currentCarTrack == track then
		return
	end
	if currentCarTrack then
		currentCarTrack:Stop(0.1)
	end
	track:Play(0.1)
	currentCarTrack = track
end

local function applyEvent(eventState: any)
	latestEvent, hasEvent = eventState, true
	if not carPart or not carPart:IsDescendantOf(Workspace) then
		return
	end
	if type(eventState) ~= "table" or eventState.eventType ~= "CAR" then
		stopTimeline(
			eventState == nil or (type(eventState) == "table" and eventState.eventType == "NONE")
		)
		if currentCarTrack then
			currentCarTrack:Stop(0.1)
			currentCarTrack = nil
		end
		return
	end
	if type(eventState.id) ~= "number" or eventState.id < lastEventId then
		return
	end
	lastEventId = eventState.id
	if eventState.phase == "entering" then
		playCarTrack("open")
	elseif eventState.phase == "exiting" then
		playCarTrack("close")
	elseif eventState.phase == "driving" then
		playCarTrack("driving")
	end
	if eventState.phase ~= "driving" then
		stopTimeline(false)
		return
	end

	local data = eventState.data
	if
		type(data) ~= "table"
		or typeof(data.Origin) ~= "CFrame"
		or type(data.Segments) ~= "table"
		or type(eventState.startedAt) ~= "number"
	then
		return
	end

	local segments: { CarSegment } = {}
	for _, segment in data.Segments do
		if
			type(segment) == "table"
			and typeof(segment.CFrame) == "CFrame"
			and type(segment.Duration) == "number"
			and segment.Duration > 0
		then
			table.insert(segments, segment)
		end
	end
	stopQueue(carPart)
	stopTimeline(false)
	local sound = if typeof(data.Sound) == "Instance" and data.Sound:IsA("Sound")
		then data.Sound
		else nil
	activeTimeline = {
		id = eventState.id,
		part = carPart,
		sound = sound,
		origin = data.Origin,
		segments = segments,
		startedAt = eventState.startedAt,
	}
	if sound then
		sound:Play()
	end
end

local function renderTimeline()
	local timeline = activeTimeline
	if not timeline or not timeline.part:IsDescendantOf(Workspace) then
		return
	end
	local elapsed =
		math.max(Workspace:GetServerTimeNow() - timeline.startedAt - INTERPOLATION_DELAY, 0)
	local cframe, pitch = CarCurve.Evaluate(timeline.origin, timeline.segments, elapsed)
	timeline.part.CFrame = cframe
	if timeline.sound then
		timeline.sound.PlaybackSpeed = pitch
	end
end

local function runQueue(part: BasePart, queue: CarQueue)
	if queue.active then
		return
	end
	queue.active = true
	while queues[part] == queue do
		local segment = table.remove(queue.segments, 1)
		if not segment then
			if queue.done then
				break
			end
			task.wait()
			continue
		end

		local tween = TweenService:Create(
			part,
			TweenInfo.new(segment.Duration, Enum.EasingStyle.Linear),
			{ CFrame = segment.CFrame }
		)
		queue.tween = tween
		if queue.sound and segment.Pitch then
			TweenService:Create(
				queue.sound,
				TweenInfo.new(segment.Duration, Enum.EasingStyle.Linear),
				{ PlaybackSpeed = segment.Pitch }
			):Play()
		end
		tween:Play()
		tween.Completed:Wait()
		queue.tween = nil
	end

	if queues[part] == queue then
		queues[part] = nil
	end
end

-- // Main

local Car = {}

-- // Public Methods

local function bindCar()
	if carPart and carPart:IsDescendantOf(Workspace) then
		return
	end
	stopTimeline(false)
	for _, track in carTracks do
		track:Stop(0)
		track:Destroy()
	end
	table.clear(carTracks)
	table.clear(carSounds)
	currentCarTrack = nil
	carPart, carModel = nil, nil
	local model = Workspace
	for _, name in { "House", "EventSpecials", "CAR", "theCar" } do
		model = model and model:FindFirstChild(name)
	end
	local part = model and model:FindFirstChild("CarPart")
	local controller = model and model:FindFirstChild("AnimationController")
	local animator = controller and controller:FindFirstChild("Animator")
	local animations = model and model:FindFirstChild("Animations")
	local soundsFolder = part and part:FindFirstChild("sounds")
	if
		not part
		or not part:IsA("BasePart")
		or not animator
		or not animations
		or not soundsFolder
	then
		return
	end
	carModel, carPart = model, part
	initialCFrame = part.CFrame
	for alias, name in { open = "Open", close = "Exit", driving = "Driving" } do
		local animation = animations:FindFirstChild(name)
		if animation and animation:IsA("Animation") then
			local ok, track = pcall(animator.LoadAnimation, animator, animation)
			if ok then
				carTracks[alias] = track
				track.Looped = alias == "driving"
			end
		end
	end
	for alias, name in
		{
			stop = "kaput_stop",
			startFailed = "kaput_startFailed",
			start = "kaput_start",
			running = "kaput_running",
			running2 = "kaput_running2",
			doorOpen = "door_open",
			doorClose = "door_close",
		}
	do
		local sound = soundsFolder:FindFirstChild(name)
		if sound and sound:IsA("Sound") then
			carSounds[alias] = sound
		end
	end
	if hasEvent then
		applyEvent(latestEvent)
	end
end

function Car.Init()
	if renderConnection then
		return
	end
	renderConnection = RunService.PreRender:Connect(function()
		if os.clock() >= nextBind then
			nextBind = os.clock() + 0.5
			bindCar()
		end
		renderTimeline()
	end)
end

function Car.HandleRemote(action: string, data: any): boolean
	if action == "joe/bootstrap" then
		applyEvent(type(data) == "table" and data.event or nil)
		return false
	elseif action == "joe/event" then
		applyEvent(data)
		return false
	elseif action == "joe/cue" then
		playCue(data)
		return false
	elseif action == "CarDriveStart" then
		if
			type(data) ~= "table"
			or typeof(data.Part) ~= "Instance"
			or not data.Part:IsA("BasePart")
		then
			return true
		end
		local part = data.Part :: BasePart
		stopQueue(part)
		queues[part] = {
			segments = {},
			sound = typeof(data.Sound) == "Instance" and data.Sound:IsA("Sound") and data.Sound
				or nil,
			done = false,
			active = false,
			tween = nil,
		}
		return true
	elseif action == "CarDriveChunk" then
		if
			type(data) ~= "table"
			or typeof(data.Part) ~= "Instance"
			or not data.Part:IsA("BasePart")
		then
			return true
		end
		local part = data.Part :: BasePart
		local queue = queues[part]
		if not queue or type(data.Segments) ~= "table" then
			return true
		end
		for _, segment in data.Segments do
			if
				type(segment) == "table"
				and typeof(segment.CFrame) == "CFrame"
				and type(segment.Duration) == "number"
				and segment.Duration > 0
			then
				table.insert(queue.segments, segment)
			end
		end
		task.spawn(runQueue, part, queue)
		return true
	elseif action == "CarDriveEnd" then
		if
			type(data) == "table"
			and typeof(data.Part) == "Instance"
			and data.Part:IsA("BasePart")
		then
			stopQueue(data.Part)
		end
		return true
	end
	return false
end

function Car.Destroy()
	if renderConnection then
		renderConnection:Disconnect()
		renderConnection = nil
	end
	stopTimeline(true)
	if currentCarTrack then
		currentCarTrack:Stop(0)
		currentCarTrack = nil
	end
	local parts: { BasePart } = {}
	for part in queues do
		table.insert(parts, part)
	end
	for _, part in parts do
		stopQueue(part)
	end
end

return Car
