--!optimize 2

-- // Roblox Services

local CollectionService = game:GetService("CollectionService")
local HttpService = game:GetService("HttpService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

-- // Imports

local CarCurve =
	require(ReplicatedStorage:WaitForChild("SharedModules"):WaitForChild("JoeCarCurve"))
local JoeAssets = require(ReplicatedStorage:WaitForChild("SharedModules"):WaitForChild("JoeAssets"))

-- // Types

type Snapshot = {
	serverTime: number,
	sequence: number,
	cframe: CFrame,
	velocity: Vector3,
}

type CarTimeline = {
	startedAt: number,
	origin: CFrame,
	joeOffset: CFrame,
	segments: { any },
}

type EventState = {
	id: number,
	eventType: string,
	phase: string,
	startedAt: number,
	duration: number?,
}

-- // Settings

local INTERPOLATION_DELAY = 0.1
local MAX_EXTRAPOLATION = 0.1
local CORRECTION_SPEED = 30
local MAX_SNAPSHOTS = 32

-- // Constants

local VISUAL_NAME = "JoeVisual"
local OWNER_ATTRIBUTE = "JoeClientOwner"

local ANIMATION_ALIASES: { [string]: string } = table.freeze({
	sofa_sit_start = "SofaSitStart",
	sofa_sit_idle = "SofaSitIdle",
	sofa_laugh1 = "SofaLaugh1",
	sofa_laugh2 = "SofaLaugh2",
	sofa_angry = "SofaAngry",
	car_enter = "CarEnter",
	car_exit = "CarExit",
	car_idle = "CarIdle",
})

local CAR_ON_FOOT_PHASES: { [string]: boolean } = table.freeze({
	onFoot = true,
	pursuing = true,
	returning = true,
	stage = true,
})

local STATE_TRACKS: { [string]: string } = table.freeze({
	idle = "Idle",
	roaming = "Walk",
	investigating = "Walk",
	shocked = "Shocked",
	chasing = "Run",
	jumpscare = "Jumpscare",
	tvEvent = "SofaSitIdle",
	carEvent = "CarIdle",
	activity = "Idle",
})

-- // Variables

local serverJoe = Workspace:FindFirstChild("JoeNPC")
local template = JoeAssets.VisualTemplate()
local visual: Model? = nil
local rootPart: BasePart? = nil
local tracks: { [string]: AnimationTrack } = {}
local sounds: { [string]: Sound } = {}
local footsteps: { [string]: Sound } = {}
local emotionHeads: { [string]: Model } = {}
local snapshots: { Snapshot } = {}
local renderCFrame: CFrame? = nil
local currentTrack: AnimationTrack? = nil
local currentState = "idle"
local currentEventType: string? = nil
local currentEventPhase: string? = nil
local actionOverrideUntil = 0
local currentEmotion = "normal"
local lastSequence = -1
local lastCueId = -1
local lastEventId = -1
local footstepElapsed = 0
local footstepToggle: { [string]: boolean } = {
	carpet = false,
	gravel = false,
	plastic = false,
	wood = false,
	grass = false,
}
local renderConnection: RBXScriptConnection? = nil
local visualWatchConnection: RBXScriptConnection? = nil
local activeCarTimeline: CarTimeline? = nil
local ownerToken = HttpService:GenerateGUID(false)
local serverWatchConnection: RBXScriptConnection? = nil
local networkConnection: RBXScriptConnection? = nil
local lastPacketAt = -math.huge
local televisionEnabled = false
local lastTelevision: Instance? = nil
local nextWorldRefresh = 0
local initialized = false
local hasBootstrap = false
local started = false
local generation = 0

-- // Local Methods

local function setServerJoeHidden(hidden: boolean)
	local modifier = hidden and 1 or 0

	if not serverJoe then
		return
	end
	for _, instance in serverJoe:GetDescendants() do
		if instance:IsA("BasePart") or instance:IsA("Decal") then
			instance.LocalTransparencyModifier = modifier
		end
	end
end

local function hideServerJoe()
	setServerJoeHidden(true)
end

local function ownsVisual(): boolean
	local currentVisual = visual

	return currentVisual ~= nil
		and currentVisual.Parent == Workspace
		and currentVisual:GetAttribute(OWNER_ATTRIBUTE) == ownerToken
end

local function getServerJoePosition(): Vector3?
	local succeeded, pivot = pcall(function()
		return serverJoe:GetPivot()
	end)

	return succeeded and pivot.Position or nil
end

local function getVisualCandidates(): { Model }
	local candidates = {}

	for _, instance in Workspace:GetChildren() do
		if instance:IsA("Model") and instance.Name == VISUAL_NAME then
			table.insert(candidates, instance)
		end
	end

	return candidates
end

local function selectExistingVisual(): Model?
	local candidates = getVisualCandidates()
	if #candidates == 0 then
		return nil
	end

	local serverPosition = getServerJoePosition()
	local selected = candidates[1]
	local selectedDistance = math.huge

	if serverPosition then
		for _, candidate in candidates do
			local succeeded, pivot = pcall(function()
				return candidate:GetPivot()
			end)

			if succeeded then
				local distance = (pivot.Position - serverPosition).Magnitude
				if distance < selectedDistance then
					selected = candidate
					selectedDistance = distance
				end
			end
		end
	end

	for _, candidate in candidates do
		if candidate ~= selected then
			candidate:Destroy()
		end
	end

	return selected
end

local function stopVisualRuntime(model: Model)
	local joe = model:FindFirstChild("JOE")
	local animationController = joe and joe:FindFirstChildOfClass("AnimationController")
	local animator = animationController and animationController:FindFirstChildOfClass("Animator")

	if animator then
		for _, track in animator:GetPlayingAnimationTracks() do
			track:Stop(0)
		end
	end

	for _, instance in model:GetDescendants() do
		if instance:IsA("Sound") then
			instance:Stop()
		end
	end
end

local function resetRuntimeState()
	if renderConnection then
		renderConnection:Disconnect()
		renderConnection = nil
	end

	if visualWatchConnection then
		visualWatchConnection:Disconnect()
		visualWatchConnection = nil
	end

	if serverWatchConnection then
		serverWatchConnection:Disconnect()
		serverWatchConnection = nil
	end
	for _, track in tracks do
		track:Stop(0)
		track:Destroy()
	end
	initialized = false
	hasBootstrap = false

	rootPart = nil
	currentTrack = nil
	renderCFrame = nil
	currentState = "idle"
	currentEventType = nil
	currentEventPhase = nil
	actionOverrideUntil = 0
	currentEmotion = "normal"
	lastSequence = -1
	lastCueId = -1
	lastEventId = -1
	footstepElapsed = 0
	activeCarTimeline = nil

	table.clear(snapshots)
	table.clear(tracks)
	table.clear(sounds)
	table.clear(footsteps)
	table.clear(emotionHeads)

	for material in footstepToggle do
		footstepToggle[material] = false
	end
end

local function getSound(parent: Instance, name: string): Sound
	local sound = parent:FindFirstChild(name)
	assert(sound and sound:IsA("Sound"), "Missing Joe sound: " .. name)
	return sound
end

local function setEmotion(name: string)
	if currentEmotion == name then
		return
	end
	currentEmotion = name
	for emotionName, head in emotionHeads do
		local visible = emotionName == name
		for _, instance in head:GetDescendants() do
			if instance:IsA("BasePart") then
				instance.Transparency = visible and 0 or 1
				instance.LocalTransparencyModifier = visible and 0 or 1
			end
		end
	end
end

local function playTrack(name: string, fadeTime: number?)
	local track = tracks[name]
	if not track then
		return
	end

	if currentTrack == track then
		if not track.IsPlaying then
			track:Play(fadeTime or 0.15)
		end
		return
	end

	if currentTrack then
		currentTrack:Stop(fadeTime or 0.15)
	end

	track:Play(fadeTime or 0.15)
	currentTrack = track
end

local function updateStateTrack(horizontalSpeed: number)
	if Workspace:GetServerTimeNow() < actionOverrideUntil then
		return
	end
	if currentEventType == "CAR" then
		local phase = currentEventPhase
		if phase == "entering" or phase == "exiting" then
			return
		elseif phase == "seated" or phase == "engineStart" or phase == "driving" then
			playTrack("CarIdle")
			return
		elseif phase and CAR_ON_FOOT_PHASES[phase] then
			local movingTrack = phase == "pursuing" and "Run" or "Walk"
			playTrack(horizontalSpeed > 1 and movingTrack or "Idle")
			return
		end
	elseif
		currentEventType == "TV"
		and (currentEventPhase == "entering" or currentEventPhase == "exiting")
	then
		return
	elseif currentEventType == "ACTIVITY" then
		return
	end

	local desired = STATE_TRACKS[currentState] or "Idle"
	if currentState == "roaming" or currentState == "investigating" then
		desired = horizontalSpeed > 1 and "Walk" or "Idle"
	elseif currentState == "chasing" then
		desired = horizontalSpeed > 1 and "Run" or "Idle"
	end
	playTrack(desired)
end

local function playCue(data: { [string]: any })
	local id = data.id
	if type(id) ~= "number" or id <= lastCueId then
		return
	end
	lastCueId = id

	local name = data.name
	if type(name) ~= "string" then
		return
	end
	local sound = sounds[name]
	if not sound then
		return
	end
	local playbackSpeed = data.playbackSpeed
	if type(playbackSpeed) == "number" then
		sound.PlaybackSpeed = playbackSpeed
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

local function setTelevisionEnabled(enabled: boolean)
	televisionEnabled = enabled
	local current: Instance? = nil
	for _, tagged in CollectionService:GetTagged("JoeTelevision") do
		if tagged:IsA("BasePart") and tagged:IsDescendantOf(Workspace) then
			current = tagged
			break
		end
	end
	if not current then
		lastTelevision = nil
		return
	end
	local powered = current:GetAttribute("InteractionPowered")
	if type(powered) == "boolean" then
		enabled = powered
	end
	local changed = current ~= lastTelevision
		or current:GetAttribute("JoeTelevisionEnabled") ~= enabled
	lastTelevision = current
	if not changed then
		return
	end
	current:SetAttribute("JoeTelevisionEnabled", enabled)
	for _, child in current:GetChildren() do
		if child:IsA("SurfaceGui") or child:IsA("SurfaceLight") then
			child.Enabled = enabled
		elseif child:IsA("Sound") and (child.Name == "pluh" or child.Name == "static") then
			if enabled then
				child:Play()
			else
				child:Stop()
			end
		end
	end
end

local function refreshWorld()
	local current = Workspace:FindFirstChild("JoeNPC")
	if current ~= serverJoe or not serverWatchConnection then
		if serverWatchConnection then
			serverWatchConnection:Disconnect()
			serverWatchConnection = nil
		end
		serverJoe = current
		if current then
			setServerJoeHidden(initialized and #snapshots > 0)
			serverWatchConnection = current.DescendantAdded:Connect(function(child)
				if child:IsA("BasePart") or child:IsA("Decal") then
					child.LocalTransparencyModifier = (initialized and #snapshots > 0) and 1 or 0
				end
			end)
		end
	end
	setTelevisionEnabled(televisionEnabled)
end

local function handleEvent(eventState: EventState?)
	if not eventState then
		activeCarTimeline = nil
		currentEventType = nil
		currentEventPhase = nil
		lastEventId = math.max(lastEventId, 0)
		setTelevisionEnabled(false)
		return
	end
	if eventState.id < lastEventId then
		return
	end
	lastEventId = eventState.id
	currentEventType = eventState.eventType
	currentEventPhase = eventState.phase

	if eventState.eventType == "TV" then
		if eventState.phase == "entering" then
			playTrack("SofaSitStart", 0.1)
		elseif eventState.phase == "watching" then
			setTelevisionEnabled(true)
			playTrack("SofaSitIdle", 0.1)
		elseif eventState.phase == "exiting" then
			setTelevisionEnabled(false)
			playTrack("SofaSitStart", 0.1)
			local standUp = tracks.SofaSitStart
			if standUp then
				standUp.TimePosition = standUp.Length
				standUp:AdjustSpeed(-1)
			end
		else
			setTelevisionEnabled(false)
		end
	elseif eventState.eventType == "ACTIVITY" then
		activeCarTimeline = nil
		local data = (eventState :: any).data
		local enterName = type(data) == "table" and type(data.enter) == "string" and data.enter or nil
		local loopName = type(data) == "table" and type(data.loop) == "string" and data.loop or "Idle"
		local enterTrack = enterName and tracks[enterName]
		if eventState.phase == "entering" and enterTrack then
			playTrack(enterName, 0.1)
		elseif eventState.phase == "active" then
			local name = if tracks[loopName] then loopName else "Idle"
			tracks[name].Looped = true
			playTrack(name, 0.2)
		elseif eventState.phase == "exiting" and enterTrack then
			playTrack(enterName, 0.1)
			enterTrack.TimePosition = enterTrack.Length
			enterTrack:AdjustSpeed(-1)
		end
	elseif eventState.eventType == "CAR" then
		setTelevisionEnabled(false)
		if eventState.phase == "driving" then
			local data = (eventState :: any).data
			if
				type(data) == "table"
				and typeof(data.Origin) == "CFrame"
				and typeof(data.JoeOffset) == "CFrame"
				and type(data.Segments) == "table"
			then
				activeCarTimeline = {
					startedAt = eventState.startedAt,
					origin = data.Origin,
					joeOffset = data.JoeOffset,
					segments = data.Segments,
				}
			end
		else
			activeCarTimeline = nil
		end
		if eventState.phase == "entering" then
			playTrack("CarEnter", 0.05)
		elseif
			eventState.phase == "seated"
			or eventState.phase == "engineStart"
			or eventState.phase == "driving"
		then
			playTrack("CarIdle", 0.05)
		elseif eventState.phase == "exiting" then
			playTrack("CarExit", 0.05)
		end
	else
		activeCarTimeline = nil
		currentEventType = nil
		currentEventPhase = nil
		setTelevisionEnabled(false)
	end
end

local function addSnapshot(snapshot: Snapshot)
	if snapshot.sequence <= lastSequence then
		return
	end
	lastSequence = snapshot.sequence
	lastPacketAt = os.clock()
	table.insert(snapshots, snapshot)
	while #snapshots > MAX_SNAPSHOTS do
		table.remove(snapshots, 1)
	end
end

local function getRenderTarget(): (CFrame?, Vector3)
	local carTimeline = activeCarTimeline
	if carTimeline then
		local elapsed = Workspace:GetServerTimeNow() - carTimeline.startedAt - INTERPOLATION_DELAY
		local carCFrame = CarCurve.Evaluate(carTimeline.origin, carTimeline.segments, elapsed)
		return carCFrame * carTimeline.joeOffset, Vector3.zero
	end
	if #snapshots == 0 then
		return nil, Vector3.zero
	end

	local renderTime = Workspace:GetServerTimeNow() - INTERPOLATION_DELAY
	local first = snapshots[1]
	if renderTime <= first.serverTime then
		return first.cframe, first.velocity
	end

	for index = 2, #snapshots do
		local to = snapshots[index]
		if renderTime <= to.serverTime then
			local from = snapshots[index - 1]
			local duration = to.serverTime - from.serverTime
			local alpha = duration > 0
					and math.clamp((renderTime - from.serverTime) / duration, 0, 1)
				or 1
			return from.cframe:Lerp(to.cframe, alpha), from.velocity:Lerp(to.velocity, alpha)
		end
	end

	local newest = snapshots[#snapshots]
	local extrapolation = math.min(renderTime - newest.serverTime, MAX_EXTRAPOLATION)
	return newest.cframe + newest.velocity * math.max(extrapolation, 0), newest.velocity
end

local function playFootstep(deltaTime: number, velocity: Vector3)
	local horizontalSpeed = Vector3.new(velocity.X, 0, velocity.Z).Magnitude
	local carOnFoot = currentEventType == "CAR"
		and currentEventPhase ~= nil
		and CAR_ON_FOOT_PHASES[currentEventPhase] == true
	if
		horizontalSpeed < 1
		or currentState == "idle"
		or currentState == "shocked"
		or currentState == "jumpscare"
		or currentState == "tvEvent"
		or (currentState == "carEvent" and not carOnFoot)
	then
		footstepElapsed = 0
		return
	end

	footstepElapsed += deltaTime
	local interval = (currentState == "chasing" or currentEventPhase == "pursuing") and 0.385
		or 0.55
	if footstepElapsed < interval then
		return
	end
	footstepElapsed %= interval

	local currentRoot = rootPart
	if not currentRoot then
		return
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { visual :: Model, serverJoe }
	local result = Workspace:Raycast(currentRoot.Position, Vector3.new(0, -8, 0), params)
	local material = result and result.Instance:GetAttribute("footsteps_material")
	if typeof(material) ~= "string" or footstepToggle[material] == nil then
		return
	end

	local useSecond = footstepToggle[material]
	footstepToggle[material] = not useSecond
	local sound = footsteps[material .. (useSecond and "2" or "1")]
	if sound then
		sound.PlaybackSpeed = math.random(80, 120) / 100
		sound:Play()
	end
end

local function render(deltaTime: number)
	if not ownsVisual() then
		if renderConnection then
			renderConnection:Disconnect()
			renderConnection = nil
		end
		return
	end

	if os.clock() >= nextWorldRefresh then
		nextWorldRefresh = os.clock() + 0.5
		refreshWorld()
	end
	local targetCFrame, velocity = getRenderTarget()
	if not targetCFrame then
		return
	end

	if not renderCFrame then
		renderCFrame = targetCFrame
	else
		local alpha = 1 - math.exp(-CORRECTION_SPEED * deltaTime)
		renderCFrame = renderCFrame:Lerp(targetCFrame, alpha)
	end

	local currentVisual = visual
	if currentVisual then
		currentVisual:PivotTo(renderCFrame)
	end

	local horizontalSpeed = Vector3.new(velocity.X, 0, velocity.Z).Magnitude
	updateStateTrack(horizontalSpeed)
	playFootstep(deltaTime, velocity)
end

-- // Main

local JoeClient = {}

-- // Public Methods

function JoeClient.Init()
	if initialized and ownsVisual() then
		return
	end

	resetRuntimeState()

	local clone = selectExistingVisual()
	if not clone then
		clone = template:Clone()
		clone.Name = VISUAL_NAME
		clone.Parent = Workspace
	end

	clone:SetAttribute(OWNER_ATTRIBUTE, ownerToken)
	visual = clone
	rootPart = clone:FindFirstChild("HumanoidRootPart")

	assert(rootPart and rootPart:IsA("BasePart"), "JoeVisual HumanoidRootPart missing")

	stopVisualRuntime(clone)

	for _, instance in clone:GetDescendants() do
		if instance:IsA("BasePart") then
			instance.CanCollide = false
			instance.CanTouch = false
			instance.CanQuery = false
			instance.Massless = true
		end
	end

	local joe = clone:FindFirstChild("JOE")
	local animations = JoeAssets.Animations()
	local heads = clone:FindFirstChild("HEADS")
	local animationController = joe and joe:FindFirstChildOfClass("AnimationController")
	local animator = animationController and animationController:FindFirstChildOfClass("Animator")

	assert(animator, "JoeVisual Animator missing")
	assert(animations, "JoeVisual Animations missing")
	assert(heads, "JoeVisual HEADS missing")

	for _, animation in animations:GetChildren() do
		if animation:IsA("Animation") then
			local trackName = ANIMATION_ALIASES[animation.Name] or animation.Name
			local ok, track = pcall(animator.LoadAnimation, animator, animation)
			if ok then
				tracks[trackName] = track
			else
				warn("Joe animation unavailable: " .. animation.Name)
			end
		end
	end

	for _, name in { "Idle", "Walk", "Run", "SofaSitIdle", "CarIdle" } do
		if tracks[name] then
			tracks[name].Looped = true
		end
	end

	local defaultSounds = rootPart:FindFirstChild("DEFAULT_SOUNDS")
	local televisionSounds = rootPart:FindFirstChild("TV_SOUNDS")
	local footstepSounds = rootPart:FindFirstChild("FOOTSTEPS")

	assert(defaultSounds, "JoeVisual DEFAULT_SOUNDS missing")
	assert(televisionSounds, "JoeVisual TV_SOUNDS missing")
	assert(footstepSounds, "JoeVisual FOOTSTEPS missing")

	sounds = {
		thinking = getSound(defaultSounds, "hmm"),
		gasp = getSound(defaultSounds, "gasp"),
		whistle = getSound(defaultSounds, "whistle1"),
		angry = getSound(defaultSounds, "angry"),
		laugh = getSound(defaultSounds, "laugh1"),
		tvLaugh1 = getSound(televisionSounds, "laugh1"),
		tvLaugh2 = getSound(televisionSounds, "laugh2"),
		tvAngry = getSound(televisionSounds, "angry"),
	}

	footsteps = {
		carpet1 = getSound(footstepSounds, "carpet1"),
		carpet2 = getSound(footstepSounds, "carpet2"),
		gravel1 = getSound(footstepSounds, "garvel1"),
		gravel2 = getSound(footstepSounds, "garvel2"),
		plastic1 = getSound(footstepSounds, "plastic1"),
		plastic2 = getSound(footstepSounds, "plastic2"),
		wood1 = getSound(footstepSounds, "wood1"),
		wood2 = getSound(footstepSounds, "wood2"),
		grass1 = getSound(footstepSounds, "grass1"),
		grass2 = getSound(footstepSounds, "grass2"),
	}

	emotionHeads = {
		normal = heads:FindFirstChild("NORMAL"),
		angry = heads:FindFirstChild("ANGRY"),
		tired = heads:FindFirstChild("TIRED"),
		shocked = heads:FindFirstChild("SHOCKED"),
	}

	for name, head in emotionHeads do
		assert(head and head:IsA("Model"), "JoeVisual head missing: " .. name)
	end

	currentEmotion = ""
	setEmotion("normal")
	playTrack("Idle", 0)

	visualWatchConnection = Workspace.ChildAdded:Connect(function(child)
		if child == visual or child.Name ~= VISUAL_NAME or not child:IsA("Model") then
			return
		end

		task.defer(function()
			if ownsVisual() and child.Parent == Workspace and child ~= visual then
				child:Destroy()
			end
		end)
	end)

	initialized = true
	refreshWorld()
	renderConnection = RunService.PreRender:Connect(render)
end

function JoeClient.HandleRemote(action: string, data: any): boolean
	if type(action) ~= "string" then
		return false
	end
	if string.sub(action, 1, 4) == "joe/" and (not initialized or not ownsVisual()) then
		return true
	end

	if action == "joe/bootstrap" then
		if
			type(data) ~= "table"
			or typeof(data.cframe) ~= "CFrame"
			or typeof(data.velocity) ~= "Vector3"
			or type(data.serverTime) ~= "number"
			or type(data.sequence) ~= "number"
		then
			return true
		end
		currentState = type(data.state) == "string" and data.state or currentState
		setEmotion(type(data.emotion) == "string" and data.emotion or "normal")
		table.clear(snapshots)
		lastSequence = data.sequence - 1
		addSnapshot(data :: Snapshot)
		renderCFrame = data.cframe
		local currentVisual = visual
		if currentVisual then
			currentVisual:PivotTo(data.cframe)
		end
		hasBootstrap = true
		hideServerJoe()
		handleEvent(data.event)
		return true
	elseif action == "joe/snapshot" then
		if
			type(data) == "table"
			and typeof(data.cframe) == "CFrame"
			and typeof(data.velocity) == "Vector3"
			and type(data.serverTime) == "number"
			and type(data.sequence) == "number"
		then
			addSnapshot(data :: Snapshot)
		end
		return true
	elseif action == "joe/state" then
		if type(data) == "table" then
			if type(data.state) == "string" then
				currentState = data.state
			end
			if type(data.emotion) == "string" then
				setEmotion(data.emotion)
			end
		end
		return true
	elseif action == "joe/cue" then
		if type(data) == "table" then
			playCue(data)
		end
		return true
	elseif action == "joe/event" then
		handleEvent(type(data) == "table" and data or nil)
		return true
	elseif action == "joe/jumpscare" then
		activeCarTimeline = nil
		local track = tracks.Jumpscare
		local duration = track and track.Length > 0 and track.Length / 0.75 or 2
		actionOverrideUntil = Workspace:GetServerTimeNow() + duration + 0.5
		playTrack("Jumpscare", 0.05)
		if track then
			track:AdjustSpeed(0.75)
		end
		return false
	end
	return false
end

-- Networking starts independently of streamed map objects and interface setup.
function JoeClient.Start()
	if started then
		return
	end
	started = true
	generation += 1
	local session = generation
	local remote = ReplicatedStorage:WaitForChild("main") :: RemoteEvent
	networkConnection = remote.OnClientEvent:Connect(function(action, data)
		JoeClient.HandleRemote(action, data)
	end)
	task.spawn(function()
		local warned = false
		while started and generation == session do
			if not initialized or not ownsVisual() then
				local ok, message = pcall(JoeClient.Init)
				if not ok then
					resetRuntimeState()
					setServerJoeHidden(false)
					if not warned then
						warn("Joe client initialization: " .. tostring(message))
						warned = true
					end
				end
			end
			if initialized and ownsVisual() and (not hasBootstrap or os.clock() - lastPacketAt > 2) then
				remote:FireServer("joe/ready")
			end
			task.wait(1)
		end
	end)
end

function JoeClient.GetVisual(): Model?
	return ownsVisual() and visual or nil
end

function JoeClient.Destroy()
	started = false
	generation += 1
	if networkConnection then
		networkConnection:Disconnect()
		networkConnection = nil
	end
	local ownedVisual = ownsVisual() and visual or nil

	resetRuntimeState()

	if ownedVisual and ownedVisual.Parent then
		ownedVisual:Destroy()
	end

	visual = nil

	if #getVisualCandidates() == 0 then
		setServerJoeHidden(false)
	end
end

return JoeClient

