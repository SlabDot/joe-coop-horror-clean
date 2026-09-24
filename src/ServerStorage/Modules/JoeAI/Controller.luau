--!optimize 2

-- // Roblox Services

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ServerStorage = game:GetService("ServerStorage")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

-- // Imports

local ActivityPlanner = require(script.Parent.ActivityPlanner)
local Awareness = require(script.Parent.Awareness)
local Config = require(script.Parent.Config)
local Diagnostics = require(script.Parent.Diagnostics)
local DoorController = require(script.Parent.DoorController)
local Jumpscare = require(script.Parent.Jumpscare)
local Navigation = require(script.Parent.Navigation)
local Perception = require(script.Parent.Perception)
local PlayerRegistry = require(script.Parent.PlayerRegistry)
local Presentation = require(script.Parent.Presentation)
local Pursuit = require(script.Parent.Pursuit)
local Replication = require(script.Parent.Replication)
local RouteNetwork = require(script.Parent.RouteNetwork)
local Strategy = require(script.Parent.Strategy)
local Types = require(script.Parent.Types)
local ActivitySpot = require(script.Parent.Events.ActivitySpot)
local CarEvent = require(script.Parent.Events.CarEvent)
local TVEvent = require(script.Parent.Events.TVEvent)
local General = require(ServerStorage.Modules.General)

-- // Types

type Difficulty = Types.Difficulty

-- // Constants

local VALID_STATES: {[string]: boolean} = table.freeze({
	idle = true,
	roaming = true,
	investigating = true,
	shocked = true,
	chasing = true,
	jumpscare = true,
	tvEvent = true,
	carEvent = true,
	dormant = true,
	activity = true,
	stunned = true,
}) :: {[string]: boolean}

-- States a stun or a trip may interrupt. Anything else is mid-event, mid-grab or asleep.
local INTERRUPTIBLE_STATES: {[string]: boolean} = table.freeze({
	idle = true,
	roaming = true,
	investigating = true,
	shocked = true,
	chasing = true,
	activity = true,
	tvEvent = true,
}) :: {[string]: boolean}

local DETECTION_BLOCKED_STATES: {[string]: boolean} = table.freeze({
	dormant = true,
	shocked = true,
	chasing = true,
	jumpscare = true,
	carEvent = true,
	stunned = true,
}) :: {[string]: boolean}

-- // Main

local Controller = {}
Controller.__index = Controller

-- // Local Methods

local function setServerOwnership(model: Model)
	for _, instance in model:GetDescendants() do
		if instance:IsA("BasePart") then
			pcall(function()
				instance:SetNetworkOwner(nil)
			end)
		end
	end
end

local function preserveRoamingMomentum(self: any)
	local position = self.activityPlanner:GetContinuityPosition()
	if position and self.rootPart.Parent then
		-- This command bridges only the short planning window. The validated path
		-- replaces it immediately, so route selection no longer looks like a stop.
		self.humanoid:MoveTo(position)
	end
end

local function restoreAfterEvent(self: any)
	self.navigation:Cancel()
	local carWeld = self.rootPart:FindFirstChild("JoeCarWeld")
	if carWeld and carWeld:IsA("WeldConstraint") then
		carWeld:Destroy()
	end
	self.rootPart.Anchored = false
	self.rootPart.AssemblyLinearVelocity = Vector3.zero
	self.rootPart.AssemblyAngularVelocity = Vector3.zero
	self.humanoid.AutoRotate = true
	self.humanoid.WalkSpeed = Config.RoamWalkSpeed
	self.presentation:SetCarAnimationLocked(false)
	self.perception:SetVisionExclusions({})
	self.rig:SetAttribute("CarPhase", nil)
	Replication.SetEvent(nil, nil)
	setServerOwnership(self.rig)
end

local function rootCFrameOnSpawn(self: any, spawnPart: BasePart): CFrame
	local standHeight = spawnPart.Size.Y * 0.5 + self.humanoid.HipHeight + self.rootPart.Size.Y * 0.5
	return spawnPart.CFrame + Vector3.new(0, standHeight, 0)
end

-- // Public Methods

function Controller.new(joeModel: Model, aiAssets: Script, difficulty: Difficulty): any
	local profile = Config.Difficulties[difficulty]
	assert(profile, "Invalid Joe difficulty: " .. tostring(difficulty))

	local humanoid = joeModel:FindFirstChildOfClass("Humanoid")
	local rootPart = joeModel:FindFirstChild("HumanoidRootPart")
	local mainRemote = ReplicatedStorage:FindFirstChild("main")
	assert(humanoid, "Joe Humanoid missing")
	assert(rootPart and rootPart:IsA("BasePart"), "Joe HumanoidRootPart missing")
	assert(mainRemote and mainRemote:IsA("RemoteEvent"), "ReplicatedStorage.main missing")

	local forceInitialCarEvent = Config.ForceInitialCarEvent
	if RunService:IsStudio() then
		local configScript = script.Parent.Config
		local testOverridesEnabled = configScript:GetAttribute("StudioTestOverridesEnabled") == true
		Diagnostics.SetEnabled(
			testOverridesEnabled and configScript:GetAttribute("StudioDiagnosticsEnabled") == true
		)
		local testSeed = testOverridesEnabled and configScript:GetAttribute("StudioTestSeed") or nil
		Diagnostics.SetSeed(type(testSeed) == "number" and testSeed ~= 0 and testSeed or nil)
		if testOverridesEnabled then
			local studioForceInitialCar = configScript:GetAttribute("StudioForceInitialCarEvent")
			if type(studioForceInitialCar) == "boolean" then
				forceInitialCarEvent = studioForceInitialCar
			end
		end
	else
		Diagnostics.SetEnabled(Config.DebugStrategy)
		Diagnostics.SetSeed(nil)
	end

	local registry = PlayerRegistry.new()
	local navigation = Navigation.new(humanoid, rootPart)
	local presentation = Presentation.new(joeModel)
	local perception = Perception.new(joeModel, rootPart, registry, profile)
	local doors = Workspace.House.Doors
	assert(doors:IsA("Folder"), "Joe door folder missing")
	local doorController = DoorController.new(rootPart, doors, General)
	local routeNetwork = RouteNetwork.new()
	local strategy = Strategy.new(registry, profile, routeNetwork)
	local activityPlanner = ActivityPlanner.new(rootPart, navigation, strategy, profile, routeNetwork)

	local self = setmetatable({
		rig = joeModel,
		aiAssets = aiAssets,
		humanoid = humanoid,
		rootPart = rootPart,
		mainRemote = mainRemote,
		registry = registry,
		navigation = navigation,
		presentation = presentation,
		perception = perception,
		doorController = doorController,
		strategy = strategy,
		activityPlanner = activityPlanner,
		routeNetwork = routeNetwork,
		difficulty = difficulty,
		profile = profile,
		state = "idle",
		generation = 0,
		running = false,
		started = false,
		destroyed = false,
		heartbeatDelta = 1 / 60,
		heartbeatConnection = nil,
		noiseConnection = nil,
		currentActivity = nil,
		activitySpot = nil,
		initialCarPending = forceInitialCarEvent,
		caughtTarget = nil,
		caughtHandler = nil,
		pendingSpawn = nil,
		wakeRequested = false,
		lastLostPlayer = nil,
		lastLostAt = -math.huge,
		stunSeconds = 0,
		tripAwaySeconds = nil,
	}, Controller)

	self.context = {
		rig = joeModel,
		humanoid = humanoid,
		rootPart = rootPart,
		mainRemote = mainRemote,
		navigation = navigation,
		presentation = presentation,
		perception = perception,
		strategy = strategy,
		routeNetwork = routeNetwork,
		difficulty = difficulty,
		profile = profile,
		blackboard = {},
		serverLagging = function()
			return self:ServerLagging()
		end,
		onCaught = function(player: Player): boolean
			local handler = self.caughtHandler
			if not handler then
				return true
			end
			return handler(player) ~= false
		end,
	}

	return self
end

function Controller.SetTargetFilter(self: any, filter: ((Player) -> boolean)?)
	self.registry:SetFilter(filter)
end

function Controller.SetCaughtHandler(self: any, handler: ((Player) -> boolean?)?)
	self.caughtHandler = handler
end

function Controller.Sleep(self: any)
	if self.destroyed then
		return
	end
	self.wakeRequested = false
	if self.state ~= "dormant" then
		self:SetState("dormant", "sleep")
	end
end

-- Always passes through dormant, so a wake mid-chase still drops the target and resets Joe.
function Controller.Wake(self: any, spawnPart: BasePart?)
	if self.destroyed then
		return
	end
	self.pendingSpawn = spawnPart
	self.wakeRequested = true
	if self.state ~= "dormant" then
		self:SetState("dormant", "wake")
	end
end

function Controller.CanBeStunned(self: any): boolean
	return not self.destroyed and INTERRUPTIBLE_STATES[self.state] == true
end

function Controller.Stun(self: any, seconds: number): boolean
	if not self:CanBeStunned() then
		return false
	end
	self.stunSeconds = seconds
	self:SetState("stunned", "stun")
	return true
end

-- A trip is the car event with a real wait at the far end, so it only starts from a calm state.
function Controller.StartTrip(self: any, awaySeconds: number): boolean
	if self.destroyed or (self.state ~= "roaming" and self.state ~= "idle" and self.state ~= "activity") then
		return false
	end
	self.tripAwaySeconds = awaySeconds
	self:SetState("carEvent", "trip")
	return true
end

function Controller.ServerLagging(self: any): boolean
	return self.heartbeatDelta > 0.12
end

function Controller.IsActive(self: any, state: string, generation: number): boolean
	return self.running and self.state == state and self.generation == generation
end

function Controller.WaitActive(self: any, state: string, generation: number, duration: number): boolean
	local deadline = os.clock() + duration
	while os.clock() < deadline do
		if not self:IsActive(state, generation) then
			return false
		end
		task.wait(math.min(0.05, math.max(deadline - os.clock(), 0)))
	end
	return self:IsActive(state, generation)
end

function Controller.SetState(self: any, state: string, reason: string?)
	assert(VALID_STATES[state], "Invalid Joe state: " .. state)
	if self.state == state then
		return
	end

	local previous = self.state
	self.generation += 1
	self.navigation:Cancel()
	if previous == "idle" then
		self.presentation:GetSound("thinking"):Stop()
		Replication.Cue("thinking", nil, false)
	end
	if previous == "roaming" then
		self.currentActivity = nil
		self.activityPlanner:Interrupt()
	end
	self.state = state
	self.rig:SetAttribute("AIState", state)
	Replication.SetState(state)
	Diagnostics.Record("stateTransition", {
		from = previous,
		to = state,
		reason = reason or "stateLoop",
		generation = self.generation,
	})
end

function Controller.HandleIdle(self: any, generation: number): string?
	-- Idle is now a transition state, not a blocking "thinking" phase. Strategic
	-- events can still stop Joe explicitly, while normal patrol resumes immediately.
	self.presentation:GetSound("thinking"):Stop()
	Replication.Cue("thinking", nil, false)
	self.humanoid.AutoRotate = true
	self.humanoid.WalkSpeed = Config.RoamWalkSpeed
	self.presentation:SetEmotion("normal")
	self.presentation:Play("Idle")

	return self:IsActive("idle", generation) and "roaming" or nil
end

function Controller.HandleRoaming(self: any, generation: number): string?
	self.humanoid.AutoRotate = true
	self.humanoid.WalkSpeed = Config.RoamWalkSpeed

	local choice = self.currentActivity
	if not choice and self.initialCarPending then
		local carPoint = Workspace.PathfindingPoints.Event.CAR
		assert(carPoint:IsA("BasePart"), "Joe car event point missing")
		local intent = self.strategy:GetCurrentIntent()
		choice = {
			key = "event:CAR",
			state = "carEvent",
			position = carPoint.Position,
			groupId = intent and intent.groupId or 0,
			memberUserIds = intent and intent.memberUserIds or {},
			duration = 0,
			phase = "ambient",
			appliesPressure = false,
			cancelOnGroupChange = false,
			destinationSource = "eventPoint",
		}
		Diagnostics.Record("activitySelected", {
			groupId = choice.groupId,
			phase = "ambient",
			position = choice.position,
			destinationSource = "eventPoint",
			state = "carEvent",
			forced = true,
		})
	end
	choice = choice or self.activityPlanner:Select()
	if not self:IsActive("roaming", generation) then
		self.activityPlanner:Interrupt()
		return nil
	end
	self.currentActivity = choice
	if not choice then
		-- No artificial thinking state. Failed/cooling destinations are skipped and
		-- selection retries on the next scheduler slice without cancelling movement.
		preserveRoamingMomentum(self)
		task.wait()
		return self:IsActive("roaming", generation) and "roaming" or nil
	end

	local token = self.navigation:NewToken()
	local succeeded, result = self.navigation:FollowPath(
		choice.position,
		token,
		function()
			return self:IsActive("roaming", generation)
				and (not choice.deadline or os.clock() < choice.deadline)
		end,
		function()
			return self:ServerLagging()
		end,
		function(waypointPosition: Vector3)
			if choice.destinationSource ~= "authoredNode"
				or (choice.phase == "ambient" and choice.cancelOnGroupChange == false)
			then
				return true
			end
			local safe: boolean
			if choice.phase == "disengage" then
				safe = self.strategy:ValidateRetreat(
					choice.groupId,
					choice.position,
					nil,
					self.rootPart.Position,
					waypointPosition
				)
			else
				safe = self.strategy:ValidateStrategicProgress(
					self.rootPart.Position,
					waypointPosition,
					choice.position
				)
			end
			if not safe then
				choice.safetyCancelled = true
				return false
			end
			return true
		end,
		choice.preparedWaypoints
	)
	if not self:IsActive("roaming", generation) then
		return nil
	end

	self.currentActivity = nil
	if not succeeded then
		if choice.safetyCancelled then
			self.activityPlanner:AbortForSafety(choice)
			return "roaming"
		elseif result == "noPath" or result == "stuck" then
			self.activityPlanner:RecordFailure(choice, result)
		elseif result == "cancelled" and choice.deadline and os.clock() >= choice.deadline then
			self.activityPlanner:Complete(choice)
			preserveRoamingMomentum(self)
			return "roaming"
		end
		preserveRoamingMomentum(self)
		return "roaming"
	end

	self.activityPlanner:MarkUsed(choice)
	local continuePlan, startsPressure = self.activityPlanner:Complete(choice)
	if startsPressure and choice.sectorId and choice.memberUserIds then
		self.strategy:RecordPressure(choice.groupId, choice.sectorId, choice.memberUserIds)
	end
	if choice.state == "carEvent" then
		self.initialCarPending = false
	end
	if choice.state ~= "roaming" then
		self.activitySpot = choice.spot
		return choice.state
	end
	preserveRoamingMomentum(self)
	if choice.duration > 0
		and not self:WaitActive("roaming", generation, choice.duration)
	then
		return nil
	end
	-- Continue selecting the next route without bouncing through idle; SetState
	-- cancels movement on state changes, which caused a visible stop between legs.
	return "roaming"
end

function Controller.HandleInvestigating(self: any, generation: number): string?
	local cue = self.perception:ConsumeInvestigationCue()
	if not cue then
		return "roaming"
	end

	self.humanoid.AutoRotate = true
	self.humanoid.WalkSpeed = Config.RoamWalkSpeed
	self.presentation:SetEmotion("normal")
	local token = self.navigation:NewToken()
	self.navigation:FollowPath(
		cue.position,
		token,
		function()
			return self:IsActive("investigating", generation) and self.perception:GetTarget() == nil
		end,
		function()
			return self:ServerLagging()
		end
	)
	if not self:IsActive("investigating", generation) then
		return nil
	end
	if self.perception:GetTarget() then
		return "shocked"
	end

	local elapsed = 0
	local duration = cue.kind == "visual"
		and Config.VisionInvestigationDuration
		or math.clamp(self.profile.SearchDuration, 2, 4)
	while elapsed < duration and self:IsActive("investigating", generation) do
		if self.perception:GetTarget() then
			return "shocked"
		end
		task.wait(0.1)
		elapsed += 0.1
	end
	return self:IsActive("investigating", generation) and "roaming" or nil
end

function Controller.HandleShocked(self: any, generation: number): string?
	self.humanoid:MoveTo(self.rootPart.Position)
	self.humanoid.WalkSpeed = 0
	self.humanoid.AutoRotate = false
	self.presentation:SetEmotion("shocked")
	local shockedTrack = self.presentation:Play("Shocked")
	self.presentation:GetSound("gasp"):Play()
	Replication.Cue("gasp")

	local targetPosition = self.perception:GetLastSeenPosition()
	if targetPosition then
		local offset = targetPosition - self.rootPart.Position
		local flatDirection = Vector3.new(offset.X, 0, offset.Z)
		if flatDirection.Magnitude > 0.1 then
			TweenService:Create(
				self.rootPart,
				TweenInfo.new(0.3, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
				{CFrame = CFrame.new(self.rootPart.Position, self.rootPart.Position + flatDirection)}
			):Play()
		end
	end

	local duration = shockedTrack.Length > 0 and shockedTrack.Length or 1.5
	local runLeadTime = math.min(Config.AnimationTransitionLeadTime, duration)
	if not self:WaitActive("shocked", generation, duration - runLeadTime) then
		return nil
	end

	self.presentation:GetTrack("Run"):Play(0)
	if not self:WaitActive("shocked", generation, runLeadTime) then
		return nil
	end
	return "chasing"
end

function Controller.HandleChasing(self: any, generation: number): string?
	local result, target = Pursuit.Run(self.context, function()
		return self:IsActive("chasing", generation)
	end)

	if result == "caught" and target then
		local intent = self.strategy:GetIntentForPlayer(target.player)
		if intent then
			self.strategy:RecordPressure(intent.groupId, intent.sectorId, {target.player.UserId})
		end
		self.caughtTarget = target
		return "jumpscare"
	end
	if result == "investigate" then
		self.perception:ForgetTarget()
		return "investigating"
	end
	if result == "lost" or result == "unreachable" then
		local player = self.perception:GetTargetPlayer()
		local intent = player and self.strategy:GetIntentForPlayer(player) or nil
		if intent and player then
			self.strategy:RecordPressure(intent.groupId, intent.sectorId, {player.UserId})
			self.activityPlanner:RequestDisengage(intent)
		end
		if player and result == "unreachable" then
			self.registry:Ignore(player, Config.ChaseUnreachableIgnoreDuration)
		elseif player then
			self.lastLostPlayer = player
			self.lastLostAt = os.clock()
		end
		self.perception:ForgetTarget()
		return "roaming"
	end
	return nil
end

function Controller.HandleJumpscare(self: any, generation: number): string?
	local target = self.caughtTarget
	self.caughtTarget = nil

	if not target
		or not target.player
		or not target.character
		or target.player.Character ~= target.character
		or not target.character.Parent
	then
		self.perception:ForgetTarget()
		return self:IsActive("jumpscare", generation) and "idle" or nil
	end

	local succeeded, failure = xpcall(Jumpscare.Run, debug.traceback, self.context, target, function()
		return self:IsActive("jumpscare", generation)
	end)
	self.perception:ForgetTarget()
	if not succeeded then
		error(failure, 0)
	end
	return self:IsActive("jumpscare", generation) and "idle" or nil
end

function Controller.HandleDormant(self: any, generation: number): string?
	restoreAfterEvent(self)
	self.caughtTarget = nil
	self.lastLostPlayer = nil
	self.perception:ForgetTarget()
	self.perception:ClearCues()
	self.humanoid:MoveTo(self.rootPart.Position)
	self.presentation:SetEmotion("normal")
	self.presentation:Play("Idle")

	while self:IsActive("dormant", generation) do
		local spawnPart = self.pendingSpawn
		if spawnPart then
			self.pendingSpawn = nil
			local rootCFrame = rootCFrameOnSpawn(self, spawnPart)
			self.rig:PivotTo(rootCFrame * self.rootPart.CFrame:ToObjectSpace(self.rig:GetPivot()))
			self.humanoid:MoveTo(rootCFrame.Position)
		end
		if self.wakeRequested then
			self.wakeRequested = false
			return "idle"
		end
		task.wait(0.1)
	end
	return nil
end

function Controller.HandleTVEvent(self: any, generation: number): string?
	local succeeded, failure = xpcall(function()
		TVEvent.Run(self.context, function()
			return self:IsActive("tvEvent", generation)
		end)
	end, debug.traceback)
	if not self.destroyed then
		restoreAfterEvent(self)
	end
	if not succeeded then
		error(failure, 0)
	end
	return self:IsActive("tvEvent", generation) and "idle" or nil
end

function Controller.HandleActivity(self: any, generation: number): string?
	local spot = self.activitySpot
	self.activitySpot = nil
	if not spot then
		return self:IsActive("activity", generation) and "roaming" or nil
	end
	local succeeded, failure = xpcall(ActivitySpot.Run, debug.traceback, self.context, spot, function()
		return self:IsActive("activity", generation)
	end)
	if not self.destroyed then
		restoreAfterEvent(self)
	end
	if not succeeded then
		error(failure, 0)
	end
	return self:IsActive("activity", generation) and "roaming" or nil
end

function Controller.HandleStunned(self: any, generation: number): string?
	self.perception:ForgetTarget()
	self.perception:ClearCues()
	self.humanoid:MoveTo(self.rootPart.Position)
	self.humanoid.WalkSpeed = 0
	self.humanoid.AutoRotate = false
	self.presentation:SetEmotion("shocked")
	self.presentation:Play("Shocked")
	self.presentation:GetSound("gasp"):Play()
	Replication.Cue("gasp")

	local finished = self:WaitActive("stunned", generation, self.stunSeconds)
	self.humanoid.AutoRotate = true
	self.humanoid.WalkSpeed = Config.RoamWalkSpeed
	self.presentation:SetEmotion("normal")
	return finished and "idle" or nil
end

function Controller.HandleCarEvent(self: any, generation: number): string?
	local awaySeconds = self.tripAwaySeconds
	self.tripAwaySeconds = nil
	if not Config.CarEventEnabled and not awaySeconds then
		return self:IsActive("carEvent", generation) and "idle" or nil
	end
	self.context.blackboard.tripAwaySeconds = awaySeconds
	local succeeded, failure = xpcall(function()
		CarEvent.Run(self.context, function()
			return self:IsActive("carEvent", generation)
		end)
	end, debug.traceback)
	if not self.destroyed then
		restoreAfterEvent(self)
	end
	if not succeeded then
		error(failure, 0)
	end
	return self:IsActive("carEvent", generation) and "idle" or nil
end

function Controller.RunStateLoop(self: any)
	local handlers: {[string]: (self: any, generation: number) -> string?} = {
		idle = Controller.HandleIdle,
		roaming = Controller.HandleRoaming,
		investigating = Controller.HandleInvestigating,
		shocked = Controller.HandleShocked,
		chasing = Controller.HandleChasing,
		jumpscare = Controller.HandleJumpscare,
		dormant = Controller.HandleDormant,
		activity = Controller.HandleActivity,
		tvEvent = Controller.HandleTVEvent,
		carEvent = Controller.HandleCarEvent,
		stunned = Controller.HandleStunned,
	} :: {[string]: (self: any, generation: number) -> string?}

	while self.running do
		local state = self.state
		local generation = self.generation
		local handler = handlers[state]
		assert(handler, "Missing Joe handler: " .. state)
		local succeeded, nextState = xpcall(function()
			return handler(self, generation)
		end, debug.traceback)

		if not succeeded then
			warn("[JoeAI] State failed: " .. tostring(nextState))
			if self.running and self.generation == generation then
				self:SetState("idle")
			end
		elseif self.running and self.generation == generation then
			self:SetState(nextState or "idle")
		end

		task.wait()
	end
end

function Controller.Start(self: any)
	if self.started or self.destroyed then
		return
	end
	self.started = true
	self.running = true
	self.rig:SetAttribute("AIState", self.state)
	self.rig:SetAttribute("AIDifficulty", self.difficulty)
	Replication.Bind(self.rig, self.rootPart)

	setServerOwnership(self.rig)
	local car = Workspace.House.EventSpecials.CAR.theCar
	assert(car:IsA("Model"), "Joe car model missing")
	setServerOwnership(car)

	self.registry:Start()
	Diagnostics.Record("controllerStarted", {
		difficulty = self.difficulty,
		forcedInitialCar = self.initialCarPending,
	})
	self.noiseConnection = Awareness.Connect(function(cue)
		if self.state == "dormant" or not self.registry:IsEligible(cue.player) then
			return
		end
		if self.perception:HearNoise(cue) then
			self.strategy:RecordHeard(cue.player)
		end
	end)
	self.heartbeatConnection = RunService.Heartbeat:Connect(function(deltaTime)
		if not self.running then
			return
		end
		if self.humanoid.Health <= 0 or not self.rig:IsDescendantOf(Workspace) or not self.rootPart.Parent then
			self:Destroy()
			return
		end
		self.heartbeatDelta = deltaTime
		Replication.Tick(deltaTime)
		if self.state == "dormant" then
			self.presentation:Update(deltaTime, self.state)
			self.doorController:Update(deltaTime)
			return
		end
		local intent = self.strategy:Update(deltaTime, self.rootPart.Position)
		if self.state == "roaming"
			and self.currentActivity
			and self.currentActivity.cancelOnGroupChange ~= false
			and (not intent or self.currentActivity.groupId ~= intent.groupId)
		then
			self:SetState("idle", "groupChanged")
		elseif self.state == "roaming"
			and self.currentActivity
			and self.currentActivity.phase == "ambient"
			and self.currentActivity.destinationSource == "authoredNode"
			and intent
			and self.activityPlanner:ShouldPrioritizeUpperFloor(intent)
		then
			self:SetState("idle", "upperFloorPriority")
		end

		local target, visualCue = self.perception:Update(deltaTime)
		if target then
			self.strategy:RecordSeen(target.player)
		end
		if visualCue then
			self.strategy:RecordSeen(visualCue.player)
			Diagnostics.Record("contactAccepted", {
				kind = "visual",
				userId = visualCue.player.UserId,
				position = visualCue.position,
			})
		end
		self.presentation:Update(deltaTime, self.state)
		self.doorController:Update(deltaTime)

		if self.initialCarPending then
			self.perception:ClearCues()
		elseif target and not DETECTION_BLOCKED_STATES[self.state] then
			local reacquired = target.player == self.lastLostPlayer
				and os.clock() - self.lastLostAt < Config.ChaseReacquireGraceDuration
			self:SetState(reacquired and "chasing" or "shocked", "confirmedSight")
		elseif not target
			and (self.state == "idle" or self.state == "roaming" or self.state == "activity")
			and self.perception:GetInvestigationCue()
		then
			self:SetState("investigating", "acceptedCue")
		end
	end)

	task.spawn(function()
		self:RunStateLoop()
	end)
end

function Controller.Destroy(self: any)
	if self.destroyed then
		return
	end

	self.destroyed = true
	self.running = false
	self.started = false
	self.generation += 1

	if self.heartbeatConnection then
		self.heartbeatConnection:Disconnect()
		self.heartbeatConnection = nil
	end
	if self.noiseConnection then
		self.noiseConnection:Disconnect()
		self.noiseConnection = nil
	end
	if self.state == "tvEvent" or self.state == "carEvent" or self.state == "activity" then
		restoreAfterEvent(self)
	end

	Diagnostics.Record("controllerDestroyed", {
		state = self.state,
		generation = self.generation,
	})
	self.navigation:Destroy()
	self.doorController:Destroy()
	self.activityPlanner:Destroy()
	self.strategy:Destroy()
	self.routeNetwork:Destroy()
	self.perception:Destroy()
	self.presentation:Destroy()
	self.registry:Destroy()
	Replication.Unbind(self.rig)
	self.rootPart.Anchored = false
	self.humanoid.AutoRotate = true
end

return Controller
