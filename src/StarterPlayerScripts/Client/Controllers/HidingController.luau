--!strict
local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ProximityPromptService = game:GetService("ProximityPromptService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Janitor = require(ReplicatedStorage.Packages.Janitor)
local JoeConfig = require(ReplicatedStorage.Shared.Config.JoeConfig)
local Log = require(ReplicatedStorage.Shared.Util.Log)

local HideEnter = Packet("HideEnter")
local HideExit = Packet("HideExit")
local HidePeek = Packet("HidePeek")
local HideState = Packet("HideState")
local RequestHideState = Packet("RequestHideState")

local SPOT_TAG = "JoeHidingSpot"
local PROMPT_DISTANCE = 10
local LEAVE_KEYS = { Enum.KeyCode.E, Enum.KeyCode.ButtonB }
local PEEK_KEYS = { Enum.KeyCode.Q, Enum.KeyCode.ButtonL2 }
local RENDER_STEP = "JoeHidingCamera"
local FLAT = Vector3.new(1, 0, 1)
local MIN_FACING_SPAN = 0.5
local EYE_HEIGHT = 1.5
local STICK_DEGREES_PER_SECOND = 140
local STICK_DEADZONE = 0.15
local SLIT_KIND = "Locker"
local SLIT_COVER = 0.36
local SLAT_COUNT = 3
local OVERLAY_COLOR = Color3.fromRGB(6, 6, 8)
-- The slit draws under Main so open panels and the hotbar stay readable; the buttons stay on top.
local SLIT_DISPLAY_ORDER = -1
local BUTTONS_DISPLAY_ORDER = 5
local PANELS = { "Crafting", "Inventory", "Settings" }

type Hidden = {
	origin: Vector3,
	forward: Vector3,
	slit: boolean,
}

local HidingController = {}

local log = Log.new("HidingController")
local player = Players.LocalPlayer
local Hiding = JoeConfig.Hiding

local prompts = Janitor.new()
local promptById: { [string]: ProximityPrompt } = {}
local spotId: string? = nil
local peekAllowed = false
local peekHeld = false
local hidden: Hidden? = nil
local yaw, pitch = 0, 0
local stick = Vector2.zero
local peekAlpha = 0
local blendFrom: CFrame? = nil
local blendStart = 0
local exitZoom = 10
local promptsDisabled = false
local overlay = Janitor.new()
local overlayParts: { root: Frame?, top: Frame?, bottom: Frame?, slats: Frame?, peekButton: TextButton? } = {}

local function smooth(alpha: number): number
	local a = math.clamp(alpha, 0, 1)
	return a * a * (3 - 2 * a)
end

local function spotById(id: string): Model?
	for _, model in CollectionService:GetTagged(SPOT_TAG) do
		if model:IsA("Model") and model:GetAttribute("SpotId") == id then
			return model
		end
	end
	return nil
end

-- Mirrors HidingService: the spot looks from EnterPoint toward ExitPoint, whatever way its parts are turned.
local function facingOf(model: Model): Vector3?
	local enter = model:FindFirstChild("EnterPoint")
	if not (enter and enter:IsA("BasePart")) then
		return nil
	end
	local exit = model:FindFirstChild("ExitPoint")
	local flat = if exit and exit:IsA("BasePart") then (exit.Position - enter.Position) * FLAT else Vector3.zero
	if flat.Magnitude < MIN_FACING_SPAN then
		flat = enter.CFrame.LookVector * FLAT
	end
	return if flat.Magnitude > 1e-3 then flat.Unit else nil
end

local function readHidden(model: Model): Hidden?
	local forward = facingOf(model)
	local enter = model:FindFirstChild("EnterPoint")
	if not forward or not (enter and enter:IsA("BasePart")) then
		return nil
	end
	local point = model:FindFirstChild("CameraPoint")
	local origin = if point and point:IsA("BasePart")
		then point.Position
		else enter.Position + Vector3.new(0, EYE_HEIGHT, 0)
	if not (point and point:IsA("BasePart")) then
		log:Warn("hiding spot '%s' has no CameraPoint; using EnterPoint", tostring(model:GetAttribute("SpotId")))
	end
	return {
		origin = origin,
		forward = forward,
		slit = model:GetAttribute("SpotKind") == SLIT_KIND,
	}
end

local function hiddenCFrame(spot: Hidden): CFrame
	local eye = spot.origin + spot.forward * Hiding.PeekLeanStuds * smooth(peekAlpha)
	return CFrame.lookAt(eye, eye + spot.forward) * CFrame.Angles(0, yaw, 0) * CFrame.Angles(pitch, 0, 0)
end

local function addLook(dx: number, dy: number)
	local maxYaw = math.rad(Hiding.LookYawDegrees)
	local maxPitch = math.rad(Hiding.LookPitchDegrees)
	yaw = math.clamp(yaw - math.rad(dx), -maxYaw, maxYaw)
	pitch = math.clamp(pitch - math.rad(dy), -maxPitch, maxPitch)
end

local function panelOpen(): boolean
	local hud = Loader.HUDController
	if not hud or not hud.IsPanelOpen then
		return false
	end
	for _, name in PANELS do
		if hud:IsPanelOpen(name) then
			return true
		end
	end
	return false
end

-- Hidden, E and ButtonB mean "leave"; a door or pickup prompt in reach would take the same press.
local function suppressWorldPrompts()
	if ProximityPromptService.Enabled then
		ProximityPromptService.Enabled = false
		promptsDisabled = true
	end
end

local function restoreWorldPrompts()
	if promptsDisabled then
		promptsDisabled = false
		ProximityPromptService.Enabled = true
	end
end

local function setPeekHeld(held: boolean)
	if peekHeld == held then
		return
	end
	peekHeld = held
	if spotId and peekAllowed then
		HidePeek:Fire({ peeking = held })
	end
end

local function makeBar(parent: Instance, name: string, transparency: number): Frame
	local bar = Instance.new("Frame")
	bar.Name = name
	bar.BackgroundColor3 = OVERLAY_COLOR
	bar.BackgroundTransparency = transparency
	bar.BorderSizePixel = 0
	bar.Parent = parent
	return bar
end

local function makeEdge(parent: Instance, rotation: number)
	local edge = makeBar(parent, "Edge", 0)
	edge.Size = UDim2.fromScale(1, 1)
	local gradient = Instance.new("UIGradient")
	gradient.Rotation = rotation
	gradient.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.15),
		NumberSequenceKeypoint.new(0.22, 1),
		NumberSequenceKeypoint.new(1, 1),
	})
	gradient.Parent = edge
end

local function makeButton(parent: Instance, text: string, order: number): TextButton
	local button = Instance.new("TextButton")
	button.AutoButtonColor = true
	button.BackgroundColor3 = OVERLAY_COLOR
	button.BackgroundTransparency = 0.35
	button.BorderSizePixel = 0
	button.Font = Enum.Font.GothamBold
	button.TextColor3 = Color3.fromRGB(235, 235, 235)
	button.TextSize = 18
	button.Text = text
	button.Size = UDim2.fromOffset(150, 40)
	button.LayoutOrder = order
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 8)
	corner.Parent = button
	button.Parent = parent
	return button
end

local function buildOverlay(spot: Hidden)
	overlay:Cleanup()
	table.clear(overlayParts)
	local playerGui = player:FindFirstChildOfClass("PlayerGui")
	if not playerGui then
		return
	end

	local gui = Instance.new("ScreenGui")
	gui.Name = "HidingOverlay"
	gui.IgnoreGuiInset = true
	gui.ResetOnSpawn = false
	gui.DisplayOrder = SLIT_DISPLAY_ORDER
	overlay:Add(gui, "Destroy")

	local buttons = Instance.new("ScreenGui")
	buttons.Name = "HidingButtons"
	buttons.IgnoreGuiInset = true
	buttons.ResetOnSpawn = false
	buttons.DisplayOrder = BUTTONS_DISPLAY_ORDER
	overlay:Add(buttons, "Destroy")

	local root = Instance.new("Frame")
	root.BackgroundTransparency = 1
	root.Size = UDim2.fromScale(1, 1)
	root.Parent = gui
	overlayParts.root = root

	for _, rotation in { 0, 90, 180, 270 } do
		makeEdge(root, rotation)
	end

	if spot.slit then
		local top = makeBar(root, "SlitTop", 0.05)
		local bottom = makeBar(root, "SlitBottom", 0.05)
		bottom.AnchorPoint = Vector2.new(0, 1)
		bottom.Position = UDim2.fromScale(0, 1)
		local slats = Instance.new("Frame")
		slats.BackgroundTransparency = 1
		slats.Size = UDim2.fromScale(1, 1)
		slats.Parent = root
		for i = 1, SLAT_COUNT do
			local slat = makeBar(slats, "Slat", 0.55)
			slat.AnchorPoint = Vector2.new(0, 0.5)
			slat.Size = UDim2.new(1, 0, 0, 6)
			slat.Position = UDim2.fromScale(0, SLIT_COVER + (1 - 2 * SLIT_COVER) * i / (SLAT_COUNT + 1))
		end
		overlayParts.top, overlayParts.bottom, overlayParts.slats = top, bottom, slats
	end

	local bar = Instance.new("Frame")
	bar.BackgroundTransparency = 1
	bar.AnchorPoint = Vector2.new(0.5, 1)
	bar.Position = UDim2.new(0.5, 0, 1, -36)
	bar.Size = UDim2.fromOffset(320, 40)
	bar.Parent = buttons
	local layout = Instance.new("UIListLayout")
	layout.FillDirection = Enum.FillDirection.Horizontal
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Padding = UDim.new(0, 12)
	layout.Parent = bar

	local touch = UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled
	local leave = makeButton(bar, if touch then "Leave" else "[E] Leave", 1)
	overlay:Add(leave.Activated:Connect(function()
		HidingController:Leave()
	end), "Disconnect")

	local peek = makeButton(bar, if touch then "Peek" else "Hold [Q] Peek", 2)
	peek.Visible = peekAllowed
	overlayParts.peekButton = peek
	overlay:Add(peek.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then
			setPeekHeld(true)
		end
	end), "Disconnect")
	overlay:Add(peek.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.Touch or input.UserInputType == Enum.UserInputType.MouseButton1 then
			setPeekHeld(false)
		end
	end), "Disconnect")

	gui.Parent = playerGui
	buttons.Parent = playerGui
end

local function drawOverlay(fade: number)
	local root = overlayParts.root
	if root then
		root.Visible = fade > 0.01
	end
	local open = smooth(peekAlpha)
	local cover = SLIT_COVER * (1 - 0.6 * open) * fade
	local top, bottom, slats = overlayParts.top, overlayParts.bottom, overlayParts.slats
	if top and bottom then
		top.Size = UDim2.fromScale(1, cover)
		bottom.Size = UDim2.fromScale(1, cover)
	end
	if slats then
		slats.Visible = open < 0.5 and fade > 0.5
	end
end

local function renderHidden(dt: number)
	local camera = Workspace.CurrentCamera
	local spot = hidden
	if not camera or not spot then
		return
	end

	if stick.Magnitude > STICK_DEADZONE then
		local step = STICK_DEGREES_PER_SECOND * dt
		addLook(stick.X * step, -stick.Y * step)
	end
	local peekTarget = if peekHeld and peekAllowed then 1 else 0
	local peekStep = dt / math.max(Hiding.PeekBlendSeconds, 1e-3)
	peekAlpha = if peekTarget > peekAlpha
		then math.min(peekTarget, peekAlpha + peekStep)
		else math.max(peekTarget, peekAlpha - peekStep)

	camera.CameraType = Enum.CameraType.Scriptable
	if not UserInputService.TouchEnabled or UserInputService.MouseEnabled then
		UserInputService.MouseBehavior = if panelOpen()
			then Enum.MouseBehavior.Default
			else Enum.MouseBehavior.LockCenter
	end
	suppressWorldPrompts()

	local target = hiddenCFrame(spot)
	local fade = 1
	if blendFrom then
		fade = smooth((os.clock() - blendStart) / Hiding.CameraBlendSeconds)
		camera.CFrame = blendFrom:Lerp(target, fade)
		if fade >= 1 then
			blendFrom = nil
		end
	else
		camera.CFrame = target
	end
	drawOverlay(fade)
end

local function headPosition(): Vector3?
	local character = player.Character
	local head = character and character:FindFirstChild("Head")
	return if head and head:IsA("BasePart") then head.Position else nil
end

-- The default camera reads its look direction back from camera.CFrame, so ending the blend facing
-- out of the spot leaves the player looking where they were already looking.
local function blendOut(spot: Hidden)
	local camera = Workspace.CurrentCamera
	if not camera then
		return
	end
	local from = camera.CFrame
	local started = os.clock()
	RunService:BindToRenderStep(RENDER_STEP, Enum.RenderPriority.Camera.Value + 1, function()
		local head = headPosition()
		local alpha = smooth((os.clock() - started) / Hiding.CameraBlendSeconds)
		if head then
			local eye = head - spot.forward * exitZoom
			camera.CFrame = from:Lerp(CFrame.lookAt(eye, eye + spot.forward), alpha)
		end
		if alpha >= 1 or not head then
			RunService:UnbindFromRenderStep(RENDER_STEP)
			local humanoid = player.Character and player.Character:FindFirstChildOfClass("Humanoid")
			camera.CameraType = Enum.CameraType.Custom
			if humanoid then
				camera.CameraSubject = humanoid
			end
		end
	end)
end

local function enterSpot(spot: Hidden)
	local camera = Workspace.CurrentCamera
	if not camera then
		return
	end
	RunService:UnbindFromRenderStep(RENDER_STEP)
	exitZoom = math.clamp((camera.CFrame.Position - camera.Focus.Position).Magnitude, 0.5, 20)
	hidden = spot
	yaw, pitch, peekAlpha, stick = 0, 0, 0, Vector2.zero
	blendFrom, blendStart = camera.CFrame, os.clock()
	suppressWorldPrompts()
	buildOverlay(spot)
	RunService:BindToRenderStep(RENDER_STEP, Enum.RenderPriority.Camera.Value + 1, renderHidden)
end

local function leaveSpot()
	local spot = hidden
	hidden = nil
	peekHeld = false
	overlay:Cleanup()
	table.clear(overlayParts)
	RunService:UnbindFromRenderStep(RENDER_STEP)
	UserInputService.MouseBehavior = Enum.MouseBehavior.Default
	restoreWorldPrompts()
	if spot then
		blendOut(spot)
	end
end

local function setPromptsEnabled(enabled: boolean)
	for _, prompt in promptById do
		prompt.Enabled = enabled
	end
end

local function promptFor(model: Model)
	local id = model:GetAttribute("SpotId")
	local enter = model:FindFirstChild("EnterPoint")
	if type(id) ~= "string" or not (enter and enter:IsA("BasePart")) then
		return
	end

	local prompt = Instance.new("ProximityPrompt")
	prompt.ActionText = "Hide"
	prompt.ObjectText = tostring(model:GetAttribute("SpotKind") or "Hiding Spot")
	prompt.MaxActivationDistance = PROMPT_DISTANCE
	prompt.RequiresLineOfSight = false
	prompt.Enabled = spotId == nil
	prompt.Parent = enter
	promptById[id] = prompt

	-- Indexed by SpotId: the house is rebuilt every round, and re-indexing drops the prompt that
	-- went with the old one instead of stacking a fresh one beside it.
	prompts:Add(prompt, "Destroy", id)
	prompts:Add(prompt.Triggered:Connect(function()
		if not spotId then
			HideEnter:Fire({ uid = id })
		end
	end), "Disconnect", id .. ":trigger")
	prompts:Add(prompt.Destroying:Connect(function()
		if promptById[id] == prompt then
			promptById[id] = nil
		end
	end), "Disconnect", id .. ":destroying")
end

function HidingController:IsHidden(): boolean
	return spotId ~= nil
end

function HidingController:Leave()
	if spotId then
		HideExit:Fire({})
	end
end

function HidingController:Init() end

function HidingController:Start()
	for _, model in CollectionService:GetTagged(SPOT_TAG) do
		if model:IsA("Model") then
			promptFor(model)
		end
	end
	prompts:Add(CollectionService:GetInstanceAddedSignal(SPOT_TAG):Connect(function(model)
		if model:IsA("Model") then
			promptFor(model)
		end
	end), "Disconnect")

	-- The server owns whether the player is hidden; this only reflects it.
	HideState.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" then
			return
		end

		local previous = spotId
		spotId = if type(data.uid) == "string" then data.uid else nil
		peekAllowed = data.peekAllowed == true
		setPromptsEnabled(spotId == nil)
		local peekButton = overlayParts.peekButton
		if peekButton then
			peekButton.Visible = peekAllowed
		end

		if spotId == previous then
			return
		end
		if previous and hidden then
			leaveSpot()
		end
		if not spotId then
			return
		end
		local model = spotById(spotId)
		local spot = model and readHidden(model)
		if spot then
			enterSpot(spot)
		else
			log:Warn("hiding spot '%s' is missing or has no EnterPoint", spotId)
		end
	end)

	UserInputService.InputBegan:Connect(function(input, processed)
		if processed or not spotId then
			return
		end
		if table.find(LEAVE_KEYS, input.KeyCode) then
			self:Leave()
		elseif table.find(PEEK_KEYS, input.KeyCode) then
			setPeekHeld(true)
		end
	end)

	UserInputService.InputEnded:Connect(function(input)
		if table.find(PEEK_KEYS, input.KeyCode) then
			setPeekHeld(false)
		elseif input.KeyCode == Enum.KeyCode.Thumbstick2 then
			stick = Vector2.zero
		end
	end)

	UserInputService.InputChanged:Connect(function(input, processed)
		if not hidden then
			return
		end
		if input.UserInputType == Enum.UserInputType.MouseMovement then
			if panelOpen() then
				return
			end
			local scale = Hiding.LookDegreesPerPixel
			addLook(input.Delta.X * scale, input.Delta.Y * scale)
		elseif input.UserInputType == Enum.UserInputType.Touch and not processed then
			local scale = Hiding.LookDegreesPerPixel
			addLook(input.Delta.X * scale, input.Delta.Y * scale)
		elseif input.KeyCode == Enum.KeyCode.Thumbstick2 then
			stick = Vector2.new(input.Position.X, input.Position.Y)
		end
	end)

	RequestHideState:Fire({})
end

return HidingController
