--!strict
local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ProximityPromptService = game:GetService("ProximityPromptService")

local PERK_ATTRIBUTE = "PerkInteractSpeedMul"
local MIN_SPEED_MUL = 0.1
-- HoldDuration is stored as a float, so reading back the double we wrote is not exact.
local HOLD_EPSILON = 1e-3

local InteractPerkController = {}

local baseHold: { [ProximityPrompt]: number } = setmetatable({}, { __mode = "k" }) :: any
local appliedHold: { [ProximityPrompt]: number } = setmetatable({}, { __mode = "k" }) :: any
local watching: { [ProximityPrompt]: RBXScriptConnection } = {}

local function speedMul(): number
	local value = Players.LocalPlayer:GetAttribute(PERK_ATTRIBUTE)
	return if type(value) == "number" then math.max(value, MIN_SPEED_MUL) else 1
end

local function isOurs(prompt: ProximityPrompt): boolean
	local applied = appliedHold[prompt]
	return applied ~= nil and math.abs(prompt.HoldDuration - applied) < HOLD_EPSILON
end

local function apply(prompt: ProximityPrompt)
	if not isOurs(prompt) then
		baseHold[prompt] = prompt.HoldDuration
	end
	local scaled = (baseHold[prompt] or 0) / speedMul()
	appliedHold[prompt] = scaled
	if math.abs(prompt.HoldDuration - scaled) >= HOLD_EPSILON then
		prompt.HoldDuration = scaled
	end
end

local function onShown(prompt: ProximityPrompt)
	apply(prompt)
	if not watching[prompt] then
		watching[prompt] = prompt:GetPropertyChangedSignal("HoldDuration"):Connect(function()
			if not isOurs(prompt) then
				apply(prompt)
			end
		end)
	end
end

local function onHidden(prompt: ProximityPrompt)
	local connection = watching[prompt]
	if connection then
		connection:Disconnect()
		watching[prompt] = nil
	end
end

function InteractPerkController:Init() end

function InteractPerkController:Start()
	ProximityPromptService.PromptShown:Connect(onShown)
	ProximityPromptService.PromptHidden:Connect(onHidden)
end

return InteractPerkController
