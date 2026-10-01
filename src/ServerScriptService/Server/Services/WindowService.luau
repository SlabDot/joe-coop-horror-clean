--!strict
local Players = game:GetService("Players")
local ProximityPromptService = game:GetService("ProximityPromptService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Janitor = require(ReplicatedStorage.Packages.Janitor)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local JoeConfig = require(ReplicatedStorage.Shared.Config.JoeConfig)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local Maps = require(ReplicatedStorage.Shared.Util.Maps)
local PromptKit = require(ReplicatedStorage.Shared.Util.PromptKit)
local WindowsConfig = require(ReplicatedStorage.Shared.Config.WindowsConfig)

local Notify = Packet("Notify")

local OPEN_ATTRIBUTE = "Open"
local ID_ATTRIBUTE = "WindowId"
local CLIMBABLE_ATTRIBUTE = "Climbable"
local OBJECT_TEXT = "Window"
local JAMMED_TEXT = "This window is jammed shut."

type Window = {
	model: Model,
	id: string,
	frame: BasePart,
	glass: BasePart?,
	inside: BasePart?,
	outside: BasePart?,
	open: boolean,
	sealed: boolean,
	busyUntil: number,
	toggle: ProximityPrompt?,
	climb: ProximityPrompt?,
	tween: Tween?,
}

local WindowService = {}

local log = Log.new("WindowService")
local janitor = Janitor.new()
local windows: { [Model]: Window } = {}
local byPrompt: { [ProximityPrompt]: Window } = {}
local glassHome: { [BasePart]: CFrame } = {}
local lastClimb: { [Player]: number } = {}

local function findPart(parent: Instance, name: string): BasePart?
	local part = parent:FindFirstChild(name)
	return if part and part:IsA("BasePart") then part else nil
end

local function rootOf(player: Player): BasePart?
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	return if root and root:IsA("BasePart") then root else nil
end

local function verticalExtent(part: BasePart): number
	local cframe, size = part.CFrame, part.Size
	return math.abs(cframe.RightVector.Y) * size.X
		+ math.abs(cframe.UpVector.Y) * size.Y
		+ math.abs(cframe.LookVector.Y) * size.Z
end

local function glassCFrame(glass: BasePart, open: boolean): CFrame
	local home = glassHome[glass]
	if not open then
		return home
	end
	return home + Vector3.new(0, verticalExtent(glass) * WindowsConfig.SlideFraction, 0)
end

local function isSealed(window: Window): boolean
	local StageService = Loader.StageService
	local points = { window.frame.Position }
	if window.inside then
		table.insert(points, window.inside.Position)
	end
	if window.outside then
		table.insert(points, window.outside.Position)
	end
	for _, point in points do
		if not StageService:IsOpenAt(point) then
			return true
		end
	end
	return false
end

local function canAct(player: Player, window: Window): boolean
	local RoundService = Loader.RoundService
	if not RoundService:IsInRound(player) or RoundService:GetStatus(player) ~= "Alive" then
		return false
	end
	if Loader.HidingService:IsHidden(player) then
		return false
	end
	local root = rootOf(player)
	return root ~= nil
		and (root.Position - window.frame.Position).Magnitude
			<= WindowsConfig.PromptDistance + WindowsConfig.ReachSlack + window.frame.Size.Y / 2
end

local function refreshPrompts(window: Window)
	local toggle = window.toggle
	if toggle then
		toggle.ActionText = if window.open then "Close" else "Open"
		toggle.HoldDuration = if window.open then WindowsConfig.CloseHoldSeconds else WindowsConfig.OpenHoldSeconds
		PromptKit.SetLocked(toggle, window.sealed)
	end
	if window.climb then
		window.climb.Enabled = window.open and not window.sealed
	end
end

function WindowService:IsOpen(model: Model): boolean
	local window = windows[model]
	return window ~= nil and window.open
end

-- Opens or shuts a window without a player, for Joe or scripted events. False when it can't move.
function WindowService:SetOpen(model: Model, open: boolean): boolean
	local window = windows[model]
	if not window or not window.glass or (open and window.sealed) then
		return false
	end
	self:_apply(window, open, false)
	return true
end

function WindowService:_apply(window: Window, open: boolean, instant: boolean)
	window.open = open
	window.model:SetAttribute(OPEN_ATTRIBUTE, open)
	local glass = window.glass
	if glass then
		if window.tween then
			window.tween:Cancel()
			window.tween = nil
		end
		local target = glassCFrame(glass, open)
		if instant then
			glass.CFrame = target
		else
			local tween = TweenService:Create(
				glass,
				TweenInfo.new(WindowsConfig.SlideSeconds, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
				{ CFrame = target }
			)
			window.tween = tween
			tween:Play()
		end
	end
	refreshPrompts(window)
end

function WindowService:_toggle(player: Player, window: Window)
	if not window.glass or not canAct(player, window) then
		return
	end
	if window.sealed then
		Notify:FireClient(player, { text = JAMMED_TEXT, kind = "error" })
		return
	end
	local now = os.clock()
	if now < window.busyUntil then
		return
	end
	window.busyUntil = now + WindowsConfig.ToggleCooldown

	local opening = not window.open
	self:_apply(window, opening, false)
	if opening then
		local profile = JoeConfig.Hearing[WindowsConfig.NoiseKind]
		local loudness = (if profile then profile.loudness else 0.15) * WindowsConfig.NoiseScale
		GameEvents.NoiseEmitted:Fire(player, WindowsConfig.NoiseKind :: any, window.frame.Position, loudness)
	end
	log:Debug("%s %s '%s'", player.Name, if opening then "opened" else "closed", window.id)
end

function WindowService:_climb(player: Player, window: Window)
	local inside, outside = window.inside, window.outside
	if not inside or not outside or not window.open or window.sealed or not canAct(player, window) then
		return
	end
	local root = rootOf(player) :: BasePart
	local now = os.clock()
	if now - (lastClimb[player] or -math.huge) < WindowsConfig.ClimbCooldown then
		return
	end
	local toOutside = (root.Position - inside.Position).Magnitude <= (root.Position - outside.Position).Magnitude
	local to = if toOutside then outside else inside
	local character = player.Character
	if not character or not character.Parent then
		return
	end
	lastClimb[player] = now
	character:PivotTo(to.CFrame + Vector3.new(0, WindowsConfig.ArrivalLift, 0))
	GameEvents.ShortcutUsed:Fire(player, `Window:{window.id}`)
end

function WindowService:_addPrompts(window: Window)
	local anchor = Instance.new("Attachment")
	anchor.Name = "WindowPrompts"
	anchor.Position = Vector3.new(0, -window.frame.Size.Y / 2 + WindowsConfig.PromptHeight, 0)
	anchor.Parent = window.frame
	janitor:Add(anchor, "Destroy")

	if window.glass then
		local toggle = PromptKit.new({
			name = "WindowTogglePrompt",
			action = "Open",
			object = OBJECT_TEXT,
			hold = WindowsConfig.OpenHoldSeconds,
			distance = WindowsConfig.PromptDistance,
			slot = 1,
			parent = anchor,
		})
		window.toggle = toggle
		byPrompt[toggle] = window
	end
	if window.inside and window.outside and window.model:GetAttribute(CLIMBABLE_ATTRIBUTE) ~= false then
		local climb = PromptKit.new({
			name = "WindowClimbPrompt",
			action = "Climb through",
			object = OBJECT_TEXT,
			hold = WindowsConfig.ClimbHoldSeconds,
			distance = WindowsConfig.PromptDistance,
			slot = 2,
			parent = anchor,
		})
		window.climb = climb
		byPrompt[climb] = window
	end
end

function WindowService:_setup()
	self:_teardown()
	for _, instance in Maps.Tagged(WindowsConfig.Tag) do
		if not instance:IsA("Model") then
			continue
		end
		local frame = findPart(instance, "Frame")
		if not frame then
			log:Warn("'%s' has no Frame part; skipped", instance:GetFullName())
			continue
		end
		local glass = findPart(instance, "Glass")
		if glass and not glassHome[glass] then
			glassHome[glass] = glass.CFrame
		end
		local window: Window = {
			model = instance,
			id = tostring(instance:GetAttribute(ID_ATTRIBUTE) or instance.Name),
			frame = frame,
			glass = glass,
			inside = findPart(instance, "InsideStand"),
			outside = findPart(instance, "OutsideStand"),
			open = false,
			sealed = false,
			busyUntil = 0,
		}
		window.sealed = isSealed(window)
		windows[instance] = window
		self:_addPrompts(window)
		self:_apply(window, glass == nil, true)
	end
end

function WindowService:_teardown()
	for _, window in windows do
		window.toggle = nil
		window.climb = nil
		if window.glass then
			self:_apply(window, false, true)
		end
	end
	janitor:Cleanup()
	table.clear(windows)
	table.clear(byPrompt)
	table.clear(glassHome)
end

function WindowService:Init() end

function WindowService:Start()
	ProximityPromptService.PromptTriggered:Connect(function(prompt: ProximityPrompt, player: Player)
		local window = byPrompt[prompt]
		if not window then
			return
		end
		if prompt == window.toggle then
			self:_toggle(player, window)
		elseif prompt == window.climb then
			self:_climb(player, window)
		end
	end)
	GameEvents.RoundStarted:Connect(function()
		self:_setup()
	end)
	GameEvents.RoundEnded:Connect(function()
		self:_teardown()
	end)
	Players.PlayerRemoving:Connect(function(player)
		lastClimb[player] = nil
	end)
end

return WindowService
