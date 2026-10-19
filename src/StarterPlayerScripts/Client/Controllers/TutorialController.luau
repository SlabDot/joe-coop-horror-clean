--!strict
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Steps = require(ReplicatedStorage.Shared.Config.TutorialSteps)
local HudKit = require(ReplicatedStorage.Shared.Util.HudKit)
local InputMode = require(ReplicatedStorage.Shared.Util.InputMode)

local Tutorial = Packet("Tutorial")
local CrouchIntent = Packet("CrouchIntent")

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
local lastState: { [string]: any }? = nil
local tippedStep: number? = nil
local railShown = false

local function withInputs(text: string): string
	local mode = InputMode.Current()
	return (string.gsub(text, "{(%w+)}", function(name: string)
		local variants = Steps.Inputs[name]
		return if variants then variants[mode] else nil
	end))
end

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
	local lobby = HudKit.Lobby()
	for _, strip in { main and main:FindFirstChild("Left"), lobby and lobby:FindFirstChild("Buttons") } do
		HudKit.Button(strip and strip:FindFirstChild(BANNER_NAME), function()
			if not active then
				Tutorial:Fire({ Type = "Replay" })
			end
		end)
	end
end

-- HUDController shows the match rail (Crafting, Inventory) only in a round, and gamepad and touch
-- players have no other way to open crafting.
local function showMatchRail(shown: boolean)
	local main = HudKit.Main()
	local rail = main and main:FindFirstChild("Left")
	if not rail or not rail:IsA("GuiObject") or shown == railShown then
		return
	end
	railShown = shown
	rail.Visible = shown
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
		newBeam.Width1 = 0.1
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

local function showTip(step: number)
	local tip = Steps.Steps[step] and Steps.Steps[step].tip
	if not tip or tippedStep == step then
		return
	end
	tippedStep = step
	local Notifications = Loader.NotificationController
	if Notifications then
		Notifications:Show(withInputs(tip), "info")
	end
end

local function render(data: { [string]: any })
	local wasActive = active
	active = data.active == true
	player:SetAttribute("TutorialActive", active)
	showMatchRail(active)
	local frame = banner
	if frame then
		frame.Visible = active
	end
	target = if typeof(data.target) == "Vector3" then data.target else nil
	stillSince = os.clock()
	hideArrow()
	if not active then
		tippedStep = nil
		local Sprint = Loader.SprintController
		if wasActive and Sprint and Sprint:IsCrouched() then
			CrouchIntent:Fire({ crouching = false })
		end
		return
	end
	local step = if type(data.step) == "number" then data.step else 1
	local total = if type(data.total) == "number" then data.total else #Steps.Steps
	local text = if type(data.text) == "string" then data.text else ""
	HudKit.SetLabel(frame, "Step", `Tutorial {step}/{total}`)
	HudKit.SetLabel(frame, "Text", withInputs(text))
	local bar = frame and frame:FindFirstChild("Bar")
	HudKit.SetFill(bar and bar:FindFirstChild("Fill"), step / math.max(total, 1))
	showTip(step)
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
		lastState = data
		render(data)
	end)

	InputMode.Changed(function()
		local state = lastState
		if active and state then
			render(state)
		end
	end)

	RunService.Heartbeat:Connect(watchIdle)
end

return TutorialController
