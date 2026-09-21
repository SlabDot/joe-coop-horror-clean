--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local HudKit = require(ReplicatedStorage.Shared.Util.HudKit)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local PullRetry = require(ReplicatedStorage.Shared.Util.PullRetry)

local HungerState = Packet("HungerState")
local RequestHungerState = Packet("RequestHungerState")

local FILL_TWEEN = TweenInfo.new(0.35, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
local FED_COLOR = Color3.fromRGB(210, 114, 0)
local LOW_COLOR = Color3.fromRGB(178, 58, 32)
local LOW_FRACTION = 0.25

local HungerController = {}

local log = Log.new("HungerController")
local filler: Frame? = nil
local valueLabel: TextLabel? = nil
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
end

function HungerController:Init() end

function HungerController:Start()
	local hunger = HudKit.Panel("Hunger")
	if not hunger then
		log:Warn("Main.Hunger not found; controller idle")
		return
	end

	local group = hunger:FindFirstChild("CanvasGroup")
	local found = group and group:FindFirstChild("Filler")
	filler = if found and found:IsA("Frame") then found else nil
	valueLabel = findValueLabel(hunger)
	if not filler then
		log:Warn("Main.Hunger.CanvasGroup.Filler not found; the bar will not move")
	end

	hunger.Visible = false

	HungerState.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" or type(data.hunger) ~= "number" or type(data.max) ~= "number" then
			return
		end
		answered = true
		hunger.Visible = data.inRound == true
		render(data.hunger, data.max, data.starving == true)
	end)

	PullRetry.Run(RequestHungerState, function()
		return answered
	end, "HungerController")
end

return HungerController
