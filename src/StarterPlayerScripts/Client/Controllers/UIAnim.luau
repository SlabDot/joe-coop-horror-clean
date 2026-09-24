--!strict
--[[
	UIAnim — the one place panel motion, list motion and the modal backdrop live.

	Pure library: no Init/Start, so ModuleLoader requires + caches it but never runs
	it as a controller. Pulled in directly
	with require(script.Parent:WaitForChild("UIAnim")).

	One engine: HUDController drives it, UITweenController delegates to it.

	THE MOTION
	Open  — the panel rises from RISE px below its home while scaling up from
	        START_SCALE. Scale eases Back/Out (a small overshoot = the "pop"),
	        position eases Quint/Out (decelerates hard, so the rise reads as smooth
	        rather than springy). Two different eases on purpose: bouncing BOTH
	        properties reads as wobble.
	Close — the reverse, shorter, and easing IN so it accelerates away. The frame is
	        only actually hidden on completion.
	Content — once the shell has started moving, the panel's own rows/cards CASCADE
	        in behind it (see Stagger). A panel whose body appears fully-formed on
	        frame one reads as a screenshot being shown; one whose cards land a few
	        milliseconds apart reads as being built for you. This is the single
	        biggest "does this game feel expensive" lever in the whole kit, and it
	        costs one tween per visible card, once, on open.

	THE BACKDROP
	Two layers, tweened together with the panel:
	  * Lighting blur (the existing BlurCustom) — blurs the 3D world behind the UI.
	  * A full-screen dim ScreenGui — separates the panel from the HUD behind it.

	The dim frame is `Active = false` ON PURPOSE. An Active frame swallows mouse
	input, which would silently break every flow that expects a click to land on the
	HUD while a panel is open — the tutorial spotlight above all. Non-active frames
	don't hit-test, so it dims without blocking.

	Its DisplayOrder is re-derived from the opening panel's own ScreenGui each time
	(panelOrder - 1) rather than hardcoded: panels are separate ScreenGuis whose
	authored orders we don't control, and a fixed order would put the dim in front of
	one of them.

	BASE SCALE
	Every scale animation is RELATIVE to whatever the object was authored at, and the
	base is published as the `UIAnimBaseScale` attribute.

	Two reasons. (1) A panel or card authored with its own UIScale — a responsive
	scaler, a card deliberately sized at 0.9 — must come back to THAT scale on close,
	not to 1.0. (2) UITweenController captures a button's resting scale when it hooks
	it for hover; hooking a card mid-cascade would capture 0.86 as "resting" and leave
	that button shrunk forever. It reads the attribute instead — see ensureUIScale.

	RE-ENTRANCY
	Every frame carries a monotonic token. Starting an open or a close bumps it, and
	the close completion no-ops unless its token is still current — so opening a
	panel mid-close can't have the stale close hide it a moment later. While a close
	is in flight the frame is still `Visible`, so `UIAnim.IsClosing` exists for
	callers whose "is this open?" check would otherwise say yes to a dying panel.

	Containers carry their own token for the same reason: re-opening a panel, or a
	controller repopulating a list, must not leave a half-finished earlier cascade
	writing scales onto cards it no longer owns.
]]

local TweenService = game:GetService("TweenService")
local Players = game:GetService("Players")
local Lighting = game:GetService("Lighting")
local UserInputService = game:GetService("UserInputService")
local GuiService = game:GetService("GuiService")

local UIAnim = {}

UIAnim.CHROME_ATTRIBUTE = "UIAnimChrome"

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")


--[[
	PANEL MOTION — smooth, not punchy.

	The old numbers came from two different curve families fighting each other: the
	scale ran Back/Out (overshoot past the target and settle back) while the position
	ran Quint/Out (decelerate straight onto the target). They finish at the same
	instant but describe different paths, so the panel grew past its size while still
	sliding into place and then shrank again — a small wobble at the end of every
	open, which is what "not smooth" looks like. The close then did the mirror of it
	with a Back/In wind-up.

	So: ONE curve family for both properties, no overshoot in either direction, and
	less distance to cover. Quint/Out on the way in decelerates hard — most of the
	travel happens in the first third and the last stretch is a glide onto the mark,
	which is the smoothest arrival there is without a spring. Quart/In on the way out
	is its mirror: it lets go gently and accelerates away, so the panel leaves rather
	than blinking out.

	Both are also SHORTER in distance than before (RISE 36 -> 20px, START_SCALE 0.85
	-> 0.93) and slightly LONGER in time. Smoothness is mostly this ratio: the less
	ground a move covers per frame, the smoother it reads, and a big travel over a
	short duration is what makes UI feel snappy-but-jerky.
]]
local OPEN_TIME = 0.34
local CLOSE_TIME = 0.24
local START_SCALE = 0.93   -- open: scale up from here (× the authored base)
local EXIT_SCALE = 0.95    -- close: scale down to here (not 0 — a shrink to nothing reads as a glitch)
local RISE = 20            -- px the panel travels on open
local FALL = 16            -- px it drops on close

-- 18 was doing nothing you could see. A panel covers the middle of the screen and
-- the dim darkens what's left, so a soft blur just reads as "the game got darker" —
-- the blur has to be strong enough to be legible in the strip of world around the
-- panel, and the dim has to be light enough to let it through. Hence a stronger
-- blur over a lighter dim: same amount of "the world went away", far more of it
-- carried by the blur, which is the part that reads as depth.
local BLUR_SIZE = 28
local DIM_ALPHA = 0.45     -- BackgroundTransparency of the dim at full strength

-- Deliberately the SAME TweenInfo on the panel's scale and its position. See above:
-- two eases on one object is the wobble.
local OPEN_SCALE_EASE = TweenInfo.new(OPEN_TIME, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
local OPEN_MOVE_EASE = OPEN_SCALE_EASE

local CLOSE_EASE = TweenInfo.new(CLOSE_TIME, Enum.EasingStyle.Quart, Enum.EasingDirection.In)

-- Transparency gets its own, gentler curve. A CanvasGroup panel that fades on the
-- same Quart/In stays fully opaque for most of the close and then vanishes in the
-- last few frames; Sine spreads the fade across the whole move instead.
local CLOSE_FADE_EASE = TweenInfo.new(CLOSE_TIME, Enum.EasingStyle.Sine, Enum.EasingDirection.In)

-- The backdrop leads the panel in and trails it out — the dim wants to be under the
-- panel while it is still travelling, which is what sells the panel as sitting in
-- FRONT of something rather than replacing it. Sine both ways: the blur ramp is the
-- one thing on screen the eye tracks continuously, and any ease with a hard end (a
-- Quad/In tail, a Back overshoot) shows up in it as a visible "click" at the finish.
local BACKDROP_IN = TweenInfo.new(0.26, Enum.EasingStyle.Sine, Enum.EasingDirection.Out)
local BACKDROP_OUT = TweenInfo.new(0.22, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut)


local STAGGER_STEP = 0.035     -- delay added per item
local STAGGER_TIME = 0.26      -- each item's own tween length
local STAGGER_SCALE = 0.92     -- × base, where an item starts
local STAGGER_MAX = 14         -- items past this appear instantly (they're scrolled off anyway)
local STAGGER_LEAD = 0.06      -- cascade starts this far into the panel's own open

-- Matched to the panel's own ease for the same reason the panel's scale and position
-- are now matched: the cards used to overshoot their size (Back/Out) inside a shell
-- that was itself overshooting, so an open was a wobble on top of a wobble. They now
-- glide up from a much smaller offset (0.86 -> 0.92 of base) on the same decelerating
-- curve as the panel, which reads as the content settling rather than popping.
local STAGGER_EASE = TweenInfo.new(STAGGER_TIME, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)

-- Phones are already the CPU-bound case in this game (see the NPC-density work),
-- and a cascade is one tween per card. Halve the item budget and tighten the step so
-- the whole cascade still finishes in about the same wall-clock time.
local IS_TOUCH = UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled

local function staggerBudget(): number
	return IS_TOUCH and 8 or STAGGER_MAX
end

local function staggerStep(): number
	return IS_TOUCH and 0.025 or STAGGER_STEP
end


-- Honour the platform's own "reduce motion" switch where the client exposes one,
-- and let callers force it. Everything still OPENS and CLOSES — only the travel and
-- the overshoot are dropped, so nothing depends on an animation completing.
local reducedMotion = false
do
	local ok, value = pcall(function()
		return (GuiService :: any).ReducedMotionEnabled
	end)
	if ok and typeof(value) == "boolean" then
		reducedMotion = value
	end
	pcall(function()
		(GuiService :: any):GetPropertyChangedSignal("ReducedMotionEnabled"):Connect(function()
			reducedMotion = (GuiService :: any).ReducedMotionEnabled
		end)
	end)
end

function UIAnim.SetReducedMotion(on: boolean)
	reducedMotion = on and true or false
end

function UIAnim.IsReducedMotion(): boolean
	return reducedMotion
end


-- Never WaitForChild here: this runs at require() time and a miss would hang the
-- whole ModuleLoader Ignite. Self-create the fallback instead.
local blur: BlurEffect
do
	local found = Lighting:FindFirstChild("BlurCustom")
	if found and found:IsA("BlurEffect") then
		blur = found
	else
		local made = Instance.new("BlurEffect")
		made.Name = "BlurCustom"
		made.Size = 0
		made.Parent = Lighting
		blur = made
	end
end


local dimGui: ScreenGui? = nil
local dimFrame: Frame? = nil

-- The set of panels currently open. Declared up here rather than with the rest of
-- the per-frame state because it is what the backdrop is REF-COUNTED on: the blur and
-- dim are up exactly while this table is non-empty, and SuspendBackdrop below needs
-- to re-derive that on its way out.
local openFrames: { [GuiObject]: boolean } = {}

local function ensureDim(): Frame
	local existingGui, existingFrame = dimGui, dimFrame
	if existingGui and existingGui.Parent and existingFrame and existingFrame.Parent then
		return existingFrame
	end

	local gui = Instance.new("ScreenGui")
	gui.Name = "UIAnimDim"
	gui.IgnoreGuiInset = true
	gui.ResetOnSpawn = false
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	gui.DisplayOrder = -1
	gui.Enabled = false

	local frame = Instance.new("Frame")
	frame.Name = "Dim"
	frame.Size = UDim2.fromScale(1, 1)
	frame.BackgroundColor3 = Color3.new(0, 0, 0)
	frame.BackgroundTransparency = 1
	frame.BorderSizePixel = 0
	frame.ZIndex = 0
	frame.Active = false   -- see header: must NOT eat input
	frame.Parent = gui

	gui.Parent = playerGui
	dimGui, dimFrame = gui, frame
	return frame
end

local backdropToken = 0
local backdropOn = false
local backdropOrder: number? = nil
local backdropSuspended = false

--[[
	Raise or drop the blur + dim together.

	`order` is the DisplayOrder of the ScreenGui we're backing; the dim sits one
	below it. Ignored when turning off.
]]
local function setBackdrop(on: boolean, order: number?)
	backdropToken += 1
	local myToken = backdropToken
	backdropOn = on
	if order then
		backdropOrder = order
	end

	local frame = ensureDim()
	local gui = dimGui :: ScreenGui

	-- A cutscene owns the screen (see UIAnim.SuspendBackdrop / UiCurtain). Record the
	-- state so it can be re-applied on the way out, but put nothing on screen now.
	if backdropSuspended then
		return
	end

	if on then
		if order then
			gui.DisplayOrder = order - 1
		end
		gui.Enabled = true
		TweenService:Create(frame, BACKDROP_IN, { BackgroundTransparency = DIM_ALPHA }):Play()
		TweenService:Create(blur, BACKDROP_IN, { Size = BLUR_SIZE }):Play()
	else
		TweenService:Create(frame, BACKDROP_OUT, { BackgroundTransparency = 1 }):Play()
		local out = TweenService:Create(blur, BACKDROP_OUT, { Size = 0 })
		out:Play()
		out.Completed:Once(function()
			-- A panel opened again while this was fading out — leave it up.
			if backdropToken ~= myToken then return end
			gui.Enabled = false
		end)
	end
end

--[[
	Take the blur and dim off screen for a cutscene, and put back exactly what was
	there when it ends.

	UiCurtain hides every ScreenGui for cutscenes, but the blur is a Lighting effect and
	the dim is a ScreenGui this module owns — so a cutscene started from an open panel
	played through an 18-stud blur, and the curtain's blanket restore could bring the dim
	back over a game with no panel behind it. Neither is something the curtain can reason about, so it asks here.

	Returns a restore function. Safe to call twice; the second call is a no-op.
]]
function UIAnim.SuspendBackdrop(): () -> ()
	if backdropSuspended then
		return function() end
	end
	backdropSuspended = true

	local frame = ensureDim()
	local gui = dimGui :: ScreenGui
	backdropToken += 1     -- abandon any in-flight fade; it must not write while suspended
	blur.Size = 0
	frame.BackgroundTransparency = 1
	gui.Enabled = false

	local done = false
	return function()
		if done then return end
		done = true
		backdropSuspended = false
		-- Re-derive from what is ACTUALLY open rather than from what was open when the
		-- cutscene started: the panel may well have been closed during it.
		setBackdrop(next(openFrames) ~= nil, backdropOrder)
	end
end


--[[
	The UIScale we drive for `obj`, plus the scale the object was AUTHORED at.

	The base is cached on the instance as `UIAnimBaseScale` so it survives this
	module's per-frame state being dropped, and so UITweenController can read the
	true resting scale of a button it hooks mid-animation instead of sampling
	whatever the tween happened to be at. See the header.
]]
local function scaleOf(obj: GuiObject): (UIScale, number)
	local scale = obj:FindFirstChildWhichIsA("UIScale")
	if not scale then
		local made = Instance.new("UIScale")
		made.Name = "UIAnimScale"
		made.Parent = obj
		scale = made
	end
	local uiScale = scale :: UIScale

	local base = obj:GetAttribute("UIAnimBaseScale")
	if typeof(base) ~= "number" then
		base = uiScale.Scale
		obj:SetAttribute("UIAnimBaseScale", base)
	end
	return uiScale, base :: number
end

--[[
	The UIScale for `obj` and its authored resting scale, creating the UIScale and
	recording the base on first call.

	This is the seam UITweenController hooks buttons through, so that the hover/press
	engine and the cascade agree on one UIScale per object and on one number for
	"resting" — rather than the hover engine sampling `.Scale` at hook time and
	catching whatever a cascade happened to be mid-tween.
]]
function UIAnim.EnsureScale(obj: GuiObject): (UIScale, number)
	return scaleOf(obj)
end

--[[
	The authored resting scale of `obj` — for other controllers (UITweenController)
	that need to know it without starting an animation.
]]
function UIAnim.BaseScale(obj: GuiObject?): number
	if not (obj and obj:IsA("GuiObject")) then return 1 end
	local existing = obj:GetAttribute("UIAnimBaseScale")
	if typeof(existing) == "number" then return existing end
	local scale = obj:FindFirstChildWhichIsA("UIScale")
	return scale and scale.Scale or 1
end


type State = {
	home: UDim2,
	scale: UIScale,
	base: number,
	token: number,
}

local states: { [GuiObject]: State } = {}

-- Defined below (it reads `openFrames`, which is right here, but its listener list
-- belongs with the rest of the public surface). Forward-declared because the
-- stray-hide safety net inside stateFor has to be able to fire it.
local notifyPanelState: () -> ()

local function stateFor(frame: GuiObject): State
	local existing = states[frame]
	if existing then return existing end

	local uiScale, base = scaleOf(frame)

	local st: State = {
		-- Captured ONCE, and ideally at register time while the panel is still
		-- untouched — every open/close puts the frame back here, so a home read off a
		-- mid-animation position would permanently shift the panel.
		home = frame.Position,
		scale = uiScale,
		base = base,
		token = 0,
	}
	states[frame] = st

	-- SAFETY NET: something hid the frame without going through Close().
	--
	-- The backdrop is reference-counted off `openFrames`, so a stray `.Visible =
	-- false` anywhere in the codebase would close the panel and leave the blur and
	-- dim sitting over the game with nothing behind them — and nothing would ever
	-- clear them, because no Close ran. Rather than trusting eleven controllers to
	-- keep the contract forever, reconcile here: one connection per panel, and it
	-- costs nothing until it's needed.
	--
	-- Our own Close clears openFrames BEFORE it sets Visible = false, and Open sets
	-- Visible = true, so neither of those paths trips this.
	frame:GetPropertyChangedSignal("Visible"):Connect(function()
		if frame.Visible then return end
		if not openFrames[frame] then return end
		openFrames[frame] = nil
		st.token += 1
		frame:SetAttribute("UIAnimClosing", nil)
		st.scale.Scale = st.base
		frame.Position = st.home
		if next(openFrames) == nil then
			setBackdrop(false)
		end
		notifyPanelState()
	end)

	return st
end


--[[
	One broadcast whenever the game goes from no-panel to some-panel and back.

	The HUD rails are supposed to slide away while a menu is up, and that slide used
	to hang off UITweenController:OpenFrame — which nothing has called since
	HUDController became the owner of panel visibility, so in practice the rails never
	moved at all. Rather than teaching HUDController about the rails (a second owner
	of HUD chrome) or teaching UIAnim what a rail is, the state everyone actually
	needs is published from the one place that already tracks it: `openFrames`, the
	same ref-count the backdrop rides on. Whoever opened the panel, and by whichever
	path, the rails react.

	Listeners are called immediately on registration with the current state, so a
	controller that starts late can't miss the edge it needed.
]]
local panelListeners: { (boolean) -> () } = {}
local anyPanelOpen = false

function notifyPanelState()
	local now = next(openFrames) ~= nil
	if now == anyPanelOpen then return end
	anyPanelOpen = now
	for _, fn in ipairs(panelListeners) do
		task.spawn(fn, now)
	end
end

function UIAnim.OnPanelsOpenChanged(fn: (boolean) -> ())
	table.insert(panelListeners, fn)
	task.spawn(fn, anyPanelOpen)
end

function UIAnim.AnyPanelOpen(): boolean
	return anyPanelOpen
end

--[[
	Bind one piece of HUD chrome — the hunger bar, the spectate strip, the leave button — to
	`shouldShow`, and stand it down for as long as any menu is up. Returns the refresh to call
	whenever the controller's own half of that condition changes.
]]
function UIAnim.Chrome(obj: GuiObject?, shouldShow: () -> boolean): () -> ()
	if obj then
		obj:SetAttribute(UIAnim.CHROME_ATTRIBUTE, true)
	end
	local function refresh()
		if not (obj and obj.Parent) then return end
		if shouldShow() and not anyPanelOpen then
			UIAnim.Show(obj)
		else
			UIAnim.Hide(obj)
		end
	end
	UIAnim.OnPanelsOpenChanged(refresh)
	return refresh
end

local function screenOrder(frame: GuiObject): number?
	local node: Instance? = frame
	while node do
		if node:IsA("ScreenGui") then
			return (node :: ScreenGui).DisplayOrder
		end
		node = node.Parent
	end
	return nil
end


local staggerTokens: { [Instance]: number } = {}

--[[
	Order the items of a cascade the way the player's eye reads them.

	A UIListLayout/UIGridLayout container orders by LayoutOrder, but plenty of the
	kit's panels are hand-placed frames where LayoutOrder is 0 across the board. So:
	LayoutOrder first, then top-to-bottom / left-to-right off AbsolutePosition, which
	is what "reading order" means for both cases.
]]
local function cascadeOrder(a: GuiObject, b: GuiObject): boolean
	if a.LayoutOrder ~= b.LayoutOrder then
		return a.LayoutOrder < b.LayoutOrder
	end
	local pa, pb = a.AbsolutePosition, b.AbsolutePosition
	if math.abs(pa.Y - pb.Y) > 4 then
		return pa.Y < pb.Y
	end
	return pa.X < pb.X
end

export type StaggerOptions = {
	step: number?,     -- seconds between items
	delay: number?,    -- seconds before the first item
	max: number?,      -- cap on animated items
	from: number?,     -- starting scale, × each item's own base
}

--[[
	Cascade `container`'s visible children in: each one pops from `from` × its own
	authored scale up to that scale, a beat after the one before it.

	Scale, NOT position: every list in this kit sits under a UIListLayout or
	UIGridLayout, and a layout OVERWRITES the Position of everything it manages every
	frame — a positional cascade there animates nothing at all (and fights the layout
	while it tries). UIScale is untouched by layouts, so it works in both the laid-out
	and the hand-placed panels without the caller having to know which it has.

	Safe to call on a container that is already cascading (the earlier one is
	abandoned mid-flight and its items are snapped home first, so nothing is left
	stranded at 0.86), and on one whose children are destroyed under it.
]]
function UIAnim.Stagger(container: Instance?, opts: StaggerOptions?)
	if not (container and container:IsA("Instance")) then return end

	local token = (staggerTokens[container] or 0) + 1
	staggerTokens[container] = token

	local items: { GuiObject } = {}
	for _, child in ipairs(container:GetChildren()) do
		if child:IsA("GuiObject") and child.Visible then
			table.insert(items, child)
		end
	end
	if #items == 0 then return end
	table.sort(items, cascadeOrder)

	local o = opts or {}
	local step = o.step or staggerStep()
	local lead = o.delay or STAGGER_LEAD
	local budget = o.max or staggerBudget()
	local from = o.from or STAGGER_SCALE

	-- Reduced motion still gets the panel, just not the wave: make sure anything a
	-- previous cascade shrank is put back, then stop.
	if reducedMotion then
		for _, item in ipairs(items) do
			local uiScale, base = scaleOf(item)
			uiScale.Scale = base
		end
		return
	end

	for index, item in ipairs(items) do
		local uiScale, base = scaleOf(item)
		if index > budget then
			-- Past the budget: no tween, but still snap to base in case an abandoned
			-- cascade left this one small.
			uiScale.Scale = base
		else
			uiScale.Scale = base * from
			task.delay(lead + (index - 1) * step, function()
				-- The panel closed, the list was repopulated, or the card was destroyed
				-- while this item was waiting its turn.
				if staggerTokens[container] ~= token then return end
				if not item.Parent then return end
				TweenService:Create(uiScale, STAGGER_EASE, { Scale = base }):Play()
			end)
		end
	end
end

--[[
	Abandon any cascade on `container` and put its children back at rest. Call this
	before a teardown that hides the panel instantly, so no item is left shrunk.
]]
function UIAnim.SettleStagger(container: Instance?)
	if not container then return end
	staggerTokens[container] = (staggerTokens[container] or 0) + 1
	for _, child in ipairs(container:GetChildren()) do
		if child:IsA("GuiObject") then
			local uiScale, base = scaleOf(child)
			uiScale.Scale = base
		end
	end
end

--[[
	The list a panel's cascade should run over: its ScrollingFrame if it has one
	(the rows the player actually reads), else its Content, else nothing.

	Returns nil for a panel carrying the `UIAnimNoStagger` attribute. Two panels
	already ship a HAND-AUTHORED entrance that is richer than the generic cascade —
	the Store rises and fades each card's CanvasGroup (StoreController.playEntrance),
	the Starter Pack pops its reward slots from 0.55 — and both drive the very same
	per-card UIScale this would. Running both means two tweens fighting over one
	property and a visibly doubled animation, so those panels opt out and keep their
	own. UIAnim.NoStagger() is how a controller declares that.
]]
local function cascadeTarget(frame: GuiObject): Instance?
	if frame:GetAttribute("UIAnimNoStagger") == true then return nil end
	local content = frame:FindFirstChild("Content") or frame:FindFirstChild("HOLDER")
	if not content then
		-- The in-match kit has no Content shell: its rows sit in a ScrollingFrame hung
		-- straight off the panel.
		for _, child in ipairs(frame:GetChildren()) do
			if child:IsA("ScrollingFrame") and child.Visible then
				return child
			end
		end
		return nil
	end
	for _, child in ipairs(content:GetChildren()) do
		if child:IsA("ScrollingFrame") and child.Visible then
			return child
		end
	end
	return content
end


--[[
	Capture a panel's resting position before anything has moved it. Optional —
	Open() registers on demand — but calling it at startup is the safe order.
]]
function UIAnim.Register(frame: GuiObject?)
	if not (frame and frame:IsA("GuiObject")) then return end
	stateFor(frame)
end

--[[
	Declare that `frame` owns its own content entrance, so the generic cascade must
	keep its hands off it. Call it once at startup, before the panel is ever opened.
]]
function UIAnim.NoStagger(frame: GuiObject?)
	if not (frame and frame:IsA("GuiObject")) then return end
	frame:SetAttribute("UIAnimNoStagger", true)
end

--[[ True while a close animation is still running (the frame is Visible but dying). ]]
function UIAnim.IsClosing(frame: GuiObject?): boolean
	if not (frame and frame:IsA("GuiObject")) then return false end
	return frame:GetAttribute("UIAnimClosing") == true
end

--[[ Visible AND not in the middle of closing — what callers actually mean by "open". ]]
function UIAnim.IsOpen(frame: GuiObject?): boolean
	if not (frame and frame:IsA("GuiObject")) then return false end
	return frame.Visible and not UIAnim.IsClosing(frame)
end

export type OpenOptions = {
	stagger: boolean?,     -- cascade the panel's content in (default true)
	backdrop: boolean?,    -- raise the blur/dim (default true)
}

--[[ Show `frame` with the rise + pop, cascade its content, and raise the blur/dim. ]]
function UIAnim.Open(frame: GuiObject?, opts: OpenOptions?)
	if not (frame and frame:IsA("GuiObject")) then return end
	local st = stateFor(frame)
	st.token += 1

	openFrames[frame] = true
	frame:SetAttribute("UIAnimClosing", nil)

	local o = opts or {}

	if reducedMotion then
		st.scale.Scale = st.base
		frame.Position = st.home
		frame.Visible = true
		if frame:IsA("CanvasGroup") then
			(frame :: CanvasGroup).GroupTransparency = 0
		end
		if o.backdrop ~= false then
			setBackdrop(true, screenOrder(frame))
		end
		notifyPanelState()
		return
	end

	st.scale.Scale = st.base * START_SCALE
	frame.Position = st.home + UDim2.fromOffset(0, RISE)
	frame.Visible = true

	TweenService:Create(st.scale, OPEN_SCALE_EASE, { Scale = st.base }):Play()
	TweenService:Create(frame, OPEN_MOVE_EASE, { Position = st.home }):Play()
	-- Free extra polish when a panel happens to be authored as a CanvasGroup: the
	-- whole subtree fades as one. Plain Frames just skip it (fading a Frame means
	-- walking every descendant's transparency, which is not worth the cost here).
	if frame:IsA("CanvasGroup") then
		local cg = frame :: CanvasGroup
		cg.GroupTransparency = 1
		TweenService:Create(cg, OPEN_MOVE_EASE, { GroupTransparency = 0 }):Play()
	end

	if o.stagger ~= false then
		-- DEFERRED, not immediate. Several panels rebuild their list in response to
		-- their own frame becoming visible (SellShop destroys and re-clones a card per
		-- inventory stack), and property-changed signals are deferred — so those
		-- handlers run AFTER this function returns. Cascading right here would shrink
		-- the cards that are about to be destroyed and leave the replacements, the ones
		-- the player actually sees, snapping in at full size.
		--
		-- The token check is the panel being closed again inside that same frame.
		local myToken = st.token
		task.defer(function()
			if st.token ~= myToken or not openFrames[frame] then return end
			UIAnim.Stagger(cascadeTarget(frame))
		end)
	end

	if o.backdrop ~= false then
		setBackdrop(true, screenOrder(frame))
	end

	notifyPanelState()
end

--[[
	Hide `frame` with the drop-away, then run `onDone`. Safe to call on an already
	hidden frame (no-op) or twice (the second call is ignored while the first runs).
]]
function UIAnim.Close(frame: GuiObject?, onDone: (() -> ())?)
	if not (frame and frame:IsA("GuiObject")) then return end
	if not frame.Visible then
		openFrames[frame] = nil
		notifyPanelState()
		if onDone then onDone() end
		return
	end
	if UIAnim.IsClosing(frame) then return end

	local st = stateFor(frame)
	st.token += 1
	local myToken = st.token

	openFrames[frame] = nil
	frame:SetAttribute("UIAnimClosing", true)

	-- Whatever the cascade was doing, it is over: the panel is leaving as one piece.
	-- Left running, its queued task.delays would keep writing scales onto cards while
	-- the shell shrank, and the last one would land AFTER the panel was hidden.
	UIAnim.SettleStagger(cascadeTarget(frame))

	if reducedMotion then
		frame.Visible = false
		frame:SetAttribute("UIAnimClosing", nil)
		st.scale.Scale = st.base
		frame.Position = st.home
		if next(openFrames) == nil then
			setBackdrop(false)
		end
		notifyPanelState()
		if onDone then onDone() end
		return
	end

	local scaleTween = TweenService:Create(st.scale, CLOSE_EASE, { Scale = st.base * EXIT_SCALE })
	TweenService:Create(frame, CLOSE_EASE, { Position = st.home + UDim2.fromOffset(0, FALL) }):Play()
	if frame:IsA("CanvasGroup") then
		TweenService:Create(frame :: CanvasGroup, CLOSE_FADE_EASE, { GroupTransparency = 1 }):Play()
	end
	scaleTween:Play()

	scaleTween.Completed:Once(function()
		-- Re-opened mid-close: that Open owns the frame now, so hiding it here would
		-- yank a panel the player just asked for.
		if st.token ~= myToken then return end
		frame.Visible = false
		frame:SetAttribute("UIAnimClosing", nil)
		st.scale.Scale = st.base
		frame.Position = st.home
		if frame:IsA("CanvasGroup") then
			(frame :: CanvasGroup).GroupTransparency = 0
		end
		if onDone then onDone() end
	end)

	-- Only drop the backdrop once NOTHING is open. Callers that swap panels should
	-- Open the new one before Closing the old (see HUDController.openOnly) so the
	-- blur never flickers off and back on between the two.
	if next(openFrames) == nil then
		setBackdrop(false)
	end

	-- Fires as the close STARTS, not when it finishes: the rails should be on their
	-- way back in while the panel is still dropping away, or the HUD reappears in a
	-- separate beat after it and the two read as unrelated events.
	notifyPanelState()
end

--[[ Hide instantly, no animation — for teardown paths that can't wait a tween. ]]
function UIAnim.Snap(frame: GuiObject?)
	if not (frame and frame:IsA("GuiObject")) then return end
	local st = stateFor(frame)
	st.token += 1
	openFrames[frame] = nil
	frame:SetAttribute("UIAnimClosing", nil)
	UIAnim.SettleStagger(cascadeTarget(frame))
	frame.Visible = false
	st.scale.Scale = st.base
	frame.Position = st.home
	if next(openFrames) == nil and backdropOn then
		setBackdrop(false)
	end
	notifyPanelState()
end


--[[
	Swap one section of a panel for another.

	Instant `.Visible` swaps are what make a tabbed panel feel like a spreadsheet:
	the window stays put, the body teleports. Here the outgoing body is dropped at
	once (it is behind the incoming one anyway) and the incoming body cascades in —
	so a tab press produces the same wave of cards a fresh panel open does, and the
	player's eye is given something to follow.

	`outFrame` may be nil (nothing was showing). Returns immediately; the motion runs
	on its own.
]]
function UIAnim.SwitchTo(outFrame: GuiObject?, inFrame: GuiObject?)
	if outFrame and outFrame:IsA("GuiObject") and outFrame ~= inFrame then
		UIAnim.SettleStagger(outFrame)
		outFrame.Visible = false
	end
	if not (inFrame and inFrame:IsA("GuiObject")) then return end
	inFrame.Visible = true
	UIAnim.Stagger(inFrame, { delay = 0 })
end


--[[
	Fading a plain Frame means walking every descendant's own transparency — there is
	no group alpha unless the object happens to be a CanvasGroup — so the authored
	values are collected ONCE per subtree and cached.

	Fading toward a flat 0 would be wrong as well as slow: kit art layers a dark
	shadow label under a light face, strokes at their own transparency, a plate behind
	an icon. Driving all of them to 0 flattens the design the first time something
	fades back in. Each property is driven from ITS OWN authored value instead.

	The cache is weak-keyed: a subtree that gets destroyed takes its entry with it.
]]
type FadeProp = { inst: Instance, prop: string, value: number }

local fadeCache: { [Instance]: { FadeProp } } = setmetatable({}, { __mode = "k" }) :: any

local function fadePropsFor(root: Instance): { FadeProp }
	local cached = fadeCache[root]
	if cached then return cached end

	local out: { FadeProp } = {}
	local function visit(inst: Instance)
		if inst:IsA("GuiObject") then
			out[#out + 1] = { inst = inst, prop = "BackgroundTransparency", value = inst.BackgroundTransparency }
		end
		if inst:IsA("TextLabel") or inst:IsA("TextButton") or inst:IsA("TextBox") then
			out[#out + 1] = { inst = inst, prop = "TextTransparency", value = (inst :: any).TextTransparency }
			out[#out + 1] = { inst = inst, prop = "TextStrokeTransparency", value = (inst :: any).TextStrokeTransparency }
		end
		if inst:IsA("ImageLabel") or inst:IsA("ImageButton") then
			out[#out + 1] = { inst = inst, prop = "ImageTransparency", value = (inst :: any).ImageTransparency }
		end
		if inst:IsA("UIStroke") then
			out[#out + 1] = { inst = inst, prop = "Transparency", value = inst.Transparency }
		end
		for _, child in ipairs(inst:GetChildren()) do
			visit(child)
		end
	end
	visit(root)

	fadeCache[root] = out
	return out
end

--[[
	Fade a whole subtree. `alpha` 0 = fully authored, 1 = fully invisible. Omit
	`seconds` to set it instantly.

	A CanvasGroup takes the cheap path — one GroupTransparency — since that is exactly
	what it is for.
]]
function UIAnim.Fade(root: GuiObject?, alpha: number, seconds: number?, ease: TweenInfo?)
	if not (root and root:IsA("GuiObject")) then return end

	if root:IsA("CanvasGroup") then
		local cg = root :: CanvasGroup
		if seconds then
			TweenService:Create(cg, ease or TweenInfo.new(seconds), { GroupTransparency = alpha }):Play()
		else
			cg.GroupTransparency = alpha
		end
		return
	end

	local info = ease or (seconds and TweenInfo.new(seconds))
	for _, f in ipairs(fadePropsFor(root)) do
		local target = f.value + (1 - f.value) * alpha
		if info then
			TweenService:Create(f.inst, info, { [f.prop] = target }):Play()
		else
			(f.inst :: any)[f.prop] = target
		end
	end
end

--[[
	Forget the cached authored transparencies for `root`. Only needed if the subtree's
	AUTHORED look changed (a card re-skinned in place) — not after an ordinary fade,
	which always returns to those same values.
]]
function UIAnim.ForgetFade(root: Instance?)
	if root then fadeCache[root] = nil end
end


local SWAP_OUT_TIME = 0.16
local SWAP_IN_TIME = 0.30
local SWAP_OUT_SCALE = 0.82
local SWAP_IN_SCALE = 0.80
local SWAP_TILT = 5           -- degrees the incoming face rights itself through

local SWAP_OUT_EASE = TweenInfo.new(SWAP_OUT_TIME, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
local SWAP_IN_EASE = TweenInfo.new(SWAP_IN_TIME, Enum.EasingStyle.Back, Enum.EasingDirection.Out)

local swapTokens: { [Instance]: number } = {}

--[[
	One token per OBJECT, bumped by both dealIn and dealOut.

	This is separate from `swapTokens`, which scopes a SLOT. The object token settles a
	narrower race: a hide that is already in flight when the same object is asked to
	come back. In the rotating 2x pair that happens on every fast re-entry — plate A is
	mid-shrink when the next rotation asks for plate A again, so it is dealt back in,
	and 0.16s later the abandoned shrink's completion would have hidden the plate the
	player is now looking at, leaving the slot empty until the next rotation.
]]
local objTokens: { [GuiObject]: number } = {}

local function bumpObject(obj: GuiObject): number
	local token = (objTokens[obj] or 0) + 1
	objTokens[obj] = token
	return token
end

--[[
	Bring a single object in: pop from small with a slight tilt, fading up.

	SCALE, FADE AND ROTATION ONLY — never Position or Size. Callers own slots that may
	well sit under a UIListLayout, and a layout overwrites both of those every frame,
	so a positional entrance there animates nothing while fighting the layout to do it.
]]
local function dealIn(obj: GuiObject)
	bumpObject(obj)   -- abandons any hide still in flight on this object
	local uiScale, base = scaleOf(obj)

	if reducedMotion then
		uiScale.Scale = base
		UIAnim.Fade(obj, 0)
		obj.Visible = true
		return
	end

	uiScale.Scale = base * SWAP_IN_SCALE
	obj.Rotation = -SWAP_TILT
	UIAnim.Fade(obj, 1)
	obj.Visible = true

	TweenService:Create(uiScale, SWAP_IN_EASE, { Scale = base }):Play()
	TweenService:Create(obj, SWAP_IN_EASE, { Rotation = 0 }):Play()
	UIAnim.Fade(obj, 0, SWAP_IN_TIME)
end

--[[
	Take a single object out, then run `onDone`.

	Rest state is restored BEFORE the object is hidden. Everything this is used on is
	shown again later — a rotating plate, a boost badge whose timer restarts — and one
	left parked at 0.82 and fully transparent comes back invisible for good.
]]
local function dealOut(obj: GuiObject, onDone: (() -> ())?)
	if reducedMotion then
		obj.Visible = false
		UIAnim.Fade(obj, 0)
		if onDone then onDone() end
		return
	end

	local token = bumpObject(obj)
	local uiScale, base = scaleOf(obj)
	local shrink = TweenService:Create(uiScale, SWAP_OUT_EASE, { Scale = base * SWAP_OUT_SCALE })
	UIAnim.Fade(obj, 1, SWAP_OUT_TIME, SWAP_OUT_EASE)
	shrink:Play()
	shrink.Completed:Once(function()
		-- Something brought this object back while it was leaving; it owns the object's
		-- visibility and rest state now, so touching either here would undo it.
		if objTokens[obj] ~= token then return end
		if obj.Parent then
			obj.Visible = false
			uiScale.Scale = base
			obj.Rotation = 0
			UIAnim.Fade(obj, 0)
		end
		if onDone then onDone() end
	end)
end

--[[
	Show `obj` with the pop, unless it is already showing. The animated counterpart to
	`obj.Visible = true` for anything that appears in place — a boost badge, a status
	pill, a slot that fills.
]]
function UIAnim.Show(obj: GuiObject?)
	if not (obj and obj:IsA("GuiObject")) then return end
	if obj.Visible then return end
	swapTokens[obj] = (swapTokens[obj] or 0) + 1
	dealIn(obj)
end

--[[ Hide `obj` with the shrink-away. No-op if it is already hidden. ]]
function UIAnim.Hide(obj: GuiObject?, onDone: (() -> ())?)
	if not (obj and obj:IsA("GuiObject")) then return end
	if not obj.Visible then
		if onDone then onDone() end
		return
	end
	local token = (swapTokens[obj] or 0) + 1
	swapTokens[obj] = token
	dealOut(obj, function()
		if swapTokens[obj] ~= token then return end
		if onDone then onDone() end
	end)
end

--[[
	Replace `outObj` with `inObj` where the two occupy the SAME slot.

	SEQUENTIAL, not a crossfade. These live on top of each other, so fading them
	through one another shows both plates half-lit and overlapping — legible as
	neither. The outgoing face shrinks away first, then the incoming one is dealt in
	behind it, and the slot reads as one object being replaced rather than two
	fighting for it.

	`key` scopes the re-entrancy guard: a second swap through the same key abandons the
	first mid-flight, so a rotation timer firing faster than the animation cannot leave
	both faces visible or neither.
]]
function UIAnim.Swap(key: Instance, outObj: GuiObject?, inObj: GuiObject?)
	local token = (swapTokens[key] or 0) + 1
	swapTokens[key] = token

	local function bringIn()
		if swapTokens[key] ~= token then return end
		if not (inObj and inObj:IsA("GuiObject") and inObj.Parent) then return end
		dealIn(inObj)
	end

	if not (outObj and outObj:IsA("GuiObject") and outObj.Visible) then
		bringIn()
		return
	end

	dealOut(outObj, function()
		-- A newer swap took over mid-shrink. It may well have made this same object the
		-- incoming face, and it has already set its own scale, fade and visibility.
		if swapTokens[key] ~= token then return end
		bringIn()
	end)
end


local pulseTokens: { [GuiObject]: number } = {}

--[[
	A quick swell and settle — "this just changed", "you got this". Relative to the
	object's authored scale, so it is safe on a button UITweenController also owns.
]]
function UIAnim.Pulse(obj: GuiObject?, strength: number?)
	if not (obj and obj:IsA("GuiObject")) then return end
	if reducedMotion then return end

	local uiScale, base = scaleOf(obj)
	local token = (pulseTokens[obj] or 0) + 1
	pulseTokens[obj] = token

	local up = TweenService:Create(uiScale,
		TweenInfo.new(0.10, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
		{ Scale = base * (strength or 1.12) })
	up:Play()
	up.Completed:Once(function()
		if pulseTokens[obj] ~= token then return end
		TweenService:Create(uiScale, TweenInfo.new(0.24, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
			{ Scale = base }):Play()
	end)
end

-- Weak keys on both: these run on list items (a crafting card, a hotbar slot) that are
-- destroyed and re-cloned on every rebuild, and a strong key would pin every dead clone.
local stampTokens: { [GuiObject]: number } = setmetatable({}, { __mode = "k" }) :: any

--[[
	Land one element onto its resting scale from `from` × it — over 1 for a headline
	that slams down, under 1 for something that grows in — after `delay` seconds.

	The overshoot is the point: a result title that arrives at exactly its final size
	reads as a label that was always there, and one that lands past it and settles
	reads as an announcement. Sequence a screen by giving each part a later delay.
]]
function UIAnim.Stamp(obj: GuiObject?, from: number?, delay: number?)
	if not (obj and obj:IsA("GuiObject")) then return end

	local uiScale, base = scaleOf(obj)
	local token = (stampTokens[obj] or 0) + 1
	stampTokens[obj] = token

	if reducedMotion then
		uiScale.Scale = base
		return
	end

	uiScale.Scale = base * (from or 1.5)
	task.delay(delay or 0, function()
		if stampTokens[obj] ~= token or not obj.Parent then return end
		TweenService:Create(uiScale, TweenInfo.new(0.32, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
			{ Scale = base }):Play()
	end)
end

local holdTokens: { [GuiObject]: number } = setmetatable({}, { __mode = "k" }) :: any

local HOLD_SCALE = 1.16
local HOLD_BREATHE = 1.035
local HOLD_BREATHE_TIME = 0.9

local function breathe(obj: GuiObject, uiScale: UIScale, token: number, target: number)
	local function step(to: number, andThen: () -> ())
		local tween = TweenService:Create(uiScale,
			TweenInfo.new(HOLD_BREATHE_TIME, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut),
			{ Scale = to })
		tween:Play()
		tween.Completed:Once(function()
			if holdTokens[obj] ~= token or not obj.Parent then return end
			andThen()
		end)
	end
	step(target * HOLD_BREATHE, function()
		step(target, function()
			breathe(obj, uiScale, token, target)
		end)
	end)
end

--[[
	The "this one is active" state: a pop up to `scale`, then a slow breathe for as long
	as it stays held, and a settle back to rest on release. Relative to the authored
	scale, like Pulse, so it composes with whatever else owns the object's size.

	Scale only. The hotbar slots this was written for sit in a UIListLayout, which
	overwrites Position every frame — a lift has to go on something inside the slot.
]]
function UIAnim.Hold(obj: GuiObject?, held: boolean, scale: number?)
	if not (obj and obj:IsA("GuiObject")) then return end

	local uiScale, base = scaleOf(obj)
	local token = (holdTokens[obj] or 0) + 1
	holdTokens[obj] = token
	local target = base * (scale or HOLD_SCALE)

	if reducedMotion then
		uiScale.Scale = if held then target else base
		return
	end

	if not held then
		TweenService:Create(uiScale, TweenInfo.new(0.16, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
			{ Scale = base }):Play()
		return
	end

	local pop = TweenService:Create(uiScale, TweenInfo.new(0.18, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
		{ Scale = target })
	pop:Play()
	pop.Completed:Once(function()
		if holdTokens[obj] ~= token or not obj.Parent then return end
		breathe(obj, uiScale, token, target)
	end)
end

local shakeTokens: { [GuiObject]: number } = {}

--[[
	A short horizontal refusal — for "you can't afford that" / "that slot is locked".

	Runs on Position, so do NOT call it on something a UIListLayout manages (the
	layout would fight it every frame); the panel shell and standalone buttons are
	the intended targets. The rest position is read once at the start and always
	restored, even if the shake is interrupted by a second one.
]]
function UIAnim.Shake(obj: GuiObject?, amplitude: number?)
	if not (obj and obj:IsA("GuiObject")) then return end

	local token = (shakeTokens[obj] or 0) + 1
	shakeTokens[obj] = token

	-- A shake already running owns the true home; re-reading Position mid-shake
	-- would bake the offset in permanently.
	local home: UDim2
	local existing = states[obj]
	if existing and token > 1 then
		home = existing.home
	else
		home = obj.Position
		if not existing then
			stateFor(obj).home = home
		end
	end

	if reducedMotion then
		obj.Position = home
		return
	end

	local amp = amplitude or 10
	local steps = { amp, -amp * 0.7, amp * 0.4, 0 }
	task.spawn(function()
		for _, offset in ipairs(steps) do
			if shakeTokens[obj] ~= token or not obj.Parent then return end
			local tween = TweenService:Create(obj, TweenInfo.new(0.055, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
				{ Position = home + UDim2.fromOffset(offset, 0) })
			tween:Play()
			tween.Completed:Wait()
		end
		if shakeTokens[obj] == token and obj.Parent then
			obj.Position = home
		end
	end)
end

return UIAnim
