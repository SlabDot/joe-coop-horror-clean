--!strict
local ContextActionService = game:GetService("ContextActionService")
local HapticService = game:GetService("HapticService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Janitor = require(ReplicatedStorage.Packages.Janitor)
local BreathGame = require(ReplicatedStorage.Shared.Util.BreathGame)
local InputMode = require(ReplicatedStorage.Shared.Util.InputMode)
local JoeConfig = require(ReplicatedStorage.Shared.Config.JoeConfig)

local BreathCheck = Packet("BreathCheck")
local BreathInput = Packet("BreathInput")
local BreathResult = Packet("BreathResult")

local ACTION = "JoeHoldBreath"
local HOLD_INPUTS =
	{ Enum.KeyCode.Space, Enum.KeyCode.ButtonA, Enum.KeyCode.ButtonR2, Enum.UserInputType.MouseButton1 }
local DISPLAY_ORDER = 20
local BAR_SIZE = Vector2.new(34, 280)
local MARKER_HEIGHT = 6
local CALM_COLOR = Color3.fromRGB(150, 200, 170)
local LOUD_COLOR = Color3.fromRGB(215, 60, 50)
local BAR_COLOR = Color3.fromRGB(8, 8, 10)
local TEXT_COLOR = Color3.fromRGB(235, 235, 235)
local SHAKE_PIXELS = 3
local TOUCH_BUTTON_SIZE = 150
local HOLD_HINTS: { [string]: string } = {
	Keyboard = "Hold [Space] to hold your breath",
	Gamepad = "Hold (A) to hold your breath",
	Touch = "Press and hold HOLD to hold your breath",
}
-- Controller rumble: a low buzz while the breath is out of the zone, a hard jolt when he hears.
local RUMBLE_LOUD = 0.35
local RUMBLE_HEARD = 1
local RUMBLE_HEARD_SECONDS = 0.4
local RESULT_SECONDS = 1.6
-- A check the server never closes still has to come off the screen.
local STALE_SLACK_SECONDS = 3

type Session = {
	state: BreathGame.State,
	holding: boolean,
	gui: ScreenGui,
	bar: Frame,
	zone: Frame,
	marker: Frame,
	exposure: Frame,
	hint: TextLabel,
	janitor: any,
}

-- Draws the hold-your-breath check while Joe stands at the player's hiding spot. The server runs
-- the same rules from the inputs sent here and alone decides whether he heard them.
local BreathController = {}

local player = Players.LocalPlayer
local Breath = JoeConfig.Breath
local session: Session? = nil
local rumble = 0

local function corner(parent: Instance, radius: number)
	local round = Instance.new("UICorner")
	round.CornerRadius = UDim.new(0, radius)
	round.Parent = parent
end

local function label(parent: Instance, text: string, size: number, position: UDim2): TextLabel
	local textLabel = Instance.new("TextLabel")
	textLabel.BackgroundTransparency = 1
	textLabel.AnchorPoint = Vector2.new(0.5, 0.5)
	textLabel.Position = position
	textLabel.Size = UDim2.fromOffset(320, size + 8)
	textLabel.Font = Enum.Font.GothamBold
	textLabel.TextSize = size
	textLabel.TextColor3 = TEXT_COLOR
	textLabel.TextStrokeTransparency = 0.5
	textLabel.Text = text
	textLabel.Parent = parent
	return textLabel
end

local function holdText(): string
	return HOLD_HINTS[InputMode.Current()]
end

local function setRumble(strength: number)
	if strength == rumble then
		return
	end
	rumble = strength
	pcall(function()
		if HapticService:IsMotorSupported(Enum.UserInputType.Gamepad1, Enum.VibrationMotor.Small) then
			HapticService:SetMotor(Enum.UserInputType.Gamepad1, Enum.VibrationMotor.Small, strength)
		end
	end)
end

local function jolt()
	pcall(function()
		if HapticService:IsMotorSupported(Enum.UserInputType.Gamepad1, Enum.VibrationMotor.Large) then
			HapticService:SetMotor(Enum.UserInputType.Gamepad1, Enum.VibrationMotor.Large, RUMBLE_HEARD)
			task.delay(RUMBLE_HEARD_SECONDS, function()
				HapticService:SetMotor(Enum.UserInputType.Gamepad1, Enum.VibrationMotor.Large, 0)
			end)
		end
	end)
end

local function setHolding(holding: boolean)
	local current = session
	if not current or current.holding == holding then
		return
	end
	current.holding = holding
	BreathInput:Fire({ holding = holding })
end

local function buildGui(): (ScreenGui, Frame, Frame, Frame, Frame, TextLabel)
	local gui = Instance.new("ScreenGui")
	gui.Name = "BreathCheck"
	gui.IgnoreGuiInset = true
	gui.ResetOnSpawn = false
	gui.DisplayOrder = DISPLAY_ORDER

	local bar = Instance.new("Frame")
	bar.Name = "Bar"
	bar.AnchorPoint = Vector2.new(0.5, 0.5)
	bar.Position = UDim2.new(0.5, 0, 0.45, 0)
	bar.Size = UDim2.fromOffset(BAR_SIZE.X, BAR_SIZE.Y)
	bar.BackgroundColor3 = BAR_COLOR
	bar.BackgroundTransparency = 0.25
	bar.BorderSizePixel = 0
	corner(bar, 10)
	local stroke = Instance.new("UIStroke")
	stroke.Color = TEXT_COLOR
	stroke.Transparency = 0.8
	stroke.Parent = bar
	bar.Parent = gui

	local zone = Instance.new("Frame")
	zone.Name = "Zone"
	zone.AnchorPoint = Vector2.new(0.5, 0.5)
	zone.Size = UDim2.new(1, -6, Breath.ZoneSize, 0)
	zone.BackgroundColor3 = CALM_COLOR
	zone.BackgroundTransparency = 0.45
	zone.BorderSizePixel = 0
	corner(zone, 8)
	zone.Parent = bar

	local marker = Instance.new("Frame")
	marker.Name = "Marker"
	marker.AnchorPoint = Vector2.new(0.5, 0.5)
	marker.Size = UDim2.new(1, 10, 0, MARKER_HEIGHT)
	marker.BackgroundColor3 = TEXT_COLOR
	marker.BorderSizePixel = 0
	marker.ZIndex = 2
	corner(marker, 3)
	marker.Parent = bar

	local track = Instance.new("Frame")
	track.Name = "Exposure"
	track.AnchorPoint = Vector2.new(0.5, 0)
	track.Position = UDim2.new(0.5, 0, 0.45, BAR_SIZE.Y / 2 + 16)
	track.Size = UDim2.fromOffset(200, 6)
	track.BackgroundColor3 = BAR_COLOR
	track.BackgroundTransparency = 0.3
	track.BorderSizePixel = 0
	corner(track, 3)
	track.Parent = gui

	local exposure = Instance.new("Frame")
	exposure.Size = UDim2.fromScale(0, 1)
	exposure.BackgroundColor3 = LOUD_COLOR
	exposure.BorderSizePixel = 0
	corner(exposure, 3)
	exposure.Parent = track

	label(gui, "HE'S RIGHT OUTSIDE", 20, UDim2.new(0.5, 0, 0.45, -BAR_SIZE.Y / 2 - 26))
	local hint = label(gui, holdText(), 15, UDim2.new(0.5, 0, 0.45, BAR_SIZE.Y / 2 + 40))
	hint.Font = Enum.Font.GothamMedium

	return gui, bar, zone, marker, exposure, hint
end

local function buildTouchButton(current: Session)
	if InputMode.Current() ~= "Touch" then
		return
	end
	local button = Instance.new("TextButton")
	button.AnchorPoint = Vector2.new(1, 1)
	button.Position = UDim2.new(1, -40, 1, -120)
	button.Size = UDim2.fromOffset(TOUCH_BUTTON_SIZE, TOUCH_BUTTON_SIZE)
	button.BackgroundColor3 = BAR_COLOR
	button.BackgroundTransparency = 0.3
	button.Font = Enum.Font.GothamBold
	button.TextSize = 24
	button.TextColor3 = TEXT_COLOR
	button.Text = "HOLD"
	corner(button, TOUCH_BUTTON_SIZE / 2)
	local ring = Instance.new("UIStroke")
	ring.Color = TEXT_COLOR
	ring.Transparency = 0.6
	ring.Thickness = 2
	ring.Parent = button
	button.Parent = current.gui
	current.janitor:Add(button.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.Touch then
			button.BackgroundTransparency = 0.05
			setHolding(true)
		end
	end), "Disconnect")
	current.janitor:Add(button.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.Touch then
			button.BackgroundTransparency = 0.3
			setHolding(false)
		end
	end), "Disconnect")
end

local function finish(heard: boolean?)
	local current = session
	if not current then
		return
	end
	session = nil
	ContextActionService:UnbindAction(ACTION)
	setRumble(0)
	if heard then
		jolt()
	end
	current.janitor:Cleanup()
	if current.holding then
		BreathInput:Fire({ holding = false })
	end

	if heard == nil then
		current.gui:Destroy()
		return
	end
	for _, child in current.gui:GetChildren() do
		if child:IsA("GuiObject") then
			child.Visible = false
		end
	end
	local message = if heard then "HE HEARD YOU" else "He moved on..."
	local result = label(current.gui, message, 26, UDim2.fromScale(0.5, 0.45))
	result.TextColor3 = if heard then LOUD_COLOR else CALM_COLOR
	result.Visible = true
	TweenService:Create(result, TweenInfo.new(RESULT_SECONDS), { TextTransparency = 1, TextStrokeTransparency = 1 }):Play()
	task.delay(RESULT_SECONDS, function()
		current.gui:Destroy()
	end)
end

local function render(dt: number)
	local current = session
	if not current then
		return
	end
	local state = current.state
	BreathGame.Step(state, current.holding, dt)

	local inZone = BreathGame.InZone(state)
	current.zone.Position = UDim2.fromScale(0.5, 1 - BreathGame.ZoneCentre(state))
	current.zone.BackgroundColor3 = if inZone then CALM_COLOR else LOUD_COLOR
	current.marker.Position = UDim2.fromScale(0.5, 1 - state.marker)
	current.exposure.Size = UDim2.fromScale(math.clamp(state.exposure / Breath.ExposureSeconds, 0, 1), 1)

	local shake = if inZone
		then Vector2.zero
		else Vector2.new(math.random() - 0.5, math.random() - 0.5) * 2 * SHAKE_PIXELS
	current.bar.Position = UDim2.new(0.5, shake.X, 0.45, shake.Y)
	current.hint.Text = if state.elapsed < Breath.ReadySeconds then "Get ready..." else holdText()
	setRumble(if inZone or state.elapsed < Breath.ReadySeconds then 0 else RUMBLE_LOUD)

	if state.elapsed > Breath.CheckSeconds + STALE_SLACK_SECONDS then
		finish(nil)
	end
end

local function begin(seed: number)
	finish(nil)
	local playerGui = player:FindFirstChildOfClass("PlayerGui")
	if not playerGui then
		return
	end
	local gui, bar, zone, marker, exposure, hint = buildGui()
	local current: Session = {
		state = BreathGame.new(seed),
		holding = false,
		gui = gui,
		bar = bar,
		zone = zone,
		marker = marker,
		exposure = exposure,
		hint = hint,
		janitor = Janitor.new(),
	}
	session = current
	buildTouchButton(current)
	gui.Parent = playerGui

	ContextActionService:BindActionAtPriority(ACTION, function(_, inputState: Enum.UserInputState)
		if inputState == Enum.UserInputState.Begin then
			setHolding(true)
		elseif inputState == Enum.UserInputState.End or inputState == Enum.UserInputState.Cancel then
			setHolding(false)
		end
		return Enum.ContextActionResult.Sink
	end, false, Enum.ContextActionPriority.High.Value, table.unpack(HOLD_INPUTS))
	current.janitor:Add(RunService.RenderStepped:Connect(render), "Disconnect")
end

function BreathController:IsActive(): boolean
	return session ~= nil
end

function BreathController:Init() end

function BreathController:Start()
	BreathCheck.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" or type(data.seed) ~= "number" then
			return
		end
		begin(data.seed)
	end)

	BreathResult.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" then
			return
		end
		if data.cancelled == true then
			finish(nil)
		else
			finish(data.heard == true)
		end
	end)
end

return BreathController
