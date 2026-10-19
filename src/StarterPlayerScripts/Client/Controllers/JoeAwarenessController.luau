--!strict
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local JoeConfig = require(ReplicatedStorage.Shared.Config.JoeConfig)
local RoundView = require(ReplicatedStorage.Shared.Util.RoundView)

local SuspicionUpdate = Packet("SuspicionUpdate")
local JoeHint = Packet("JoeHint")
local RoundState = Packet("RoundState")

local CHASE_RATE = 10
local FADE_RATE = 6
local EYE_SIZE = Vector2.new(46, 24)
local BAR_WIDTH = 120
local CLOSED_LID = 0.12
local CALM_COLOR = Color3.fromRGB(232, 184, 72)
local ALERT_COLOR = Color3.fromRGB(214, 58, 42)
local EYE_COLOR = Color3.fromRGB(236, 230, 218)
local PUPIL_COLOR = Color3.fromRGB(24, 18, 16)
local TRACK_COLOR = Color3.fromRGB(20, 16, 14)
local HUNTED_PULSE_SPEED = 9
local ARROW_RADIUS = 150
local ARROW_SIZE = 34
-- Hints arrive every 0.15 s; one missing for this long means the server stopped sending.
local HINT_STALE_SECONDS = 0.6
local VIGNETTE_DEPTH = 0.22
local VIGNETTE_MAX = 0.7
local VIGNETTE_PULSE = 0.2
local VIGNETTE_PULSE_SPEED = 7

local JoeAwarenessController = {}

local target = 0
local shown = 0
local opacity = 0
local inMatch = false
local aliveInRound = false
local hintDirection: Vector3? = nil
local hintSeesYou = false
local hintAt = 0
local arrowOpacity = 0
local vignetteLevel = 0

local root: CanvasGroup? = nil
local eye: Frame? = nil
local pupil: Frame? = nil
local fill: Frame? = nil
local arrow: TextLabel? = nil
local vignette: { UIGradient } = {}

local function corner(parent: Instance, radius: UDim)
	local round = Instance.new("UICorner")
	round.CornerRadius = radius
	round.Parent = parent
end

local function buildVignette(gui: ScreenGui)
	local edges = {
		{ anchor = Vector2.new(0.5, 0), size = UDim2.fromScale(1, VIGNETTE_DEPTH), rotation = 90 },
		{ anchor = Vector2.new(0.5, 1), size = UDim2.fromScale(1, VIGNETTE_DEPTH), rotation = -90 },
		{ anchor = Vector2.new(0, 0.5), size = UDim2.fromScale(VIGNETTE_DEPTH, 1), rotation = 0 },
		{ anchor = Vector2.new(1, 0.5), size = UDim2.fromScale(VIGNETTE_DEPTH, 1), rotation = 180 },
	}
	for _, edge in edges do
		local frame = Instance.new("Frame")
		frame.Name = "Vignette"
		frame.AnchorPoint = edge.anchor
		frame.Position = UDim2.fromScale(edge.anchor.X, edge.anchor.Y)
		frame.Size = edge.size
		frame.BackgroundColor3 = ALERT_COLOR
		frame.BorderSizePixel = 0
		frame.Active = false
		frame.Parent = gui
		local gradient = Instance.new("UIGradient")
		gradient.Rotation = edge.rotation
		gradient.Transparency = NumberSequence.new(1)
		gradient.Parent = frame
		table.insert(vignette, gradient)
	end
end

local function buildArrow(gui: ScreenGui)
	local label = Instance.new("TextLabel")
	label.Name = "JoeArrow"
	label.AnchorPoint = Vector2.new(0.5, 0.5)
	label.Size = UDim2.fromOffset(ARROW_SIZE, ARROW_SIZE)
	label.BackgroundTransparency = 1
	label.Text = "▲"
	label.TextScaled = true
	label.Font = Enum.Font.GothamBold
	label.TextColor3 = CALM_COLOR
	label.TextTransparency = 1
	label.TextStrokeTransparency = 1
	label.Parent = gui
	arrow = label
end

local function build()
	local gui = Instance.new("ScreenGui")
	gui.Name = "JoeAwareness"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	gui.DisplayOrder = 2
	buildVignette(gui)
	buildArrow(gui)

	local group = Instance.new("CanvasGroup")
	group.Name = "Meter"
	group.AnchorPoint = Vector2.new(0.5, 0)
	group.Position = UDim2.fromScale(0.5, 0.14)
	group.Size = UDim2.fromOffset(BAR_WIDTH, EYE_SIZE.Y + 14)
	group.BackgroundTransparency = 1
	group.GroupTransparency = 1
	group.Parent = gui

	local socket = Instance.new("Frame")
	socket.Name = "Socket"
	socket.AnchorPoint = Vector2.new(0.5, 0.5)
	socket.Position = UDim2.new(0.5, 0, 0, EYE_SIZE.Y / 2)
	socket.Size = UDim2.fromOffset(EYE_SIZE.X, EYE_SIZE.Y)
	socket.BackgroundTransparency = 1
	socket.Parent = group

	local white = Instance.new("Frame")
	white.Name = "Eye"
	white.AnchorPoint = Vector2.new(0.5, 0.5)
	white.Position = UDim2.fromScale(0.5, 0.5)
	white.Size = UDim2.fromScale(1, CLOSED_LID)
	white.BackgroundColor3 = EYE_COLOR
	white.BorderSizePixel = 0
	white.ClipsDescendants = true
	white.Parent = socket
	corner(white, UDim.new(1, 0))

	local stroke = Instance.new("UIStroke")
	stroke.Thickness = 2
	stroke.Color = CALM_COLOR
	stroke.Parent = white

	local iris = Instance.new("Frame")
	iris.Name = "Pupil"
	iris.AnchorPoint = Vector2.new(0.5, 0.5)
	iris.Position = UDim2.fromScale(0.5, 0.5)
	iris.Size = UDim2.fromOffset(EYE_SIZE.Y - 8, EYE_SIZE.Y - 8)
	iris.BackgroundColor3 = PUPIL_COLOR
	iris.BorderSizePixel = 0
	iris.Parent = white
	corner(iris, UDim.new(1, 0))

	local track = Instance.new("Frame")
	track.Name = "Track"
	track.AnchorPoint = Vector2.new(0.5, 1)
	track.Position = UDim2.fromScale(0.5, 1)
	track.Size = UDim2.new(1, 0, 0, 5)
	track.BackgroundColor3 = TRACK_COLOR
	track.BackgroundTransparency = 0.25
	track.BorderSizePixel = 0
	track.Parent = group
	corner(track, UDim.new(1, 0))

	local bar = Instance.new("Frame")
	bar.Name = "Fill"
	bar.Size = UDim2.fromScale(0, 1)
	bar.BackgroundColor3 = CALM_COLOR
	bar.BorderSizePixel = 0
	bar.Parent = track
	corner(bar, UDim.new(1, 0))

	local mark = Instance.new("Frame")
	mark.Name = "CheckMark"
	mark.AnchorPoint = Vector2.new(0.5, 0.5)
	mark.Position = UDim2.fromScale(JoeConfig.Suspicion.SuspiciousAt, 0.5)
	mark.Size = UDim2.new(0, 2, 1, 4)
	mark.BackgroundColor3 = EYE_COLOR
	mark.BackgroundTransparency = 0.3
	mark.BorderSizePixel = 0
	mark.ZIndex = 2
	mark.Parent = track

	gui.Parent = Players.LocalPlayer:WaitForChild("PlayerGui")
	root = group
	eye = white
	pupil = iris
	fill = bar
end

local function ease(current: number, goal: number, rate: number, delta: number): number
	return current + (goal - current) * (1 - math.exp(-rate * delta))
end

local function paintVignette(delta: number)
	local goal = if inMatch and target >= 1
		then VIGNETTE_MAX - VIGNETTE_PULSE * (0.5 + 0.5 * math.sin(os.clock() * VIGNETTE_PULSE_SPEED))
		else 0
	vignetteLevel = ease(vignetteLevel, goal, FADE_RATE, delta)
	local edge = NumberSequence.new(1 - vignetteLevel, 1)
	for _, gradient in vignette do
		gradient.Transparency = edge
	end
end

local function paintArrow(delta: number)
	local label = arrow
	local camera = Workspace.CurrentCamera
	if not label or not camera then
		return
	end
	local fresh = inMatch and hintDirection ~= nil and os.clock() - hintAt < HINT_STALE_SECONDS
	arrowOpacity = ease(arrowOpacity, if fresh then 1 else 0, FADE_RATE, delta)
	label.TextTransparency = 1 - arrowOpacity
	label.TextStrokeTransparency = 1 - arrowOpacity * 0.6
	local direction = hintDirection
	if arrowOpacity < 0.01 or not direction then
		return
	end
	local relative = camera.CFrame:VectorToObjectSpace(direction)
	local angle = math.atan2(relative.X, -relative.Z)
	local center = camera.ViewportSize / 2
	label.Position = UDim2.fromOffset(
		center.X + math.sin(angle) * ARROW_RADIUS,
		center.Y - math.cos(angle) * ARROW_RADIUS
	)
	label.Rotation = math.deg(angle)
	label.TextColor3 = if hintSeesYou then ALERT_COLOR else CALM_COLOR
end

local function paint(delta: number)
	paintVignette(delta)
	paintArrow(delta)

	local group, white, iris, bar = root, eye, pupil, fill
	if not group or not white or not iris or not bar then
		return
	end

	shown = ease(shown, target, CHASE_RATE, delta)
	if math.abs(target - shown) < 0.002 then
		shown = target
	end
	local wanted = if inMatch and (shown > 0.01 or target > 0) then 1 else 0
	opacity = ease(opacity, wanted, FADE_RATE, delta)
	group.GroupTransparency = 1 - opacity
	if opacity < 0.01 then
		return
	end

	local alert = shown >= JoeConfig.Suspicion.SuspiciousAt
	local hunted = target >= 1
	local color = if alert then ALERT_COLOR else CALM_COLOR
	white.Size = UDim2.fromScale(1, CLOSED_LID + (1 - CLOSED_LID) * shown)
	local pupilScale = if hunted then 0.75 + 0.15 * math.sin(os.clock() * HUNTED_PULSE_SPEED) else 1 - 0.3 * shown
	iris.Size = UDim2.fromOffset((EYE_SIZE.Y - 8) * pupilScale, (EYE_SIZE.Y - 8) * pupilScale)
	bar.Size = UDim2.fromScale(shown, 1)
	bar.BackgroundColor3 = color
	local stroke = white:FindFirstChildOfClass("UIStroke")
	if stroke then
		stroke.Color = color
	end
end

function JoeAwarenessController:Init() end

function JoeAwarenessController:Start()
	build()

	SuspicionUpdate.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" or type(data.value) ~= "number" or data.value ~= data.value then
			return
		end
		target = math.clamp(data.value, 0, 1)
	end)

	JoeHint.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" or type(data.distance) ~= "number" then
			return
		end
		if data.distance < 0 or type(data.dirX) ~= "number" or type(data.dirZ) ~= "number" then
			hintDirection = nil
			return
		end
		local direction = Vector3.new(data.dirX, 0, data.dirZ)
		hintDirection = if direction.Magnitude > 0.01 then direction.Unit else nil
		hintSeesYou = data.visible == true
		hintAt = os.clock()
	end)

	local function refreshInMatch()
		inMatch = aliveInRound or Players.LocalPlayer:GetAttribute("TutorialActive") == true
		if not inMatch then
			target = 0
			hintDirection = nil
			hintSeesYou = false
		end
	end
	RoundState.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" then
			return
		end
		aliveInRound = RoundView.StatusOf(data, Players.LocalPlayer.UserId) == "Alive"
		refreshInMatch()
	end)
	Players.LocalPlayer:GetAttributeChangedSignal("TutorialActive"):Connect(refreshInMatch)

	RunService.RenderStepped:Connect(paint)
end

return JoeAwarenessController
