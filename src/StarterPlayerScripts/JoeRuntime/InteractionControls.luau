--!strict
--!optimize 2

-- // Roblox Services

local ContextActionService = game:GetService("ContextActionService")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

-- // Main

local InteractionControls = {}
local initialized = false

-- // Public Methods

function InteractionControls.Init(
	player: Player,
	remote: RemoteEvent,
	throws: any,
	gui: ScreenGui,
	canInteract: () -> boolean
)
	if initialized then
		return
	end
	initialized = true
	local hint = Instance.new("TextLabel")
	hint.Name = "InteractionHint"
	hint.AnchorPoint = Vector2.new(0.5, 1)
	hint.Position = UDim2.new(0.5, 0, 0.76, 0)
	hint.Size = UDim2.new(0.85, 0, 0, 32)
	hint.BackgroundTransparency = 1
	hint.Font = Enum.Font.GothamMedium
	hint.TextColor3 = Color3.fromRGB(235, 235, 235)
	hint.TextStrokeTransparency = 0.4
	hint.TextSize = 14
	hint.TextWrapped = true
	hint.Text = ""
	hint.Visible = false
	hint.Parent = gui
	local feedbackText = ""
	local feedbackUntil = 0

	local function ready(): boolean
		local character = player.Character
		local humanoid = character and character:FindFirstChildOfClass("Humanoid")
		return canInteract()
			and not UserInputService:GetFocusedTextBox()
			and humanoid ~= nil
			and humanoid.Health > 0
	end

	local function getTool(): Tool?
		local character = player.Character
		return character and character:FindFirstChildOfClass("Tool")
	end

	local function onAction(action: string, state: Enum.UserInputState): Enum.ContextActionResult
		if not ready() or not getTool() then
			return Enum.ContextActionResult.Pass
		end
		local throwState = throws.GetState()
		if action == "JoeThrow" then
			if state == Enum.UserInputState.Begin and throwState == "idle" then
				throws.StartWindup()
			elseif state == Enum.UserInputState.End and throwState == "winding" then
				task.spawn(throws.ReleaseThrow)
			end
			return Enum.ContextActionResult.Sink
		end
		if state ~= Enum.UserInputState.Begin then
			return Enum.ContextActionResult.Sink
		end
		if action == "JoeAim" then
			if throwState == "idle" then
				throws.StartWindup()
			elseif throwState == "winding" then
				throws.CancelThrow()
			end
		elseif action == "JoeDrop" then
			local tool = getTool()
			local camera = Workspace.CurrentCamera
			if tool and tool:GetAttribute("WorldCarry") == true and camera and throwState ~= "throwing" then
				if throwState == "winding" then
					throws.CancelThrow()
				end
				remote:FireServer("world/drop", tool, camera.CFrame.LookVector)
			end
		end
		return Enum.ContextActionResult.Sink
	end

	ContextActionService:BindAction("JoeAim", onAction, true, Enum.KeyCode.Q, Enum.KeyCode.ButtonL2)
	ContextActionService:BindAction("JoeThrow", onAction, true, Enum.KeyCode.ButtonR2)
	ContextActionService:BindAction("JoeDrop", onAction, true, Enum.KeyCode.G, Enum.KeyCode.DPadDown)
	ContextActionService:SetTitle("JoeAim", "Aim")
	ContextActionService:SetTitle("JoeThrow", "Throw")
	ContextActionService:SetTitle("JoeDrop", "Drop")
	ContextActionService:SetPosition("JoeAim", UDim2.new(1, -175, 1, -170))
	ContextActionService:SetPosition("JoeThrow", UDim2.new(1, -105, 1, -225))
	ContextActionService:SetPosition("JoeDrop", UDim2.new(1, -245, 1, -115))
	remote.OnClientEvent:Connect(function(action, message)
		if action == "world/feedback" and type(message) == "string" then
			feedbackText = message
			feedbackUntil = os.clock() + 3
		end
	end)
	local elapsed = 0
	RunService.RenderStepped:Connect(function(deltaTime)
		elapsed += deltaTime
		if elapsed < 0.1 then
			return
		end
		elapsed = 0
		local tool = getTool()
		local active = ready() and tool ~= nil
		local winding = throws.GetState() == "winding"
		for _, action in { "JoeAim", "JoeThrow", "JoeDrop" } do
			local button = ContextActionService:GetButton(action)
			if button then
				button.Visible = active
					and (action ~= "JoeDrop" or (tool ~= nil and tool:GetAttribute("WorldCarry") == true))
			end
		end
		ContextActionService:SetTitle("JoeAim", winding and "Cancel" or "Aim")
		local message = ""
		if canInteract() and os.clock() < feedbackUntil then
			message = feedbackText
		elseif active and tool and tool:GetAttribute("WorldCarry") == true then
			if UserInputService.PreferredInput == Enum.PreferredInput.Gamepad then
				message = tool.Name .. "  ·  Hold R2: throw  ·  L2: aim/cancel  ·  D-pad down: drop"
			elseif UserInputService.PreferredInput == Enum.PreferredInput.Touch then
				message = tool.Name .. "  ·  Hold Throw to throw further  ·  Drop"
			else
				message = tool.Name .. "  ·  Hold click: throw  ·  Q: aim/cancel  ·  G: drop"
			end
		end
		hint.Text = message
		hint.Visible = message ~= ""
	end)
end

return InteractionControls
