-- LoadingHandler (ReplicatedFirst)
-- Clone the "Loading" template into PlayerGui immediately, then hold the screen
-- until the game is ACTUALLY ready and reveal the moment it is.
--
-- "Ready" is a composite of real milestones, each awaited event-driven (parked
-- threads, no polling):
--   1. game.Loaded            — instances replicated (fires EARLY under streaming)
--   2. Player "DataLoaded"    — profile + PlayerData mirror live (DataManager)
--   3. Player "PlotIndex"     — plot built + assigned (PlotService)
--   4. Character + HRP        — server spawns only after 2-3, so this lands last
--   5. own plot model streamed in on this client (best-effort, bounded)
-- The progress bar is driven by those milestones — not a timer — so "Loading 92%"
-- means something. Failure paths fail CLOSED: a slow save shows "still loading"
-- instead of revealing a dataless game (the old 15s deadline revealed a broken
-- session; the only fail-open left is a 90s absolute failsafe so nobody can be
-- trapped on the screen forever).
--
-- No backdrop — the blurred world IS the background the whole time.

local Players = game:GetService("Players")
local ReplicatedFirst = game:GetService("ReplicatedFirst")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")
local ContentProvider = game:GetService("ContentProvider")
local Lighting = game:GetService("Lighting")
local Workspace = game:GetService("Workspace")

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

pcall(function() ReplicatedFirst:RemoveDefaultLoadingScreen() end)

local template = ReplicatedFirst:WaitForChild("Loading", 10)
if not template then
	-- No loading UI to show — mark "done" right away so anything gated on the loading
	-- screen (e.g. the first-visit tutorial) doesn't sit out its full fallback timeout.
	player:SetAttribute("LoadingRevealSeconds", time())
	player:SetAttribute("LoadingScreenDone", true)
	return
end

-- Keep the screen up at least this long even when readiness beats it — a
-- sub-second flash reads as a glitch, and the player should get to see the
-- ship shot / a tip. Only the HAPPY path waits this out; failure paths and the
-- failsafe ignore it.
local MIN_SHOW_SECONDS = 3.0

local loadingGui = template:Clone()
loadingGui.Enabled = true
loadingGui.ResetOnSpawn = false
loadingGui.DisplayOrder = 1000
loadingGui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
loadingGui.Parent = playerGui
local shownAt = os.clock()

-- No backdrop at all — the blurred world is the background. Kill any
-- Backdrop the template might already have.
do
	local existingBackdrop = loadingGui:FindFirstChild("Backdrop")
	if existingBackdrop then existingBackdrop:Destroy() end
end

-- Warm the loading screen's OWN images (docs-sanctioned narrow preload: instances,
-- not content-id strings; never gates anything — pure best-effort).
task.spawn(function()
	pcall(function() ContentProvider:PreloadAsync({ loadingGui }) end)
end)

------------------------------------------------------------------------
-- Blur — builds up immediately over whatever the camera's looking at (the
-- dock/world behind the tint), cleared in the same tween as the final
-- fade-out below.
------------------------------------------------------------------------
local blur = Instance.new("BlurEffect")
blur.Name = "LoadingBlur"
blur.Size = 0
blur.Parent = Lighting
pcall(function()
	TweenService:Create(blur, TweenInfo.new(1), { Size = 18 }):Play()
end)

------------------------------------------------------------------------
-- Establishing shot: a high, angled-down view over the dock/plot in front of
-- the player so the ship/plot reads in frame while it's blurred. Falls back to
-- a plain sky-aim until the character exists. Restored to Custom at hand-off.
------------------------------------------------------------------------
local loadingDone = false
task.spawn(function()
	local cam = Workspace.CurrentCamera
	if not cam then return end
	cam.CameraType = Enum.CameraType.Scriptable

	local skyDir = Vector3.new(0, 0.9, -0.45).Unit

	while not loadingDone do
		local cur = Workspace.CurrentCamera
		if cur then
			cur.CameraType = Enum.CameraType.Scriptable
			local char = player.Character
			local hrp = char and char:FindFirstChild("HumanoidRootPart")
			if hrp and hrp:IsA("BasePart") then
				local focus = hrp.Position
				local camPos = focus + Vector3.new(0, 55, 70)
				cur.CFrame = CFrame.lookAt(camPos, focus + Vector3.new(0, 5, 0))
			else
				local pos = cur.CFrame.Position
				cur.CFrame = CFrame.lookAt(pos, pos + skyDir)
			end
		end
		RunService.RenderStepped:Wait()
	end
end)

-- Keep every other PlayerGui ScreenGui (HUD, shops, etc.) hidden until we're done —
-- StarterGui clones its ScreenGuis into PlayerGui as soon as the character/gui is
-- ready, which can land mid-loading-screen and flash the HUD through.
local hiddenGuis: { ScreenGui } = {}

local function hideIfOther(inst: Instance)
	if inst == loadingGui then return end
	if inst:IsA("ScreenGui") and inst.Enabled then
		inst.Enabled = false
		table.insert(hiddenGuis, inst)
	end
end

for _, child in ipairs(playerGui:GetChildren()) do
	hideIfOther(child)
end
local guiAddedConn = playerGui.ChildAdded:Connect(hideIfOther)

local function revealHiddenGuis()
	guiAddedConn:Disconnect()
	for _, gui in ipairs(hiddenGuis) do
		if gui.Parent then gui.Enabled = true end
	end
end

local bar = loadingGui:FindFirstChild("Bar")
local barFill = bar and bar:FindFirstChild("BarItself")
local loadingText = loadingGui:FindFirstChild("Loading")
local tipsLabel = loadingGui:FindFirstChild("Tips")

if barFill and barFill:IsA("GuiObject") then
	local y = barFill.Size.Y
	barFill.Size = UDim2.new(0, 0, y.Scale, y.Offset)
end

------------------------------------------------------------------------
-- The logo sways while we wait, so the screen never looks frozen.
--
-- This is the tell that a loading screen is ALIVE. The bar only moves on real
-- milestones (see the header) and those land in clumps, so it can sit still for
-- seconds at a time on a slow join — with a dead-still logo above it the whole
-- screen reads as hung. A slow rock costs nothing and fixes that read. It's also
-- the house look for the genre ("My ... Park" games all do it).
--
-- Rotation, NOT a UIScale pulse: GFX is under a UIAspectRatioConstraint
-- (FitWithinMaxSize), so anything touching Size fights the constraint every
-- frame. Rotation is orthogonal to layout and pivots on the AnchorPoint, which
-- is already the image's centre.
--
-- Seeded at -SWAY and reversing to +SWAY so the sway is symmetrical about
-- upright; tweening 0 -> +SWAY would rock to one side only.
--
-- The fade-out below tweens ImageTransparency on this same label. Different
-- property, so the two tweens coexist and the logo keeps rocking as it fades —
-- no need to cancel this one, and the GUI is destroyed straight after.
------------------------------------------------------------------------
do
	local gfx = loadingGui:FindFirstChild("GFX")
	if gfx and gfx:IsA("GuiObject") then
		local SWAY = 3.5   -- degrees either side of upright
		local SWEEP = 1.6  -- seconds for one -SWAY -> +SWAY pass (3.2s round trip)

		gfx.Rotation = -SWAY
		pcall(function()
			TweenService:Create(
				gfx,
				TweenInfo.new(SWEEP, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true),
				{ Rotation = SWAY }
			):Play()
		end)
	end
end

------------------------------------------------------------------------
-- Rotating tips. When a stage is genuinely stuck (slow save, join-route),
-- `stuckMessage` overrides the rotation so the player is told what's
-- happening instead of reading trivia over a frozen bar.
------------------------------------------------------------------------
local stuckMessage: string? = nil

local TIPS = {
	"Cook fast and keep your customers happy!",
	"Happy customers leave bigger tips.",
	"Place tables and chairs to seat more customers.",
	"Decorate your lot to make your truck stand out.",
	"Don't forget to collect from your Tip Jar.",
}
do
	local i = 0
	local function nextTip()
		i += 1
		if i > #TIPS then i = 1 end
		if tipsLabel and tipsLabel:IsA("TextLabel") then
			tipsLabel.Text = stuckMessage or TIPS[i]
		end
	end
	nextTip()
	task.spawn(function()
		while loadingGui.Parent do
			task.wait(2.5)
			nextTip()
		end
	end)
end

------------------------------------------------------------------------
-- Progress bar — MILESTONE-driven. Each stage owns a [base, cap] band of the
-- bar; while a stage is in flight the fill creeps asymptotically toward its
-- cap (so the bar always moves, honestly), and completing the stage jumps the
-- base. Monotonic — the bar never goes backwards.
------------------------------------------------------------------------
local stageBase = 0
local stageCap = 0.25
local stageAt = os.clock()
local shownProgress = 0
local progressLoopActive = true

local function setStage(base: number, cap: number)
	stageBase = math.max(stageBase, base)
	stageCap = cap
	stageAt = os.clock()
end

task.spawn(function()
	while progressLoopActive do
		local elapsed = os.clock() - stageAt
		local creep = 1 - math.exp(-elapsed / 3) -- asymptotic: fast at first, never arrives
		local target = stageBase + (stageCap - stageBase) * 0.9 * creep
		if target > shownProgress then shownProgress = target end
		if barFill and barFill:IsA("GuiObject") then
			local y = barFill.Size.Y
			barFill.Size = UDim2.new(shownProgress, 0, y.Scale, y.Offset)
		end
		if loadingText and loadingText:IsA("TextLabel") then
			loadingText.Text = ("Loading %d%%"):format(math.floor(shownProgress * 100))
		end
		RunService.RenderStepped:Wait()
	end
end)

local function finishProgressBar()
	progressLoopActive = false
	if barFill and barFill:IsA("GuiObject") then
		local y = barFill.Size.Y
		pcall(function()
			TweenService:Create(barFill, TweenInfo.new(0.35), {
				Size = UDim2.new(1, 0, y.Scale, y.Offset),
			}):Play()
		end)
	end
	if loadingText and loadingText:IsA("TextLabel") then
		loadingText.Text = "Loading 100%"
	end
end

------------------------------------------------------------------------
-- Event-driven waits. Each helper parks the thread on the attribute's changed
-- signal — zero CPU while waiting, resumes the instant the server sets it.
-- (Attribute and instance replication have NO cross-channel ordering guarantee,
-- so every milestone is checked independently — nothing assumes "attribute
-- arrived ⇒ instances arrived".)
------------------------------------------------------------------------
local function waitAttr(attr: string, pred: (any) -> boolean)
	while true do
		local v = player:GetAttribute(attr)
		if pred(v) then return v end
		player:GetAttributeChangedSignal(attr):Wait()
	end
end

local sideThreads: { thread } = {}
local function sideThread(fn: () -> ())
	table.insert(sideThreads, task.spawn(fn))
end

------------------------------------------------------------------------
-- Hand-off (idempotent — reached by the normal path or the 90s failsafe).
------------------------------------------------------------------------
local revealed = false
local function reveal()
	if revealed then return end
	revealed = true

	for _, t in ipairs(sideThreads) do
		pcall(task.cancel, t)
	end

	finishProgressBar()

	-- Reveal the real UI and start fading everything out together, right now.
	revealHiddenGuis()

	-- Stop the establishing shot and hand the camera back to the player.
	loadingDone = true
	do
		local cam = Workspace.CurrentCamera
		local char = player.Character
		local hum = char and char:FindFirstChildOfClass("Humanoid")
		if cam then
			cam.CameraType = Enum.CameraType.Custom
			if hum then cam.CameraSubject = hum end
		end
	end

	local FADE_OUT_TIME = 0.4
	pcall(function()
		TweenService:Create(blur, TweenInfo.new(FADE_OUT_TIME), { Size = 0 }):Play()
	end)
	for _, d in ipairs(loadingGui:GetDescendants()) do
		if d:IsA("GuiObject") then
			pcall(function() TweenService:Create(d, TweenInfo.new(FADE_OUT_TIME), { BackgroundTransparency = 1 }):Play() end)
		end
		if d:IsA("ImageLabel") or d:IsA("ImageButton") then
			pcall(function() TweenService:Create(d, TweenInfo.new(FADE_OUT_TIME), { ImageTransparency = 1 }):Play() end)
		end
		if d:IsA("TextLabel") or d:IsA("TextButton") then
			pcall(function() TweenService:Create(d, TweenInfo.new(FADE_OUT_TIME), { TextTransparency = 1 }):Play() end)
		end
	end
	task.wait(FADE_OUT_TIME + 0.1)
	blur:Destroy()
	loadingGui:Destroy()

	-- The loading screen has fully handed off. `LoadingRevealSeconds` (client-local,
	-- read by JoinTelemetryController -> server join funnel) records how long the
	-- join FELT; `LoadingScreenDone` gates flows like the first-visit tutorial.
	player:SetAttribute("LoadingRevealSeconds", time())
	player:SetAttribute("LoadingScreenDone", true)
end

-- Absolute failsafe: if some milestone silently never resolves, don't trap the
-- player on the screen forever. 90s is far beyond any legitimate join (the
-- server's own join-route watchdog rescues at 30s).
task.delay(90, function()
	if not revealed then
		warn("[LoadingHandler] 90s failsafe hit — revealing without full readiness. See [JoinTiming] on the server.")
		reveal()
	end
end)

------------------------------------------------------------------------
-- The readiness chain.
------------------------------------------------------------------------
task.spawn(function()
	-- 1 ── instances replicated. Fires early under streaming; cheap baseline.
	setStage(0, 0.25)
	if not game:IsLoaded() then
		game.Loaded:Wait()
	end

	-- 2 ── profile + mirror. DataManager ALWAYS resolves the attribute (true, or
	-- false right before kicking), so this wait is unbounded but safe. Fail
	-- CLOSED: a slow save gets a status line, not a dataless reveal.
	setStage(0.25, 0.5)
	sideThread(function()
		task.wait(20)
		if player:GetAttribute("DataLoaded") == nil then
			stuckMessage = "Still loading your save — hang tight..."
		end
	end)
	waitAttr("DataLoaded", function(v) return v ~= nil end)
	if player:GetAttribute("DataLoaded") ~= true then
		-- Load failed — DataManager is kicking us. Never reveal; the kick dialog
		-- takes over from here.
		stuckMessage = "Couldn't load your save — please rejoin."
		return
	end
	stuckMessage = nil

	-- 3 ── plot assigned + built. If we're being join-routed to another place,
	-- PlotIndex never arrives HERE — say so and keep holding; either the teleport
	-- tears this client down or the server's 30s watchdog hosts us locally and
	-- PlotIndex arrives after all.
	setStage(0.5, 0.75)
	sideThread(function()
		waitAttr("JoinRouted", function(v) return v == true end)
		stuckMessage = "Moving you to your park..."
	end)
	-- Every plot on this dock was taken (PlotService exhausted its retries). PlotIndex is
	-- never coming; the server is teleporting us to a place with room. Say so instead of
	-- showing "almost there" for a wait that will never end here.
	sideThread(function()
		waitAttr("ServerFull", function(v) return v == true end)
		stuckMessage = "This server is full — finding you another..."
	end)
	sideThread(function()
		task.wait(25)
		if player:GetAttribute("PlotIndex") == nil
			and player:GetAttribute("JoinRouted") ~= true
			and player:GetAttribute("ServerFull") ~= true
		then
			stuckMessage = "Preparing your food truck — almost there..."
		end
	end)
	waitAttr("PlotIndex", function(v) return v ~= nil end)
	stuckMessage = nil

	-- 4 ── character on deck (server spawns only after 2-3, so this is the last
	-- server-driven milestone).
	setStage(0.75, 0.9)
	local char = player.Character or player.CharacterAdded:Wait()
	pcall(function() char:WaitForChild("HumanoidRootPart", 10) end)

	-- 5 ── our own plot model actually present on THIS client (PlotIndex only
	-- says the server built it; streaming replicates it separately, and there is
	-- no ordering guarantee between the attribute and the model). Best-effort,
	-- bounded — PersistentPerPlayer pinning makes this fast in practice.
	setStage(0.9, 1)
	do
		local ok, ClientReady = pcall(function()
			return require(ReplicatedStorage:WaitForChild("Shared", 5)
				:WaitForChild("Util", 5)
				:WaitForChild("ClientReady", 5))
		end)
		if ok and ClientReady then
			pcall(function() ClientReady.WaitForPlotModel(8) end)
		end
	end

	-- Minimum display time — everything's ready, but don't blink the screen away.
	local remaining = MIN_SHOW_SECONDS - (os.clock() - shownAt)
	if remaining > 0 then
		task.wait(remaining)
	end

	reveal()
end)
