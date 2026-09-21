--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local HudKit = require(ReplicatedStorage.Shared.Util.HudKit)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local PullRetry = require(ReplicatedStorage.Shared.Util.PullRetry)
local UIAnim = require(script.Parent:WaitForChild("UIAnim"))

local HungerState = Packet("HungerState")
local RequestHungerState = Packet("RequestHungerState")

local FILL_TWEEN = TweenInfo.new(0.35, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
local MOVE_TWEEN = TweenInfo.new(0.3, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
local FED_COLOR = Color3.fromRGB(210, 114, 0)
local LOW_COLOR = Color3.fromRGB(178, 58, 32)
local LOW_FRACTION = 0.25

local HungerController = {}

local log = Log.new("HungerController")
local panel: Frame? = nil
local filler: Frame? = nil
local valueLabel: TextLabel? = nil
local abovePosition = UDim2.new()
local restPosition = UDim2.new()
local raised: boolean? = nil
local wasLow = false
local answered = false

-- The authored panel holds two same-named `Number` labels: a standing hint and the readout.
-- The readout is the one whose authored text names the bar.
local function findValueLabel(root: Instance): TextLabel?
	local fallback: TextLabel? = nil
	for _, child in root:GetChildren() do
		if not child:IsA("TextLabel") then
			continue
		end
		if string.find(child.Text, "Hunger") then
			return child
		end
		fallback = fallback or child
	end
	return fallback
end

local function setRaised(next: boolean, instant: boolean?)
	local bar = panel
	if not bar or raised == next then
		return
	end
	raised = next

	local goal = if next then abovePosition else restPosition
	if instant then
		bar.Position = goal
		return
	end
	TweenService:Create(bar, MOVE_TWEEN, { Position = goal }):Play()
end

local function render(hunger: number, max: number, starving: boolean)
	local fraction = if max > 0 then math.clamp(hunger / max, 0, 1) else 0

	if filler then
		TweenService:Create(filler, FILL_TWEEN, {
			Size = UDim2.fromScale(fraction, 1),
			BackgroundColor3 = if starving or fraction <= LOW_FRACTION then LOW_COLOR else FED_COLOR,
		}):Play()
	end
	if valueLabel then
		valueLabel.Text = `Hunger ({math.floor(hunger)}/{math.floor(max)})`
	end

	-- One pulse on the way into trouble, not on every tick inside it: a bar that throbs
	-- continuously stops reading as an alert and starts reading as decoration.
	local low = starving or fraction <= LOW_FRACTION
	if low and not wasLow then
		UIAnim.Pulse(panel, if starving then 1.12 else 1.08)
	end
	wasLow = low
end

function HungerController:Init() end

function HungerController:Start()
	local hunger = HudKit.Panel("Hunger")
	if not hunger then
		log:Warn("Main.Hunger not found; controller idle")
		return
	end
	panel = hunger

	local group = hunger:FindFirstChild("CanvasGroup")
	local found = group and group:FindFirstChild("Filler")
	filler = if found and found:IsA("Frame") then found else nil
	valueLabel = findValueLabel(hunger)
	if not filler then
		log:Warn("Main.Hunger.CanvasGroup.Filler not found; the bar will not move")
	end

	abovePosition = hunger.Position
	local hotbar = HudKit.Panel("Hotbar")
	restPosition = if hotbar then UDim2.new(hunger.Position.X, hotbar.Position.Y) else hunger.Position

	hunger.Visible = false

	local Hotbar = Loader.HotbarController
	if Hotbar then
		Hotbar.ItemsChanged:Connect(function(count: number)
			setRaised(count > 0)
		end)
	end
	setRaised(Hotbar ~= nil and Hotbar:HasItems(), true)

	HungerState.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" or type(data.hunger) ~= "number" or type(data.max) ~= "number" then
			return
		end
		answered = true
		-- Shown as soon as the server answers rather than only in a round: RoundService
		-- never puts anyone in a match yet, so the round gate hid the bar permanently.
		hunger.Visible = true
		render(data.hunger, data.max, data.starving == true)
	end)

	PullRetry.Run(RequestHungerState, function()
		return answered
	end, "HungerController")
end

return HungerController
