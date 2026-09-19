--!strict
--!optimize 2

-- // Roblox Services

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

-- // Imports

local Config = require(ReplicatedStorage.SharedModules.InteractionConfig)
local Awareness = require(script.Parent.JoeAI.Awareness)

-- // Variables

local started = false
local lastToggle = -math.huge

-- // Main

local Television = {}

-- // Public Methods

function Television.SetEnabled(screen: BasePart, enabled: boolean)
	screen:SetAttribute("InteractionPowered", enabled)
	local prompt = screen:FindFirstChild("TelevisionPower")
	if prompt and prompt:IsA("ProximityPrompt") then
		prompt.ActionText = enabled and "Turn off" or "Turn on"
	end
end

function Television.Start()
	if started then
		return
	end
	started = true
	local television = Workspace.House.EventSpecials.TV.Television
	local screen = television.SCREEN
	assert(screen:IsA("BasePart"), "Television screen missing")
	local prompt = Instance.new("ProximityPrompt")
	prompt.Name = "TelevisionPower"
	prompt.ObjectText = "Television"
	prompt.KeyboardKeyCode = Enum.KeyCode.E
	prompt.GamepadKeyCode = Enum.KeyCode.ButtonX
	prompt.MaxActivationDistance = Config.InteractionRange
	prompt.RequiresLineOfSight = true
	prompt.Parent = screen
	Television.SetEnabled(screen, false)
	prompt.Triggered:Connect(function(player)
		local now = os.clock()
		if now - lastToggle < Config.TelevisionInterval or player.Parent ~= Players then
			return
		end
		local character = player.Character
		local head = character and character:FindFirstChild("Head")
		local humanoid = character and character:FindFirstChildOfClass("Humanoid")
		if
			not character
			or not character:IsDescendantOf(Workspace)
			or not head
			or not head:IsA("BasePart")
			or not humanoid
			or humanoid.Health <= 0
			or not (head.Position.Magnitude < math.huge)
			or (humanoid.RootPart ~= nil and humanoid.RootPart.Anchored)
			or (head.Position - screen.Position).Magnitude > Config.InteractionRange
		then
			return
		end
		local params = RaycastParams.new()
		params.FilterType = Enum.RaycastFilterType.Exclude
		params.FilterDescendantsInstances = { character }
		params.RespectCanCollide = true
		local hit = Workspace:Raycast(head.Position, screen.Position - head.Position, params)
		if hit and not hit.Instance:IsDescendantOf(television) then
			return
		end
		lastToggle = now
		Television.SetEnabled(screen, screen:GetAttribute("InteractionPowered") ~= true)
		Awareness.ReportNoise(player, screen.Position, 0.85)
	end)
end

return Television
