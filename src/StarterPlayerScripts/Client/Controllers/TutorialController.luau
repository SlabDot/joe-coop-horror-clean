--!strict
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Steps = require(ReplicatedStorage.Shared.Config.TutorialSteps)
local WorldLabel = require(ReplicatedStorage.Shared.Util.WorldLabel)

local Tutorial = Packet("Tutorial")

local ARROW_COLOR = Color3.fromRGB(255, 208, 64)
local MOVE_EPSILON = 1

local TutorialController = {}

local player = Players.LocalPlayer
local banner: Frame? = nil
local stepLabel: TextLabel? = nil
local textLabel: TextLabel? = nil
local active = false
local target: Vector3? = nil
local lastPosition: Vector3? = nil
local stillSince = os.clock()
local arrowAnchor: Part? = nil
local beam: Beam? = nil
local fromAttachment: Attachment? = nil

local function label(parent: Instance, name: string, size: UDim2, position: UDim2, color: Color3): TextLabel
	local text = Instance.new("TextLabel")
	text.Name = name
	text.BackgroundTransparency = 1
	text.Size = size
	text.Position = position
	text.Font = WorldLabel.Font
	text.TextScaled = true
	text.TextColor3 = color
	text.TextStrokeTransparency = 0.4
	text.TextXAlignment = Enum.TextXAlignment.Left
	text.Parent = parent
	return text
end

local function makeGui()
	local screen = Instance.new("ScreenGui")
	screen.Name = "Tutorial"
	screen.ResetOnSpawn = false
	screen.DisplayOrder = 5

	local frame = Instance.new("Frame")
	frame.Name = "Banner"
	frame.AnchorPoint = Vector2.new(0.5, 0)
	frame.Position = UDim2.new(0.5, 0, 0, 70)
	frame.Size = UDim2.fromOffset(520, 74)
	frame.BackgroundColor3 = WorldLabel.Ink
	frame.BackgroundTransparency = 0.25
	frame.Visible = false
	frame.Parent = screen
	Instance.new("UICorner").Parent = frame
	local padding = Instance.new("UIPadding")
	padding.PaddingLeft = UDim.new(0, 12)
	padding.PaddingRight = UDim.new(0, 12)
	padding.PaddingTop = UDim.new(0, 6)
	padding.PaddingBottom = UDim.new(0, 6)
	padding.Parent = frame

	stepLabel = label(frame, "Step", UDim2.new(1, -90, 0, 22), UDim2.new(), WorldLabel.Accent)
	textLabel = label(frame, "Text", UDim2.new(1, -90, 1, -24), UDim2.fromOffset(0, 24), WorldLabel.Face)

	local skip = Instance.new("TextButton")
	skip.Name = "Skip"
	skip.AnchorPoint = Vector2.new(1, 0.5)
	skip.Position = UDim2.fromScale(1, 0.5)
	skip.Size = UDim2.fromOffset(78, 34)
	skip.BackgroundColor3 = Color3.fromRGB(70, 70, 82)
	skip.Font = WorldLabel.Font
	skip.Text = "Skip"
	skip.TextScaled = true
	skip.TextColor3 = WorldLabel.Face
	skip.Parent = frame
	Instance.new("UICorner").Parent = skip
	skip.Activated:Connect(function()
		Tutorial:Fire({ Type = "Skip" })
	end)

	banner = frame
	screen.Parent = player:WaitForChild("PlayerGui")
end

local function hideArrow()
	if beam then
		beam.Enabled = false
	end
end

local function showArrow(at: Vector3)
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if not root then
		return
	end
	if not arrowAnchor then
		local anchor = Instance.new("Part")
		anchor.Name = "TutorialArrowTarget"
		anchor.Anchored = true
		anchor.CanCollide = false
		anchor.CanQuery = false
		anchor.CanTouch = false
		anchor.Transparency = 1
		anchor.Size = Vector3.one
		anchor.Parent = workspace
		local toAttachment = Instance.new("Attachment")
		toAttachment.Parent = anchor
		local newBeam = Instance.new("Beam")
		newBeam.Attachment1 = toAttachment
		newBeam.Color = ColorSequence.new(ARROW_COLOR)
		newBeam.Width0 = 0.6
		newBeam.Width1 = 0.6
		newBeam.FaceCamera = true
		newBeam.LightEmission = 1
		newBeam.Parent = anchor
		arrowAnchor = anchor
		beam = newBeam
	end
	if not fromAttachment or fromAttachment.Parent ~= root then
		local attachment = Instance.new("Attachment")
		attachment.Name = "TutorialArrowFrom"
		attachment.Parent = root
		fromAttachment = attachment
	end
	local anchor = arrowAnchor :: Part
	local currentBeam = beam :: Beam
	anchor.Position = at
	currentBeam.Attachment0 = fromAttachment
	currentBeam.Enabled = true
end

local function render(data: { [string]: any })
	active = data.active == true
	player:SetAttribute("TutorialActive", active)
	local frame = banner
	if frame then
		frame.Visible = active
	end
	target = if typeof(data.target) == "Vector3" then data.target else nil
	stillSince = os.clock()
	hideArrow()
	if not active then
		return
	end
	local step = if type(data.step) == "number" then data.step else 1
	local total = if type(data.total) == "number" then data.total else #Steps.Steps
	WorldLabel.SetText(stepLabel, `Tutorial {step}/{total}`)
	WorldLabel.SetText(textLabel, if type(data.text) == "string" then data.text else "")
end

-- The arrow is a nudge for someone who has stopped, not a constant guide.
local function watchIdle()
	if not active or not target then
		return
	end
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if not root or not root:IsA("BasePart") then
		return
	end
	local position = root.Position
	if not lastPosition or (position - lastPosition).Magnitude > MOVE_EPSILON then
		lastPosition = position
		stillSince = os.clock()
		hideArrow()
		return
	end
	if os.clock() - stillSince >= Steps.IdleArrowSeconds then
		showArrow(target :: Vector3)
	end
end

local function addReplayIcon()
	local packages = ReplicatedStorage:FindFirstChild("Packages")
	local topbar = packages and packages:FindFirstChild("TopbarPlus")
	if not topbar then
		return
	end
	local ok, Icon = pcall(require, topbar)
	if not ok or not Icon then
		return
	end
	pcall(function()
		local icon = Icon.new()
		icon:setLabel("Tutorial")
		icon:setOrder(3)
		icon:setRight()
		icon:bindEvent("selected", function()
			icon:deselect()
			if not active then
				Tutorial:Fire({ Type = "Replay" })
			end
		end)
	end)
end

function TutorialController:Init() end

function TutorialController:Start()
	-- The tutorial now happens in its own house, so the lobby HUD is never held back for it.
	player:SetAttribute("TutorialActive", false)
	player:SetAttribute("TutorialHudRevealed", true)

	makeGui()
	addReplayIcon()

	Tutorial.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" or data.Type ~= "State" then
			return
		end
		render(data)
	end)

	RunService.Heartbeat:Connect(watchIdle)
end

return TutorialController
