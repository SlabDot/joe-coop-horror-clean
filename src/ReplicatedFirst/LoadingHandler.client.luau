--!strict
-- Holds the loading screen until the join is usable: game.Loaded, ServerFrameworkReady, DataLoaded, then
-- the character. A slow save fails closed with a status line; only the failsafe reveals early.

local ContentProvider = game:GetService("ContentProvider")
local GuiService = game:GetService("GuiService")
local Players = game:GetService("Players")
local ReplicatedFirst = game:GetService("ReplicatedFirst")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local LoadingConfig = require(script.Parent:WaitForChild("LoadingConfig"))

-- A sub-second flash reads as a glitch, so the happy path always waits this out.
local MIN_SHOW_SECONDS = 3.0
local FAILSAFE_SECONDS = 45
local STALL_SECONDS = 20
local FADE_IN_TIME = 0.6
local FADE_OUT_TIME = 0.8
local TIP_FADE_TIME = 0.35
local DISPLAY_ORDER = 1000
local SCANLINE_SECONDS = 7
local FLICKER_CHANCE = 0.012

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")
local style = LoadingConfig.Style

pcall(function()
	ReplicatedFirst:RemoveDefaultLoadingScreen()
end)

local reducedMotion = false
pcall(function()
	reducedMotion = (GuiService :: any).ReducedMotionEnabled == true
end)

local function label(name: string, parent: Instance, maxSize: number): TextLabel
	local text = Instance.new("TextLabel")
	text.Name = name
	text.BackgroundTransparency = 1
	text.Font = style.Font
	text.TextColor3 = style.Cream
	text.TextScaled = true
	text.TextWrapped = true
	text.Text = ""
	local limit = Instance.new("UITextSizeConstraint")
	limit.MaxTextSize = maxSize
	limit.MinTextSize = 8
	limit.Parent = text
	text.Parent = parent
	return text
end

local function edge(parent: Instance, rotation: number, size: UDim2, position: UDim2, anchor: Vector2)
	local frame = Instance.new("Frame")
	frame.Name = "Vignette"
	frame.BorderSizePixel = 0
	frame.BackgroundColor3 = Color3.new(0, 0, 0)
	frame.Size = size
	frame.Position = position
	frame.AnchorPoint = anchor
	frame.ZIndex = 2
	local gradient = Instance.new("UIGradient")
	gradient.Rotation = rotation
	gradient.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0),
		NumberSequenceKeypoint.new(1, 1),
	})
	gradient.Parent = frame
	frame.Parent = parent
end

local gui = Instance.new("ScreenGui")
gui.Name = "LoadingScreen"
gui.IgnoreGuiInset = true
gui.ResetOnSpawn = false
gui.DisplayOrder = DISPLAY_ORDER
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
gui:SetAttribute("CurtainExempt", true)

local backdrop = Instance.new("Frame")
backdrop.Name = "Backdrop"
backdrop.BorderSizePixel = 0
backdrop.BackgroundColor3 = style.Background
backdrop.Size = UDim2.fromScale(1, 1)
backdrop.Parent = gui

edge(backdrop, 90, UDim2.fromScale(1, 0.3), UDim2.fromScale(0, 0), Vector2.zero)
edge(backdrop, -90, UDim2.fromScale(1, 0.3), UDim2.fromScale(0, 1), Vector2.new(0, 1))
edge(backdrop, 0, UDim2.fromScale(0.25, 1), UDim2.fromScale(0, 0), Vector2.zero)
edge(backdrop, 180, UDim2.fromScale(0.25, 1), UDim2.fromScale(1, 0), Vector2.new(1, 0))

local scanline = Instance.new("Frame")
scanline.Name = "Scanline"
scanline.BorderSizePixel = 0
scanline.BackgroundColor3 = style.Cream
scanline.BackgroundTransparency = 0.96
scanline.Size = UDim2.new(1, 0, 0.12, 0)
scanline.ZIndex = 1
scanline.Parent = backdrop

local safe = Instance.new("Frame")
safe.Name = "Safe"
safe.BackgroundTransparency = 1
safe.Size = UDim2.fromScale(1 - style.SafeMargin * 2, 1 - style.SafeMargin * 2)
safe.Position = UDim2.fromScale(style.SafeMargin, style.SafeMargin)
safe.ZIndex = 3
safe.Parent = backdrop

local title = label("Title", safe, 160)
title.Text = LoadingConfig.Title
title.TextColor3 = style.Red
title.TextStrokeColor3 = Color3.new(0, 0, 0)
title.TextStrokeTransparency = 0.4
title.AnchorPoint = Vector2.new(0.5, 0.5)
title.Position = UDim2.fromScale(0.5, 0.4)
title.Size = UDim2.fromScale(0.8, 0.22)
title.ZIndex = 3

local status = label("Status", safe, 26)
status.AnchorPoint = Vector2.new(0.5, 0)
status.Position = UDim2.fromScale(0.5, 0.56)
status.Size = UDim2.fromScale(0.8, 0.05)
status.TextTransparency = 0.25
status.ZIndex = 3

local track = Instance.new("Frame")
track.Name = "Progress"
track.BorderSizePixel = 0
track.BackgroundColor3 = style.Cream
track.BackgroundTransparency = 0.85
track.AnchorPoint = Vector2.new(0.5, 0)
track.Position = UDim2.fromScale(0.5, 0.63)
track.Size = UDim2.new(0.36, 0, 0, 2)
track.ZIndex = 3
track.Parent = safe

local fill = Instance.new("Frame")
fill.Name = "Fill"
fill.BorderSizePixel = 0
fill.BackgroundColor3 = style.Red
fill.Size = UDim2.fromScale(0, 1)
fill.ZIndex = 4
fill.Parent = track

local tip = label("Tip", safe, 22)
tip.AnchorPoint = Vector2.new(0.5, 1)
tip.Position = UDim2.fromScale(0.5, 1)
tip.Size = UDim2.fromScale(0.85, 0.08)
tip.TextTransparency = 0.35
tip.ZIndex = 3

for _, d in gui:GetDescendants() do
	if d:IsA("TextLabel") then
		d:SetAttribute("RestText", d.TextTransparency)
		d.TextTransparency = 1
	end
end
gui.Parent = playerGui
local shownAt = os.clock()

local function tween(instance: Instance, seconds: number, goal: { [string]: any })
	pcall(function()
		TweenService:Create(instance, TweenInfo.new(seconds, Enum.EasingStyle.Sine), goal):Play()
	end)
end

for _, d in gui:GetDescendants() do
	if d:IsA("TextLabel") then
		tween(d, FADE_IN_TIME, { TextTransparency = d:GetAttribute("RestText") })
	end
end

-- StarterGui clones its ScreenGuis into PlayerGui mid-load, which would flash the HUD through.
local hiddenGuis: { ScreenGui } = {}

local function hideIfOther(inst: Instance)
	if inst == gui or not inst:IsA("ScreenGui") then
		return
	end
	local screen = inst :: ScreenGui
	if screen.Enabled then
		screen.Enabled = false
		table.insert(hiddenGuis, screen)
	end
end

for _, child in playerGui:GetChildren() do
	hideIfOther(child)
end
local guiAddedConn = playerGui.ChildAdded:Connect(hideIfOther)

local function revealHiddenGuis()
	guiAddedConn:Disconnect()
	for _, screen in hiddenGuis do
		if screen.Parent then
			screen.Enabled = true
		end
	end
end

-- Overrides the tips so a stalled stage explains itself instead of showing trivia.
local stuckMessage: string? = nil
local stageText = LoadingConfig.Stages.Replicating
local revealed = false

task.spawn(function()
	local tips = LoadingConfig.Tips
	local index = math.random(math.max(1, #tips))
	while not revealed do
		local text = stuckMessage or tips[index] or ""
		if tip.Text ~= text then
			if tip.Text ~= "" then
				tween(tip, TIP_FADE_TIME, { TextTransparency = 1 })
				task.wait(TIP_FADE_TIME)
			end
			if revealed then
				return
			end
			tip.Text = text
			tween(tip, TIP_FADE_TIME, { TextTransparency = tip:GetAttribute("RestText") })
		end
		task.wait(LoadingConfig.TipSeconds)
		index = index % math.max(1, #tips) + 1
	end
end)

-- Each stage owns a [base, cap] band and the fill creeps asymptotically toward the cap, so it always
-- moves without ever claiming a milestone it hasn't reached.
local stageBase = 0
local stageCap = 0.25
local stageAt = os.clock()
local shownProgress = 0
local animating = true

local function setStage(base: number, cap: number, text: string)
	stageBase = math.max(stageBase, base)
	stageCap = cap
	stageAt = os.clock()
	stageText = text
end

local animation = RunService.RenderStepped:Connect(function()
	if not animating then
		return
	end
	local creep = 1 - math.exp(-(os.clock() - stageAt) / 3)
	local target = stageBase + (stageCap - stageBase) * 0.9 * creep
	if target > shownProgress then
		shownProgress = target
	end
	fill.Size = UDim2.fromScale(shownProgress, 1)
	status.Text = stageText

	if reducedMotion or os.clock() - shownAt < FADE_IN_TIME then
		return
	end
	local phase = (os.clock() % SCANLINE_SECONDS) / SCANLINE_SECONDS
	scanline.Position = UDim2.fromScale(0, phase * 1.12 - 0.12)
	if math.random() < FLICKER_CHANCE then
		title.TextTransparency = 0.35 + math.random() * 0.3
	elseif title.TextTransparency > 0 then
		title.TextTransparency = math.max(0, title.TextTransparency - 0.08)
	end
end)

local function waitAttr(attr: string, pred: (any) -> boolean)
	while true do
		local v = player:GetAttribute(attr)
		if pred(v) then
			return v
		end
		player:GetAttributeChangedSignal(attr):Wait()
	end
end

local sideThreads: { thread } = {}
local function stallNotice(message: string, stillStuck: () -> boolean)
	table.insert(
		sideThreads,
		task.delay(STALL_SECONDS, function()
			if stillStuck() then
				stuckMessage = message
			end
		end)
	)
end

local function reveal()
	if revealed then
		return
	end
	revealed = true
	for _, t in sideThreads do
		pcall(task.cancel, t)
	end

	animating = false
	stageText = LoadingConfig.Stages.Done
	status.Text = stageText
	tween(fill, 0.3, { Size = UDim2.fromScale(1, 1) })
	revealHiddenGuis()

	for _, d in gui:GetDescendants() do
		if d:IsA("TextLabel") then
			tween(d, FADE_OUT_TIME, { TextTransparency = 1, TextStrokeTransparency = 1 })
		elseif d:IsA("Frame") then
			tween(d, FADE_OUT_TIME, { BackgroundTransparency = 1 })
		end
	end
	tween(backdrop, FADE_OUT_TIME, { BackgroundTransparency = 1 })
	task.wait(FADE_OUT_TIME + 0.1)
	animation:Disconnect()
	gui:Destroy()

	-- LoadingRevealSeconds feeds JoinTelemetryController's join funnel; LoadingScreenDone gates the
	-- first-visit tutorial and StreamingPause.
	player:SetAttribute("LoadingRevealSeconds", time())
	player:SetAttribute("LoadingScreenDone", true)
end

task.delay(FAILSAFE_SECONDS, function()
	if not revealed then
		warn(("[LoadingHandler] %ds failsafe hit; revealing without full readiness.\n%s"):format(
			FAILSAFE_SECONDS,
			debug.traceback()
		))
		reveal()
	end
end)

task.spawn(function()
	setStage(0, 0.2, LoadingConfig.Stages.Replicating)
	if not game:IsLoaded() then
		game.Loaded:Wait()
	end

	task.spawn(function()
		pcall(function()
			ContentProvider:PreloadAsync(hiddenGuis :: { any })
		end)
	end)

	setStage(0.2, 0.45, LoadingConfig.Stages.Server)
	stallNotice(LoadingConfig.Stalls.Server, function()
		return not ReplicatedStorage:GetAttribute("ServerFrameworkReady")
	end)
	while not ReplicatedStorage:GetAttribute("ServerFrameworkReady") do
		ReplicatedStorage:GetAttributeChangedSignal("ServerFrameworkReady"):Wait()
	end
	stuckMessage = nil

	-- DataManager always resolves DataLoaded (false right before it kicks), so this wait is safe.
	setStage(0.45, 0.75, LoadingConfig.Stages.Save)
	stallNotice(LoadingConfig.Stalls.Save, function()
		return player:GetAttribute("DataLoaded") == nil
	end)
	waitAttr("DataLoaded", function(v)
		return v ~= nil
	end)
	if player:GetAttribute("DataLoaded") ~= true then
		stuckMessage = LoadingConfig.Stalls.SaveFailed
		return
	end
	stuckMessage = nil

	setStage(0.75, 1, LoadingConfig.Stages.Character)
	stallNotice(LoadingConfig.Stalls.Character, function()
		return player.Character == nil
	end)
	local character = player.Character or player.CharacterAdded:Wait()
	pcall(function()
		character:WaitForChild("HumanoidRootPart", 10)
	end)
	stuckMessage = nil

	local remaining = MIN_SHOW_SECONDS - (os.clock() - shownAt)
	if remaining > 0 then
		task.wait(remaining)
	end
	reveal()
end)
