--!strict
local CollectionService = game:GetService("CollectionService")
local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
local ProximityPromptService = game:GetService("ProximityPromptService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Janitor = require(ReplicatedStorage.Packages.Janitor)
local JoeConfig = require(ReplicatedStorage.Shared.Config.JoeConfig)
local InputMode = require(ReplicatedStorage.Shared.Util.InputMode)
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
local BUTTON_COLOR = Color3.fromRGB(6, 6, 8)
local BUTTON_TEXT_COLOR = Color3.fromRGB(235, 235, 235)
local BUTTON_HEIGHT = 44
local TOUCH_BUTTON_HEIGHT = 60
local KEYS_BY_MODE: { [string]: { leave: string, peek: string } } = {
	Keyboard = { leave = "E", peek = "Q" },
	Gamepad = { leave = "B", peek = "L2" },
}
local KEYCAP_SIZE = 28
local BUTTON_IDLE = { background = 0.3, stroke = 0.82 }
local BUTTON_ACTIVE = { background = 0.1, stroke = 0.35 }
local BUTTONS_DISPLAY_ORDER = 5
-- Out of the spot by more than this when the camera hands back, the player was moved (caught,
-- sent to the yard), so the camera snaps to them instead of gliding across the house.
local SNAP_BACK_DISTANCE = 12
-- A leave the server never answers hands the controls back after this long.
local EXIT_TIMEOUT_SLACK = 1.5
local LOOK_SETTLE_RATE = 8
local PANELS = { "Crafting", "Inventory", "Settings" }
-- Gradient rotation (dark side first) and the screen corner each vignette edge hangs from.
local VIGNETTE_EDGES = {
	{ rotation = 90, corner = Vector2.new(0, 0) },
	{ rotation = 270, corner = Vector2.new(0, 1) },
	{ rotation = 0, corner = Vector2.new(0, 0) },
	{ rotation = 180, corner = Vector2.new(1, 0) },
}

type Hidden = {
	origin: Vector3,
	forward: Vector3,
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
local savedFieldOfView: number? = nil
local exitingSince: number? = nil
local promptsDisabled = false
local overlay = Janitor.new()
local peekButton: TextButton? = nil
local restoreUi: (() -> ())? = nil
local darkness: ColorCorrectionEffect? = nil
local vignette: ScreenGui? = nil

local function lerp(from: number, to: number, alpha: number): number
	return from + (to - from) * alpha
end

local function smooth(alpha: number): number
	local a = math.clamp(alpha, 0, 1)
	return a * a * (3 - 2 * a)
end

-- A camera path that bends toward `via` instead of cutting straight through the furniture.
local function curve(from: Vector3, via: Vector3, to: Vector3, alpha: number): Vector3
	local rest = 1 - alpha
	return from * (rest * rest) + via * (2 * rest * alpha) + to * (alpha * alpha)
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
	}
end

local function hiddenCFrame(spot: Hidden, exitAlpha: number): CFrame
	local breath = math.sin(os.clock() * 2 * math.pi / Hiding.BreathSeconds) * Hiding.BreathStuds
	local lean = Hiding.PeekLeanStuds * smooth(peekAlpha) + Hiding.ExitLeanStuds * exitAlpha
	local eye = spot.origin + spot.forward * lean + Vector3.new(0, breath, 0)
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

local function styleButton(button: GuiObject, active: boolean)
	local look = if active then BUTTON_ACTIVE else BUTTON_IDLE
	button.BackgroundTransparency = look.background
	local stroke = button:FindFirstChildOfClass("UIStroke")
	if stroke then
		stroke.Transparency = look.stroke
	end
end

local function setPeekHeld(held: boolean)
	if peekHeld == held or (held and exitingSince) then
		return
	end
	peekHeld = held
	if peekButton then
		styleButton(peekButton, held)
	end
	if spotId and peekAllowed then
		HidePeek:Fire({ peeking = held })
	end
end

local function corner(parent: Instance, radius: number)
	local round = Instance.new("UICorner")
	round.CornerRadius = UDim.new(0, radius)
	round.Parent = parent
end

-- A dark pill with the key drawn as a keycap beside its action; touch players get the words only.
local function makeButton(parent: Instance, key: string?, text: string, order: number, height: number): TextButton
	local button = Instance.new("TextButton")
	button.AutoButtonColor = false
	button.BackgroundColor3 = BUTTON_COLOR
	button.BorderSizePixel = 0
	button.Text = ""
	button.AutomaticSize = Enum.AutomaticSize.X
	button.Size = UDim2.fromOffset(0, height)
	button.LayoutOrder = order
	corner(button, 10)
	local stroke = Instance.new("UIStroke")
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.Color = BUTTON_TEXT_COLOR
	stroke.Parent = button
	local padding = Instance.new("UIPadding")
	padding.PaddingLeft = UDim.new(0, if key then 8 else 22)
	padding.PaddingRight = UDim.new(0, if key then 16 else 22)
	padding.Parent = button
	local row = Instance.new("UIListLayout")
	row.FillDirection = Enum.FillDirection.Horizontal
	row.VerticalAlignment = Enum.VerticalAlignment.Center
	row.SortOrder = Enum.SortOrder.LayoutOrder
	row.Padding = UDim.new(0, 10)
	row.Parent = button

	if key then
		local keycap = Instance.new("TextLabel")
		keycap.LayoutOrder = 1
		keycap.Size = UDim2.fromOffset(KEYCAP_SIZE, KEYCAP_SIZE)
		keycap.AutomaticSize = Enum.AutomaticSize.X
		keycap.BackgroundColor3 = BUTTON_TEXT_COLOR
		keycap.Font = Enum.Font.GothamBold
		keycap.TextSize = 15
		keycap.TextColor3 = BUTTON_COLOR
		keycap.Text = key
		corner(keycap, 6)
		keycap.Parent = button
	end

	local label = Instance.new("TextLabel")
	label.LayoutOrder = 2
	label.BackgroundTransparency = 1
	label.AutomaticSize = Enum.AutomaticSize.X
	label.Size = UDim2.fromOffset(0, KEYCAP_SIZE)
	label.Font = Enum.Font.GothamMedium
	label.TextSize = if key then 16 else 20
	label.TextColor3 = BUTTON_TEXT_COLOR
	label.Text = text
	label.Parent = button

	styleButton(button, false)
	button.MouseEnter:Connect(function()
		styleButton(button, true)
	end)
	button.MouseLeave:Connect(function()
		styleButton(button, button == peekButton and peekHeld)
	end)
	button.Parent = parent
	return button
end

local function buildButtons()
	overlay:Cleanup()
	peekButton = nil
	local playerGui = player:FindFirstChildOfClass("PlayerGui")
	if not playerGui then
		return
	end

	local buttons = Instance.new("ScreenGui")
	buttons.Name = "HidingButtons"
	buttons.IgnoreGuiInset = true
	buttons.ResetOnSpawn = false
	buttons.DisplayOrder = BUTTONS_DISPLAY_ORDER
	overlay:Add(buttons, "Destroy")

	local bar = Instance.new("Frame")
	bar.BackgroundTransparency = 1
	bar.AnchorPoint = Vector2.new(0.5, 1)
	bar.Position = UDim2.new(0.5, 0, 1, -36)
	local mode = InputMode.Current()
	local keys = KEYS_BY_MODE[mode]
	local height = if mode == "Touch" then TOUCH_BUTTON_HEIGHT else BUTTON_HEIGHT
	bar.Size = UDim2.fromOffset(420, height)
	bar.Parent = buttons
	local layout = Instance.new("UIListLayout")
	layout.FillDirection = Enum.FillDirection.Horizontal
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Padding = UDim.new(0, 12)
	layout.Parent = bar

	local leave = makeButton(bar, keys and keys.leave, "Leave", 1, height)
	overlay:Add(leave.Activated:Connect(function()
		HidingController:Leave()
	end), "Disconnect")

	local peek = makeButton(bar, keys and keys.peek, "Hold to peek", 2, height)
	peek.Visible = peekAllowed
	peekButton = peek
	styleButton(peek, peekHeld)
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

	buttons.Parent = playerGui
end

local function fade(instance: Instance, goal: { [string]: any })
	TweenService:Create(instance, TweenInfo.new(Hiding.DarkFadeSeconds), goal):Play()
end

local function buildVignette(): ScreenGui
	local gui = Instance.new("ScreenGui")
	gui.Name = "HidingVignette"
	gui.IgnoreGuiInset = true
	gui.ResetOnSpawn = false
	gui.DisplayOrder = BUTTONS_DISPLAY_ORDER - 1
	for _, edge in VIGNETTE_EDGES do
		local vertical = edge.rotation == 90 or edge.rotation == 270
		local frame = Instance.new("Frame")
		frame.BackgroundColor3 = Color3.new(0, 0, 0)
		frame.BackgroundTransparency = 1
		frame.BorderSizePixel = 0
		frame.AnchorPoint = edge.corner
		frame.Position = UDim2.fromScale(edge.corner.X, edge.corner.Y)
		frame.Size = if vertical
			then UDim2.fromScale(1, Hiding.VignetteDepth)
			else UDim2.fromScale(Hiding.VignetteDepth, 1)
		local gradient = Instance.new("UIGradient")
		gradient.Rotation = edge.rotation
		gradient.Transparency = NumberSequence.new(Hiding.VignetteTransparency, 1)
		gradient.Parent = frame
		frame.Parent = gui
	end
	return gui
end

-- Inside a wardrobe the house goes dim and close: the HUD is put away, colour drains and the
-- edges of the view fall to black.
local function darken()
	local playerGui = player:FindFirstChildOfClass("PlayerGui")
	if not restoreUi and Loader.UiCurtain then
		restoreUi = Loader.UiCurtain.hide()
	end

	local effect = darkness or Instance.new("ColorCorrectionEffect")
	effect.Name = "HidingDark"
	effect.Parent = Lighting
	darkness = effect
	fade(effect, {
		Brightness = Hiding.DarkBrightness,
		Contrast = Hiding.DarkContrast,
		Saturation = Hiding.DarkSaturation,
		TintColor = Hiding.DarkTint,
	})

	if not vignette and playerGui then
		vignette = buildVignette()
		vignette.Parent = playerGui
	end
	if vignette then
		for _, frame in vignette:GetChildren() do
			fade(frame, { BackgroundTransparency = 0 })
		end
	end
end

local function lighten()
	if restoreUi then
		restoreUi()
		restoreUi = nil
	end

	local effect = darkness
	darkness = nil
	if effect then
		fade(effect, { Brightness = 0, Contrast = 0, Saturation = 0, TintColor = Color3.new(1, 1, 1) })
		task.delay(Hiding.DarkFadeSeconds, function()
			if darkness ~= effect then
				effect:Destroy()
			end
		end)
	end

	local gui = vignette
	vignette = nil
	if gui then
		for _, frame in gui:GetChildren() do
			fade(frame, { BackgroundTransparency = 1 })
		end
		task.delay(Hiding.DarkFadeSeconds, function()
			gui:Destroy()
		end)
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
	local exitAlpha = 0
	local leaving = exitingSince
	if leaving then
		local waited = os.clock() - leaving
		exitAlpha = smooth(waited / Hiding.DoorOpenSeconds)
		local settle = math.min(1, dt * LOOK_SETTLE_RATE)
		yaw, pitch = lerp(yaw, 0, settle), lerp(pitch, 0, settle)
		if waited > Hiding.DoorOpenSeconds + EXIT_TIMEOUT_SLACK then
			exitingSince = nil
			darken()
			buildButtons()
		end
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

	local target = hiddenCFrame(spot, exitAlpha)
	if blendFrom then
		local fade = smooth((os.clock() - blendStart) / Hiding.CameraBlendSeconds)
		local doorway = spot.origin + spot.forward * Hiding.DoorwayStuds
		local position = curve(blendFrom.Position, doorway, target.Position, fade)
		camera.CFrame = CFrame.new(position) * blendFrom.Rotation:Lerp(target.Rotation, fade)
		camera.FieldOfView = lerp(savedFieldOfView or Hiding.HiddenFieldOfView, Hiding.HiddenFieldOfView, fade)
		if fade >= 1 then
			blendFrom = nil
		end
	else
		camera.CFrame = target
		camera.FieldOfView = Hiding.HiddenFieldOfView
	end
end

local function headPosition(): Vector3?
	local character = player.Character
	local head = character and character:FindFirstChild("Head")
	return if head and head:IsA("BasePart") then head.Position else nil
end

-- The default camera reads its look direction back from camera.CFrame, so ending the blend facing
-- out of the spot leaves the player looking where they were already looking.
local function restoreCamera()
	local camera = Workspace.CurrentCamera
	if not camera then
		return
	end
	local humanoid = player.Character and player.Character:FindFirstChildOfClass("Humanoid")
	if savedFieldOfView then
		camera.FieldOfView = savedFieldOfView
		savedFieldOfView = nil
	end
	camera.CameraType = Enum.CameraType.Custom
	if humanoid then
		camera.CameraSubject = humanoid
	end
end

local function blendOut(spot: Hidden)
	local camera = Workspace.CurrentCamera
	if not camera then
		return
	end
	local landed = headPosition()
	if not landed or (landed - spot.origin).Magnitude > SNAP_BACK_DISTANCE then
		restoreCamera()
		return
	end
	local from = camera.CFrame
	local started = os.clock()
	RunService:BindToRenderStep(RENDER_STEP, Enum.RenderPriority.Camera.Value + 1, function()
		local head = headPosition()
		local progress = math.clamp((os.clock() - started) / Hiding.ExitBlendSeconds, 0, 1)
		local alpha = smooth(progress)
		if head then
			local finish = head - spot.forward * exitZoom
			local dip = Vector3.new(0, -math.sin(progress * math.pi) * Hiding.ExitDipStuds, 0)
			local rotation = from.Rotation:Lerp(CFrame.lookAt(finish, finish + spot.forward).Rotation, alpha)
			camera.CFrame = CFrame.new(curve(from.Position, head, finish, alpha) + dip) * rotation
			camera.FieldOfView = lerp(Hiding.HiddenFieldOfView, savedFieldOfView or Hiding.HiddenFieldOfView, alpha)
		end
		if progress >= 1 or not head then
			RunService:UnbindFromRenderStep(RENDER_STEP)
			restoreCamera()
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
	savedFieldOfView = savedFieldOfView or camera.FieldOfView
	hidden = spot
	exitingSince = nil
	yaw, pitch, peekAlpha, stick = 0, 0, 0, Vector2.zero
	blendFrom, blendStart = camera.CFrame, os.clock()
	suppressWorldPrompts()
	darken()
	buildButtons()
	RunService:BindToRenderStep(RENDER_STEP, Enum.RenderPriority.Camera.Value + 1, renderHidden)
end

local function leaveSpot()
	local spot = hidden
	hidden = nil
	exitingSince = nil
	peekHeld = false
	overlay:Cleanup()
	peekButton = nil
	RunService:UnbindFromRenderStep(RENDER_STEP)
	UserInputService.MouseBehavior = Enum.MouseBehavior.Default
	restoreWorldPrompts()
	lighten()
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

-- The server swings the doors open before it lets the player out, so the way out starts here:
-- the buttons go, the dark lifts and the camera leans toward the opening doors.
function HidingController:Leave()
	if not spotId or exitingSince then
		return
	end
	setPeekHeld(false)
	exitingSince = os.clock()
	overlay:Cleanup()
	peekButton = nil
	lighten()
	HideExit:Fire({})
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

	InputMode.Changed(function()
		if hidden then
			buildButtons()
		end
	end)

	RequestHideState:Fire({})
end

return HidingController
