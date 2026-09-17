--!strict
--[[
	CashFly.luau — "the money goes INTO the bar" screen-space effect.

	When the player claims something that pays cash (a reward, or any
	other one-shot payout), the balance used to just... change. The number in
	HUD.Currencys.Bananas ticked up somewhere off in the corner while the thing
	that paid you sat there doing nothing. Nobody reads that as being paid.

	This flies CASH ICONS from whatever paid you to the cash counter:

		1. SCATTER  — a handful of icons burst out of the source, spinning, popping
		              up to full size on a Back ease. Reads as "it broke open".
		2. SEEK     — each one curves to the HUD counter along a quadratic bezier
		              (control point pushed off the straight line so they arc rather
		              than slide), accelerating into the bar on a Quad-In ease.
		3. LAND     — the icon pops out of existence at the counter, which punches
		              its icon, flashes green and rings with a burst of light.

	Public API (client only — it draws into PlayerGui):

		CashFly.Burst(source, opts?)   source = GuiObject (bursts from its centre)
		                                     or Vector2 (absolute screen point)
		CashFly.SetTarget(gui)         override the destination (defaults to the
		                               HUD cash icon, resolved lazily)

	opts = {
		count    : number?   how many icons            (default 14, clamped 1..40)
		icon     : string?   image override            (default the cash icon)
		spread   : number?   scatter radius in px      (default from source size)
		duration : number?   seek time per icon        (default 0.55)
		sound    : boolean?  play Chaching on landing  (default true)
		onLand   : (() -> ())?  extra per-icon callback
	}

	COORDINATE SPACE. Every position here is an AbsolutePosition, and the overlay
	ScreenGui is deliberately left at IgnoreGuiInset = false so its origin is the
	SAME origin AbsolutePosition is measured from — an icon at absolute (x, y) is
	simply Position = UDim2.fromOffset(x, y). Flip that flag and every icon lands
	36px off.

	One RenderStepped connection drives every live icon and disconnects itself
	when the last one lands, so an idle session pays nothing for this.
--]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
local ImagesConfig = require(ReplicatedStorage.Shared.Config.ImagesConfig)
local Sfx = require(ReplicatedStorage.Shared.Util.Sfx)

local player = Players.LocalPlayer

local CashFly = {}

-- ── Tuning ────────────────────────────────────────────────────────────────────
local DEFAULT_COUNT = 14
local MAX_COUNT = 40
local SCATTER_TIME = 0.26        -- burst out of the source
local SEEK_TIME = 0.55           -- ...then curve into the counter
local STAGGER = 0.035            -- per-icon launch delay: a stream, not a clump
local SIZE_MIN, SIZE_MAX = 26, 58
local ARC = 0.45                 -- bezier control offset, as a fraction of travel distance
local SPIN_MIN, SPIN_MAX = 120, 420   -- degrees over the whole flight
-- One Chaching per this many seconds, however many icons land. Was 0.055, which
-- is ~18/sec — fast enough that a big claim rasped instead of ringing. Matches the
-- gap SFXController now enforces centrally, so this drops the plays rather than
-- making them and having them refused.
local LAND_SFX_THROTTLE = 0.13

-- ── Overlay ───────────────────────────────────────────────────────────────────
local overlay: ScreenGui? = nil

local function getOverlay(): ScreenGui?
	if overlay and overlay.Parent then return overlay end
	-- Client-only by construction: a server require finds no LocalPlayer and every
	-- entry point simply reports "couldn't draw" instead of erroring.
	if not player then return nil end
	local playerGui = player:FindFirstChildOfClass("PlayerGui")
	if not playerGui then return nil end

	local existing = playerGui:FindFirstChild("CashFlyGui")
	if existing and existing:IsA("ScreenGui") then
		overlay = existing
		return existing
	end

	local gui = Instance.new("ScreenGui")
	gui.Name = "CashFlyGui"
	gui.ResetOnSpawn = false          -- a claim mid-respawn must not lose its money
	gui.IgnoreGuiInset = false        -- see COORDINATE SPACE in the header
	gui.DisplayOrder = 1000           -- over every panel, including the one that paid
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	gui.Parent = playerGui
	overlay = gui
	return gui
end

-- ── Target (the cash counter) ───────────────────────────────────────────────
local targetOverride: GuiObject? = nil
local cachedTarget: GuiObject? = nil

--[[
	Point the effect somewhere other than the HUD cash icon. Pass nil to go back
	to resolving the counter automatically.
]]
function CashFly.SetTarget(gui: GuiObject?)
	targetOverride = gui
	cachedTarget = nil
end

local function resolveTarget(): GuiObject?
	if targetOverride and targetOverride.Parent then return targetOverride end
	if cachedTarget and cachedTarget.Parent then return cachedTarget end
	if not player then return nil end

	local playerGui = player:FindFirstChildOfClass("PlayerGui")
	local hud = playerGui and playerGui:FindFirstChild("HUD")
	if not hud then return nil end

	-- Preferred: the icon itself, so the icons land ON the icon.
	local currencys = hud:FindFirstChild("Currencys") or hud:FindFirstChild("Currency")
	local bananas = (currencys and currencys:FindFirstChild("Bananas"))
		or hud:FindFirstChild("Bananas", true)
	if not bananas then return nil end

	local icon = bananas:FindFirstChild("Icon")
	local pick: GuiObject? = nil
	if icon and icon:IsA("GuiObject") then
		pick = icon
	elseif bananas:IsA("GuiObject") then
		pick = bananas
	end
	cachedTarget = pick
	return pick
end

-- Centre of a GuiObject in AbsolutePosition space.
local function centreOf(obj: GuiObject): Vector2
	return obj.AbsolutePosition + obj.AbsoluteSize * 0.5
end

-- ── Landing feedback ──────────────────────────────────────────────────────────
local lastLandSfx = 0

-- The burst of light the counter throws when money hits it. Short-lived and always
-- on top; a couple of these overlapping is the point when a big claim lands.
local function ringFlash(at: Vector2, size: number)
	local gui = getOverlay()
	if not gui then return end
	local ring = Instance.new("ImageLabel")
	ring.Name = "LandFlash"
	ring.BackgroundTransparency = 1
	ring.Image = "rbxassetid://82990413940663"   -- the same ray burst the shop cards wear
	ring.ImageColor3 = Color3.fromRGB(255, 236, 140)
	ring.ImageTransparency = 0.25
	ring.AnchorPoint = Vector2.new(0.5, 0.5)
	ring.Position = UDim2.fromOffset(at.X, at.Y)
	ring.Size = UDim2.fromOffset(size * 0.8, size * 0.8)
	ring.ZIndex = 5
	ring.Parent = gui

	TweenService:Create(ring, TweenInfo.new(0.34, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Size = UDim2.fromOffset(size * 2.6, size * 2.6),
		ImageTransparency = 1,
		Rotation = 35,
	}):Play()
	task.delay(0.4, function()
		if ring.Parent then ring:Destroy() end
	end)
end

local function onLanded(at: Vector2, size: number, playSound: boolean, gain: boolean)
	ringFlash(at, size)

	-- The counter reacts: icon punch + green flash, driven by whoever owns it. Only
	-- on the way IN — a purchase that punches the balance up is a lie.
	local Cash = gain and Loader.CashController or nil
	if Cash and typeof(Cash.Impact) == "function" then
		pcall(function() Cash:Impact() end)
	end

	if playSound and gain then
		local now = os.clock()
		if now - lastLandSfx >= LAND_SFX_THROTTLE then
			lastLandSfx = now
			Sfx.Play("Chaching", 0.35)
		end
	end
end

-- ── Flight ────────────────────────────────────────────────────────────────────
type Banana = {
	gui: ImageLabel,
	start: Vector2,
	scatter: Vector2,
	control: Vector2?,   -- resolved at hand-off, since the counter can move
	born: number,
	delay: number,
	seek: number,
	spin: number,
	size: number,
	sound: boolean,
	onLand: (() -> ())?,
	handedOff: boolean,
	-- Where this one is headed. nil = the HUD counter (a payout). A getter, not a
	-- point, because the destination moves: the counter reflows when the People row
	-- appears, and a shop card scrolls under the player's thumb mid-flight.
	dest: (() -> GuiObject?)?,
	-- true = money coming IN (the counter punches, Chaching rings). false = money
	-- going OUT, where a counter punch would read as being paid for spending.
	gain: boolean,
}

local live: { Banana } = {}
local stepConn: RBXScriptConnection? = nil

local function bezier(a: Vector2, b: Vector2, c: Vector2, t: number): Vector2
	local u = 1 - t
	return a * (u * u) + b * (2 * u * t) + c * (t * t)
end

local function place(b: Banana, at: Vector2, scale: number, rot: number)
	local s = math.max(4, b.size * scale)
	b.gui.Position = UDim2.fromOffset(at.X, at.Y)
	b.gui.Size = UDim2.fromOffset(s, s)
	b.gui.Rotation = rot
end

local function step()
	local now = os.clock()
	local counter = resolveTarget()

	for i = #live, 1, -1 do
		local b = live[i]
		-- Resolved per icon, per frame: a spend flies to its own card, a payout
		-- flies to the shared counter.
		local target = b.dest and b.dest() or counter
		local targetPoint = (target and target.AbsoluteSize.Y > 0) and centreOf(target) or nil
		if not b.gui.Parent then
			table.remove(live, i)
			continue
		end

		local age = now - b.born - b.delay
		if age < 0 then
			-- Still waiting its turn: kept invisible so the stagger doesn't show as
			-- a pile of icons parked on the source.
			b.gui.ImageTransparency = 1
			continue
		end
		b.gui.ImageTransparency = 0

		if age < SCATTER_TIME then
			-- Phase 1: burst out, popping up to full size.
			local t = age / SCATTER_TIME
			local eased = TweenService:GetValue(t, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
			local pop = TweenService:GetValue(math.min(t * 1.6, 1), Enum.EasingStyle.Back, Enum.EasingDirection.Out)
			place(b, b.start:Lerp(b.scatter, eased), 0.25 + 0.95 * pop, b.spin * t * 0.35)
			continue
		end

		-- Phase 2: curve into the counter. If the HUD isn't resolvable (still
		-- loading, or hidden), drop the icon rather than parking it on screen.
		if not targetPoint then
			b.gui:Destroy()
			table.remove(live, i)
			continue
		end

		if not b.handedOff then
			b.handedOff = true
			-- Control point pushed perpendicular to the travel line, alternating
			-- sides, so the stream fans out instead of tracing one wire.
			local from, to = b.scatter, targetPoint :: Vector2
			local delta = to - from
			local dist = delta.Magnitude
			local perp = dist > 1 and Vector2.new(-delta.Y, delta.X) / dist or Vector2.new(0, -1)
			local sway = (math.random() * 0.6 + 0.7) * ARC * dist * (math.random(0, 1) == 0 and 1 or -1)
			b.control = from + delta * 0.5 + perp * sway - Vector2.new(0, dist * 0.15)
		end

		local t = (age - SCATTER_TIME) / b.seek
		if t >= 1 then
			local landSize = target and target.AbsoluteSize.Y or b.size
			b.gui:Destroy()
			table.remove(live, i)
			onLanded(targetPoint :: Vector2, math.max(landSize, 24), b.sound, b.gain)
			if b.onLand then pcall(b.onLand) end
			continue
		end

		local eased = TweenService:GetValue(t, Enum.EasingStyle.Quad, Enum.EasingDirection.In)
		local at = bezier(b.scatter, b.control :: Vector2, targetPoint :: Vector2, eased)
		-- Shrink into the counter so it reads as being absorbed, not dropped on top.
		place(b, at, 1.2 - 0.55 * t, b.spin * (0.35 + 0.65 * t))
	end

	if #live == 0 and stepConn then
		stepConn:Disconnect()
		stepConn = nil
	end
end

local function ensureStepping()
	if stepConn then return end
	stepConn = RunService.RenderStepped:Connect(step)
end

-- ── Public ────────────────────────────────────────────────────────────────────

-- The shared body of Burst and Spend: scatter `count` icons out of `source` and
-- hand them to `step`, which seeks them to `dest` (nil = the HUD counter).
local function launch(source: Instance | Vector2, opts: { [string]: any }?,
	dest: (() -> GuiObject?)?, gain: boolean): boolean
	local o = opts or {}
	local gui = getOverlay()
	if not gui then return false end

	local origin: Vector2
	local sourceSize = 0
	if typeof(source) == "Vector2" then
		origin = source :: Vector2
	elseif typeof(source) == "Instance" and (source :: Instance):IsA("GuiObject") then
		local g = source :: GuiObject
		if g.AbsoluteSize.Y <= 0 then return false end   -- not laid out yet
		origin = centreOf(g)
		sourceSize = math.min(g.AbsoluteSize.X, g.AbsoluteSize.Y)
	else
		return false
	end

	local count = math.clamp(math.floor(tonumber(o.count) or DEFAULT_COUNT), 1, MAX_COUNT)
	local image = (typeof(o.icon) == "string" and o.icon) or ImagesConfig.Ui.Cash
	local spread = tonumber(o.spread) or math.max(sourceSize * 0.55, 70)
	local seek = tonumber(o.duration) or SEEK_TIME
	local playSound = o.sound ~= false

	-- Icon size tracks the counter's icon, so they arrive the size of the thing
	-- they are being absorbed into, whatever the screen. (A spend measures the same
	-- icon: it is where those icons are LEAVING from.)
	local target = resolveTarget()
	local size = math.clamp(target and target.AbsoluteSize.Y or 40, SIZE_MIN, SIZE_MAX)

	local born = os.clock()
	for i = 1, count do
		local img = Instance.new("ImageLabel")
		img.Name = "FlyingBanana"
		img.BackgroundTransparency = 1
		img.Image = image
		img.ImageTransparency = 1          -- revealed when its stagger elapses
		img.ScaleType = Enum.ScaleType.Fit
		img.AnchorPoint = Vector2.new(0.5, 0.5)
		img.Position = UDim2.fromOffset(origin.X, origin.Y)
		img.Size = UDim2.fromOffset(size * 0.25, size * 0.25)
		img.ZIndex = 10
		img.Parent = gui

		local angle = math.random() * math.pi * 2
		local radius = spread * (0.35 + math.random() * 0.65)

		table.insert(live, {
			gui = img,
			start = origin,
			-- Bias the scatter upward: money that jumps has weight, money that
			-- slides sideways looks like a loading spinner.
			scatter = origin + Vector2.new(
				math.cos(angle) * radius,
				math.sin(angle) * radius * 0.7 - radius * 0.35
			),
			control = nil,
			born = born,
			delay = (i - 1) * STAGGER,
			seek = seek * (0.85 + math.random() * 0.3),
			spin = (SPIN_MIN + math.random() * (SPIN_MAX - SPIN_MIN)) * (math.random(0, 1) == 0 and 1 or -1),
			size = size,
			sound = playSound,
			onLand = (typeof(o.onLand) == "function" and o.onLand) or nil,
			handedOff = false,
			dest = dest,
			gain = gain,
		} :: Banana)
	end

	ensureStepping()
	return true
end

--[[
	Throw `count` cash icons from `source` into the cash counter.

	Returns false if it couldn't draw (no PlayerGui yet, source not laid out) —
	it never errors and never matters: this is garnish on a payout the server has
	already made.
]]
function CashFly.Burst(source: Instance | Vector2, opts: { [string]: any }?): boolean
	return launch(source, opts, nil, true)
end

--[[
	THE SAME EFFECT, RUN BACKWARDS: icons leave the counter and fly into `target`
	— the shop card you just bought from.

	Buying was the silent half of the economy. Earning throws money at the counter
	from the thing that paid you; spending simply made the number go down, in the
	corner, while the card you pressed sat still. This is the answer to "did that
	work?", and it costs the same one RenderStepped the payout side already pays.

	The counter does NOT punch and nothing rings on landing (see `onLanded`): a buy
	should not feel like a payout. Callers own the purchase sound.

	Returns false when it couldn't draw — the HUD is curtained, the counter has no
	layout yet, or the card is gone. Never errors; the purchase already happened.
]]
-- Is this thing actually on screen? `Visible = false` on an ancestor does NOT zero
-- a descendant's AbsoluteSize, so a card in a closed panel measures perfectly well
-- and would happily receive a stream of icons nobody can see.
local function onScreen(obj: GuiObject): boolean
	local node: Instance? = obj
	while node do
		if node:IsA("ScreenGui") then return (node :: ScreenGui).Enabled end
		if node:IsA("GuiObject") and not (node :: GuiObject).Visible then return false end
		node = node.Parent
	end
	return false
end

function CashFly.Spend(target: GuiObject?, opts: { [string]: any }?): boolean
	if not (target and target.Parent and target.AbsoluteSize.Y > 0) then return false end
	if not onScreen(target) then return false end
	local counter = resolveTarget()
	if not counter or counter.AbsoluteSize.Y <= 0 then return false end

	local o = opts or {}
	local merged: { [string]: any } = {
		count = o.count or 10,
		icon = o.icon,
		-- A tight scatter: these are leaving a small icon, not bursting out of a
		-- card. A wide one reads as the HUD exploding.
		spread = o.spread or math.max(counter.AbsoluteSize.Y * 0.9, 46),
		duration = o.duration or 0.5,
		sound = false,
		onLand = o.onLand,
	}
	return launch(counter, merged, function()
		return (target and target.Parent) and target or nil
	end, false)
end

return CashFly
