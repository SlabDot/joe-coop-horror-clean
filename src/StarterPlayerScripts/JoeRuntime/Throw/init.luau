--!strict
--!optimize 2

-- // Roblox Services

local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local InteractionGeometry = require(ReplicatedStorage.SharedModules.InteractionGeometry)

local ThrowModule = {}

local camera
local mouse
local player
local mainRemote
local defaultFOV
local equippedTool
local windupTrack, holdTrack, endTrack

local function getToolWeight(tool)
	local weightValue = tool and tool:FindFirstChild("Weight")
	return weightValue and weightValue.Value or 1
end

local function loadThrowAnimations(character)
	for _, track in {windupTrack, holdTrack, endTrack} do
		track:Stop(0)
		track:Destroy()
	end
	windupTrack, holdTrack, endTrack = nil, nil, nil
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	local animator = humanoid and humanoid:FindFirstChildOfClass("Animator")
	if not animator then return end
	windupTrack = animator:LoadAnimation(script.throwWindup_PLAYER)
	holdTrack = animator:LoadAnimation(script.throwHold_PLAYER)
	endTrack = animator:LoadAnimation(script.throwEnd_PLAYER)
	holdTrack.Looped = true
end

local throwOffsetValue = Instance.new("CFrameValue")
throwOffsetValue.Value = CFrame.new()
local throwToken = 0
local throwState = "idle"
-- Offsets of the first-person arm about its shoulder, in camera space.
local windupCFrame = CFrame.new(0.35, 0.3, 0.15) * CFrame.Angles(math.rad(32), math.rad(-14), math.rad(-8))
local throwCFrame = CFrame.new(-0.6, 0.15, -0.5) * CFrame.Angles(math.rad(-4), math.rad(34), math.rad(10))
local chargeCFrame = CFrame.new(0.45, 0.4, 0.25) * CFrame.Angles(math.rad(40), math.rad(-18), math.rad(-8))
local ThrowPhysics = require(ReplicatedStorage.SharedModules:WaitForChild("ThrowPhysics"))

local landingIndicator = Instance.new("Part")
landingIndicator.Name = "LandingIndicator"
landingIndicator.Shape = Enum.PartType.Cylinder
landingIndicator.Size = Vector3.new(0.2, 2, 2)
landingIndicator.Anchored = true
landingIndicator.CanCollide = false
landingIndicator.CanQuery = false
landingIndicator.CastShadow = false
landingIndicator.Material = Enum.Material.Neon
landingIndicator.Color = Color3.fromRGB(255, 60, 60)
landingIndicator.Transparency = 1
landingIndicator.Parent = workspace
local landingIndicatorConnection = nil

local torsoAimConnection = nil
local updateTorsoReturn
local waistJoint = nil
local waistRestC0 = nil
local currentPitch = 0
local currentYaw = 0
local isFirstPerson = false
local maxPitchUp = math.rad(55)
local maxPitchDown = math.rad(45)
local maxYaw = math.rad(65)
local torsoYawOffset = math.rad(65)
local torsoPitchOffset = math.rad(0)

local function raycastIgnoringInvisible(origin, direction, baseExclude)
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	local excludeList = table.clone(baseExclude)
	params.FilterDescendantsInstances = excludeList
	for _ = 1, 15 do
		local result = workspace:Raycast(origin, direction, params)
		if not result then return nil end
		if result.Instance.Transparency < 1 or result.Instance.CanCollide then
			return result
		end
		table.insert(excludeList, result.Instance)
		params.FilterDescendantsInstances = excludeList
	end
	return nil
end

local function getThrowAimData()
	local head = player.Character and player.Character:FindFirstChild("Head")
	camera = workspace.CurrentCamera or camera
	local unitRay = if isFirstPerson or not UserInputService.MouseEnabled
		then camera:ViewportPointToRay(camera.ViewportSize.X * 0.5, camera.ViewportSize.Y * 0.5)
		else camera:ScreenPointToRay(mouse.X, mouse.Y)
	local origin = unitRay.Origin
	local direction = unitRay.Direction * 500
	local result = raycastIgnoringInvisible(origin, direction, {player.Character})
	local endPoint = result and result.Position or (origin + direction)
	local referencePosition = head and head.Position or origin
	local offset = endPoint - referencePosition
	local aimDirection = offset.Magnitude > 0.001 and offset.Unit or camera.CFrame.LookVector
	local maxDistance = ThrowPhysics.GetMaxDistance(getToolWeight(equippedTool))
	local distance = math.min((endPoint - referencePosition).Magnitude, maxDistance)
	return aimDirection, distance
end

local function getSurfaceCFrame(position, normal)
	local upReference = math.abs(normal:Dot(Vector3.new(0, 1, 0))) < 0.99 and Vector3.new(0, 1, 0) or Vector3.new(1, 0, 0)
	local yAxis = (upReference - normal * upReference:Dot(normal)).Unit
	local zAxis = normal:Cross(yAxis)
	return CFrame.fromMatrix(position, normal, yAxis, zAxis)
end

local function getThrowLandingCFrame()
	local character = player.Character
	local head = character and character:FindFirstChild("Head")
	if not equippedTool or not head then return nil end
	local aimDirection, distance = getThrowAimData()
	local spawnPosition = head.Position + aimDirection * 2
	if equippedTool:GetAttribute("WorldCarry") == true then
		local frame = InteractionGeometry.ReleaseFrame(head.Position, aimDirection,
			equippedTool:GetAttribute("CarrySize"), equippedTool:GetAttribute("CarryRotation"), {character})
		if not frame then return nil end
		spawnPosition = frame.Position
	end
	local fallbackHorizontal = Vector3.new(head.CFrame.LookVector.X, 0, head.CFrame.LookVector.Z)
	fallbackHorizontal = fallbackHorizontal.Magnitude > 0.01 and fallbackHorizontal.Unit or Vector3.new(0, 0, -1)
	local velocity = ThrowPhysics.ComputeVelocity(aimDirection, distance, fallbackHorizontal, getToolWeight(equippedTool))
	local gravity = Vector3.new(0, -workspace.Gravity, 0)
	local timeStep = 0.05
	local previousPosition = spawnPosition
	for step = 1, 100 do
		local elapsed = step * timeStep
		local currentPosition = spawnPosition + velocity * elapsed + 0.5 * gravity * elapsed * elapsed
		local result = raycastIgnoringInvisible(previousPosition, currentPosition - previousPosition, {character})
		if result then
			return getSurfaceCFrame(result.Position, result.Normal)
		end
		previousPosition = currentPosition
	end
	return nil
end

local function updateLandingIndicator()
	local surfaceCFrame = getThrowLandingCFrame()
	if surfaceCFrame then
		landingIndicator.CFrame = surfaceCFrame
		landingIndicator.Transparency = 0
	else
		landingIndicator.Transparency = 1
	end
end

local function stopLandingIndicator()
	if landingIndicatorConnection then
		landingIndicatorConnection:Disconnect()
		landingIndicatorConnection = nil
	end
	landingIndicator.Transparency = 1
end

local function findWaistJoint(character)
	local upperTorso = character and character:FindFirstChild("UpperTorso")
	return upperTorso and upperTorso:FindFirstChild("Waist")
end

local function setupTorsoAim()
	local character = player.Character
	if torsoAimConnection then
		torsoAimConnection:Disconnect()
		torsoAimConnection = nil
	end
	waistJoint = findWaistJoint(character)
	waistRestC0 = nil
	currentPitch = 0
	currentYaw = 0
end

local function stopTorsoAim()
	if torsoAimConnection then
		torsoAimConnection:Disconnect()
		torsoAimConnection = nil
	end
	if waistJoint then
		torsoAimConnection = RunService.PreSimulation:Connect(updateTorsoReturn)
	end
end

local function updateTorsoAim(deltaTime)
	local character = player.Character
	if not waistJoint then
		waistJoint = findWaistJoint(character)
	end
	if not waistJoint then return end
	local aimDirection = getThrowAimData()
	local targetPitch = math.clamp(math.asin(math.clamp(aimDirection.Y, -1, 1)) + torsoPitchOffset, -maxPitchDown, maxPitchUp)
	local targetYaw = currentYaw
	if not isFirstPerson then
		local rootPart = character and character:FindFirstChild("HumanoidRootPart")
		if rootPart then
			local rootLook = rootPart.CFrame.LookVector
			local aimFlatRaw = Vector3.new(aimDirection.X, 0, aimDirection.Z)
			local rootFlat = Vector3.new(rootLook.X, 0, rootLook.Z)
			local mag = aimFlatRaw.Magnitude
			if mag > 0.15 and rootFlat.Magnitude > 0.01 then
				local aimFlat = aimFlatRaw / mag
				local rootFlatUnit = rootFlat.Unit
				local dot = rootFlatUnit:Dot(aimFlat)
				if dot > -0.97 then
					local cross = rootFlatUnit:Cross(aimFlat)
					local angle = math.atan2(cross.Y, dot)
					local computedYaw = math.clamp(angle, -maxYaw, maxYaw) + torsoYawOffset
					local blend = math.clamp((mag - 0.15) / 0.5, 0, 1)
					targetYaw = torsoYawOffset + (computedYaw - torsoYawOffset) * blend
				end
			end
		end
	end
	local smoothing = math.clamp(deltaTime * 12, 0, 1)
	currentPitch += (targetPitch - currentPitch) * smoothing
	currentYaw += (targetYaw - currentYaw) * smoothing
	waistJoint.Transform = waistJoint.Transform * CFrame.Angles(0, currentYaw, 0) * CFrame.Angles(currentPitch, 0, 0)
end

updateTorsoReturn = function(deltaTime)
	if not waistJoint then
		if torsoAimConnection then
			torsoAimConnection:Disconnect()
			torsoAimConnection = nil
		end
		return
	end
	local smoothing = math.clamp(deltaTime * 12, 0, 1)
	currentPitch += (0 - currentPitch) * smoothing
	currentYaw += (0 - currentYaw) * smoothing
	waistJoint.Transform = waistJoint.Transform * CFrame.Angles(0, currentYaw, 0) * CFrame.Angles(currentPitch, 0, 0)
	if math.abs(currentPitch) < 0.001 and math.abs(currentYaw) < 0.001 then
		if torsoAimConnection then
			torsoAimConnection:Disconnect()
			torsoAimConnection = nil
		end
		waistJoint = nil
	end
end

function ThrowModule.Init(cameraRef, mouseRef, playerRef, mainRemoteRef, defaultFOVRef)
	camera = cameraRef
	mouse = mouseRef
	player = playerRef
	mainRemote = mainRemoteRef
	defaultFOV = defaultFOVRef
	if player.Character then
		loadThrowAnimations(player.Character)
	end
	player.CharacterAdded:Connect(loadThrowAnimations)
end

function ThrowModule.GetOffsetValue()
	return throwOffsetValue
end

function ThrowModule.SetEquippedTool(tool)
	equippedTool = tool
end

function ThrowModule.GetState()
	return throwState
end

function ThrowModule.CancelThrow()
	stopLandingIndicator()
	stopTorsoAim()
	throwToken += 1
	local myToken = throwToken
	throwState = "idle"
	if windupTrack then
		local reversePosition = (holdTrack and holdTrack.IsPlaying) and windupTrack.Length or windupTrack.TimePosition
		if holdTrack then holdTrack:Stop() end
		windupTrack:Play()
		windupTrack.TimePosition = reversePosition
		windupTrack:AdjustSpeed(-1.3)
		task.delay(reversePosition, function()
			if throwToken == myToken then
				windupTrack:Stop()
				windupTrack:AdjustSpeed(1)
			end
		end)
	end
	TweenService:Create(throwOffsetValue, TweenInfo.new(0.2, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {Value = CFrame.new()}):Play()
	TweenService:Create(camera, TweenInfo.new(0.2, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {FieldOfView = defaultFOV}):Play()
end

function ThrowModule.StartWindup()
	if not equippedTool or throwState ~= "idle" then return end
	throwToken += 1
	throwState = "winding"
	if windupTrack then
		windupTrack:Play()
		local myToken = throwToken
		task.delay(windupTrack.Length, function()
			if throwToken == myToken and throwState == "winding" and holdTrack then
				holdTrack:Play()
			end
		end)
	end
	TweenService:Create(throwOffsetValue, TweenInfo.new(0.35, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {Value = windupCFrame}):Play()
	TweenService:Create(camera, TweenInfo.new(0.35, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {FieldOfView = 60}):Play()
	landingIndicatorConnection = RunService.RenderStepped:Connect(updateLandingIndicator)
	setupTorsoAim()
	torsoAimConnection = RunService.PreSimulation:Connect(updateTorsoAim)
end

function ThrowModule.ReleaseThrow()
	if throwState ~= "winding" or not equippedTool then return end
	stopLandingIndicator()
	stopTorsoAim()
	throwToken += 1
	local myToken = throwToken
	throwState = "throwing"
	if windupTrack then windupTrack:Stop() end
	if holdTrack then holdTrack:Stop() end
	if endTrack then endTrack:Play() end

	local aimDirection, distance = getThrowAimData()
	mainRemote:FireServer("throw/release", equippedTool, aimDirection, distance)
	local chargeTween = TweenService:Create(throwOffsetValue, TweenInfo.new(0.15, Enum.EasingStyle.Sine, Enum.EasingDirection.Out), {Value = chargeCFrame}); chargeTween:Play()
	chargeTween.Completed:Wait()
	if throwToken ~= myToken then return end
	local throwTween = TweenService:Create(throwOffsetValue, TweenInfo.new(0.35, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut), {Value = throwCFrame}); throwTween:Play()
	TweenService:Create(camera, TweenInfo.new(0.35, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {FieldOfView = defaultFOV}):Play()
	throwTween.Completed:Wait()
	if throwToken ~= myToken then return end
	local returnTween = TweenService:Create(throwOffsetValue, TweenInfo.new(0.8, Enum.EasingStyle.Quad, Enum.EasingDirection.In), {Value = CFrame.new()}); returnTween:Play()
	returnTween.Completed:Wait()
	if throwToken ~= myToken then return end
	throwState = "idle"
end

function ThrowModule.Reset()
	stopLandingIndicator()
	stopTorsoAim()
	throwToken += 1
	throwState = "idle"
	if windupTrack then windupTrack:Stop() end
	if holdTrack then holdTrack:Stop() end
	if endTrack then endTrack:Stop() end
	throwOffsetValue.Value = CFrame.new()
	if camera and defaultFOV then
		camera.FieldOfView = defaultFOV
	end
end

function ThrowModule.SetFirstPerson(value)
	isFirstPerson = value
end

return ThrowModule
