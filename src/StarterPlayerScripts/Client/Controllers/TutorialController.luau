--!strict
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Steps = require(ReplicatedStorage.Shared.Config.TutorialSteps)
local HudKit = require(ReplicatedStorage.Shared.Util.HudKit)

local Tutorial = Packet("Tutorial")

local BANNER_NAME = "Tutorial"
local ARROW_COLOR = Color3.fromRGB(255, 208, 64)
local MOVE_EPSILON = 1

local TutorialController = {}

local player = Players.LocalPlayer
local banner: Frame? = nil
local active = false
local target: Vector3? = nil
local lastPosition: Vector3? = nil
local stillSince = os.clock()
local arrowAnchor: Part? = nil
local beam: Beam? = nil
local fromAttachment: Attachment? = nil

local function bindGui()
	banner = HudKit.Panel(BANNER_NAME)
	if not banner then
		warn("[TutorialController] Main.Tutorial not found")
		return
	end
	banner.Visible = false
	HudKit.Button(banner:FindFirstChild("Skip"), function()
		Tutorial:Fire({ Type = "Skip" })
	end)
	local main = HudKit.Main()
	local left = main and main:FindFirstChild("Left")
	HudKit.Button(left and left:FindFirstChild(BANNER_NAME), function()
		if not active then
			Tutorial:Fire({ Type = "Replay" })
		end
	end)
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
	HudKit.SetLabel(frame, "Step", `Tutorial {step}/{total}`)
	HudKit.SetLabel(frame, "Text", if type(data.text) == "string" then data.text else "")
	local bar = frame and frame:FindFirstChild("Bar")
	HudKit.SetFill(bar and bar:FindFirstChild("Fill"), step / math.max(total, 1))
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

function TutorialController:Init() end

function TutorialController:Start()
	-- The tutorial now happens in its own house, so the lobby HUD is never held back for it.
	player:SetAttribute("TutorialActive", false)
	player:SetAttribute("TutorialHudRevealed", true)

	bindGui()

	Tutorial.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" or data.Type ~= "State" then
			return
		end
		render(data)
	end)

	RunService.Heartbeat:Connect(watchIdle)
end

return TutorialController
