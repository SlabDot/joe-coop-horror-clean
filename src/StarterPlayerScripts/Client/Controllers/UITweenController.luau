-- UITweenController (client) — imported from the source ("Swift") tree and adapted.
--
-- WHAT IT OWNS NOW: the global BUTTON feel — hover grow/tilt, the icon hop, the
-- press pop — plus the decorative layer (sunburst spin, glow breathe, star twinkle)
-- and the side-rail slide. It hooks every GuiButton and every decorative element in
-- the HUD and in each panel ScreenGui listed at the bottom of :Start.
--
-- WHAT IT NO LONGER OWNS: panel open/close motion and the blur. Those moved to
-- UIAnim, which HUDController drives — this controller had a second, divergent copy
-- of that engine behind an :OpenFrame that nothing called, which is why the blur was
-- never once seen in game. :OpenFrame/:CloseFrame remain as thin forwarders onto
-- UIAnim so any straggling caller gets the same motion as everything else.

local TweenService = game:GetService("TweenService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))

local UITweenController = {}

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")
local SFXController

-- Panel open/close motion and the blur/dim backdrop now live in UIAnim — ONE owner,
-- shared with HUDController (which is what actually drives panels). This controller
-- kept its own duplicate blur and its own scale engine while its :OpenFrame had no
-- callers at all, so the two could never agree. :OpenFrame/:CloseFrame below are thin
-- forwarders kept for anything still holding a reference.
local UIAnim = require(script.Parent:WaitForChild("UIAnim"))


-- Hover grow, pulled 1.10 -> 1.06. At 1.10 a button in a tight grid visibly shoved
-- against its neighbours and the Back overshoot pushed it further still; 1.06 with
-- the overshoot lands at roughly the old peak without the collision.
local HOVER_SCALE = 1.06
local HOVER_IN_TIME = 0.18
local HOVER_OUT_TIME = 0.22
local HOVER_TILT_DEG = 4      -- single soft tilt as the pointer arrives, then settles back

-- Eases are split by DIRECTION on purpose. Back/Out overshoots, which is what sells
-- the grow — but running it on the shrink too made the button dip visibly BELOW its
-- resting size every time the pointer left, so idle rows of buttons flickered as the
-- mouse crossed them. Leaving is Quad/Out: quick, monotonic, no undershoot.
local GROW_EASE = TweenInfo.new(HOVER_IN_TIME, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
local SHRINK_EASE = TweenInfo.new(HOVER_OUT_TIME, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)

local CLICK_SCALE = 0.93
local CLICK_TIME = 0.07

-- Frames that play the shop-open SFX
local SHOP_FRAMES = {
	Store = true,
	PremiumShop = true,
}


local openFrame = nil
local tutorialLock = false

-- Side panels that slide out while any center frame is open.
local sidePanels = {}            -- { { frame, origPos, direction } }
local sidePanelsHidden = false

-- Out accelerates (Quad/In) so the rail leaves like it was pulled off screen; back in
-- decelerates with a touch of overshoot (Back/Out) so it lands rather than stops.
-- Back is safe here because the rail is travelling to a position, not a size — the
-- overshoot happens off its own edge and never collides with a neighbour.
local SIDE_TWEEN_IN  = TweenInfo.new(0.26, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
local SIDE_TWEEN_OUT = TweenInfo.new(0.42, Enum.EasingStyle.Back, Enum.EasingDirection.Out)

-- Rails leave and return a beat apart rather than as one slab. Small — this is the
-- difference between "the HUD moved" and "the HUD got out of the way".
local SIDE_STAGGER = 0.035

-- A breath after the loading screen lets go before the HUD flies in, so the two
-- transitions don't overlap into one busy moment.
local HUD_ENTRANCE_DELAY = 0.2


--[[
	The button's UIScale and the scale it RESTS at.

	Both come from UIAnim so that this controller and the panel content cascade agree
	on one UIScale per button and on one number for "resting". Reading `.Scale` here
	instead — which is what this did — sampled whatever the object was at the instant
	it got hooked, and hooking happens on DescendantAdded: a card cloned into a
	shop list is hooked on the very frame the cascade has it shrunk to 0.86, so that
	card's hover engine would take 0.86 as its resting size and it would stay small
	for the rest of the session. UIAnim records the authored value once, before
	anything animates, and hands the same number to everyone.
]]
local function ensureUIScale(button: GuiObject): (UIScale, number)
	return UIAnim.EnsureScale(button)
end

--[[
	What to actually animate for a button.

	The in-match kit (`Main`) authors its buttons as an invisible TextButton filling a
	wrapper Frame that carries all the art — icon, title, shine, plate. Scaling and
	tilting the BUTTON there moves nothing the player can see, so hover read as dead
	on every button in that kit. The wrapper is the visual, so the motion goes there;
	the button is still what hit-tests and fires the events.
]]
local function hostOf(button: GuiButton): GuiObject
	local parent = button.Parent
	if not (parent and parent:IsA("GuiObject")) then return button end
	if button.BackgroundTransparency < 0.99 then return button end
	if button:IsA("TextButton") and button.Text ~= "" then return button end
	if button:IsA("ImageButton") and button.Image ~= "" then return button end
	local size = button.Size
	if size.X.Scale < 1 or size.Y.Scale < 1 then return button end
	return parent
end

--[[
	Tween a button's UIScale, picking the ease from which way it's going: growing
	overshoots (Back/Out), shrinking doesn't (Quad/Out). See GROW_EASE/SHRINK_EASE.
	`info` overrides both — the click pop uses its own timing.
]]
local function tweenScale(uiScale: UIScale, target: number, info: TweenInfo?)
	local ease = info or (target > uiScale.Scale and GROW_EASE or SHRINK_EASE)
	local tween = TweenService:Create(uiScale, ease, { Scale = target })
	tween:Play()
	return tween
end

--[[
	The one image inside a button that reads as its ICON — the thing that hops on
	hover and bobs at idle.

	Badge art (anything under `Info`) is skipped so a notification pip is never the
	thing that hops, and so is the decorative sunburst/shine/glow behind the icon —
	that art has its own spin/breathe in the decor driver, and an icon shine added
	by :Start below is a SIBLING of the icon, so without the name test it would be
	found first (it is earlier in the child order) and the real icon would never move.
]]
local function iconOf(button: GuiObject): GuiObject?
	for _, d in ipairs(button:GetDescendants()) do
		if d:IsA("ImageLabel") then
			local n = d.Name:lower()
			local inBadge = false
			local a: Instance? = d
			while a and a ~= button do
				if a.Name == "Info" then inBadge = true break end
				a = a.Parent
			end
			-- `Studs`/`Pattern` are the tiling TEXTURE of the button's own colour plate,
			-- not its icon. They were being picked here (they come first in the child
			-- order, inside `Color`), so hovering a buy button hopped the plate texture
			-- five pixels and opened a seam along its edge, while the actual icon sat
			-- still.
			if not inBadge
				and not n:find("sunburst")
				and not n:find("shine")
				and n ~= "glow"
				and n ~= "studs"
				and n ~= "pattern"
				-- A toggle's two stacked faces are state art; hopping the one that
				-- happens to come first moves nothing half the time.
				and n ~= "on"
				and n ~= "off"
			then
				return d
			end
		end
	end
	return nil
end

-- Assigned by the icon-life engine further down. Returns true when that engine owns
-- the icon's Position, in which case the tween hop below must stay off it: a tween
-- and a per-frame loop both writing Position leaves the icon wherever the loser
-- wrote last, which on a quick hover in/out reads as the icon sticking mid-hop.
local iconLifeHop: (GuiObject) -> boolean = function() return false end

local function setupHover(button: GuiButton)
	-- Hooking the same button twice stacks duplicate connections and re-captures
	-- originalScale mid-tween. hookAllButtons runs over the HUD and again over
	-- individual GUIs, and its DescendantAdded fires on every ancestor it's bound
	-- to, so the same button can reach setupHover more than once.
	if button:GetAttribute("HoverHooked") then return end
	local host = hostOf(button)
	-- NoHover opts a button out, on either half of the pair. The hotbar slots carry it:
	-- their UIScale is held by UIAnim.Hold for as long as the item is selected, and two
	-- systems writing one UIScale leaves the slot at whichever wrote last.
	if button:GetAttribute("NoHover") or host:GetAttribute("NoHover") then return end
	-- Two buttons sharing one wrapper would otherwise stack two engines on it.
	if host ~= button and host:GetAttribute("HoverHooked") then return end
	button:SetAttribute("HoverHooked", true)
	host:SetAttribute("HoverHooked", true)

	local uiScale, originalScale = ensureUIScale(host)
	local originalRotation = host.Rotation

	local hovered = false
	local popping = false

	local function restingScale(): number
		return hovered and originalScale * HOVER_SCALE or originalScale
	end

	local function settle()
		if popping then return end
		tweenScale(uiScale, restingScale())
	end

	-- Juice: a soft tilt as the pointer arrives, layered on top of the scale-up.
	-- Rotation (unlike UIScale) doesn't feed hit-testing, so this can't cause the
	-- shrink-under-pointer dropped-click problem described further down.
	--
	-- Was a three-stage left→right→settle shake, which at 5° read as a twitch rather
	-- than a flourish — and sweeping the mouse across a row of buttons set the whole
	-- row jittering. Now it's two stages: tilt out on Sine (no snap at the start),
	-- then home on Back/Out, whose overshoot supplies the little counter-swing the
	-- explicit third stage used to. Same character, half the stages, much smoother.
	local wiggleSeq = 0
	local function wiggle()
		wiggleSeq += 1
		local mySeq = wiggleSeq
		local out = TweenService:Create(host, TweenInfo.new(0.09, Enum.EasingStyle.Sine, Enum.EasingDirection.Out),
			{ Rotation = originalRotation - HOVER_TILT_DEG })
		out:Play()
		out.Completed:Once(function()
			if mySeq ~= wiggleSeq then return end
			TweenService:Create(host, TweenInfo.new(0.34, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
				{ Rotation = originalRotation }):Play()
		end)
	end

	-- The icon IMAGE inside the button does a happy little hop on hover, on top of
	-- the whole-button tilt. Position only (Rotation/UIScale stay free for the
	-- badge-driven icon animations — book wobble, starter-pack pop — so nothing
	-- fights). Skips badge/sunburst art so those keep their own animations.
	local hopIcon: GuiObject? = iconOf(host)
	local hopHome: UDim2? = hopIcon and hopIcon.Position or nil
	local hopping = false
	local function hop()
		local icon = hopIcon
		if not (icon and icon.Parent and hopHome) or hopping then return end
		-- HUD rail icons are driven by the idle engine, which folds the hop into the
		-- same per-frame Position write as the bob. Panel icons keep the tween.
		if iconLifeHop(icon :: GuiObject) then return end
		hopping = true
		-- Sine out of the rest position rather than Quad: the icon eases off the mark
		-- instead of jumping, which is the difference between a hop and a flinch.
		local up = TweenService:Create(icon, TweenInfo.new(0.11, Enum.EasingStyle.Sine, Enum.EasingDirection.Out),
			{ Position = (hopHome :: UDim2) - UDim2.fromOffset(0, 5) })
		up:Play()
		up.Completed:Once(function()
			if not (icon and icon.Parent) then hopping = false return end
			local down = TweenService:Create(icon, TweenInfo.new(0.5, Enum.EasingStyle.Bounce, Enum.EasingDirection.Out),
				{ Position = hopHome :: UDim2 })
			down:Play()
			down.Completed:Once(function() hopping = false end)
		end)
	end

	button.MouseEnter:Connect(function()
		hovered = true
		settle()
		wiggle()
		hop()
	end)
	button.MouseLeave:Connect(function()
		hovered = false
		settle()
		-- Cancel any wiggle mid-flight and glide the tilt back to rest. Sine, and a
		-- touch slower than the tilt-out, so leaving a button never snaps.
		wiggleSeq += 1
		TweenService:Create(host, TweenInfo.new(0.16, Enum.EasingStyle.Sine, Enum.EasingDirection.Out),
			{ Rotation = originalRotation }):Play()
	end)

	-- The press "pop" runs on Activated — AFTER the click has registered — and never
	-- on MouseButton1Down.
	--
	-- UIScale drives the button's AbsoluteSize, and AbsoluteSize is what Roblox
	-- hit-tests input against. Shrinking on press therefore pulled the button's hit
	-- area out from under the pointer: a hovered button sits at 1.1, the press
	-- shrank it to 0.9, and any press landing in that outer ~18% ring released onto
	-- nothing — so MouseButton1Up never fired on the button and the click was
	-- silently dropped. Clicking dead centre worked; clicking anywhere near an edge
	-- needed several tries. Growing is safe (it only moves the edge further from the
	-- pointer); shrinking is not, so the shrink now happens after activation.
	--
	-- Animation only. The click SOUND is owned solely by SFXController's global
	-- button auto-bind (playing it here too caused the double-click).
	button.Activated:Connect(function()
		if popping then return end
		popping = true
		-- Explicit ease: the dip is a fast Quad/In so the press reads as impact, then
		-- settle() springs it back out on the normal grow ease.
		local down = tweenScale(uiScale, originalScale * CLICK_SCALE,
			TweenInfo.new(CLICK_TIME, Enum.EasingStyle.Quad, Enum.EasingDirection.In))
		down.Completed:Once(function()
			popping = false
			settle()
		end)
	end)
end

local function hookAllButtons(parent: Instance)
	for _, child in ipairs(parent:GetDescendants()) do
		if child:IsA("GuiButton") then
			setupHover(child)
		end
	end
	parent.DescendantAdded:Connect(function(desc)
		if desc:IsA("GuiButton") then
			task.defer(function() setupHover(desc) end)
		end
	end)
end

--[[
	The kit draws a light-burst BEHIND every item — `SunBurst` on the shop cards,
	plus a `Stars` folder of seven little sparkles on each Store
	card — and a `Glow` behind the two HUD promo buttons. That art is what makes a
	card read as "lit"; static, it reads as wallpaper.

	What was here before spun only `ImageLabel`s named sunburst, on ONE tween each:
	4s linear, `Rotation = 360`. Three problems that showed up on screen:

	  * every burst in a grid started the instant its card was cloned and ran at
	    the same speed, so a scroller of six cards turned in perfect lockstep —
	    which reads as a machine, not as light;
	  * the tween's target is an ABSOLUTE 360, so any art authored at a non-zero
	    Rotation (the Store's `Stars` sit at -45°..42°) got snapped to level and
	    then jumped back on every loop;
	  * the stars and the glows were never animated at all.

	So the burst is no longer a tween per element. Everything decorative registers
	into one list driven by a single RenderStepped, each entry carrying its own
	period, direction and phase offset — same motion vocabulary, no two elements in
	step. Rotation is written RELATIVE to the authored angle, so art keeps the tilt
	the designer gave it.

	COST. The Store alone authors ~90 stars and ~80 bursts, and a panel is closed
	almost all the time, so an entry is skipped unless its ScreenGui is enabled AND
	the panel frame under that ScreenGui is visible — a closed panel costs two
	boolean reads per entry per frame and nothing else. Stars additionally update on
	a 1-in-3 frame stride (staggered by slot, so the load spreads rather than
	spiking): a twinkle at 20Hz is indistinguishable from one at 60, and it cuts the
	Store's open-panel property writes by roughly two thirds.
]]

local RunService = game:GetService("RunService")

-- Spin: slow enough to read as light rather than a fan. The range is what keeps a
-- grid from marching — neighbouring cards drift apart within a couple of seconds.
local SPIN_PERIOD_MIN, SPIN_PERIOD_MAX = 5.0, 8.0

-- Breathe: the burst swells and brightens on a cycle unrelated to its spin, which
-- is what sells "illuminated" over "rotating texture".
local BREATHE_PERIOD_MIN, BREATHE_PERIOD_MAX = 2.2, 3.6
local BREATHE_SCALE = 0.06   -- ±6%; more than that and the burst clips its card
local BREATHE_FADE = 0.16

--[[
	Twinkle: a SHIMMER, and the numbers below are all about not letting it become a
	strobe.

	It was one: the stars are authored at ImageTransparency 0.25 and the fade added up
	to 0.55 on top, so every star swung between clearly visible and all but gone —
	while its scale swung ±22% and it rocked ±6°, all three driven by the SAME phase,
	on a cycle as short as 1.1s. A Store card carries seven of them. Seven things
	blinking out and back in your peripheral vision is the flicker.

	Three changes, in order of how much they matter:

	  * the fade is decoupled from the scale and the sway (its own period and phase,
	    see fadePeriod below). A star that dims exactly when it shrinks and tilts reads
	    as one thing switching off; the same motions out of step read as light moving
	    across it, which is what a twinkle is;
	  * the fade is a third as deep — 0.25 -> 0.47 transparency, never near invisible;
	  * everything is slower and smaller. A twinkle is at the edge of vision by
	    design, and the eye reads fast + deep changes there as a fault.

	The stride of 3 stays: at these amplitudes an update every third frame moves alpha
	by about 0.002 a step, which no one can see, and there are 149 of these stars.
]]
local TWINKLE_PERIOD_MIN, TWINKLE_PERIOD_MAX = 2.2, 4.0
local TWINKLE_SCALE = 0.10
local TWINKLE_FADE = 0.22
local TWINKLE_SWAY = 3       -- degrees either side of the authored angle

-- How far the fade's own cycle is detuned from the scale/sway cycle. Not a multiple
-- of 1, or the two would drift back into step every few seconds and the strobe would
-- come and go.
local TWINKLE_FADE_DETUNE = 1.37

local decor = {}                                      -- active entries
local decorHooked = setmetatable({}, { __mode = "k" }) -- weak: a destroyed card drops out
local decorDriver = nil
local decorSlot = 0

-- Assigned by the icon-life engine below. Called with every sunburst the decor
-- driver adopts, so that the art a shine sits BEHIND gets animated at the same
-- moment the shine itself does — one registration point for both halves of the
-- effect, and it fires for cards cloned into a list at runtime as readily as for
-- the ones authored in the kit.
local lightIconsFor: (GuiObject) -> () = function() end

local function isSunburstName(name: string): boolean
	return name:lower():find("sunburst") ~= nil
end

local function isStarName(name: string): boolean
	local n = name:lower()
	return n == "star" or n == "stars"
end

-- Transparency lives under a different property on each class the kit uses for this
-- art (ImageLabel / ImageButton / CanvasGroup), and some decor is a CanvasGroup
-- wrapper — hence the pair rather than a direct write.
local function getAlpha(obj: GuiObject): number?
	if obj:IsA("ImageLabel") or obj:IsA("ImageButton") then
		return obj.ImageTransparency
	elseif obj:IsA("CanvasGroup") then
		return obj.GroupTransparency
	end
	return nil
end

local function setAlpha(obj: GuiObject, alpha: number)
	alpha = math.clamp(alpha, 0, 1)
	if obj:IsA("ImageLabel") or obj:IsA("ImageButton") then
		obj.ImageTransparency = alpha
	elseif obj:IsA("CanvasGroup") then
		obj.GroupTransparency = alpha
	end
end

-- The frame directly under the ScreenGui: the thing HUDController/UIAnim toggle when
-- a panel opens. Cached once so the per-frame visibility test is one property read
-- rather than an ancestor walk.
local function panelUnder(obj: Instance, gui: Instance): GuiObject?
	local node: Instance? = obj
	while node and node.Parent and node.Parent ~= gui do
		node = node.Parent
	end
	if node and node ~= gui and node:IsA("GuiObject") then
		return node
	end
	return nil
end

local function startDecorDriver()
	if decorDriver then return end
	local frameCount = 0
	decorDriver = RunService.RenderStepped:Connect(function()
		frameCount += 1
		local now = os.clock()
		for i = #decor, 1, -1 do
			local e = decor[i]
			local obj = e.obj
			if not obj.Parent then
				-- Card rebuilt: every shop rebuild destroys and re-clones its rows.
				table.remove(decor, i)
			elseif (frameCount + e.slot) % e.stride == 0
				and e.gui.Enabled
				and (e.panel == nil or e.panel.Visible)
			then
				if e.spin then
					local turn = ((now / e.spinPeriod + e.spinPhase) % 1) * 360
					obj.Rotation = e.baseRot + turn * e.dir
				end

				local pulse = math.sin((now / e.pulsePeriod + e.pulsePhase) * math.pi * 2)
				if e.uiScale then
					e.uiScale.Scale = e.baseScale * (1 + e.pulseScale * pulse)
				end
				if e.baseAlpha then
					--[[
						The resting transparency is NOT frozen at registration. Controllers
						repaint this same art to carry state (dimming a card's SunBurst for a
						locked entry and lifting it on unlock), and a driver that wrote a
						captured value every frame would simply undo that.

						So: if the current transparency isn't the one we wrote last frame,
						somebody else set it, and that becomes the new resting value. The
						pulse then rides on top of whatever state the owning controller wants.
					]]
					local current = getAlpha(obj)
					if current and e.lastAlpha and math.abs(current - e.lastAlpha) > 1e-3 then
						e.baseAlpha = current
					end
					-- Stars fade on their own cycle (see TWINKLE_FADE_DETUNE); a burst or a
					-- glow has no fadePeriod and keeps brightening as it swells, which for
					-- something standing in for a light source is correct.
					local fadePulse = pulse
					if e.fadePeriod then
						fadePulse = math.sin((now / e.fadePeriod + e.fadePhase) * math.pi * 2)
					end
					local alpha = math.clamp(e.baseAlpha + e.pulseFade * (0.5 - 0.5 * fadePulse), 0, 1)
					setAlpha(obj, alpha)
					e.lastAlpha = alpha
				end
				if e.sway > 0 and not e.spin then
					obj.Rotation = e.baseRot + e.sway * pulse
				end
			end
		end
	end)
end

--[[
	Register one decorative element. `kind` picks the motion:

		"sunburst" — spin + breathe, every frame
		"glow"     — breathe only (it isn't radial art; spinning it would wobble)
		"star"     — twinkle + sway, every third frame

	Idempotent per instance. NOT via an attribute: a card is cloned from a template
	that may itself be registered, and attributes survive :Clone(), so an attribute
	flag would make every clone believe it was already hooked and leave the whole
	scroller frozen. A weak-keyed table is per-instance and collects itself.
]]
local function registerDecor(obj: GuiObject, kind: string)
	if decorHooked[obj] then return end

	local gui = obj:FindFirstAncestorWhichIsA("ScreenGui")
	if not gui then return end

	-- A burst wrapped in a CanvasGroup of the same name (the old Store kit does
	-- exactly this) would otherwise turn twice as fast, wrapper under art.
	if kind == "sunburst" then
		local a: Instance? = obj.Parent
		while a and a ~= gui do
			if a:IsA("GuiObject") and isSunburstName(a.Name) then return end
			a = a.Parent
		end
	end

	decorHooked[obj] = true
	decorSlot += 1

	-- Through UIAnim like the hover engine, so `baseScale` is the scale the object
	-- was AUTHORED at rather than whatever it reads at the instant it was hooked.
	-- Decor is hooked on DescendantAdded, which for a card cloned into a shop list
	-- fires while the panel's content cascade has it shrunk — sampling `.Scale` there
	-- would make that card's idle pulse breathe around 0.86 forever.
	local uiScale, baseScale = UIAnim.EnsureScale(obj)

	local isStar = kind == "star"
	local pulsePeriod = isStar
		and (TWINKLE_PERIOD_MIN + math.random() * (TWINKLE_PERIOD_MAX - TWINKLE_PERIOD_MIN))
		or (BREATHE_PERIOD_MIN + math.random() * (BREATHE_PERIOD_MAX - BREATHE_PERIOD_MIN))

	table.insert(decor, {
		obj = obj,
		gui = gui,
		panel = panelUnder(obj, gui),
		slot = decorSlot,
		stride = isStar and 3 or 1,

		baseRot = obj.Rotation,
		baseScale = baseScale,
		baseAlpha = getAlpha(obj),
		uiScale = uiScale,

		spin = kind == "sunburst",
		spinPeriod = SPIN_PERIOD_MIN + math.random() * (SPIN_PERIOD_MAX - SPIN_PERIOD_MIN),
		spinPhase = math.random(),
		-- Alternating direction: two bursts side by side turning opposite ways stop
		-- reading as one texture scrolling.
		dir = (decorSlot % 2 == 0) and 1 or -1,

		pulsePeriod = pulsePeriod,
		pulsePhase = math.random(),
		-- Stars only: a fade cycle detuned from the scale/sway one. nil on a burst or
		-- a glow, which the driver reads as "brighten in step with the swell".
		fadePeriod = isStar and (pulsePeriod * TWINKLE_FADE_DETUNE) or nil,
		fadePhase = math.random(),
		pulseScale = isStar and TWINKLE_SCALE or BREATHE_SCALE,
		pulseFade = isStar and TWINKLE_FADE or BREATHE_FADE,
		sway = isStar and TWINKLE_SWAY or 0,
	})

	startDecorDriver()

	-- A shine exists to draw the eye to something. Animate that something too.
	if kind == "sunburst" then
		lightIconsFor(obj)
	end
end

local function considerDecor(obj: Instance)
	if not obj:IsA("GuiObject") then return end
	if isSunburstName(obj.Name) then
		registerDecor(obj, "sunburst")
	elseif isStarName(obj.Name) then
		registerDecor(obj, "star")
	elseif obj.Name:lower() == "glow" then
		registerDecor(obj, "glow")
	end
end

local function hookAllDecor(parent: Instance)
	for _, desc in ipairs(parent:GetDescendants()) do
		considerDecor(desc)
	end
	parent.DescendantAdded:Connect(function(desc)
		-- Deferred: a freshly cloned card's Rotation/UIScale are settled by the time
		-- we read them as the entry's resting values.
		task.defer(considerDecor, desc)
	end)
end
--[[
	The HUD icons were static unless the pointer was on them — which on a phone is
	never — so the whole rail read as a printed sheet next to a moving game. Each
	registered icon now gets a slow vertical bob and a small tilt sway, every one on
	its own period and phase so no two icons in a rail move together, and two
	one-shot moves ride on the same offsets: the hover HOP (moved here off its old
	tween, see iconLifeHop) and a POP that gameplay fires when the value behind the
	icon changes — CashController calls :PopIcon when the cash count moves.

	ONE WRITER, and that is the point. The bob, the hop and the pop resolve to a
	single Position write per frame; nothing else may tween these icons' Position.

	HOME IS NOT FROZEN. CashController re-seats and re-sizes the cash icon in its
	own :Start, which may land after this registers, and a rail can be re-laid-out
	later. So a Position we did not write ourselves is taken as the new home — the
	same adoption the decor driver does for transparency. Freezing it at registration
	would snap the icon back to its authored spot on the next frame and quietly undo
	CashController's fix.

	COST: about ten icons, skipped entirely while their ScreenGui is disabled.
]]

local ICON_BOB_PX = 3                                     -- ± pixels
local ICON_BOB_PERIOD_MIN, ICON_BOB_PERIOD_MAX = 1.8, 2.8
local ICON_SWAY_DEG = 2.5                                 -- gentle: past ~5° it reads as broken art
local ICON_SWAY_PERIOD_MIN, ICON_SWAY_PERIOD_MAX = 2.6, 4.2

-- Hover hop: the same shape the tween version had (quick lift on Sine, Bounce
-- home), now expressed as an envelope the driver samples.
local ICON_HOP_PX = 6
local ICON_HOP_RISE, ICON_HOP_FALL = 0.11, 0.5

-- Value pop: a scale punch, not a move, so it reads as "this number changed"
-- rather than as another hop.
local ICON_POP = 0.3
local ICON_POP_RISE, ICON_POP_FALL = 0.09, 0.34

local icons = {}
local iconEntry = setmetatable({}, { __mode = "k" }) -- weak: obj -> entry
local iconDriver = nil
local iconSlot = 0
local iconFrame = 0

--[[
	One-shot envelope: 0 -> 1 over `rise`, back to 0 over `fall`, and nil once
	finished (the driver reads nil as "clear the impulse"). `fallStyle` is Bounce for
	the hop and Quad for the pop — a bouncing scale punch reads as a stutter.
]]
local function envelope(t: number, rise: number, fall: number, fallStyle: Enum.EasingStyle): number?
	if t < rise then
		return TweenService:GetValue(t / rise, Enum.EasingStyle.Sine, Enum.EasingDirection.Out)
	end
	local a = (t - rise) / fall
	if a >= 1 then return nil end
	return 1 - TweenService:GetValue(a, fallStyle, Enum.EasingDirection.Out)
end

local function startIconDriver()
	if iconDriver then return end
	iconDriver = RunService.RenderStepped:Connect(function()
		iconFrame += 1
		local now = os.clock()
		local calm = UIAnim.IsReducedMotion()
		for i = #icons, 1, -1 do
			local e = icons[i]
			local obj = e.obj
			-- The parentless check stays OUTSIDE the stride gate: a shop list re-clones
			-- its rows constantly and the panel is usually shut, so entries have to be
			-- reaped on the frame they die whether or not it is their turn to move.
			if not obj.Parent then
				table.remove(icons, i)
			elseif (iconFrame + e.slot) % e.stride == 0
				and e.gui.Enabled
				and (e.panel == nil or e.panel.Visible)
				-- Card slots come in pairs: a shop row holds an `ItemImage` and an
				-- `ItemRender` viewport in the same place and hides whichever it isn't
				-- using, so roughly half of everything registered in a panel is
				-- explicitly invisible at any moment. One read to skip two writes.
				and obj.Visible
			then
				-- Someone else moved it (CashController's re-seat, a rail relayout):
				-- that position is the new home, not something to fight.
				if obj.Position ~= e.lastPos then
					e.home = obj.Position
				end

				local lift = 0
				if e.hopAt then
					local v = envelope(now - e.hopAt, ICON_HOP_RISE, ICON_HOP_FALL, Enum.EasingStyle.Bounce)
					if v then lift = ICON_HOP_PX * v else e.hopAt = nil end
				end

				local bob, sway = 0, 0
				if not calm then
					bob = e.bobPx * math.sin((now / e.bobPeriod + e.bobPhase) * math.pi * 2)
					sway = e.swayDeg * math.sin((now / e.swayPeriod + e.swayPhase) * math.pi * 2)
				end

				-- Rounded: a sub-pixel Position write every frame dirties layout for
				-- something the player cannot see.
				if e.bobPx > 0 then
					local pos = e.home - UDim2.fromOffset(0, math.round(lift + bob))
					obj.Position = pos
					e.lastPos = pos
				end

				if e.swayDeg > 0 then
					obj.Rotation = e.baseRot + sway
				end

				if e.popAt then
					local v = envelope(now - e.popAt, ICON_POP_RISE, ICON_POP_FALL, Enum.EasingStyle.Quad)
					if v then
						e.uiScale.Scale = e.baseScale * (1 + ICON_POP * v)
					else
						e.popAt = nil
						e.uiScale.Scale = e.baseScale
					end
				end
			end
		end
	end)
end

--[[
	Give one icon the idle treatment.

	`sway = false` for art another controller rotates itself — that gets the bob only, so the two never fight over Rotation.
	`stride` is how many frames apart this icon updates: the HUD's handful run every
	frame, the hundreds inside panels run every other one.

	LAYOUT-OWNED ICONS GET NO BOB. A UIListLayout/UIGridLayout rewrites the Position
	of everything it manages every frame, so a positional bob under one animates
	nothing and fights the layout while it does it (the same trap UIAnim.Stagger
	documents for the content cascade). Those icons keep the sway, which no layout
	touches.
]]
local function registerIconLife(icon: Instance?, opts: { sway: boolean?, stride: number? }?)
	if not (icon and icon:IsA("GuiObject")) then return end
	local obj = icon :: GuiObject
	if iconEntry[obj] then return end

	local gui = obj:FindFirstAncestorWhichIsA("ScreenGui")
	if not gui then return end

	local laidOut = false
	local parent = obj.Parent
	if parent then
		for _, c in ipairs(parent:GetChildren()) do
			if c:IsA("UIGridStyleLayout") then laidOut = true break end
		end
	end
	iconSlot += 1

	-- Through UIAnim so the pop punches around the AUTHORED scale, not around
	-- whatever a cascade happened to have the icon at when we registered.
	local uiScale, baseScale = UIAnim.EnsureScale(obj)
	local entry = {
		obj = obj,
		gui = gui,
		panel = panelUnder(obj, gui),
		home = obj.Position,
		lastPos = obj.Position,
		baseRot = obj.Rotation,
		uiScale = uiScale,
		baseScale = baseScale,
		slot = iconSlot,
		stride = (opts and opts.stride) or 1,
		bobPx = laidOut and 0 or ICON_BOB_PX,
		bobPeriod = ICON_BOB_PERIOD_MIN + math.random() * (ICON_BOB_PERIOD_MAX - ICON_BOB_PERIOD_MIN),
		bobPhase = math.random(),
		swayDeg = (opts and opts.sway == false) and 0 or ICON_SWAY_DEG,
		swayPeriod = ICON_SWAY_PERIOD_MIN + math.random() * (ICON_SWAY_PERIOD_MAX - ICON_SWAY_PERIOD_MIN),
		swayPhase = math.random(),
		hopAt = nil,
		popAt = nil,
	}
	iconEntry[obj] = entry
	table.insert(icons, entry)
	startIconDriver()
end

--[[
	Every sunburst the decor driver adopts hands its art to this, which finds the
	thing the burst sits behind and gives that the idle treatment. So the rule across
	the whole game is simply: IF IT HAS A SHINE BEHIND IT, IT MOVES — the shop cards,
	the reward rows, the
	offline-earnings pile, the two HUD counters. No per-panel list to keep in step
	with the kit, and a card cloned into a scroller at runtime is registered on the
	same DescendantAdded pass that starts its burst spinning.

	HOW THE ART IS IDENTIFIED. The kit is consistent: a burst is a SIBLING of what it
	lights, drawn one ZIndex below it (`Item.SunBurst` Z=1 under `Item.ItemImage` Z=2,
	`TemplateRare.SunBurst` Z=1 under `TemplateRare.ItemImage` Z=2, and so on). So the
	candidates are the burst's siblings at or above its own ZIndex, minus the other
	decorative art, and:

	  * anything named from the kit's icon vocabulary wins outright, and ALL of them
	    are taken. A shop row holds both an `ItemImage` and an `ItemRender` viewport
	    in the same slot — the controller shows whichever suits the item and hides the
	    other — so picking one would animate the hidden one about half the time;

	  * failing that, the topmost sibling that actually carries an image. This is the
	    Store's card-level bursts, which span a whole card behind an unnamed
	    `ImageLabel` of product art (and a second, lower one for the card's plate) —
	    highest ZIndex is the art.

	The image test is deliberately NOT applied to the named vocabulary: `ItemImage` in
	a template is authored EMPTY and filled by its controller after the clone lands,
	so requiring an image would have skipped exactly the cards that are built at
	runtime, which is most of them.
]]

-- Slots the kit uses for "the thing this card is about".
local ICON_SLOT_NAMES: { [string]: boolean } = {
	itemimage = true,
	itemrender = true,
	icon = true,
	image = true,
	cashimage = true,
	prizeimage = true,
}

-- Art that is part of the CARD rather than its subject: other bursts, the twinkle
-- stars, the glow, the tiling plate textures, the lock scrim's backing.
local function isCardDecorName(name: string): boolean
	local n = name:lower()
	return n:find("sunburst") ~= nil
		or n:find("shine") ~= nil
		or n == "glow"
		or n == "star"
		or n == "stars"
		or n == "studs"
		or n == "pattern"
		or n == "scrim"
end

-- A ViewportFrame is art by class (its content is a 3D model, not an Image).
local function carriesImage(obj: GuiObject): boolean
	if obj:IsA("ImageLabel") or obj:IsA("ImageButton") then
		return (obj :: any).Image ~= ""
	end
	return false
end

local function iconsLitBy(burst: GuiObject): { GuiObject }
	local parent = burst.Parent
	if not (parent and parent:IsA("GuiObject")) then return {} end

	local named: { GuiObject } = {}
	local fallback: { GuiObject } = {}

	for _, c in ipairs(parent:GetChildren()) do
		if c ~= burst and c:IsA("GuiObject") and c.ZIndex >= burst.ZIndex and not isCardDecorName(c.Name) then
			local isArtClass = c:IsA("ImageLabel") or c:IsA("ImageButton") or c:IsA("ViewportFrame")
			if isArtClass then
				if ICON_SLOT_NAMES[c.Name:lower()] then
					table.insert(named, c)
				elseif carriesImage(c) then
					table.insert(fallback, c)
				end
			end
		end
	end

	if #named > 0 then return named end
	if #fallback == 0 then return {} end
	table.sort(fallback, function(a, b) return a.ZIndex > b.ZIndex end)
	return { fallback[1] }
end

-- See the forward declaration above the decor section. Panel art runs on a stride of
-- 2: there are hundreds of these (the Store alone authors ~80 bursts), a 3px sine
-- sampled at 30Hz is indistinguishable from one sampled at 60, and it halves the
-- per-frame writes of an open shop.
lightIconsFor = function(burst: GuiObject)
	for _, icon in ipairs(iconsLitBy(burst)) do
		registerIconLife(icon, { stride = 2 })
	end
end

-- See the forward declaration above setupHover.
iconLifeHop = function(icon: GuiObject): boolean
	local e = iconEntry[icon]
	if not e then return false end
	e.hopAt = os.clock()
	return true
end

--[[
	Punch an icon because the value it labels just changed. Silently does nothing for
	an icon this engine doesn't own, so a caller needn't know what is registered.
]]
function UITweenController:PopIcon(icon: Instance?)
	if not icon then return end
	local e = iconEntry[icon]
	if e then e.popAt = os.clock() end
end

--[[
	The kit draws a ray burst behind every ITEM on a shop card but nothing behind the
	icons in the HUD, so the two halves of the game read as different products. This
	drops the same burst art behind a curated handful of HUD icons; because it is
	named `SunBurst`, the decor driver above adopts it on DescendantAdded and it
	spins and breathes exactly like the ones on the cards — no second engine.

	Z-ORDER. The burst sits one ZIndex BELOW the icon it lights, and that is the whole
	rule — do not give it the icon's own ZIndex.

	HUD is ZIndexBehavior.Sibling, where equal ZIndex is broken by child order, last on
	top. A burst matching its icon's ZIndex is therefore drawn OVER the icon (and over
	any label sharing that ZIndex — the cash count sits at the same 1 as its icon),
	because it is added last. Re-seating the icon afterwards does not reliably win that
	tie either. One below is unambiguous in both directions.

	It leaves a free rung wherever this is used: the counters' pill Frame is authored
	at ZIndex 0 and its icon and number at 1, so the burst lands on 0 — over the pill,
	under both. Anything added to the curated list in :Start needs the same headroom,
	which several of the rail buttons do NOT have (on the TopButtons the colour panel
	and the icon both sit at ZIndex 1).
]]
local SHINE_IMAGE = "rbxassetid://82990413940663"  -- the item burst used on every card
local SHINE_SIZE = 1.6                            -- multiples of the icon it sits behind: enough to spill past it, not enough to escape the pill it sits in
local SHINE_ALPHA = 0.62                          -- HUD art is small; a card-strength burst just muddies the icon

-- The icon's centre, expressed as a Position for an AnchorPoint-0.5 sibling.
local function centerOf(obj: GuiObject): UDim2
	local a, p, sz = obj.AnchorPoint, obj.Position, obj.Size
	return UDim2.new(
		p.X.Scale + sz.X.Scale * (0.5 - a.X), p.X.Offset + math.round(sz.X.Offset * (0.5 - a.X)),
		p.Y.Scale + sz.Y.Scale * (0.5 - a.Y), p.Y.Offset + math.round(sz.Y.Offset * (0.5 - a.Y))
	)
end

local function addShine(icon: Instance?)
	if not (icon and icon:IsA("GuiObject")) then return end
	local obj = icon :: GuiObject
	local parent = obj.Parent
	if not (parent and parent:IsA("GuiObject")) then return end

	-- Authored art wins: if the designer already put a burst in this slot, leave it.
	for _, c in ipairs(parent:GetChildren()) do
		if c:IsA("GuiObject") and isSunburstName(c.Name) then return end
	end

	local sz = obj.Size
	local shine = Instance.new("ImageLabel")
	shine.Name = "SunBurst"
	shine.Image = SHINE_IMAGE
	shine.ImageTransparency = SHINE_ALPHA
	shine.BackgroundTransparency = 1
	shine.AnchorPoint = Vector2.new(0.5, 0.5)
	shine.Position = centerOf(obj)
	shine.Size = UDim2.new(
		sz.X.Scale * SHINE_SIZE, math.round(sz.X.Offset * SHINE_SIZE),
		sz.Y.Scale * SHINE_SIZE, math.round(sz.Y.Offset * SHINE_SIZE)
	)
	shine.ZIndex = obj.ZIndex - 1
	shine.ScaleType = Enum.ScaleType.Fit
	-- Squared off the height, like the icons themselves: the rails are wide pills and
	-- an unconstrained burst would stretch into an oval.
	local ratio = Instance.new("UIAspectRatioConstraint")
	ratio.AspectRatio = 1
	ratio.DominantAxis = Enum.DominantAxis.Height
	ratio.Parent = shine
	shine.Parent = parent
end


--[[
	Register a HUD rail that clears out of the way while a menu is up.

	`direction` is the edge it leaves by — "left", "right", "up" or "down" — so each
	rail exits toward the screen edge it already lives against, and the HUD looks like
	it parted for the panel rather than like it slid sideways as one sheet. The
	resting position is captured HERE, at startup, before anything has moved it: read
	later it would be whatever a half-finished slide left behind, and the rail would
	creep further off screen every time a panel opened.
]]
-- Where a rail sits while it is out of the way. Off its OWN edge, in the axis it
-- travels, with the other axis left exactly as authored (so a rail doesn't drift
-- across the screen on its way out).
local function offscreenPos(entry): UDim2
	local pos = entry.origPos
	local dir = entry.direction
	if dir == "up" then
		return UDim2.new(pos.X.Scale, pos.X.Offset, -1.2, 0)
	elseif dir == "down" then
		return UDim2.new(pos.X.Scale, pos.X.Offset, 1.6, 0)
	elseif dir == "left" then
		return UDim2.new(-1.2, 0, pos.Y.Scale, pos.Y.Offset)
	end
	return UDim2.new(1.6, 0, pos.Y.Scale, pos.Y.Offset)
end

--[[
	Register a HUD rail that clears out of the way while a menu is up.

	`direction` is the edge it leaves by — "left", "right", "up" or "down" — so each
	rail exits toward the screen edge it already lives against, and the HUD looks like
	it parted for the panel rather than sliding away as one sheet.

	WHY THE HOME POSITION IS WATCHED, NOT JUST CAPTURED
	Some of these rails are MOVED at runtime by their own controllers — a rail that
	grows and shrinks re-seats the rail beneath it. A home captured once at startup is
	therefore wrong the moment that happens: every panel close would yank the lower
	rail back to where it sat on join and leave a gap above it.

	So the home tracks whatever its owner last set, and a re-seat that lands while the
	rail is parked off screen is absorbed: the new home is recorded and the rail is put
	straight back off screen at the matching offset, rather than snapping into view on
	top of the open panel. `animating` gates the watcher off while WE are the one
	writing Position, otherwise every frame of our own tween would read as an owner
	re-seat.
]]
local function registerSidePanel(frame, direction)
	if not frame then return end
	local entry
	entry = {
		frame = frame,
		origPos = frame.Position,
		offPos = nil,
		direction = direction,
		animating = false,
		-- Bumped on every hide/show so a slide interrupted halfway — panel opened,
		-- closed, reopened faster than 0.42s — can't have the stale tween finish and
		-- park the rail at the wrong end.
		token = 0,
	}
	entry.offPos = offscreenPos(entry)
	table.insert(sidePanels, entry)

	frame:GetPropertyChangedSignal("Position"):Connect(function()
		if entry.animating then return end
		local pos = frame.Position
		if sidePanelsHidden then
			if pos ~= entry.offPos then
				entry.origPos = pos
				entry.offPos = offscreenPos(entry)
				entry.animating = true
				frame.Position = entry.offPos
				entry.animating = false
			end
		else
			entry.origPos = pos
			entry.offPos = offscreenPos(entry)
		end
	end)
end

--[[
	Slide every rail to `target(entry)`, staggered, each one guarded by its own token
	so an interrupted slide can never finish after the one that replaced it.
]]
local function slideRails(info: TweenInfo, target: (any) -> UDim2)
	for index, entry in ipairs(sidePanels) do
		entry.token += 1
		local myToken = entry.token
		task.delay((index - 1) * SIDE_STAGGER, function()
			if entry.token ~= myToken or not entry.frame.Parent then return end
			entry.animating = true
			local tween = TweenService:Create(entry.frame, info, { Position = target(entry) })
			tween.Completed:Once(function()
				-- Only hand Position back to its owner if we are still the last writer;
				-- otherwise the next slide owns the flag and clearing it here would let
				-- that slide's own frames be misread as an owner re-seat.
				if entry.token == myToken then
					entry.animating = false
				end
			end)
			tween:Play()
		end)
	end
end

local function hideSidePanels()
	if sidePanelsHidden then return end
	sidePanelsHidden = true
	slideRails(SIDE_TWEEN_IN, function(entry)
		entry.offPos = offscreenPos(entry)
		return entry.offPos
	end)
end

-- Held from :Start until the loading screen hands the HUD over. Without it, the
-- panel-state listener's initial "nothing is open" callback would fly the rails in
-- the instant they were parked — while the HUD is still disabled — and the player
-- would arrive to a HUD that was simply already there.
local entranceHeld = false

local function showSidePanels()
	if entranceHeld then return end
	if not sidePanelsHidden then return end
	sidePanelsHidden = false
	slideRails(SIDE_TWEEN_OUT, function(entry)
		return entry.origPos
	end)
end

--[[
	Fly the HUD in when the loading screen lets go of it.

	The rails are parked off their own edges first — safe at any point before the
	reveal, since LoadingHandler keeps HUD.Enabled false until then, so nothing of this
	is on screen. Each rail then arrives from the edge it lives against, a beat apart,
	on the same slide the panels use: the HUD assembles itself instead of appearing.

	If a panel is already up at reveal — a popup that auto-opens on join — the rails
	stay parked and arrive when it closes, off the same broadcast that drives them the
	rest of the session. The HUD must not slide in UNDER an open
	panel and then immediately slide back out.
]]
local function playHudEntrance(hud: ScreenGui)
	if #sidePanels == 0 then return end

	entranceHeld = true
	sidePanelsHidden = true
	for _, entry in ipairs(sidePanels) do
		entry.token += 1
		entry.offPos = offscreenPos(entry)
		entry.animating = true
		entry.frame.Position = entry.offPos
		entry.animating = false
	end

	local function reveal()
		entranceHeld = false
		-- A panel owns the screen: leave the rails parked. The panel-state broadcast
		-- brings them in when it closes.
		if UIAnim.AnyPanelOpen() then return end
		showSidePanels()
	end

	if hud.Enabled then
		task.delay(HUD_ENTRANCE_DELAY, reveal)
		return
	end
	local conn: RBXScriptConnection
	conn = hud:GetPropertyChangedSignal("Enabled"):Connect(function()
		if not hud.Enabled then return end
		conn:Disconnect()
		task.delay(HUD_ENTRANCE_DELAY, reveal)
	end)
end


local function findCloseButton(frame: Frame): GuiButton?
	for _, desc in ipairs(frame:GetDescendants()) do
		if desc:IsA("GuiButton") and desc.Name == "Close" then
			return desc
		end
	end
	return nil
end

local hookedCloseFrames = {}

--[[
	Open a frame with the standard panel motion.

	The scale/blur engine that used to be inlined here is UIAnim's now, so a frame
	opened through this path animates identically to one opened by HUDController —
	previously they were two separate implementations and only one of them had a
	blur. What stays here is the bookkeeping this controller owns: the side-rail
	slide, the shop sound, and the lazily wired "Close" button.
]]
function UITweenController:OpenFrame(frame: Frame)
	if not frame then return end
	if openFrame == frame then return end

	if not hookedCloseFrames[frame] then
		hookedCloseFrames[frame] = true
		local closeBtn = findCloseButton(frame)
		if closeBtn then
			closeBtn.MouseButton1Click:Connect(function()
				UITweenController:CloseFrame()
			end)
		end
	end

	-- Open before closing the outgoing frame: UIAnim drops the backdrop as soon as
	-- nothing is open, and the old code's `task.wait(CLOSE_TIME + 0.05)` between the
	-- two also meant the caller's thread yielded mid-click.
	local previous = openFrame
	openFrame = frame

	-- No hideSidePanels() here any more: the rails follow UIAnim's own "is anything
	-- open" broadcast (see :Start), so they react to EVERY panel however it was
	-- opened. Driving them from this function meant they only ever moved for callers
	-- of :OpenFrame — and HUDController, which opens every panel in the game, is not
	-- one. In practice the rails never slid at all.
	UIAnim.Open(frame)

	if previous then
		UIAnim.Close(previous)
	end

	if SHOP_FRAMES[frame.Name] and SFXController then
		SFXController:Play("ShopOpenSfx")
	end
end

function UITweenController:CloseFrame(force)
	if not openFrame then return end
	if tutorialLock and not force then return end

	local frame = openFrame
	openFrame = nil

	if SFXController then SFXController:Play("CloseSfx") end

	-- The rails come back on UIAnim's broadcast, which fires as the close STARTS —
	-- so the HUD is already on its way in while the panel drops away, instead of
	-- appearing in a second beat after it.
	UIAnim.Close(frame)
end

function UITweenController:SetTutorialLock(locked)
	tutorialLock = locked
end


function UITweenController:Init()
	SFXController = Loader.SFXController
end

function UITweenController:Start()
	local hud = playerGui:WaitForChild("HUD", 10)
	if not hud then warn("[UITweenController]: HUD not found") return end

	local leftButtons = hud:WaitForChild("LeftButtons", 10)

	-- Side rails that slide off-screen while a panel is open. BottomLeft /
	-- The rails this HUD has; registerSidePanel nil-guards a missing one.
	registerSidePanel(hud:FindFirstChild("TopButtons"), "up")
	registerSidePanel(leftButtons, "left")
	registerSidePanel(hud:FindFirstChild("ButtonDoubles"), "right")
	registerSidePanel(hud:FindFirstChild("Quests"), "right")
	registerSidePanel(hud:FindFirstChild("Boosts"), "right")

	-- Currencys deliberately STAYS. The cash and visitor counts are exactly what a
	-- player is checking while a shop is open — sliding them away would mean closing
	-- the shop to find out whether you can afford what is in it.

	-- The rails now follow the panel state UIAnim publishes rather than this
	-- controller's own :OpenFrame, so they move for every panel HUDController opens
	-- (which is all of them) and for anything that opens one directly.
	-- Park + hold BEFORE subscribing: the subscription fires immediately with the
	-- current state, and "nothing is open" means "show the rails".
	playHudEntrance(hud)

	UIAnim.OnPanelsOpenChanged(function(open)
		if open then
			hideSidePanels()
		else
			showSidePanels()
		end
	end)

	-- No button -> frame openers here any more. Every panel is its own ScreenGui
	-- and HUDController is the single owner of which one is open (OpenPanel /
	-- ClosePanel). This controller does the ANIMATION only — hover/click pops via
	-- hookGui below — so the two can't fight over visibility.
	local buttonMap = {}

	for _, entry in ipairs(buttonMap) do
		if entry.button and entry.frame then
			entry.frame.Visible = false
			entry.button.MouseButton1Click:Connect(function()
				if openFrame == entry.frame then
					self:CloseFrame()
				else
					self:OpenFrame(entry.frame)
				end
			end)
			-- Close wiring is handled by the universal centre-panel loop below.
		end
	end

	-- ⚠️ REMOVED: a "universal Close wiring" loop over `center:GetChildren()`.
	-- `center` was never declared — it was a leftover from the HUD.Center build,
	-- where every panel was a child of one frame. Indexing that nil THREW, and it
	-- threw BEFORE hookAllButtons/hookGui below, so nothing in this kit ever got its
	-- hover/click animation and the sunburst spin never started. Panels are their own
	-- ScreenGuis now and HUDController owns every Header.ButtonExit, so there is
	-- nothing left for this loop to do. OpenFrame still lazily hooks a "Close" button
	-- on any frame it opens (findCloseButton / hookedCloseFrames).

	hookAllButtons(hud)
	hookAllDecor(hud)

	--
	-- Curated rather than blanket. Every icon in the game bobbing would be noise, and
	-- panel content is rebuilt constantly (a shop scroller re-clones its rows on every
	-- refresh), so registering there would churn entries for art that is off screen
	-- almost all the time. These are the icons a player looks at all session.
	local function resolve(root: Instance, path: { string }): Instance?
		local node: Instance? = root
		for _, name in ipairs(path) do
			if not node then return nil end
			node = node:FindFirstChild(name)
		end
		return node
	end

	-- A spinning ray burst behind the COUNTER, and nothing else. The rail buttons
	-- deliberately don't get one: they already sit on their own bright colour panels,
	-- and a burst behind every button turns the rails into noise instead of drawing the
	-- eye anywhere in particular.
	addShine(resolve(hud, { "Currencys", "Bananas", "Icon" }))

	-- Idle bob/sway: every rail button's icon, plus the currency icon (which sits in a
	-- plain Frame, not a button, so the rail sweep below can't reach it).
	for _, railName in ipairs({ "LeftButtons", "TopButtons", "ButtonDoubles" }) do
		local rail = hud:FindFirstChild(railName)
		if rail then
			for _, btn in ipairs(rail:GetChildren()) do
				if btn:IsA("GuiButton") then
					registerIconLife(iconOf(btn))
				end
			end
		end
	end
	registerIconLife(resolve(hud, { "Currencys", "Bananas", "Icon" }))

	-- The standalone panel ScreenGuis (Store and friends) live OUTSIDE HUD, so their
	-- buy/robux/gift buttons weren't getting the hover/click anim.
	-- Hook them too (and tolerate them appearing a frame late).
	--
	-- Sunbursts as well as buttons: only `hud` was ever hooked, so every sunburst
	-- authored on a panel card (the Store shelf alone has one behind each card) sat frozen while the HUD's spun.
	local wanted: { [string]: boolean } = {}
	local hookedGuis: { [Instance]: boolean } = {}

	--[[
		The icon in a panel's title bar — the icon on Offline Earnings, the gift on
		the Store — gets the same idle bob as everything else.
		Without it a panel had motion everywhere except the one piece of art at the top
		of it, which reads as that icon having failed to load its animation.

		Every header in the kit is built the same way: a shared plate `ImageLabel` at
		ZIndex 0 (asset 139014910721089, identical in all nine panels) with the panel's
		own icon sitting on it at ZIndex 1. So the icon is simply the highest-ZIndex
		ImageLabel in the header that carries an image — which skips the plate, skips
		the `Pattern` tiling texture behind both, and skips ButtonExit/ButtonRestock
		by class, since those are ImageButtons.

		The plate deliberately stays put: the icon lifting off its badge is the effect.
	]]
	local function registerHeaderIcon(gui: Instance)
		local frame = gui:FindFirstChild("Frame")
		local header = frame and frame:FindFirstChild("Header")
		if not header then return end

		local best: ImageLabel? = nil
		for _, c in ipairs(header:GetChildren()) do
			if c:IsA("ImageLabel") and c.Image ~= "" and c.Name:lower() ~= "pattern" then
				if best == nil or c.ZIndex > (best :: ImageLabel).ZIndex then
					best = c
				end
			end
		end
		registerIconLife(best)
	end

	local function hookBoth(gui: Instance)
		-- Cheap idempotence at the GUI level. setupHover already guards per button,
		-- but hooking the same GUI twice would still stack a second DescendantAdded
		-- on it — and a second one on every decor object it holds.
		if hookedGuis[gui] then return end
		hookedGuis[gui] = true
		hookAllButtons(gui)
		hookAllDecor(gui)
		registerHeaderIcon(gui)
	end

	-- ONE listener for every name, and it is never disconnected.
	--
	-- This was a one-shot connection per name, dropped on first match. Any ScreenGui
	-- that is destroyed and re-created — anything authored ResetOnSpawn, and the
	-- runtime-built pickers — comes back as a NEW instance with nothing watching for
	-- it, so from the player's first respawn onwards its buttons had no hover and no
	-- press pop while the click SOUND still played (SFXController binds that across
	-- the whole PlayerGui). A button that sounds but doesn't move reads as broken.
	playerGui.ChildAdded:Connect(function(child)
		if wanted[child.Name] then
			hookBoth(child)
		end
	end)

	local function hookGui(name: string)
		wanted[name] = true
		local gui = playerGui:FindFirstChild(name)
		if gui then
			hookBoth(gui)
		end
	end

	-- Every panel is its own ScreenGui, so each needs hooking explicitly or its
	-- buttons get no hover/click pop. Keep the first block in step with
	-- HUDController's PANEL_NAMES.
	for _, n in ipairs({
		"Settings",

		-- Not HUDController panels, but real UI the player clicks, and all of it was
		-- getting the click sound and none of the motion. "Main" is the in-match kit:
		-- its button strip, its panels and their rows all live in that one ScreenGui.
		"Main", "TutorialGui", "AdminPanel",
	}) do
		hookGui(n)
	end
end

return UITweenController
