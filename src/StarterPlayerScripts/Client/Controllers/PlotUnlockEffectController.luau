--!strict
--[[
	PlotUnlockEffectController (client) — ModuleLoader framework (NOT Knit).
	-------------------------------------------------------------------------
	The celebration when a plot section unlocks. The server fires
	PlotAreaUnlockVfx { AreaName, NewLevel, MaxLevel, CFrame } immediately before
	it destroys the locked section, so this runs while the ground is opening up.

	It takes the SCREEN:
	UiCurtain.hide() drops the HUD, the core widgets and the proximity prompts for
	the length of the banner. Reason: the banner used to render on top of a live
	HUD — over the shop rail, the quest tracker and whatever panel happened to be
	open — and a full-screen "AREA UNLOCKED!" competing with eight buttons reads
	as a bug, not a reward. Confetti is the one exception: ConfettiGui is itself a
	ScreenGui so the curtain hides it too, and it is re-enabled (and lifted above
	this GUI) for the duration, then put back exactly as it was.

	The banner is gradient-driven rather than flat: a five-stop gold ColorSequence
	on the title with a shimmer sweeping through it (UIGradient.Offset animated —
	the only way to MOVE a gradient; the ColorSequence itself is built once and
	never rebuilt per frame), a glow bar behind the text made from a transparency
	ramp, and two accent rules that wipe out from the centre.

	Re-entrant: a second unlock while one is on screen tears the first one down
	(banner + curtain) before starting, so the curtain can never be left up.
--]]

local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService        = game:GetService("RunService")
local TweenService      = game:GetService("TweenService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)

local UiCurtain = require(script.Parent:WaitForChild("UiCurtain"))

local PlotUnlockEffectController = {}

local player = Players.LocalPlayer

-- ── Timing (seconds) ─────────────────────────────────────────────────────
local IN   = 0.34   -- pop / fade in
local HOLD = 2.05   -- time the banner owns the screen after the pop
local OUT  = 0.45   -- fade out
local DISPLAY_ORDER = 900

-- ── Palette ──────────────────────────────────────────────────────────────
-- Five stops, not two: a two-stop gradient reads as a flat wash the moment it
-- starts moving. The near-white core at 0.5 is the highlight the shimmer drags
-- across the letters.
local TITLE_GRADIENT = ColorSequence.new({
	ColorSequenceKeypoint.new(0.00, Color3.fromRGB(255, 150, 24)),
	ColorSequenceKeypoint.new(0.35, Color3.fromRGB(255, 214, 82)),
	ColorSequenceKeypoint.new(0.50, Color3.fromRGB(255, 252, 226)),
	ColorSequenceKeypoint.new(0.68, Color3.fromRGB(255, 206, 70)),
	ColorSequenceKeypoint.new(1.00, Color3.fromRGB(240, 138, 18)),
})

-- The section that completes the plot gets a cooler, "final" gradient so the last
-- unlock does not look like the seven before it.
local FINAL_GRADIENT = ColorSequence.new({
	ColorSequenceKeypoint.new(0.00, Color3.fromRGB(120, 224, 255)),
	ColorSequenceKeypoint.new(0.35, Color3.fromRGB(206, 245, 255)),
	ColorSequenceKeypoint.new(0.50, Color3.fromRGB(255, 255, 255)),
	ColorSequenceKeypoint.new(0.68, Color3.fromRGB(180, 200, 255)),
	ColorSequenceKeypoint.new(1.00, Color3.fromRGB(120, 150, 255)),
})

-- Glow bar behind the title: solid through the middle, gone at both edges, so it
-- reads as light rather than as a rectangle.
local BAR_TRANSPARENCY = NumberSequence.new({
	NumberSequenceKeypoint.new(0.00, 1),
	NumberSequenceKeypoint.new(0.28, 0.55),
	NumberSequenceKeypoint.new(0.50, 0.18),
	NumberSequenceKeypoint.new(0.72, 0.55),
	NumberSequenceKeypoint.new(1.00, 1),
})

-- Same shape for the accent rules above and below the title.
local RULE_TRANSPARENCY = NumberSequence.new({
	NumberSequenceKeypoint.new(0.00, 1),
	NumberSequenceKeypoint.new(0.50, 0),
	NumberSequenceKeypoint.new(1.00, 1),
})

-- ── Camera shake ─────────────────────────────────────────────────────────
local function cameraShake(intensity: number?, duration: number?)
	intensity = intensity or 1
	duration = duration or 0.55
	local camera = workspace.CurrentCamera
	if not camera then return end

	local startClock = os.clock()
	local shakeId = "plotUnlock_" .. tostring(startClock)
	camera:SetAttribute("_ActiveShakeId", shakeId)

	local TRANSLATE_PEAK = 0.25 * (intensity :: number)
	local ROT_PEAK = math.rad(0.6) * (intensity :: number)

	local conn
	conn = RunService.RenderStepped:Connect(function()
		if camera:GetAttribute("_ActiveShakeId") ~= shakeId then
			conn:Disconnect()
			return
		end
		local elapsed = os.clock() - startClock
		local t = elapsed / (duration :: number)
		if t >= 1 then
			conn:Disconnect()
			if camera:GetAttribute("_ActiveShakeId") == shakeId then
				camera:SetAttribute("_ActiveShakeId", nil)
			end
			return
		end
		local decay = (1 - t) * (1 - t)
		local freq = elapsed * 28
		local ox = math.sin(freq * 1.1 + 0.3) * TRANSLATE_PEAK * decay
		local oy = math.sin(freq * 1.7 + 1.1) * TRANSLATE_PEAK * decay
		local oz = math.sin(freq * 1.3 + 2.0) * TRANSLATE_PEAK * decay
		local rx = math.sin(freq * 1.9 + 0.8) * ROT_PEAK * decay
		local ry = math.sin(freq * 2.3 + 1.7) * ROT_PEAK * decay
		local rz = math.sin(freq * 2.1 + 2.4) * ROT_PEAK * decay
		camera.CFrame = camera.CFrame * CFrame.new(ox, oy, oz) * CFrame.Angles(rx, ry, rz)
	end)
end

-- ── Confetti, above the curtain ──────────────────────────────────────────
--[[
	ConfettiGui is a ScreenGui in the PlayerGui, so UiCurtain switches it off with
	everything else — confetti played behind the curtain is confetti nobody sees.
	This re-enables it and lifts it above the banner (falling paper belongs in
	FRONT of the text), then restores both fields to whatever they were. A no-op
	when there is no ConfettiGui yet (it has ResetOnSpawn = true).
]]
local function liftConfetti(): () -> ()
	local pg = player:FindFirstChildOfClass("PlayerGui")
	local gui = pg and pg:FindFirstChild("ConfettiGui")
	if not gui or not gui:IsA("ScreenGui") then return function() end end

	local confetti = gui :: ScreenGui
	local wasEnabled, wasOrder = confetti.Enabled, confetti.DisplayOrder
	confetti.Enabled = true
	confetti.DisplayOrder = DISPLAY_ORDER + 1

	return function()
		if confetti.Parent then
			confetti.Enabled = wasEnabled
			confetti.DisplayOrder = wasOrder
		end
	end
end

-- ── The banner ───────────────────────────────────────────────────────────
-- What is currently on screen for an unlock, so a second unlock can tear the
-- first one down instead of stacking curtains.
local active: { gui: ScreenGui, teardown: () -> () }? = nil

local function shimmer(grad: UIGradient, period: number)
	task.spawn(function()
		local t0 = os.clock()
		while grad.Parent do
			local phase = ((os.clock() - t0) % period) / period
			grad.Offset = Vector2.new(-1 + phase * 2, 0)
			RunService.RenderStepped:Wait()
		end
	end)
end

local function showBanner(newLevel: number?, maxLevel: number?, isFinal: boolean)
	local playerGui = player:FindFirstChildOfClass("PlayerGui")
	if not playerGui then return end

	-- Curtain FIRST, banner second: the curtain snapshots what is enabled at the
	-- moment it runs, so a GUI created after it is never in that snapshot and can
	-- never be switched off by it.
	local restoreUi = UiCurtain.hide()
	local restoreConfetti = liftConfetti()

	local gui = Instance.new("ScreenGui")
	gui.Name = "PlotUnlockBanner"
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = DISPLAY_ORDER
	gui.ResetOnSpawn = false
	gui.Parent = playerGui

	-- Dim, not black-out: the section opening up behind it is the whole point.
	local dim = Instance.new("Frame")
	dim.Name = "Dim"
	dim.Size = UDim2.fromScale(1, 1)
	dim.BackgroundColor3 = Color3.fromRGB(4, 6, 14)
	dim.BackgroundTransparency = 1
	dim.BorderSizePixel = 0
	dim.ZIndex = 1
	dim.Parent = gui

	local holder = Instance.new("Frame")
	holder.Name = "Holder"
	holder.BackgroundTransparency = 1
	holder.Size = UDim2.fromScale(0.86, 0.30)
	holder.Position = UDim2.fromScale(0.5, 0.40)
	holder.AnchorPoint = Vector2.new(0.5, 0.5)
	holder.ZIndex = 2
	holder.Parent = gui

	local scale = Instance.new("UIScale")
	scale.Scale = 0.55
	scale.Parent = holder

	local bar = Instance.new("Frame")
	bar.Name = "Glow"
	bar.AnchorPoint = Vector2.new(0.5, 0.5)
	bar.Position = UDim2.fromScale(0.5, 0.40)
	bar.Size = UDim2.fromScale(0.2, 0.62)
	bar.BackgroundColor3 = isFinal and Color3.fromRGB(120, 190, 255) or Color3.fromRGB(255, 176, 40)
	bar.BackgroundTransparency = 1
	bar.BorderSizePixel = 0
	bar.ZIndex = 2
	bar.Parent = holder

	local barGrad = Instance.new("UIGradient")
	barGrad.Transparency = BAR_TRANSPARENCY
	barGrad.Parent = bar

	local title = Instance.new("TextLabel")
	title.Name = "Title"
	title.BackgroundTransparency = 1
	title.Size = UDim2.fromScale(1, 0.52)
	title.Position = UDim2.fromScale(0.5, 0.40)
	title.AnchorPoint = Vector2.new(0.5, 0.5)
	title.Font = Enum.Font.FredokaOne
	title.Text = isFinal and "PARK COMPLETE!" or "AREA UNLOCKED!"
	title.TextScaled = true
	title.TextColor3 = Color3.new(1, 1, 1) -- white; the gradient is what colours it
	title.TextStrokeTransparency = 1
	title.TextTransparency = 1
	title.ZIndex = 3
	title.Parent = holder

	local titleGrad = Instance.new("UIGradient")
	titleGrad.Color = isFinal and FINAL_GRADIENT or TITLE_GRADIENT
	titleGrad.Rotation = 6
	titleGrad.Parent = title

	local stroke = Instance.new("UIStroke")
	stroke.Color = isFinal and Color3.fromRGB(12, 30, 66) or Color3.fromRGB(58, 22, 0)
	stroke.Thickness = 5
	stroke.LineJoinMode = Enum.LineJoinMode.Round
	stroke.Transparency = 1
	stroke.Parent = title

	-- Accent rules: they wipe out from the centre, which is what sells the reveal.
	local function makeRule(y: number): Frame
		local rule = Instance.new("Frame")
		rule.AnchorPoint = Vector2.new(0.5, 0.5)
		rule.Position = UDim2.fromScale(0.5, y)
		rule.Size = UDim2.new(0, 0, 0, 3)
		rule.BackgroundColor3 = isFinal and Color3.fromRGB(190, 232, 255) or Color3.fromRGB(255, 226, 150)
		rule.BorderSizePixel = 0
		rule.ZIndex = 3
		rule.Parent = holder
		local g = Instance.new("UIGradient")
		g.Transparency = RULE_TRANSPARENCY
		g.Parent = rule
		return rule
	end
	local ruleTop = makeRule(0.10)
	local ruleBottom = makeRule(0.70)

	local subtitle = Instance.new("TextLabel")
	subtitle.Name = "Subtitle"
	subtitle.BackgroundTransparency = 1
	subtitle.Size = UDim2.fromScale(1, 0.20)
	subtitle.Position = UDim2.fromScale(0.5, 0.84)
	subtitle.AnchorPoint = Vector2.new(0.5, 0.5)
	subtitle.Font = Enum.Font.GothamBold
	subtitle.TextScaled = true
	subtitle.TextColor3 = Color3.fromRGB(238, 240, 250)
	subtitle.TextStrokeTransparency = 1
	subtitle.TextTransparency = 1
	subtitle.ZIndex = 3
	if isFinal then
		subtitle.Text = "Every section of your park is open"
	elseif newLevel and maxLevel then
		subtitle.Text = string.format("Section %d of %d  ·  more room to build", newLevel, maxLevel)
	else
		subtitle.Text = "More room to build"
	end
	subtitle.Parent = holder

	local subStroke = Instance.new("UIStroke")
	subStroke.Color = Color3.fromRGB(14, 16, 28)
	subStroke.Thickness = 2.5
	subStroke.LineJoinMode = Enum.LineJoinMode.Round
	subStroke.Transparency = 1
	subStroke.Parent = subtitle

	shimmer(titleGrad, 1.5)

	-- ── In ──────────────────────────────────────────────────────────────
	local pop  = TweenInfo.new(IN, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
	local fade = TweenInfo.new(IN, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	local wipe = TweenInfo.new(IN * 1.5, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
	local late = TweenInfo.new(IN, Enum.EasingStyle.Quad, Enum.EasingDirection.Out, 0, false, IN * 0.5)

	TweenService:Create(dim, fade, { BackgroundTransparency = 0.42 }):Play()
	TweenService:Create(scale, pop, { Scale = 1.06 }):Play()
	TweenService:Create(bar, wipe, { Size = UDim2.fromScale(1.25, 0.62), BackgroundTransparency = 0.35 }):Play()
	TweenService:Create(title, fade, { TextTransparency = 0 }):Play()
	TweenService:Create(stroke, fade, { Transparency = 0 }):Play()
	TweenService:Create(ruleTop, wipe, { Size = UDim2.new(0.72, 0, 0, 3) }):Play()
	TweenService:Create(ruleBottom, wipe, { Size = UDim2.new(0.72, 0, 0, 3) }):Play()
	TweenService:Create(subtitle, late, { TextTransparency = 0 }):Play()
	TweenService:Create(subStroke, late, { Transparency = 0 }):Play()

	task.delay(IN, function()
		if scale.Parent then
			TweenService:Create(scale, TweenInfo.new(0.7, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut), { Scale = 1.0 }):Play()
		end
	end)

	-- ── Teardown ────────────────────────────────────────────────────────
	local torn = false
	local function teardown()
		if torn then return end
		torn = true
		pcall(restoreConfetti)
		pcall(restoreUi)
		if gui.Parent then gui:Destroy() end
		if active and active.gui == gui then active = nil end
	end

	active = { gui = gui, teardown = teardown }

	task.delay(IN + HOLD, function()
		if torn or not gui.Parent then return end
		local out = TweenInfo.new(OUT, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
		TweenService:Create(dim, out, { BackgroundTransparency = 1 }):Play()
		TweenService:Create(scale, out, { Scale = 1.14 }):Play()
		TweenService:Create(holder, out, { Position = UDim2.fromScale(0.5, 0.35) }):Play()
		TweenService:Create(bar, out, { BackgroundTransparency = 1 }):Play()
		TweenService:Create(title, out, { TextTransparency = 1 }):Play()
		TweenService:Create(stroke, out, { Transparency = 1 }):Play()
		TweenService:Create(subtitle, out, { TextTransparency = 1 }):Play()
		TweenService:Create(subStroke, out, { Transparency = 1 }):Play()
		TweenService:Create(ruleTop, out, { BackgroundTransparency = 1 }):Play()
		TweenService:Create(ruleBottom, out, { BackgroundTransparency = 1 }):Play()
		task.wait(OUT + 0.05)
		teardown()
	end)
end

function PlotUnlockEffectController:Init()
	self.ConfettiController = Loader.ConfettiController
	self.SFXController = Loader.SFXController
end

function PlotUnlockEffectController:Start()
	-- Guarded: the packet may not be registered in a place that predates it.
	local ok, packet = pcall(function()
		return Packet("PlotAreaUnlockVfx")
	end)
	if not ok or not packet then
		warn("[PlotUnlockEffectController] PlotAreaUnlockVfx packet unavailable; controller idle")
		return
	end

	packet.OnClientEvent:Connect(function(data)
		if type(data) ~= "table" then return end

		-- Second unlock mid-celebration: drop the first one (and its curtain) before
		-- raising another, or the two restores race and the HUD can stay hidden.
		if active then
			local prev = active
			active = nil
			pcall(prev.teardown)
		end

		local isFinal = (data.NewLevel ~= nil and data.MaxLevel ~= nil and data.NewLevel >= data.MaxLevel)

		showBanner(data.NewLevel, data.MaxLevel, isFinal)

		-- "Success" only — ConfettiController:Play already fires "Prize", and playing
		-- Prize here too just doubles the same clip on itself.
		if self.SFXController and typeof(self.SFXController.Play) == "function" then
			pcall(function() self.SFXController:Play("Success", nil, "PlotUnlock") end)
		end
		if self.ConfettiController and typeof(self.ConfettiController.Play) == "function" then
			pcall(function() self.ConfettiController:Play(isFinal and 130 or 90) end)
		end
		cameraShake(isFinal and 1.6 or 1.0, isFinal and 0.75 or 0.55)
	end)
end

return PlotUnlockEffectController
