--!optimize 2

-- <- Roblox Services -> --

local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

-- <- Imports -> --

local CarModule = require(script:WaitForChild("Car"))
local InteractionControls = require(script:WaitForChild("InteractionControls"))
local JoeClient = require(script:WaitForChild("JoeClient"))
local ThrowModule = require(script:WaitForChild("Throw"))
local ItemGrip = require(ReplicatedStorage:WaitForChild("Shared"):WaitForChild("Util"):WaitForChild("ItemGrip"))
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local HoldingConfig = require(ReplicatedStorage.Shared.Config.HoldingConfig)

-- <- Constants -> --

local DOOR_INTERACTION_RANGE = 15
local DOOR_RAY_DISTANCE = 30
local FIRST_PERSON_THRESHOLD = 1
local JUMPSCARE_SPEED = 0.75
local JOE_VISUAL_NAME = "JoeVisual"
local JOE_VISUAL_SETTLE_FRAMES = 3
local HELD_ITEM_NAME = "HeldItem"
local GUI_NAME = "JoeRuntimeGui"

local CURSOR_IMAGE = "rbxassetid://92155698678818"
local CURSOR_BASE_COLOR = Color3.fromRGB(200, 200, 200)
local CURSOR_HOVER_COLOR = Color3.fromRGB(255, 255, 255)
local CURSOR_BASE_SIZE = UDim2.fromOffset(5, 5)
local CURSOR_HOVER_SIZE = UDim2.fromOffset(7, 7)
local CURSOR_TWEEN_INFO = TweenInfo.new(0.15, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
-- The drawn cursor replaces the system one, so turning it off has to hand the real mouse icon back.
local CUSTOM_CURSOR = false

local VIEW = HoldingConfig.FirstPerson
local VIEWMODEL_SPRINT_SPEED = (GameConfig.Movement.PlayerWalkSpeed + GameConfig.Movement.PlayerSprintSpeed) / 2
local VIEWMODEL_ITEM_TILT = CFrame.Angles(math.rad(VIEW.ItemTilt.X), math.rad(VIEW.ItemTilt.Y), math.rad(VIEW.ItemTilt.Z))
local CROUCH_ATTRIBUTE = "Crouching"
local WORLD_CARRY_ATTRIBUTE = "WorldCarry"
-- Read by HotbarController so a click that opens a door does not also use the held item.
local AIMING_AT_DOOR_ATTRIBUTE = "AimingAtDoor"

-- <- Variables -> --

local player = Players.LocalPlayer
local mouse = player:GetMouse()
local camera = Workspace.CurrentCamera

assert(camera, "CurrentCamera missing")

local mainRemote = ReplicatedStorage:WaitForChild("main")
local r6RigArm = ReplicatedStorage:WaitForChild("R6_dontdelete")
local doorsFolder = Workspace:WaitForChild("House"):WaitForChild("Doors")
local jumpscareAnimation = script:WaitForChild("JumpscareCAM")
local defaultFOV = camera.FieldOfView

local viewmodelArm = nil
local viewmodelConnection = nil
local viewmodelParts = {}
local viewmodelGeneration = 0
local equippedTool = nil
local toolViewmodelClone = nil
local toolWeld = nil
local heldViewmodelClone = nil
local retiringClone = nil
local cornersOf = {}
local lowered = 0
local lowerTarget = 0
local viewmodelShown = false
local reducedMotion = false
local inFirstPerson = false
local cursor = nil

local characterConnections = {}

local doorClickParts = {}
local doorClickSet = {}
local doorRaycastParams = RaycastParams.new()
local hoveringDoor = false
local cursorTween = nil

local jumpscareActive = false
local jumpscareGeneration = 0
local jumpscareRenderConnection = nil
local jumpscareStoppedConnection = nil
local jumpscareTrack = nil
local hiddenCharacterModifiers = {}
local joeVisualCleanupGeneration = 0

-- <- Local Methods -> --

local function disconnect(connection)
	if connection then
		connection:Disconnect()
	end
end

local function smoothingAlpha(speed, deltaTime)
	return 1 - math.exp(-speed * deltaTime)
end

local function setLocalTransparency(instance, value)
	if instance:IsA("BasePart") or instance:IsA("Decal") then
		instance.LocalTransparencyModifier = value
	end
end

local function heldItemPutAway()
	return retiringClone ~= nil or equippedTool ~= nil
end

local function setViewmodelVisible(visible)
	viewmodelShown = visible
	local hideHeld = heldViewmodelClone ~= nil and heldItemPutAway()

	for index = #viewmodelParts, 1, -1 do
		local instance = viewmodelParts[index]
		if not instance.Parent then
			table.remove(viewmodelParts, index)
		else
			local hidden = not visible or (hideHeld and instance:IsDescendantOf(heldViewmodelClone))
			setLocalTransparency(instance, hidden and 1 or 0)
		end
	end
end

local function viewmodelWanted()
	local character = player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	return inFirstPerson
		and not jumpscareActive
		and camera.CameraType == Enum.CameraType.Custom
		and humanoid ~= nil
		and humanoid.Health > 0
end

local function refreshViewmodelVisibility()
	setViewmodelVisible(viewmodelWanted())
end

local function setToolHidden(tool, hidden)
	if not tool then
		return
	end

	local modifier = hidden and 1 or 0
	for _, instance in tool:GetDescendants() do
		setLocalTransparency(instance, modifier)
	end
end

local function restoreHiddenCharacter()
	for instance, modifier in hiddenCharacterModifiers do
		if instance.Parent then
			instance.LocalTransparencyModifier = modifier
		end
	end

	table.clear(hiddenCharacterModifiers)
end

local function hideCharacter(character)
	if not character then
		return
	end

	for _, instance in character:GetDescendants() do
		if instance:IsA("BasePart") or instance:IsA("Decal") then
			if hiddenCharacterModifiers[instance] == nil then
				hiddenCharacterModifiers[instance] = instance.LocalTransparencyModifier
			end
			instance.LocalTransparencyModifier = 1
		end
	end
end

local function rebuildViewmodelParts()
	table.clear(viewmodelParts)

	if not viewmodelArm then
		return
	end

	for _, instance in viewmodelArm:GetDescendants() do
		if (instance:IsA("BasePart") or instance:IsA("Decal")) and instance.Name ~= "Torso" then
			table.insert(viewmodelParts, instance)
		end
	end
end

local function destroyToolViewmodel()
	if toolWeld then
		toolWeld:Destroy()
		toolWeld = nil
	end

	if toolViewmodelClone then
		cornersOf[toolViewmodelClone] = nil
		toolViewmodelClone:Destroy()
		toolViewmodelClone = nil
	end

	rebuildViewmodelParts()
end

local function destroyRetiringViewmodel()
	if retiringClone then
		cornersOf[retiringClone] = nil
		retiringClone:Destroy()
		retiringClone = nil
		lowerTarget = 0
	end
end

local function destroyHeldViewmodel()
	destroyRetiringViewmodel()
	if heldViewmodelClone then
		cornersOf[heldViewmodelClone] = nil
		heldViewmodelClone:Destroy()
		heldViewmodelClone = nil
	end

	rebuildViewmodelParts()
end

-- The old item stays in hand while the arm drops out of view; the swap happens off screen.
local function retireHeldViewmodel()
	if not heldViewmodelClone then
		return
	end
	destroyRetiringViewmodel()
	retiringClone = heldViewmodelClone
	heldViewmodelClone = nil
	lowerTarget = 1
end

local function beginRaise()
	if not retiringClone then
		lowered = 1
	end
	lowerTarget = 0
end

local function destroyViewmodel()
	destroyHeldViewmodel()
	destroyToolViewmodel()
	disconnect(viewmodelConnection)
	viewmodelConnection = nil

	if viewmodelArm then
		viewmodelArm:Destroy()
		viewmodelArm = nil
	end

	table.clear(viewmodelParts)
end

local function armRestRotation()
	local up = VIEW.Reach.Unit
	local forward = Vector3.new(0, 0, -1)
	local look = (forward - up * forward:Dot(up)).Unit
	return CFrame.fromMatrix(Vector3.zero, up:Cross(-look), up, -look)
		* CFrame.Angles(0, math.rad(VIEW.RollDegrees), 0)
end

-- The fist at the end of the viewmodel arm, in arm space. The resting arm is rolled so its
-- back-of-hand faces the floor; taking "up" from the camera instead keeps the item upright on screen.
local function viewmodelFist(rightArm)
	local tip = Vector3.new(0, -rightArm.Size.Y / 2, 0)
	local upInArm = armRestRotation():VectorToObjectSpace(Vector3.yAxis)
	return CFrame.lookAt(tip, tip - Vector3.yAxis, upInArm) * VIEWMODEL_ITEM_TILT
end

-- Box corners of every part in `container`, in the arm's space, for keeping the item off the camera.
local function collectCorners(container, root, rootInArm)
	local corners = {}
	local parts = container:GetDescendants()
	table.insert(parts, container)
	for _, part in parts do
		if part:IsA("BasePart") then
			local partInArm = rootInArm * root.CFrame:ToObjectSpace(part.CFrame)
			local half = part.Size / 2
			for x = -1, 1, 2 do
				for y = -1, 1, 2 do
					for z = -1, 1, 2 do
						table.insert(corners, partInArm * (half * Vector3.new(x, y, z)))
					end
				end
			end
		end
	end
	return corners
end

-- Pushes the arm forward until nothing it holds is nearer the camera than NearClearance.
local function keepClearOfCamera(armLocal)
	local nearest = -math.huge
	for clone, corners in cornersOf do
		if clone.Parent and not (clone == heldViewmodelClone and heldItemPutAway()) then
			for _, corner in corners do
				local z = (armLocal * corner).Z
				if z > nearest then
					nearest = z
				end
			end
		end
	end
	if nearest > -VIEW.NearClearance then
		return CFrame.new(0, 0, -VIEW.NearClearance - nearest) * armLocal
	end
	return armLocal
end

local function createToolViewmodel(tool)
	destroyToolViewmodel()

	if
		not tool
		or tool.Parent ~= player.Character
		or not viewmodelArm
		or not viewmodelArm.Parent
	then
		return
	end

	local handle = tool:FindFirstChild("Handle")
	local rightArm = viewmodelArm:FindFirstChild("Right Arm")
	if not handle or not handle:IsA("BasePart") or not rightArm or not rightArm:IsA("BasePart") then
		return
	end

	local clone = tool:Clone()
	clone.Name = "ViewmodelTool"

	for _, instance in clone:GetDescendants() do
		if instance:IsA("Script") or instance:IsA("LocalScript") then
			instance:Destroy()
		elseif instance:IsA("BasePart") then
			instance.CanCollide = false
			instance.CanQuery = false
			instance.CanTouch = false
			instance.CastShadow = false
			instance.Massless = true
		end
	end

	local cloneHandle = clone:FindFirstChild("Handle")
	if not cloneHandle or not cloneHandle:IsA("BasePart") then
		clone:Destroy()
		return
	end

	clone.Parent = viewmodelArm

	local existingGrip = rightArm:FindFirstChild("ToolGrip")
	if existingGrip then
		existingGrip:Destroy()
	end

	local motor = Instance.new("Motor6D")
	motor.Name = "ToolGrip"
	motor.Part0 = rightArm
	motor.Part1 = cloneHandle
	-- Carried props get their grip from ItemGrip (R15 fist convention); legacy tools keep theirs.
	if tool:GetAttribute(WORLD_CARRY_ATTRIBUTE) == true then
		motor.C0 = viewmodelFist(rightArm)
		motor.C1 = tool.Grip
	else
		motor.C0 = CFrame.new(0, -1, 0) * tool.Grip
		motor.C1 = CFrame.new()
	end
	motor.Parent = rightArm

	toolViewmodelClone = clone
	toolWeld = motor
	cornersOf[clone] = collectCorners(clone, cloneHandle, motor.C0 * motor.C1:Inverse())

	rebuildViewmodelParts()
	refreshViewmodelVisibility()
end

-- Crafted items are a plain model welded to the real hand, which Roblox hides in first person, so
-- the viewmodel arm gets its own copy.
local function createHeldViewmodel(model)
	if heldViewmodelClone then
		cornersOf[heldViewmodelClone] = nil
		heldViewmodelClone:Destroy()
		heldViewmodelClone = nil
	end

	local rightArm = viewmodelArm and viewmodelArm:FindFirstChild("Right Arm")
	if not model or model.Parent ~= player.Character or not rightArm or not rightArm:IsA("BasePart") then
		rebuildViewmodelParts()
		return
	end

	local clone = model:Clone()
	for _, instance in clone:GetDescendants() do
		if instance:IsA("WeldConstraint") then
			instance:Destroy()
		elseif instance:IsA("BasePart") then
			instance.Anchored = false
			instance.CanCollide = false
			instance.CanQuery = false
			instance.CanTouch = false
			instance.CastShadow = false
			instance.Massless = true
		end
	end

	local itemId = clone:GetAttribute("ItemId")
	ItemGrip.PlaceAt(clone, rightArm.CFrame * viewmodelFist(rightArm), "FirstPerson", itemId)
	local root = clone.PrimaryPart or clone:FindFirstChildWhichIsA("BasePart", true)
	if root then
		cornersOf[clone] = collectCorners(clone, root, rightArm.CFrame:ToObjectSpace(root.CFrame))
	end
	for _, part in clone:GetDescendants() do
		if part:IsA("BasePart") then
			local weld = Instance.new("WeldConstraint")
			weld.Part0 = rightArm
			weld.Part1 = part
			weld.Parent = part
		end
	end
	clone.Parent = viewmodelArm
	heldViewmodelClone = clone
	beginRaise()

	rebuildViewmodelParts()
	refreshViewmodelVisibility()
end

local function isHeldItem(instance)
	return instance.Name == HELD_ITEM_NAME and instance:IsA("Model")
end

local function onToolEquipped(tool)
	if equippedTool == tool then
		return
	end

	if equippedTool then
		setToolHidden(equippedTool, false)
	end

	equippedTool = tool
	ThrowModule.SetEquippedTool(tool)
	setToolHidden(tool, inFirstPerson or jumpscareActive)
	createToolViewmodel(tool)
	beginRaise()
end

local function onToolUnequipped(tool)
	setToolHidden(tool, false)

	if tool ~= equippedTool then
		return
	end

	if ThrowModule.GetState() == "winding" then
		ThrowModule.CancelThrow()
	end

	equippedTool = nil
	ThrowModule.SetEquippedTool(nil)
	destroyToolViewmodel()
	refreshViewmodelVisibility()
end

local function getHumanoidDescription(character)
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if humanoid then
		local succeeded, description = pcall(function()
			return humanoid:GetAppliedDescription()
		end)
		if succeeded and description then
			return description
		end
	end

	local succeeded, description = pcall(function()
		return Players:GetHumanoidDescriptionFromUserIdAsync(player.UserId)
	end)
	return succeeded and description or nil
end

local function setupViewmodel(character, generation)
	local viewmodel = r6RigArm:Clone()
	viewmodel.Name = "JoeViewmodel"
	viewmodel.Parent = camera

	for _, instance in viewmodel:GetDescendants() do
		if instance:IsA("BasePart") or instance:IsA("Decal") then
			instance.LocalTransparencyModifier = 1
		end
	end

	local vmHumanoid = viewmodel:FindFirstChildOfClass("Humanoid")
	local description = getHumanoidDescription(character)

	if vmHumanoid and description then
		pcall(function()
			vmHumanoid:ApplyDescriptionAsync(description)
		end)
	end

	if generation ~= viewmodelGeneration or player.Character ~= character then
		viewmodel:Destroy()
		return
	end

	for _, instance in viewmodel:GetChildren() do
		if
			instance:IsA("BasePart")
			and instance.Name ~= "Torso"
			and instance.Name ~= "Right Arm"
		then
			instance:Destroy()
		elseif instance:IsA("Accessory") then
			local handle = instance:FindFirstChild("Handle")
			local motor = handle and handle:FindFirstChildOfClass("Motor6D")
			if not motor or not motor.Part0 or motor.Part0.Name ~= "Right Arm" then
				instance:Destroy()
			end
		end
	end

	local torso = viewmodel:FindFirstChild("Torso")
	if not torso or not torso:IsA("BasePart") then
		viewmodel:Destroy()
		return
	end

	local rightArm = viewmodel:FindFirstChild("Right Arm")
	local shoulder = torso and torso:FindFirstChild("Right Shoulder")
	if not rightArm or not shoulder or not shoulder:IsA("Motor6D") then
		viewmodel:Destroy()
		return
	end

	torso.Anchored = true
	torso.Transparency = 1

	for _, instance in viewmodel:GetDescendants() do
		if instance:IsA("BasePart") then
			instance.CanCollide = false
			instance.CanQuery = false
			instance.CanTouch = false
			instance.CastShadow = false
		end
	end

	if generation ~= viewmodelGeneration or player.Character ~= character then
		viewmodel:Destroy()
		return
	end

	destroyViewmodel()
	viewmodelArm = viewmodel
	rebuildViewmodelParts()

	local bobTime = 0
	local bobIntensity = 0
	local fallOffsetY = 0
	local fallTilt = 0
	local swayPitch = 0
	local swayYaw = 0
	local sprintBlend = 0
	local crouchBlend = 0
	local breathTime = 0
	local lastCameraCFrame = nil

	local armLength = rightArm.Size.Y
	local restRotation = armRestRotation()
	local restShoulder = VIEW.Hand + VIEW.Reach.Unit * armLength
	local shoulderToTorso = shoulder.C1 * shoulder.C0:Inverse()
	local swayMax = math.rad(VIEW.SwayMaxDegrees)

	viewmodelConnection = RunService.RenderStepped:Connect(function(deltaTime)
		if
			generation ~= viewmodelGeneration
			or player.Character ~= character
			or not viewmodelArm
		then
			return
		end

		local currentCamera = Workspace.CurrentCamera
		if currentCamera then
			camera = currentCamera
		end

		local motion = reducedMotion and VIEW.ReducedMotionScale or 1
		local humanoid = character:FindFirstChildOfClass("Humanoid")
		local rootPart = character:FindFirstChild("HumanoidRootPart")
		local horizontalSpeed = 0
		local verticalVelocity = 0

		if rootPart and rootPart:IsA("BasePart") then
			local velocity = rootPart.AssemblyLinearVelocity
			horizontalSpeed = Vector3.new(velocity.X, 0, velocity.Z).Magnitude
			verticalVelocity = velocity.Y
		end

		local moveAlpha = humanoid and humanoid.MoveDirection.Magnitude > 0.05 and 1 or 0
		local sprinting = moveAlpha > 0 and horizontalSpeed > VIEWMODEL_SPRINT_SPEED
		sprintBlend += ((sprinting and 1 or 0) - sprintBlend) * smoothingAlpha(VIEW.SprintSmoothing, deltaTime)
		local crouching = character:GetAttribute(CROUCH_ATTRIBUTE) == true
		crouchBlend += ((crouching and 1 or 0) - crouchBlend) * smoothingAlpha(VIEW.CrouchSmoothing, deltaTime)

		local speedShare = horizontalSpeed / VIEW.BobReferenceSpeed
		local targetBobIntensity = math.clamp(speedShare, 0, 1)
			* moveAlpha
			* (1 + (VIEW.SprintBobScale - 1) * sprintBlend)
		bobIntensity += (targetBobIntensity - bobIntensity) * smoothingAlpha(VIEW.BobSmoothing, deltaTime)
		bobTime += deltaTime * VIEW.BobSpeed * math.max(speedShare, 0.5)

		local bobX = math.sin(bobTime) * VIEW.BobXStuds * bobIntensity * motion
		local bobY = math.abs(math.sin(bobTime * 2)) * VIEW.BobYStuds * bobIntensity * motion
		local clampedFallVelocity = math.clamp(verticalVelocity, -VIEW.MaxFallVelocity, VIEW.MaxFallVelocity)
		local fallAlpha = smoothingAlpha(VIEW.FallSmoothing, deltaTime)
		fallOffsetY += (clampedFallVelocity * VIEW.FallOffsetScale * motion - fallOffsetY) * fallAlpha
		fallTilt += (clampedFallVelocity * VIEW.FallTiltScale * motion - fallTilt) * fallAlpha

		local cameraCFrame = camera.CFrame
		local targetSwayPitch, targetSwayYaw = 0, 0
		if lastCameraCFrame and deltaTime > 0 then
			local turnPitch, turnYaw = lastCameraCFrame:ToObjectSpace(cameraCFrame):ToEulerAnglesYXZ()
			local gain = VIEW.SwayGain * motion / deltaTime
			targetSwayPitch = math.clamp(-turnPitch * gain, -swayMax, swayMax)
			targetSwayYaw = math.clamp(-turnYaw * gain, -swayMax, swayMax)
		end
		lastCameraCFrame = cameraCFrame
		local swayAlpha = smoothingAlpha(VIEW.SwaySmoothing, deltaTime)
		swayPitch += (targetSwayPitch - swayPitch) * swayAlpha
		swayYaw += (targetSwayYaw - swayYaw) * swayAlpha

		breathTime += deltaTime * VIEW.BreathSpeed
		local breathY = math.sin(breathTime) * VIEW.BreathStuds * (1 - math.min(bobIntensity, 1)) * motion

		if retiringClone then
			lowerTarget = 1
			if lowered >= 1 then
				destroyRetiringViewmodel()
				lowerTarget = 0
				rebuildViewmodelParts()
				refreshViewmodelVisibility()
			end
		end
		if lowered < lowerTarget then
			lowered = math.min(lowered + deltaTime / VIEW.LowerSeconds, lowerTarget)
		elseif lowered > lowerTarget then
			lowered = math.max(lowered - deltaTime / VIEW.RaiseSeconds, lowerTarget)
		end
		local lowerEase = lowered * lowered * (3 - 2 * lowered)

		local viewportSize = camera.ViewportSize
		local aspect = viewportSize.Y > 0 and viewportSize.X / viewportSize.Y or VIEW.ReferenceAspect
		local aspectScale = math.clamp(aspect / VIEW.ReferenceAspect, VIEW.MinAspectScale, VIEW.MaxAspectScale)
		local shoulderAt = Vector3.new(
			restShoulder.X * aspectScale + bobX - swayYaw * VIEW.SwayShift,
			restShoulder.Y
				+ bobY
				+ fallOffsetY
				+ breathY
				+ swayPitch * VIEW.SwayShift
				- VIEW.SprintDrop * sprintBlend
				- VIEW.CrouchDrop * crouchBlend
				- VIEW.LowerDrop * lowerEase,
			restShoulder.Z
		)
		local pitch = swayPitch
			+ math.rad(fallTilt)
			+ math.rad(VIEW.SprintPitch) * sprintBlend
			+ math.rad(VIEW.CrouchPitch) * crouchBlend
			+ math.rad(VIEW.LowerPitch) * lowerEase

		-- Everything pivots at the shoulder, so sway and the throw swing the arm instead of sliding it.
		local armLocal = CFrame.new(shoulderAt)
			* CFrame.Angles(pitch, swayYaw, 0)
			* ThrowModule.ArmPose(deltaTime)
			* restRotation
			* CFrame.new(0, -armLength / 2, 0)
		torso.CFrame = cameraCFrame * keepClearOfCamera(armLocal) * shoulderToTorso

		if viewmodelWanted() ~= viewmodelShown then
			refreshViewmodelVisibility()
		end
	end)

	if equippedTool and equippedTool.Parent == character then
		createToolViewmodel(equippedTool)
	end

	local heldItem = character:FindFirstChild(HELD_ITEM_NAME)
	if heldItem and isHeldItem(heldItem) then
		createHeldViewmodel(heldItem)
	end

	refreshViewmodelVisibility()
end

local function disconnectCharacterConnections()
	for _, connection in characterConnections do
		connection:Disconnect()
	end
	table.clear(characterConnections)
end

local function getDirectDoorAncestor(instance)
	local current = instance
	while current and current.Parent ~= doorsFolder do
		current = current.Parent
	end

	return current and current:IsA("Model") and current or nil
end

local function refreshDoorRaycastFilter()
	for index = #doorClickParts, 1, -1 do
		local part = doorClickParts[index]
		if not part.Parent or not part:IsDescendantOf(doorsFolder) then
			doorClickSet[part] = nil
			table.remove(doorClickParts, index)
		end
	end

	doorRaycastParams.FilterDescendantsInstances = table.clone(doorClickParts)
end

local function registerDoor(door)
	task.spawn(function()
		local clickPart = door:FindFirstChild("open_click") or door:WaitForChild("open_click", 5)
		if
			not clickPart
			or not clickPart:IsA("BasePart")
			or not door:IsDescendantOf(doorsFolder)
		then
			return
		end

		if doorClickSet[clickPart] then
			return
		end

		doorClickSet[clickPart] = true
		table.insert(doorClickParts, clickPart)
		refreshDoorRaycastFilter()
	end)
end

local function unregisterDoor(door)
	for index = #doorClickParts, 1, -1 do
		local part = doorClickParts[index]
		if part:IsDescendantOf(door) then
			doorClickSet[part] = nil
			table.remove(doorClickParts, index)
		end
	end

	refreshDoorRaycastFilter()
end

local function getOpenClickTarget()
	if #doorClickParts == 0 then
		return nil
	end

	local unitRay = if inFirstPerson or not UserInputService.MouseEnabled
		then camera:ViewportPointToRay(camera.ViewportSize.X * 0.5, camera.ViewportSize.Y * 0.5)
		else camera:ScreenPointToRay(mouse.X, mouse.Y)
	local result =
		Workspace:Raycast(unitRay.Origin, unitRay.Direction * DOOR_RAY_DISTANCE, doorRaycastParams)
	return result and result.Instance or nil
end

local function getUsableDoorTarget()
	if ThrowModule.GetState() == "winding" then
		return nil
	end

	local target = getOpenClickTarget()
	if not target or not target:IsA("BasePart") then
		return nil
	end

	local character = player.Character
	local rootPart = character and character:FindFirstChild("HumanoidRootPart")
	if not rootPart or not rootPart:IsA("BasePart") then
		return nil
	end

	if (rootPart.Position - target.Position).Magnitude > DOOR_INTERACTION_RANGE then
		return nil
	end

	return target
end

local function setCursorHovered(hovered)
	if not cursor then
		return
	end

	if hoveringDoor == hovered then
		return
	end

	hoveringDoor = hovered

	if cursorTween then
		cursorTween:Cancel()
	end

	cursorTween = TweenService:Create(cursor, CURSOR_TWEEN_INFO, {
		ImageColor3 = hovered and CURSOR_HOVER_COLOR or CURSOR_BASE_COLOR,
		Size = hovered and CURSOR_HOVER_SIZE or CURSOR_BASE_SIZE,
	})
	cursorTween:Play()
end

local function getServerJoePosition()
	local serverJoe = Workspace:FindFirstChild("JoeNPC")
	if not serverJoe or not serverJoe:IsA("Model") then
		return nil
	end

	local succeeded, pivot = pcall(function()
		return serverJoe:GetPivot()
	end)

	return succeeded and pivot.Position or nil
end

local function getJoeVisuals()
	local visuals = {}

	for _, instance in Workspace:GetChildren() do
		if instance.Name == JOE_VISUAL_NAME and instance:IsA("Model") then
			table.insert(visuals, instance)
		end
	end

	return visuals
end

local function selectCurrentJoeVisual(visuals)
	if #visuals == 0 then
		return nil
	end

	if #visuals == 1 then
		return visuals[1]
	end

	local serverPosition = getServerJoePosition()
	if not serverPosition then
		return visuals[#visuals]
	end

	local selected = nil
	local selectedDistance = math.huge

	for _, visual in visuals do
		local succeeded, pivot = pcall(function()
			return visual:GetPivot()
		end)

		if succeeded then
			local distance = (pivot.Position - serverPosition).Magnitude
			if distance < selectedDistance then
				selected = visual
				selectedDistance = distance
			end
		end
	end

	return selected or visuals[#visuals]
end

local function getCurrentJoeVisual()
	if type(JoeClient.GetVisual) == "function" then
		local ownedVisual = JoeClient.GetVisual()
		if ownedVisual then
			return ownedVisual
		end
	end

	return selectCurrentJoeVisual(getJoeVisuals())
end

local function purgeDuplicateJoeVisuals()
	local visuals = getJoeVisuals()
	if #visuals <= 1 then
		return
	end

	local current = nil
	if type(JoeClient.GetVisual) == "function" then
		current = JoeClient.GetVisual()
	end
	current = current or selectCurrentJoeVisual(visuals)

	if not current then
		return
	end

	for _, candidate in visuals do
		if candidate ~= current and candidate.Parent == Workspace then
			candidate:Destroy()
		end
	end
end

local function scheduleJoeVisualCleanup()
	joeVisualCleanupGeneration += 1
	local generation = joeVisualCleanupGeneration

	task.spawn(function()
		for _ = 1, JOE_VISUAL_SETTLE_FRAMES do
			RunService.Heartbeat:Wait()

			if generation ~= joeVisualCleanupGeneration then
				return
			end
		end

		purgeDuplicateJoeVisuals()
	end)
end

local function getJumpscareCamera()
	local joeVisual = getCurrentJoeVisual()
	if not joeVisual then
		return nil, nil
	end

	local camRig = joeVisual:FindFirstChild("Cam")
	local camPart = camRig and camRig:FindFirstChild("Bone")
	local animationController = camRig and camRig:FindFirstChildOfClass("AnimationController")
	local animator = animationController and animationController:FindFirstChildOfClass("Animator")

	if not camPart or not camPart:IsA("BasePart") or not animator then
		return nil, nil
	end

	return camPart, animator:LoadAnimation(jumpscareAnimation)
end

local function endJumpscareCamera(expectedGeneration)
	if expectedGeneration and expectedGeneration ~= jumpscareGeneration then
		return
	end

	jumpscareGeneration += 1
	jumpscareActive = false

	disconnect(jumpscareRenderConnection)
	disconnect(jumpscareStoppedConnection)
	jumpscareRenderConnection = nil
	jumpscareStoppedConnection = nil

	if jumpscareTrack then
		if jumpscareTrack.IsPlaying then
			jumpscareTrack:Stop(0)
		end
		jumpscareTrack:Destroy()
		jumpscareTrack = nil
	end

	restoreHiddenCharacter()

	local currentCamera = Workspace.CurrentCamera
	if currentCamera then
		camera = currentCamera
		camera.CameraType = Enum.CameraType.Custom
		camera.CameraSubject = player.Character
			and player.Character:FindFirstChildOfClass("Humanoid")
	end

	refreshViewmodelVisibility()
	if equippedTool then
		setToolHidden(equippedTool, inFirstPerson)
	end
end

local function startJumpscare(data)
	purgeDuplicateJoeVisuals()

	local character = player.Character
	if not character or not character.Parent then
		return
	end

	if type(data) == "table" and data.character and data.character ~= character then
		return
	end

	endJumpscareCamera()

	local camPart, track = getJumpscareCamera()
	if not camPart or not track then
		warn("[JoeClient] Jumpscare camera rig missing")
		return
	end

	jumpscareGeneration += 1
	local generation = jumpscareGeneration
	jumpscareActive = true
	jumpscareTrack = track

	ThrowModule.Reset()
	setToolHidden(equippedTool, true)
	setViewmodelVisible(false)
	hideCharacter(character)

	camera.CameraType = Enum.CameraType.Scriptable

	jumpscareRenderConnection = RunService.RenderStepped:Connect(function()
		if
			generation ~= jumpscareGeneration
			or player.Character ~= character
			or not character.Parent
			or not camPart.Parent
		then
			endJumpscareCamera(generation)
			return
		end

		camera.CFrame = camPart.CFrame
		hideCharacter(character)
	end)

	jumpscareStoppedConnection = track.Stopped:Connect(function()
		endJumpscareCamera(generation)
	end)

	track:Play(0)
	track:AdjustSpeed(JUMPSCARE_SPEED)
end

local function updateFirstPersonState()
	if jumpscareActive then
		return
	end

	local isFirstPerson = (camera.CFrame.Position - camera.Focus.Position).Magnitude
		< FIRST_PERSON_THRESHOLD
	if isFirstPerson == inFirstPerson then
		return
	end

	inFirstPerson = isFirstPerson
	refreshViewmodelVisibility()
	ThrowModule.SetFirstPerson(inFirstPerson)
	setToolHidden(equippedTool, inFirstPerson)
end

local function onCharacterAdded(character)
	scheduleJoeVisualCleanup()

	viewmodelGeneration += 1
	local generation = viewmodelGeneration

	disconnectCharacterConnections()
	endJumpscareCamera()
	destroyViewmodel()

	if equippedTool then
		setToolHidden(equippedTool, false)
	end

	equippedTool = nil
	ThrowModule.SetEquippedTool(nil)
	ThrowModule.Reset()

	local humanoid = character:WaitForChild("Humanoid")

	table.insert(
		characterConnections,
		humanoid.Died:Connect(function()
			ThrowModule.Reset()
			setViewmodelVisible(false)
		end)
	)

	table.insert(
		characterConnections,
		character.ChildAdded:Connect(function(child)
			if child:IsA("Tool") then
				onToolEquipped(child)
			elseif isHeldItem(child) then
				createHeldViewmodel(child)
			end
		end)
	)

	table.insert(
		characterConnections,
		character.ChildRemoved:Connect(function(child)
			if child:IsA("Tool") then
				onToolUnequipped(child)
			elseif isHeldItem(child) then
				retireHeldViewmodel()
			end
		end)
	)

	local existingTool = character:FindFirstChildOfClass("Tool")
	if existingTool then
		onToolEquipped(existingTool)
	end

	task.spawn(setupViewmodel, character, generation)
end

-- <- Events -> --

local playerGui = player:WaitForChild("PlayerGui")
local runtimeOwner = playerGui:FindFirstChild("JoeClientRuntimeOwner")

if runtimeOwner and runtimeOwner:IsA("ObjectValue") then
	local owner = runtimeOwner.Value
	if owner and owner ~= script and owner.Parent then
		return
	end
else
	if runtimeOwner then
		runtimeOwner:Destroy()
	end

	runtimeOwner = Instance.new("ObjectValue")
	runtimeOwner.Name = "JoeClientRuntimeOwner"
	runtimeOwner.Parent = playerGui
end

runtimeOwner.Value = script

local existingGui = playerGui:FindFirstChild(GUI_NAME)
if existingGui then
	existingGui:Destroy()
end

local screenGui = Instance.new("ScreenGui")
screenGui.Name = GUI_NAME
screenGui.ResetOnSpawn = false
screenGui.Parent = playerGui

UserInputService.MouseIconEnabled = not CUSTOM_CURSOR

pcall(function()
	reducedMotion = GuiService.ReducedMotionEnabled == true
	GuiService:GetPropertyChangedSignal("ReducedMotionEnabled"):Connect(function()
		reducedMotion = GuiService.ReducedMotionEnabled == true
	end)
end)

doorRaycastParams.FilterType = Enum.RaycastFilterType.Include

if CUSTOM_CURSOR then
	cursor = Instance.new("ImageLabel")
	cursor.Name = "JoeCursor"
	cursor.BackgroundTransparency = 1
	cursor.Size = CURSOR_BASE_SIZE
	cursor.Image = CURSOR_IMAGE
	cursor.ImageColor3 = CURSOR_BASE_COLOR
	cursor.ZIndex = 100
	cursor.Parent = screenGui
end

CarModule.Init()
JoeClient.Start()
scheduleJoeVisualCleanup()
ThrowModule.Init(camera, mouse, player, mainRemote, defaultFOV)
InteractionControls.Init(player, mainRemote, ThrowModule, screenGui, function()
	return not jumpscareActive and camera.CameraType ~= Enum.CameraType.Scriptable
end)

for _, door in doorsFolder:GetChildren() do
	registerDoor(door)
end

mouse.Move:Connect(function()
	if cursor and not inFirstPerson then
		cursor.AnchorPoint = Vector2.new(0.5, 0.5)
		cursor.Position = UDim2.fromOffset(mouse.X, mouse.Y)
	end
end)

doorsFolder.ChildAdded:Connect(registerDoor)
doorsFolder.ChildRemoved:Connect(unregisterDoor)

Workspace.ChildAdded:Connect(function(child)
	if child.Name == JOE_VISUAL_NAME and child:IsA("Model") then
		scheduleJoeVisualCleanup()
	end
end)

RunService.RenderStepped:Connect(function()
	local currentCamera = Workspace.CurrentCamera
	if currentCamera then
		camera = currentCamera
	end

	updateFirstPersonState()
	local onDoor = getUsableDoorTarget() ~= nil
	player:SetAttribute(AIMING_AT_DOOR_ATTRIBUTE, if onDoor then true else nil)
	if not cursor then
		return
	end
	if inFirstPerson then
		cursor.AnchorPoint = Vector2.new(0.5, 0.5)
		cursor.Position = UDim2.fromScale(0.5, 0.5)
	end
	setCursorHovered(onDoor)
end)

-- Holding the button charges a throw of the carried tool; letting go throws it.
local throwButtonHeld = false

UserInputService.InputBegan:Connect(function(input, gameProcessed)
	if gameProcessed or input.UserInputType ~= Enum.UserInputType.MouseButton1 then return end
	if jumpscareActive or UserInputService:GetFocusedTextBox() or camera.CameraType == Enum.CameraType.Scriptable then return end
	if ThrowModule.GetState() == "winding" then
		throwButtonHeld = true
		return
	end

	local target = getUsableDoorTarget()
	if not target then
		if equippedTool and equippedTool.Parent == player.Character and ThrowModule.GetState() == "idle" then
			ThrowModule.StartWindup()
			throwButtonHeld = ThrowModule.GetState() == "winding"
		end
		return
	end

	local door = getDirectDoorAncestor(target)
	if door then
		mainRemote:FireServer("door/toggle", door)
	end
end)

UserInputService.InputEnded:Connect(function(input)
	if input.UserInputType ~= Enum.UserInputType.MouseButton1 or not throwButtonHeld then
		return
	end
	throwButtonHeld = false
	if ThrowModule.GetState() == "winding" then
		task.spawn(ThrowModule.ReleaseThrow)
	end
end)

mainRemote.OnClientEvent:Connect(function(action, data)
	local joeHandled = type(action) == "string" and string.sub(action, 1, 4) == "joe/"
	local carHandled = CarModule.HandleRemote(action, data)

	if action == "joe/jumpscare" or action == "StartJumpscare" then
		startJumpscare(data)
		return
	end

	if joeHandled or carHandled then
		return
	end
end)

if player.Character then
	onCharacterAdded(player.Character)
end

player.CharacterAdded:Connect(onCharacterAdded)

mainRemote:FireServer("joe/ready")
