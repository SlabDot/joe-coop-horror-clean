--!strict
--[[
	QuestTracker (client) — "show me what this quest wants".

	QuestController calls :Track(quest) when a card that isn't claimable is tapped. The
	quest payload names its guidance in `quest.track`:

	    "shop"       -> walk to the shop stall and open it (same path as HUD ButtonShop)
	    "inventory"  -> pulse the HUD inventory button
	    "unlock"     -> outline + beam to the next locked plot section's sign

	Tracking is a toggle and clears itself: tap again, track something else, get within
	ARRIVE_DIST of the target, or wait TRACK_TIMEOUT.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local WorldLabel = require(ReplicatedStorage.Shared.Util.WorldLabel)
local Maps = require(ReplicatedStorage.Shared.Util.Maps)

local GoToShopPacket = Packet("GoToShop", Packet.Any)

local SHOP_ROLE = "RideShop"
local TRACK_TIMEOUT = 45
local ARRIVE_DIST = 18
local BEAM_COLOR = Color3.fromRGB(120, 235, 120)
local OUTLINE_COLOR = Color3.fromRGB(140, 255, 140)
local LOCKED_SECTION_PREFIX = "UnavailablePlot"

local MARKER_GRADIENT = ColorSequence.new({
	ColorSequenceKeypoint.new(0.00, Color3.fromRGB(60, 190, 84)),
	ColorSequenceKeypoint.new(0.38, Color3.fromRGB(150, 250, 150)),
	ColorSequenceKeypoint.new(0.52, Color3.fromRGB(238, 255, 236)),
	ColorSequenceKeypoint.new(0.70, Color3.fromRGB(132, 244, 138)),
	ColorSequenceKeypoint.new(1.00, Color3.fromRGB(44, 172, 70)),
})

local player = Players.LocalPlayer

local QuestTracker = {}

local active: { Instance } = {}
local activeConn: RBXScriptConnection? = nil
local activeQuestId: string? = nil
local activeTween: Tween? = nil
local activeButton: GuiObject? = nil
local activeButtonSize: UDim2? = nil

local function clear()
	if activeConn then
		activeConn:Disconnect()
		activeConn = nil
	end
	if activeTween then
		pcall(function() (activeTween :: Tween):Cancel() end)
		activeTween = nil
	end
	-- Restore the exact size we found, so repeated tracking can't ratchet a button's size.
	if activeButton and activeButton.Parent and activeButtonSize then
		activeButton.Size = activeButtonSize
	end
	activeButton, activeButtonSize = nil, nil
	for _, inst in ipairs(active) do
		if inst and inst.Parent then inst:Destroy() end
	end
	table.clear(active)
	activeQuestId = nil
end

function QuestTracker:Clear()
	clear()
end

function QuestTracker:TrackedId(): string?
	return activeQuestId
end

local function rootPart(): BasePart?
	local char = player.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	return (hrp and hrp:IsA("BasePart")) and hrp or nil
end

local function anchorOf(inst: Instance?): BasePart?
	if not inst then return nil end
	if inst:IsA("BasePart") then return inst end
	if inst:IsA("Model") then
		return inst.PrimaryPart or inst:FindFirstChildWhichIsA("BasePart", true)
	end
	return inst:FindFirstChildWhichIsA("BasePart", true)
end

-- PlotUpgradeService destroys a section when it is bought, so the lowest-numbered one
-- still present is the one the sign sells. The unsuffixed name sorts as 0, matching
-- PlotUpgradeService's own ordering.
local function nextLockedSection(): Instance?
	local plot = Maps.FindOwnedPlot(player.UserId)
	local holder = plot and plot:FindFirstChild("PlotUnlockable", true)
	if not holder then return nil end

	local best, bestOrder = nil, math.huge
	for _, child in ipairs(holder:GetChildren()) do
		if child.Name:sub(1, #LOCKED_SECTION_PREFIX) == LOCKED_SECTION_PREFIX then
			local order = tonumber(child.Name:match("(%d+)$")) or 0
			if order < bestOrder then best, bestOrder = child, order end
		end
	end
	if not best then return nil end
	return best:FindFirstChild("Sign", true) or best
end

local function hudButton(name: string): GuiObject?
	local gui = player:FindFirstChild("PlayerGui")
	local hud = gui and gui:FindFirstChild("HUD")
	local btn = hud and hud:FindFirstChild(name, true)
	return (btn and btn:IsA("GuiObject")) and btn or nil
end

local function outline(target: Instance)
	local hl = Instance.new("Highlight")
	hl.Name = "QuestTrackHighlight"
	hl.FillColor = OUTLINE_COLOR
	hl.FillTransparency = 0.75
	hl.OutlineColor = OUTLINE_COLOR
	hl.OutlineTransparency = 0
	hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
	hl.Adornee = target
	hl.Parent = target
	table.insert(active, hl)
end

local function beamTo(targetPart: BasePart, label: string)
	local hrp = rootPart()
	if not hrp then return end

	local holder = Instance.new("Folder")
	holder.Name = "QuestTrackBeam"
	holder.Parent = Workspace
	table.insert(active, holder)

	local a0 = Instance.new("Attachment")
	a0.Parent = hrp
	table.insert(active, a0)
	local a1 = Instance.new("Attachment")
	a1.Parent = targetPart
	table.insert(active, a1)

	local beam = Instance.new("Beam")
	beam.Attachment0 = a0
	beam.Attachment1 = a1
	beam.FaceCamera = true
	beam.LightInfluence = 0
	beam.LightEmission = 1
	beam.Color = ColorSequence.new(BEAM_COLOR)
	-- Transparent at the player's end so the beam doesn't sit in their face.
	beam.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1),
		NumberSequenceKeypoint.new(0.35, 0.1),
		NumberSequenceKeypoint.new(1, 0.1),
	})
	beam.Width0 = 1.6
	beam.Width1 = 1.6
	beam.Segments = 14
	beam.TextureLength = 4
	beam.TextureSpeed = 2
	beam.Texture = "rbxasset://textures/ui/GuiImagePlaceholder.png"
	beam.Parent = holder
	table.insert(active, beam)

	local marker = Instance.new("Part")
	marker.Size = Vector3.one
	marker.Transparency = 1
	marker.Anchored = true
	marker.CanCollide = false
	marker.CanQuery = false
	marker.CanTouch = false
	marker.CFrame = targetPart.CFrame + Vector3.new(0, targetPart.Size.Y * 0.5 + 5, 0)
	marker.Parent = holder
	table.insert(active, marker)

	local bb = WorldLabel.Billboard({
		name = "QuestMarker",
		adornee = marker,
		size = UDim2.fromOffset(320, 96),
		offset = Vector3.zero,
		maxDistance = 400,
		plate = false,
		lines = {
			{ text = label, gradient = MARKER_GRADIENT },
		},
	})
	bb.gui.Parent = marker

	local face = bb.lines[1]
	local grad = face and face:FindFirstChildOfClass("UIGradient")
	if grad then
		task.spawn(function()
			local t0 = os.clock()
			while grad.Parent do
				grad.Offset = Vector2.new(-1 + (((os.clock() - t0) % 1.6) / 1.6) * 2, 0)
				RunService.RenderStepped:Wait()
			end
		end)
	end

	local tw = TweenService:Create(
		marker,
		TweenInfo.new(0.85, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true),
		{ CFrame = marker.CFrame + Vector3.new(0, 1.2, 0) }
	)
	tw:Play()
	activeTween = tw
end

local function pulseButton(btn: GuiObject)
	local base = btn.Size
	activeButton = btn
	activeButtonSize = base
	local big = UDim2.new(base.X.Scale * 1.12, base.X.Offset, base.Y.Scale * 1.12, base.Y.Offset)
	local tw = TweenService:Create(
		btn,
		TweenInfo.new(0.5, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true),
		{ Size = big }
	)
	tw:Play()
	activeTween = tw
end

local function notify(text: string)
	local Notifications = Loader.NotificationController
	if Notifications and typeof(Notifications.Show) == "function" then
		pcall(function() Notifications:Show(text, "info") end)
	end
end

local function watchUntilArrived(targetPart: BasePart)
	local started = os.clock()
	activeConn = RunService.Heartbeat:Connect(function()
		local hrp = rootPart()
		if os.clock() - started > TRACK_TIMEOUT or not hrp or not targetPart.Parent then
			clear()
			return
		end
		if (hrp.Position - targetPart.Position).Magnitude <= ARRIVE_DIST then clear() end
	end)
end

local function trackShop(): boolean
	pcall(function() GoToShopPacket:Fire({ shopName = SHOP_ROLE }) end)
	return false
end

local function trackInventory(questId: string): boolean
	local btn = hudButton("ButtonInventory") or hudButton("Inventory")
	if not btn then
		notify("Open your inventory to place it!")
		return false
	end
	pulseButton(btn)
	activeQuestId = questId
	task.delay(TRACK_TIMEOUT, function()
		if activeQuestId == questId then clear() end
	end)
	return true
end

local function trackUnlock(questId: string): boolean
	local target = nextLockedSection()
	local part = anchorOf(target)
	if not (target and part) then
		notify("Your lot is fully expanded!")
		return false
	end
	outline(target)
	beamTo(part, "EXPAND HERE")
	watchUntilArrived(part)
	activeQuestId = questId
	return true
end

-- Returns true if the card should show itself as tracked.
function QuestTracker:Track(quest: any): boolean
	if type(quest) ~= "table" then return false end

	if activeQuestId == quest.id then
		clear()
		return false
	end
	clear()

	local mode = quest.track
	if mode == "shop" then
		return trackShop()
	elseif mode == "inventory" then
		return trackInventory(quest.id)
	elseif mode == "unlock" then
		return trackUnlock(quest.id)
	end
	return false
end

function QuestTracker:Init() end

function QuestTracker:Start()
	-- A respawn destroys the attachment the beam hangs off.
	player.CharacterAdded:Connect(clear)
end

return QuestTracker
