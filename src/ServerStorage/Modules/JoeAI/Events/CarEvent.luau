--!optimize 2

-- // Roblox Services

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

-- // Imports

local CarCurve = require(ReplicatedStorage.SharedModules.JoeCarCurve)
local Config = require(script.Parent.Parent.Config)
local Jumpscare = require(script.Parent.Parent.Jumpscare)
local Pursuit = require(script.Parent.Parent.Pursuit)
local Replication = require(script.Parent.Parent.Replication)

-- // Types

type CarSegment = {
	CFrame: CFrame,
	Duration: number,
	Pitch: number,
}

type DriveResult = {
	completed: boolean,
	interrupted: boolean,
	nextIndex: number,
}

-- // Constants

local STAGE_IDLE_SECONDS = 2.5

-- // Main

local CarEvent = {}

-- // Local Methods

local function waitWhileActive(duration: number, isActive: () -> boolean): boolean
	local deadline = os.clock() + duration
	while os.clock() < deadline do
		if not isActive() then
			return false
		end
		task.wait(math.min(0.05, math.max(deadline - os.clock(), 0)))
	end
	return isActive()
end

local function waitInterruptible(
	duration: number,
	isActive: () -> boolean,
	shouldInterrupt: () -> boolean
): (boolean, boolean)
	local deadline = os.clock() + duration
	local interrupted = false
	while os.clock() < deadline do
		if not isActive() then
			return false, interrupted
		end
		if shouldInterrupt() then
			interrupted = true
		end
		task.wait(math.min(0.05, math.max(deadline - os.clock(), 0)))
	end
	return isActive(), interrupted
end

local function setServerOwner(part: BasePart)
	pcall(function()
		part:SetNetworkOwner(nil)
	end)
end

local function getSortedWaypoints(folder: Instance): {BasePart}
	local indexed: {{part: BasePart, index: number}} = {}
	for _, child in folder:GetChildren() do
		if child:IsA("BasePart") then
			local index = tonumber(child.Name)
			if index then
				table.insert(indexed, {
					part = child,
					index = index,
				})
			end
		end
	end

	table.sort(indexed, function(left: {part: BasePart, index: number}, right: {part: BasePart, index: number})
		return left.index < right.index
	end)

	local waypoints: {BasePart} = table.create(#indexed)
	for index, data in indexed do
		waypoints[index] = data.part
	end
	return waypoints
end

local function catmullRom(p0: Vector3, p1: Vector3, p2: Vector3, p3: Vector3, alpha: number): Vector3
	local exponent = 0.5
	local t0 = 0
	local t1 = t0 + math.max((p1 - p0).Magnitude ^ exponent, 0.001)
	local t2 = t1 + math.max((p2 - p1).Magnitude ^ exponent, 0.001)
	local t3 = t2 + math.max((p3 - p2).Magnitude ^ exponent, 0.001)
	local time = t1 + alpha * (t2 - t1)

	local a1 = p0 * ((t1 - time) / (t1 - t0)) + p1 * ((time - t0) / (t1 - t0))
	local a2 = p1 * ((t2 - time) / (t2 - t1)) + p2 * ((time - t1) / (t2 - t1))
	local a3 = p2 * ((t3 - time) / (t3 - t2)) + p3 * ((time - t2) / (t3 - t2))
	local b1 = a1 * ((t2 - time) / (t2 - t0)) + a2 * ((time - t0) / (t2 - t0))
	local b2 = a2 * ((t3 - time) / (t3 - t1)) + a3 * ((time - t1) / (t3 - t1))
	return b1 * ((t2 - time) / (t2 - t1)) + b2 * ((time - t1) / (t2 - t1))
end

local function buildForwardCurve(originCFrame: CFrame, waypoints: {BasePart}): {Vector3}
	if #waypoints == 0 then
		return {}
	end

	local points = {originCFrame.Position}
	for _, waypoint in waypoints do
		if (waypoint.Position - points[#points]).Magnitude > 0.01 then
			table.insert(points, waypoint.Position)
		end
	end
	if #points < 2 then
		return {}
	end

	local startVirtual = points[1] + originCFrame.LookVector * 10
	local endDirection = points[#points] - points[#points - 1]
	local endVirtual = points[#points] + (endDirection.Magnitude > 0.01 and endDirection or originCFrame.LookVector * 10)
	table.insert(points, 1, startVirtual)
	table.insert(points, endVirtual)

	local curve: {Vector3} = {}
	for index = 2, #points - 2 do
		for sample = 0, Config.CarCurveSamples - 1 do
			table.insert(
				curve,
				catmullRom(
					points[index - 1],
					points[index],
					points[index + 1],
					points[index + 2],
					sample / Config.CarCurveSamples
				)
			)
		end
	end
	table.insert(curve, points[#points - 1])
	return curve
end

local function buildReverseCurve(
	originCFrame: CFrame,
	waypoints: {BasePart},
	garageCFrame: CFrame
): {Vector3}
	local points = {originCFrame.Position}
	for index = #waypoints - 1, 1, -1 do
		local position = waypoints[index].Position
		if (position - points[#points]).Magnitude > 0.01 then
			table.insert(points, position)
		end
	end
	if (garageCFrame.Position - points[#points]).Magnitude > 0.01 then
		table.insert(points, garageCFrame.Position)
	end
	if #points < 2 then
		return {}
	end

	table.insert(points, 1, points[1] + originCFrame.LookVector * 10)
	table.insert(points, garageCFrame.Position + garageCFrame.LookVector * 10)

	local curve: {Vector3} = {}
	for index = 2, #points - 2 do
		for sample = 0, Config.CarCurveSamples - 1 do
			table.insert(
				curve,
				catmullRom(
					points[index - 1],
					points[index],
					points[index + 1],
					points[index + 2],
					sample / Config.CarCurveSamples
				)
			)
		end
	end
	table.insert(curve, garageCFrame.Position)
	return curve
end

local function buildSegments(curve: {Vector3}, reverse: boolean, garageCFrame: CFrame?): {CarSegment}
	local totalSegments = #curve - 1
	if totalSegments <= 0 then
		return {}
	end

	local segments: {CarSegment} = {}
	for index = 1, totalSegments do
		local speedFactor = 1
		if index <= Config.CarAccelerationSegments then
			speedFactor = Config.CarMinimumSpeedFactor
				+ (1 - Config.CarMinimumSpeedFactor) * (index / Config.CarAccelerationSegments)
		end

		local segmentsFromEnd = totalSegments - index + 1
		if segmentsFromEnd <= Config.CarDecelerationSegments then
			local deceleration = Config.CarMinimumSpeedFactor
				+ (1 - Config.CarMinimumSpeedFactor) * (segmentsFromEnd / Config.CarDecelerationSegments)
			speedFactor = math.min(speedFactor, deceleration)
		end

		if curve[index - 1] and curve[index + 2] then
			local incoming = curve[index] - curve[index - 1]
			local outgoing = curve[index + 2] - curve[index + 1]
			if incoming.Magnitude > 0.001 and outgoing.Magnitude > 0.001 then
				speedFactor = math.min(
					speedFactor,
					math.clamp(incoming.Unit:Dot(outgoing.Unit), Config.CarMinimumSpeedFactor, 1)
				)
			end
		end

		local tangent = curve[index + 1] - curve[index]
		local distance = tangent.Magnitude
		if distance <= 0.001 then
			continue
		end

		local duration = distance / (Config.CarSpeed * speedFactor)
		local rotation = CFrame.lookAt(Vector3.zero, tangent) * CFrame.Angles(0, math.pi, 0)
		local targetCFrame = CFrame.new(curve[index + 1]) * rotation
		if reverse and garageCFrame then
			local remaining = totalSegments - index
			if remaining < Config.CarCurveSamples then
				local blend = 1 - remaining / Config.CarCurveSamples
				targetCFrame = CFrame.new(curve[index + 1]) * rotation:Lerp(garageCFrame.Rotation, blend)
			end
		end

		table.insert(segments, {
			CFrame = targetCFrame,
			Duration = duration,
			Pitch = 0.5
				+ (speedFactor - Config.CarMinimumSpeedFactor) / (1 - Config.CarMinimumSpeedFactor),
		})
	end
	return segments
end

local function driveSegments(
	context: any,
	simulationPart: BasePart,
	visualPart: BasePart,
	segments: {CarSegment},
	startIndex: number,
	runningSound: Sound,
	isActive: () -> boolean,
	setDriveTween: (Tween?) -> ()
): DriveResult
	local clientSegments: {CarSegment} = {}
	local totalDuration = 0
	for index = startIndex, #segments do
		local segment = segments[index]
		table.insert(clientSegments, segment)
		totalDuration += segment.Duration
	end
	Replication.SetEvent("CAR", "driving", totalDuration, {
		Part = visualPart,
		Sound = runningSound,
		Origin = simulationPart.CFrame,
		JoeOffset = simulationPart.CFrame:ToObjectSpace(context.rootPart.CFrame),
		Segments = clientSegments,
	})

	for index = startIndex, #segments do
		local segment = segments[index]
		local simulationTween = TweenService:Create(
			simulationPart,
			TweenInfo.new(segment.Duration, Enum.EasingStyle.Linear),
			{CFrame = segment.CFrame}
		)
		setDriveTween(simulationTween)
		simulationTween:Play()
		local active, interrupted = waitInterruptible(
			segment.Duration,
			isActive,
			function()
				return context.perception:GetTarget() ~= nil
					or context.perception:GetInvestigationCue() ~= nil
			end
		)
		simulationTween:Cancel()
		simulationTween:Destroy()
		setDriveTween(nil)
		if not active then
			return {
				completed = false,
				interrupted = false,
				nextIndex = index,
			}
		end

		simulationPart.CFrame = segment.CFrame
		setServerOwner(simulationPart)
		if interrupted then
			return {
				completed = false,
				interrupted = true,
				nextIndex = index + 1,
			}
		end
	end

	return {
		completed = true,
		interrupted = false,
		nextIndex = #segments + 1,
	}
end

local function createCarWeld(rootPart: BasePart, seatPoint: BasePart): WeldConstraint
	local weld = Instance.new("WeldConstraint")
	weld.Name = "JoeCarWeld"
	weld.Part0 = rootPart
	weld.Part1 = seatPoint
	weld.Parent = rootPart
	setServerOwner(rootPart)
	setServerOwner(seatPoint)
	return weld
end

local function playDoorSounds(isActive: () -> boolean, closeDelay: number)
	task.spawn(function()
		if not waitWhileActive(0.2, isActive) then
			return
		end
		Replication.Cue("car/doorOpen")
		if not waitWhileActive(closeDelay, isActive) then
			return
		end
		Replication.Cue("car/doorClose")
	end)
end

-- The garage door lives with the interior room folders, not in the car event folder, and is
-- named for a human rather than for this lookup. Resolve it by search so a re-parent or a
-- rename does not take the whole event down with it.
local function resolveGarageHinge(data: Instance): BasePart
	local door = data:FindFirstChild("garage_door")
		or workspace:FindFirstChild("garage_door", true)
		or workspace:FindFirstChild("Garage Door", true)
	local hinge = door and door:FindFirstChild("HINGE")
	assert(hinge and hinge:IsA("BasePart"), "Joe garage hinge missing")
	return hinge
end

-- // Public Methods

function CarEvent.Run(context: any, isContextActive: () -> boolean): boolean
	local eventRunning = true
	local function isActive(): boolean
		return eventRunning and isContextActive()
	end
	local data = workspace.House.EventSpecials.CAR
	assert(data:IsA("Folder"), "Joe car event folder missing")
	local car = data.theCar
	local carPart = car.CarPart
	local simulationPart = data.CarPartServerTween
	local exitPoint = car.exit_point
	local pathFolder = data.path
	local stagePoint = data.stage2point
	local garageHinge = resolveGarageHinge(data)
	assert(car:IsA("Model"), "Joe car model missing")
	assert(carPart:IsA("BasePart"), "Joe car main part missing")
	assert(simulationPart:IsA("BasePart"), "Joe car simulation part missing")
	assert(exitPoint:IsA("BasePart"), "Joe car exit point missing")
	assert(pathFolder:IsA("Model") or pathFolder:IsA("Folder"), "Joe car path missing")
	assert(stagePoint:IsA("BasePart"), "Joe car stage point missing")
	assert(garageHinge:IsA("BasePart"), "Joe garage hinge missing")

	local sounds = carPart.sounds
	local garageClosedCFrame = garageHinge.CFrame
	local garageOpenCFrame = CFrame.new(-25.875, 30.395, 175.75) * CFrame.Angles(math.rad(90), 0, 0)
	local carInitialCFrame = carPart.CFrame
	local simulationInitialCFrame = carPart.CFrame
	local exitOffset = carPart.CFrame:ToObjectSpace(exitPoint.CFrame)
	local garageTween: Tween? = nil
	local driveTween: Tween? = nil
	local garageParkedCFrame = CFrame.new(-13.369, 18.157, 191.554) * CFrame.Angles(0, math.rad(180), 0)
	local waypoints = getSortedWaypoints(pathFolder)
	local carWeld: WeldConstraint? = nil

	local function getExitCFrame(): CFrame
		return simulationPart.CFrame * exitOffset
	end

	local function getPursuitEgressCFrame(): CFrame
		local exitCFrame = getExitCFrame()
		local offset = stagePoint.Position - exitCFrame.Position
		local direction = Vector3.new(offset.X, 0, offset.Z)
		if direction.Magnitude <= 0.1 then
			local lookVector = exitCFrame.LookVector
			direction = Vector3.new(lookVector.X, 0, lookVector.Z)
		end

		if direction.Magnitude <= 0.1 then
			return exitCFrame
		end

		direction = direction.Unit
		local distance = math.min(6, Vector3.new(offset.X, 0, offset.Z).Magnitude)
		if distance <= 0.1 then
			distance = 4
		end

		local position = exitCFrame.Position + direction * distance
		return CFrame.lookAt(position, position + direction)
	end

	local function ensureGarageOpen()
		if garageTween then
			garageTween:Cancel()
			garageTween:Destroy()
			garageTween = nil
		end
		garageHinge.CFrame = garageOpenCFrame
	end

	local function restoreOnFootState()
		context.navigation:Cancel()
		context.rootPart.Anchored = false
		context.rootPart.AssemblyLinearVelocity = Vector3.zero
		context.rootPart.AssemblyAngularVelocity = Vector3.zero
		context.humanoid.AutoRotate = true
		context.humanoid.WalkSpeed = Config.RoamWalkSpeed
		context.presentation:SetCarAnimationLocked(false)
		context.presentation:SetEmotion("normal")
		context.perception:SetVisionExclusions({})
		setServerOwner(context.rootPart)
	end

	local function setPhase(phase: string)
		context.rig:SetAttribute("CarPhase", phase)
		Replication.SetEvent("CAR", phase)
	end


	local function stopEngine()
		Replication.Cue("car/running", nil, false)
		Replication.Cue("car/running2", nil, false)
	end

	local function cleanup()
		eventRunning = false
		if driveTween then
			driveTween:Cancel()
			driveTween:Destroy()
			driveTween = nil
		end
		stopEngine()
		if garageTween then
			garageTween:Cancel()
			garageTween:Destroy()
			garageTween = nil
		end
		if carWeld then
			carWeld:Destroy()
			carWeld = nil
		end
		carPart.CFrame = carInitialCFrame
		simulationPart.CFrame = simulationInitialCFrame
		garageHinge.CFrame = garageClosedCFrame
		context.mainRemote:FireAllClients("CarDriveEnd", {Part = carPart})
		context.perception:SetVisionExclusions({})
		context.rootPart.Anchored = false
		context.humanoid.AutoRotate = true
		context.humanoid.WalkSpeed = Config.RoamWalkSpeed
		context.presentation:SetCarAnimationLocked(false)
		context.presentation:StopCurrent(0)
		context.rootPart.AssemblyLinearVelocity = Vector3.zero
		context.rootPart.AssemblyAngularVelocity = Vector3.zero
		context.rig:SetAttribute("CarPhase", nil)
		Replication.SetEvent(nil, nil)
		setServerOwner(context.rootPart)
		setServerOwner(simulationPart)
	end

	local function enterCar(): boolean
		setPhase("entering")
		context.navigation:Cancel()
		context.humanoid:MoveTo(context.rootPart.Position)
		context.humanoid.WalkSpeed = 0
		context.humanoid.AutoRotate = false
		context.presentation:SetCarAnimationLocked(true)
		context.rig:PivotTo(getExitCFrame())
		carWeld = createCarWeld(context.rootPart, simulationPart)
		context.perception:SetVisionExclusions({car})

		context.presentation:StopCurrent(0)
		local enterTrack = context.presentation:Play("CarEnter", 0)
		playDoorSounds(isActive, 1.5)
		if not waitWhileActive(enterTrack.Length > 0 and enterTrack.Length or 1, isActive) then
			return false
		end
		enterTrack:Stop(0)
		context.presentation:Play("CarIdle", 0)
		setPhase("seated")
		return true
	end

	local function exitCar(forPursuit: boolean?): boolean
		setPhase("exiting")
		stopEngine()

		if forPursuit then
			ensureGarageOpen()
		end

		context.navigation:Cancel()
		context.presentation:StopCurrent(0)
		local exitTrack = context.presentation:Play("CarExit", 0)
		playDoorSounds(isActive, 1.1)
		if not waitWhileActive(exitTrack.Length > 0 and exitTrack.Length or 1, isActive) then
			return false
		end
		exitTrack:Stop(0)

		if carWeld then
			carWeld:Destroy()
			carWeld = nil
		end

		context.rig:PivotTo(getExitCFrame())
		RunService.Heartbeat:Wait()
		restoreOnFootState()

		if forPursuit and isActive() then
			context.rig:PivotTo(getPursuitEgressCFrame())
			RunService.Heartbeat:Wait()
			restoreOnFootState()
		end

		setPhase("onFoot")
		return isActive()
	end

	local function hasOnFootThreat(): boolean
		return context.perception:GetTargetPlayer() ~= nil
	end

	local function resolveOnFootThreats(): string
		setPhase("pursuing")

		while isActive() do
			if not hasOnFootThreat() then
				context.perception:ClearCues()
				restoreOnFootState()
				return "clear"
			end

			local result, target = Pursuit.Run(context, isActive)

			if result == "cancelled" then
				restoreOnFootState()
				return "cancelled"
			end

			if result == "caught" and target then
				Jumpscare.Run(context, target, isActive)
				context.perception:ForgetTarget()
				context.perception:ClearCues()
				restoreOnFootState()
				return isActive() and "killed" or "cancelled"
			end

			if result == "lost" or result == "unreachable" then
				context.perception:ForgetTarget()
				restoreOnFootState()
				return "lost"
			end

			if result == "investigate" then
				context.perception:ForgetTarget()
				context.perception:ClearCues()
				restoreOnFootState()
				return "investigated"
			end

			restoreOnFootState()
			return "clear"
		end

		restoreOnFootState()
		return "cancelled"
	end

	local function getCarApproachPosition(): Vector3
		local distance = Config.CarReturnApproachDistance
		local exitCFrame = getExitCFrame()
		local exitPosition = exitCFrame.Position
		local candidates: {Vector3} = {
			exitPosition + exitCFrame.RightVector * distance,
			exitPosition - exitCFrame.RightVector * distance,
			exitPosition + exitCFrame.LookVector * distance,
			exitPosition - exitCFrame.LookVector * distance,
			exitPosition,
		}
		local closestPosition = exitPosition
		local closestDistance = math.huge
		for _, candidate in candidates do
			if context.navigation:ComputePath(candidate) then
				local candidateDistance = (context.rootPart.Position - candidate).Magnitude
				if candidateDistance < closestDistance then
					closestDistance = candidateDistance
					closestPosition = candidate
				end
			end
		end
		return closestPosition
	end

	local function returnToCar(): boolean
		setPhase("returning")
		restoreOnFootState()

		local attempts = 0
		while attempts < Config.CarReturnMaxAttempts and isActive() do
			if hasOnFootThreat() then
				local threatResult = resolveOnFootThreats()
				if threatResult == "cancelled" then
					return false
				end
				setPhase("returning")
				restoreOnFootState()
				continue
			end

			if (context.rootPart.Position - getExitCFrame().Position).Magnitude <= Config.CarReturnArrivalRadius then
				context.perception:ClearCues()
				return true
			end

			setPhase("returning")
			local approachPosition = getCarApproachPosition()
			local token = context.navigation:NewToken()
			local arrived = context.navigation:FollowPath(
				approachPosition,
				token,
				function()
					return isActive() and not hasOnFootThreat()
				end,
				context.serverLagging
			)
			if hasOnFootThreat() then
				continue
			end
			if arrived
				or (context.rootPart.Position - getExitCFrame().Position).Magnitude <= Config.CarReturnArrivalRadius
			then
				context.perception:ClearCues()
				return true
			end
			attempts += 1
			restoreOnFootState()
			task.wait(0.05)
		end

		restoreOnFootState()
		return false
	end

	local function handleSeatedThreat(): boolean
		Replication.Cue("car/stop")
		if not exitCar(true) then
			return false
		end

		local threatResult = resolveOnFootThreats()
		if threatResult == "cancelled" then
			return false
		end

		restoreOnFootState()
		if not returnToCar() then
			return false
		end
		if not enterCar() then
			return false
		end
		return waitWhileActive(Config.CarInterruptCooldown, isActive)
	end

	local function runEngineStart(includeFailure: boolean): boolean
		setPhase("engineStart")
		while isActive() do
			if includeFailure then
				Replication.Cue("car/startFailed")
				local duration = sounds.kaput_startFailed.TimeLength > 0 and sounds.kaput_startFailed.TimeLength or 1.5
				local active, interrupted = waitInterruptible(duration, isActive, function()
					return context.perception:GetTarget() ~= nil or context.perception:GetInvestigationCue() ~= nil
				end)
				if not active then
					return false
				end
				if interrupted then
					if not handleSeatedThreat() then
						return false
					end
					continue
				end

				context.presentation:GetSound("angry"):Play()
				active, interrupted = waitInterruptible(2, isActive, function()
					return context.perception:GetTarget() ~= nil or context.perception:GetInvestigationCue() ~= nil
				end)
				if not active then
					return false
				end
				if interrupted then
					if not handleSeatedThreat() then
						return false
					end
					continue
				end
			end

			Replication.Cue("car/start")
			local startDuration = sounds.kaput_start.TimeLength > 0 and sounds.kaput_start.TimeLength or 1.5
			local active, interrupted = waitInterruptible(startDuration, isActive, function()
				return context.perception:GetTarget() ~= nil or context.perception:GetInvestigationCue() ~= nil
			end)
			if not active then
				return false
			end
			if interrupted then
				if not handleSeatedThreat() then
					return false
				end
				continue
			end

			Replication.Cue("car/running", nil, true)
			active, interrupted = waitInterruptible(includeFailure and 2 or 1, isActive, function()
				return context.perception:GetTarget() ~= nil or context.perception:GetInvestigationCue() ~= nil
			end)
			if not active then
				return false
			end
			if interrupted then
				if not handleSeatedThreat() then
					return false
				end
				continue
			end
			return true
		end
		return false
	end

	local function runDrive(segments: {CarSegment}): boolean
		setPhase("driving")
		local nextIndex = 1
		while nextIndex <= #segments and isActive() do
			local result = driveSegments(
				context,
				simulationPart,
				carPart,
				segments,
				nextIndex,
				sounds.kaput_running2,
				isActive,
				function(tween)
					driveTween = tween
				end
			)
			nextIndex = result.nextIndex
			stopEngine()
			if result.completed then
				Replication.Cue("car/stop")
				return true
			end
			if not result.interrupted then
				return false
			end
			if not handleSeatedThreat() then
				return false
			end
			if not runEngineStart(false) then
				return false
			end
		end
		return isActive()
	end

	local function walkWithAwareness(targetPosition: Vector3): boolean
		while isActive() do
			if hasOnFootThreat() then
				local threatResult = resolveOnFootThreats()
				if threatResult == "cancelled" then
					return false
				end
				continue
			end

			setPhase("stage")
			restoreOnFootState()
			local token = context.navigation:NewToken()
			local arrived = context.navigation:FollowPath(
				targetPosition,
				token,
				function()
					return isActive() and not hasOnFootThreat()
				end,
				context.serverLagging
			)
			if hasOnFootThreat() then
				continue
			end
			return arrived
		end
		return false
	end

	local succeeded, completed = xpcall(function()
		if not isActive() then
			return false
		end
		simulationPart.CFrame = simulationInitialCFrame
		setPhase("starting")
		if not enterCar() then
			return false
		end

		garageTween = TweenService:Create(
			garageHinge,
			TweenInfo.new(2, Enum.EasingStyle.Quad, Enum.EasingDirection.InOut),
			{CFrame = garageOpenCFrame}
		)
		garageTween:Play()

		if not runEngineStart(true) then
			return false
		end

		local forwardSegments = CarCurve.BuildForward(simulationPart.CFrame, waypoints)
		if not runDrive(forwardSegments) then
			return false
		end
		if not exitCar(false) then
			return false
		end

		setPhase("stage")
		if not walkWithAwareness(stagePoint.Position) then
			return false
		end

		local idleElapsed = 0
		local stageSeconds = context.blackboard.tripAwaySeconds or STAGE_IDLE_SECONDS
		context.blackboard.tripAwaySeconds = nil
		context.humanoid.WalkSpeed = 0
		while idleElapsed < stageSeconds and isActive() do
			if hasOnFootThreat() then
				local threatResult = resolveOnFootThreats()
				if threatResult == "cancelled" then
					return false
				end
				context.humanoid.WalkSpeed = 0
				idleElapsed = 0
			else
				task.wait(0.1)
				idleElapsed += 0.1
			end
		end
		if not isActive() then
			return false
		end

		context.humanoid.WalkSpeed = Config.RoamWalkSpeed
		if not returnToCar() then
			return false
		end
		if not enterCar() then
			return false
		end
		if not waitWhileActive(Config.CarInterruptCooldown, isActive) then
			return false
		end
		if not runEngineStart(false) then
			return false
		end

		local reverseSegments = CarCurve.BuildReverse(
			simulationPart.CFrame,
			waypoints,
			garageParkedCFrame
		)
		if not runDrive(reverseSegments) then
			return false
		end

		if garageTween then
			garageTween:Cancel()
			garageTween:Destroy()
		end
		garageTween = TweenService:Create(
			garageHinge,
			TweenInfo.new(2, Enum.EasingStyle.Quad, Enum.EasingDirection.InOut),
			{CFrame = garageClosedCFrame}
		)
		garageTween:Play()
		if not exitCar(false) then
			return false
		end

		setPhase("complete")
		return isActive()
	end, debug.traceback)

	-- Restore the event resources on success, cancellation, and errors.
	cleanup()
	if not succeeded then
		error(completed, 0)
	end
	return completed
end

return CarEvent
