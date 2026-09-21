--!strict
-- Draws the stamina bar. Everything it shows is server state from StaminaState; the client
-- decides nothing about whether a sprint is allowed.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local HudKit = require(ReplicatedStorage.Shared.Util.HudKit)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local PullRetry = require(ReplicatedStorage.Shared.Util.PullRetry)
local UIAnim = require(script.Parent:WaitForChild("UIAnim"))

local StaminaState = Packet("StaminaState")
local RequestStaminaState = Packet("RequestStaminaState")

-- Stamina moves far faster than hunger, so its fill chases the value instead of gliding to it.
local FILL_TWEEN = TweenInfo.new(0.12, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
local FADE_TWEEN = TweenInfo.new(0.4, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
local READY_COLOR = Color3.fromRGB(96, 178, 255)
local LOW_COLOR = Color3.fromRGB(226, 168, 62)
local EXHAUSTED_COLOR = Color3.fromRGB(178, 58, 32)
local LOW_FRACTION = 0.25
local GAP = 0.014

local StaminaController = {}

local log = Log.new("StaminaController")
local panel: Frame? = nil
local group: CanvasGroup? = nil
local filler: Frame? = nil
local valueLabel: TextLabel? = nil
local wasExhausted = false
local wasSprinting = false
local faded: boolean? = nil
local answered = false

-- The authored Hunger panel is the only bar art in the place file, so the stamina bar is taken
-- from it. An authored `Main.Stamina` wins if one is ever built.
local function buildFrom(hunger: Frame): Frame
	local clone = hunger:Clone()
	clone.Name = "Stamina"

	local labels: { TextLabel } = {}
	for _, child in clone:GetChildren() do
		if child:IsA("TextLabel") then
			table.insert(labels, child)
		end
	end
	for _, label in labels do
		if string.find(label.Text, "Hunger") then
			label.Text = "Stamina (0/100)"
		else
			label:Destroy()
		end
	end

	clone.Parent = hunger.Parent
	return clone
end

local function follow(hunger: Frame, bar: Frame)
	-- HungerService's bar tweens between two homes; mirroring its Position on every change
	-- rides that tween for free instead of running a second one against it.
	local function place()
		bar.Position = UDim2.new(
			hunger.Position.X,
			UDim.new(hunger.Position.Y.Scale - hunger.Size.Y.Scale - GAP, hunger.Position.Y.Offset)
		)
	end
	place()
	hunger:GetPropertyChangedSignal("Position"):Connect(place)
	hunger:GetPropertyChangedSignal("Visible"):Connect(function()
		bar.Visible = hunger.Visible
	end)
	bar.Visible = hunger.Visible
end

-- A full bar that nobody is spending tells the player nothing, so it gets out of the way.
local function setFaded(hidden: boolean)
	if faded == hidden then
		return
	end
	faded = hidden

	if group then
		TweenService:Create(group, FADE_TWEEN, { GroupTransparency = if hidden then 1 else 0 }):Play()
	end
	if valueLabel then
		TweenService:Create(valueLabel, FADE_TWEEN, { TextTransparency = if hidden then 1 else 0 }):Play()
	end
end

local function render(stamina: number, max: number, sprinting: boolean, exhausted: boolean)
	local fraction = if max > 0 then math.clamp(stamina / max, 0, 1) else 0

	local color = READY_COLOR
	if exhausted then
		color = EXHAUSTED_COLOR
	elseif fraction <= LOW_FRACTION then
		color = LOW_COLOR
	end

	if filler then
		TweenService:Create(filler, FILL_TWEEN, {
			Size = UDim2.fromScale(fraction, 1),
			BackgroundColor3 = color,
		}):Play()
	end
	if valueLabel then
		valueLabel.Text = `Stamina ({math.floor(stamina)}/{math.floor(max)})`
	end

	setFaded(fraction >= 1 and not sprinting and not exhausted)

	if exhausted and not wasExhausted then
		UIAnim.Pulse(panel, 1.1)
	elseif sprinting and not wasSprinting then
		UIAnim.Pulse(panel, 1.06)
	end
	wasExhausted = exhausted
	wasSprinting = sprinting
end

function StaminaController:Init() end

function StaminaController:Start()
	local hunger = HudKit.Panel("Hunger")
	local bar = HudKit.Panel("Stamina")
	if not bar then
		if not hunger then
			log:Warn("Main.Hunger not found; no bar art to build the stamina bar from")
			return
		end
		bar = buildFrom(hunger)
	end
	panel = bar

	local found = bar and bar:FindFirstChild("CanvasGroup")
	group = if found and found:IsA("CanvasGroup") then found else nil
	local fill = group and group:FindFirstChild("Filler")
	filler = if fill and fill:IsA("Frame") then fill else nil
	local label = bar:FindFirstChildWhichIsA("TextLabel")
	valueLabel = if label and label:IsA("TextLabel") then label else nil
	if not filler then
		log:Warn("Main.Stamina.CanvasGroup.Filler not found; the bar will not move")
	end

	if hunger and bar then
		follow(hunger, bar)
	end

	StaminaState.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" or type(data.stamina) ~= "number" or type(data.max) ~= "number" then
			return
		end
		answered = true
		render(data.stamina, data.max, data.sprinting == true, data.exhausted == true)
	end)

	PullRetry.Run(RequestStaminaState, function()
		return answered
	end, "StaminaController")
end

return StaminaController
