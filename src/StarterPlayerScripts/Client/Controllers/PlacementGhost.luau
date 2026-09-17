--!strict
--[[
	PlacementGhost — the shared, ANIMATED "ghost" preview for the buy→place flows
	(DecorController). Pure
	library: no Init/Start, so ModuleLoader requires + caches it but never runs it as a
	controller. Pulled in directly via require(script.Parent:WaitForChild("PlacementGhost")).

	Owns everything ghost-shaped that the three controllers would otherwise duplicate:
	  • model prep — strip scripts, anchor, disable collision/query/touch
	  • scaffolding — Highlight validity fill, footprint SelectionBox outline on a hidden
	    Bounds part, the ground pad, an optional name BillboardGui
	  • pivot — "base" (a hidden Root at the model's base centre, so it sits ON the
	    surface — tall models) or "center" (the model's default pivot — decor)
	  • the per-frame follow, and ALL the motion/colour feel described below

	── The feel ─────────────────────────────────────────────────────────────────────
	Callers still just say "the ghost belongs HERE" (`move`) and "this spot is good /
	bad" (`setValid`) whenever their cursor moves. Those are now TARGETS, not writes:
	a single shared RenderStepped heartbeat animates every live ghost toward them, so
	the preview keeps moving on frames where the controller's `moved` gate skipped its
	(expensive) footprint work. What the player gets:

	  • drop-in    — the ghost falls the last few studs into place with a half turn,
	                 instead of popping into existence
	  • glide      — position and rotation ease toward the target (exponential smoothing,
	                 frame-rate independent), so the ghost trails the cursor and SPINS
	                 when you hit rotate rather than teleporting a quarter turn
	  • steady     — and NOTHING else moves. An idle hover and a bank-into-travel were
	                 both tried and both cut: a preview you are lining up has to hold
	                 still, or every small motion reads as a wobble. The constants are
	                 still there (BOB_AMP / TILT_MAX, both 0) if that judgement changes.
	  • …unless it opts in (cfg.wobble): the ghost hovers, banks and rocks on its own
	                 axis, and lands with a tip-and-settle.
	  • colour     — green ⇄ red is TWEENED, and the footprint outline takes the same
	                 colour, so "green outline == I can build here" is the one rule the
	                 player has to learn. Valid pulses gently; invalid pulses harder.
	  • rejection  — going invalid kicks a short decaying shake: the ghost visibly says
	                 no before the player wastes a tap on it
	  • stamp      — `playPlace` presses the ghost into the deck, flashes it white and
	                 rings the footprint, so the swap to the server's real model lands as
	                 an impact instead of a disappearance

	PERF — the reason the follow is centralised here in the first place: it uses
	Workspace:BulkMoveTo, NOT Model:PivotTo. PivotTo rewrites every descendant part's
	CFrame individually each frame (O(parts)); on a big model that alone dominated
	the placement frame (~17% in the client profiler). We cache each part's offset from
	the ghost's pivot ONCE, then move them all in a single batched call — pixel-identical
	to PivotTo(pivotCF) for any pivot, just the cheap way to do the same move.

	Animating per-frame trades some of that back, so two guards keep it honest:
	  1. a settled ghost (target reached, no intro/shake) writes NOTHING — the heartbeat
	     early-outs before the BulkMoveTo,
	  2. and the idle bob (currently off entirely) never runs above LIGHT_PART_LIMIT
	     parts, because a hover by definition never settles. The 200+-part models are far too big to read as "hovering"
	     anyway; the small stuff is what wants the life.
]]

local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local PlacementGhost = {}

local WHITE = Color3.new(1, 1, 1)

-- ── Tuning ────────────────────────────────────────────────────────────────────
-- Rates are "per second" constants fed through 1 - e^(-dt*rate), which makes every
-- ease frame-rate independent (a 30fps phone and a 240Hz monitor settle in the same
-- wall-clock time — mobile is half this game's players, so that matters).
local POS_RATE = 26 -- position glide. High: the ghost must feel stuck to the cursor.
local ROT_RATE = 14 -- rotation glide. Lower, so a rotate press reads as a turn.
local TINT_RATE = 16 -- green ⇄ red crossfade

local INTRO_TIME = 0.28
local INTRO_LIFT = 3.0 -- studs it falls from
local INTRO_SPIN = math.rad(40) -- extra yaw it unwinds on the way down

-- Idle hover — OFF (0). It was tried at 0.13 studs / 3.2 rad/s, then at 0.035 / 1.6,
-- and both read the same way in play: the ghost WIGGLES while you are trying to aim it.
-- A preview you are lining up must hold still; the motion below (the glide toward the
-- cursor) is the only movement that earns its place. Non-zero to bring it back, but it
-- also costs a BulkMoveTo every frame, because a hover by definition never settles.
local BOB_AMP = 0
local BOB_SPEED = 1.6

-- …EXCEPT for a ghost built with `wobble = true`, for loose objects where bobbing and
-- rocking is the point rather than a distraction. Opt-in per ghost, so it never leaks
-- onto items that are lined up on a grid.
local WOBBLE_BOB_AMP = 0.14
local WOBBLE_BOB_SPEED = 3.4
local WOBBLE_TILT_MAX = math.rad(11)
local WOBBLE_ROCK_AMP = math.rad(7) -- idle side-to-side rock, on top of the bank
local WOBBLE_ROCK_SPEED = 2.6
-- Above this part count a ghost is "heavy": no hover, no bank. Both are charm for a
-- lantern and a problem for a 20-stud model — the hover never settles (so it pays the
-- BulkMoveTo every frame, see PERF) and a bank about a base pivot digs the model's far
-- corner into the ground. Big models just glide.
local LIGHT_PART_LIMIT = 150

-- Bank into the direction of travel — OFF (0), same verdict as the hover. Leaning into
-- cursor movement is charm on a thing that flies past; on a thing you are lining up on
-- a grid, it means the model is never quite level while you decide. Raise TILT_MAX to
-- bring it back.
local TILT_PER_STUD = 0.018
local TILT_MAX = 0
local TILT_RATE = 9 -- how fast the bank itself eases (a raw velocity read jitters)

local SHAKE_TIME = 0.22 -- "no" shake when the spot turns invalid
local SHAKE_AMP = 0.3
local SHAKE_FREQ = 44

local FLASH_TIME = 0.16 -- white pop when the spot turns valid
local PLACE_TIME = 0.22 -- the stamp on confirm
local PLACE_ROCK = math.rad(16) -- wobble ghosts only: how far the stamp tips them over
local RING_TIME = 0.34 -- ground shockwave on confirm

local PAD_H = 0.15
local PAD_NAME = "__PlacementPad"

-- Cached mover: the parts + their offsets from the pivot, a reusable scratch buffer,
-- the animation state, and the tint scaffolding. Handed back by buildModel/buildBox;
-- fed to move/setValid/setPad/playPlace/destroy.
export type Mover = {
	instance: Instance,
	parts: { BasePart },
	offsets: { CFrame },
	scratch: { CFrame },
	highlight: Highlight?,
	outline: SelectionBox?, -- the footprint box; takes the validity colour too
	validTint: Color3,
	invalidTint: Color3,

	-- animation
	armed: boolean, -- false until the first move(): a parked ghost renders nothing
	bornAt: number, -- clock at the first move(), i.e. when the drop-in starts
	targetCF: CFrame,
	renderCF: CFrame, -- smoothed pose, WITHOUT bob/tilt/shake (the pad follows this)
	lastDisp: CFrame, -- last pose actually written, so a settled ghost writes nothing
	light: boolean, -- small ghost: allowed the idle hover + the bank (see stepMover)
	wobble: boolean, -- opt-in: hovers, banks and rocks (see WOBBLE_* above)
	tiltX: number,
	tiltZ: number,
	valid: boolean,
	tint: Color3,
	shakeUntil: number,
	flashUntil: number,

	-- optional ground pad (tall models hide their own base)
	pad: BasePart?,
	padBox: SelectionBox?,
	padLocal: CFrame?, -- pad pose in the ghost's target space, so it glides along
	padY: number,
}

export type Config = {
	displayName: string?, -- if set, a name BillboardGui is added (decor omits it)
	validTint: Color3,
	invalidTint: Color3,
	wobble: boolean?, -- true = this ghost hovers, banks and rocks. Default false:
	-- an item being lined up on a grid has to hold perfectly still.
	pivotMode: string?, -- "base" (Root at base-centre) | "center" (model default). Default "center".
	yOffset: number?, -- base mode only: positive sinks the model DOWN this many studs
	offsetCF: CFrame?, -- base mode only: full placement offset (local X/Y/Z + yaw) the server
	-- will apply on top of the placement point — the ghost mirrors it so what you see is
	-- what gets built. Composes with yOffset if both are given.
}

-- ── scaffolding ────────────────────────────────────────────────────────────────
local function addHighlight(adornee: Instance, fill: Color3): Highlight
	local hl = Instance.new("Highlight")
	hl.Name = "Tint"
	hl.FillColor = fill
	hl.FillTransparency = 0.5
	hl.OutlineColor = fill
	hl.OutlineTransparency = 0
	hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
	hl.Adornee = adornee
	hl.Parent = adornee
	return hl
end

local function addOutline(adornee: BasePart, tint: Color3): SelectionBox
	local box = Instance.new("SelectionBox")
	box.Name = "Outline"
	box.Adornee = adornee
	box.SurfaceTransparency = 1
	box.Color3 = tint
	box.LineThickness = 0.06
	box.Transparency = 0.15
	box.Parent = adornee
	return box
end

local function addLabel(adornee: BasePart, text: string, yLift: number)
	local bb = Instance.new("BillboardGui")
	bb.Name = "Label"
	bb.Size = UDim2.fromOffset(200, 44)
	bb.AlwaysOnTop = true
	if yLift > 0 then bb.StudsOffsetWorldSpace = Vector3.new(0, yLift, 0) end
	bb.Adornee = adornee
	bb.Parent = adornee
	local lbl = Instance.new("TextLabel")
	lbl.Size = UDim2.fromScale(1, 1)
	lbl.BackgroundTransparency = 0.35
	lbl.BackgroundColor3 = Color3.fromRGB(20, 20, 25)
	lbl.TextColor3 = WHITE
	lbl.Font = Enum.Font.GothamBold
	lbl.TextScaled = true
	lbl.Text = text
	lbl.Parent = bb
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 8)
	corner.Parent = lbl
end

-- ── the batched move ──────────────────────────────────────────────────────────
-- Put the whole ghost so its pivot lands on pivotCF — identical to Model:PivotTo, but
-- batched (one BulkMoveTo instead of O(parts) individual CFrame writes).
local function writePose(mover: Mover, pivotCF: CFrame)
	local parts = mover.parts
	local n = #parts
	if n == 0 then
		return
	elseif n == 1 then
		parts[1].CFrame = pivotCF * mover.offsets[1]
		return
	end
	local offsets = mover.offsets
	local scratch = mover.scratch
	for i = 1, n do
		scratch[i] = pivotCF * offsets[i]
	end
	Workspace:BulkMoveTo(parts, scratch, Enum.BulkMoveMode.FireCFrameChanged)
end

-- Snapshot every BasePart's offset from the instance's pivot so writePose can batch
-- through Workspace:BulkMoveTo. A single-part (box) ghost gets one identity offset.
local function buildMover(instance: Instance, hl: Highlight?, outline: SelectionBox?, cfg: Config): Mover
	local parts: { BasePart } = {}
	local offsets: { CFrame } = {}
	if instance:IsA("BasePart") then
		parts[1] = instance
		offsets[1] = CFrame.identity
	else
		local pivotInv = (instance :: Model):GetPivot():Inverse()
		for _, d in ipairs(instance:GetDescendants()) do
			if d:IsA("BasePart") then
				table.insert(parts, d)
				table.insert(offsets, pivotInv * d.CFrame)
			end
		end
	end
	return {
		instance = instance,
		parts = parts,
		offsets = offsets,
		scratch = table.create(#parts),
		highlight = hl,
		outline = outline,
		validTint = cfg.validTint,
		invalidTint = cfg.invalidTint,

		armed = false,
		bornAt = 0,
		targetCF = CFrame.identity,
		renderCF = CFrame.identity,
		lastDisp = CFrame.identity,
		light = #parts <= LIGHT_PART_LIMIT,
		wobble = cfg.wobble == true,
		tiltX = 0,
		tiltZ = 0,
		valid = true,
		tint = cfg.validTint,
		shakeUntil = 0,
		flashUntil = 0,

		pad = nil,
		padBox = nil,
		padLocal = nil,
		padY = 0,
	}
end

-- ── the heartbeat ─────────────────────────────────────────────────────────────
-- ONE RenderStepped for every live ghost (there is normally exactly one, but the
-- registry means a controller can never leak a stray connection). Movers unregister
-- themselves as soon as their instance leaves the DataModel, so a controller that
-- just :Destroy()s its ghost — the old contract — still cleans up correctly.
local live: { Mover } = {}
local heartbeat: RBXScriptConnection? = nil

local function clearPadInternal(mover: Mover)
	if mover.pad then
		mover.pad:Destroy()
		mover.pad = nil
		mover.padBox = nil
		mover.padLocal = nil
	end
end

local function unregister(mover: Mover)
	for i = #live, 1, -1 do
		if live[i] == mover then
			table.remove(live, i)
			break
		end
	end
	if #live == 0 and heartbeat then
		heartbeat:Disconnect()
		heartbeat = nil
	end
end

-- Ease helper: frame-rate independent "close `rate`-ish of the gap each second".
local function alpha(dt: number, rate: number): number
	return 1 - math.exp(-dt * rate)
end

local function stepMover(mover: Mover, dt: number, now: number)
	-- ── pose ──────────────────────────────────────────────────────────────────
	local prevPos = mover.renderCF.Position
	local targetPos = mover.targetCF.Position
	local newPos = prevPos:Lerp(targetPos, alpha(dt, POS_RATE))
	local rot = (mover.renderCF - prevPos):Lerp(mover.targetCF - targetPos, alpha(dt, ROT_RATE))
	mover.renderCF = rot + newPos

	-- Bank into the direction of travel. Velocity is read in the ghost's own space so
	-- the lean is "forward/sideways", not world X/Z, and it is itself eased — a raw
	-- per-frame velocity read makes the model twitch on every cursor jitter.
	local tiltMax = mover.wobble and WOBBLE_TILT_MAX or TILT_MAX
	local wantX, wantZ = 0, 0
	if mover.light and tiltMax > 0 then
		local vel = (newPos - prevPos) / math.max(dt, 1 / 240)
		local localVel = rot:VectorToObjectSpace(vel)
		local perStud = mover.wobble and 0.05 or TILT_PER_STUD
		wantX = math.clamp(localVel.Z * perStud, -tiltMax, tiltMax)
		wantZ = math.clamp(-localVel.X * perStud, -tiltMax, tiltMax)
	end
	local ta = alpha(dt, TILT_RATE)
	mover.tiltX += (wantX - mover.tiltX) * ta
	mover.tiltZ += (wantZ - mover.tiltZ) * ta

	-- Drop-in: falls the last few studs while unwinding a partial turn. Cubic so it
	-- decelerates hard into the ground rather than sliding to a stop.
	local intro = math.clamp((now - mover.bornAt) / INTRO_TIME, 0, 1)
	local k = 1 - intro
	local lift = INTRO_LIFT * k * k * k
	local spin = INTRO_SPIN * k * k

	-- Idle hover, offset so it only ever rises (a sinking ghost clips through the deck).
	local bobAmp = mover.wobble and WOBBLE_BOB_AMP or BOB_AMP
	local bobSpeed = mover.wobble and WOBBLE_BOB_SPEED or BOB_SPEED
	local bob, rock = 0, 0
	if mover.light and intro >= 1 and (bobAmp > 0 or mover.wobble) then
		-- Ramped in over half a second: joining a sine mid-cycle would pop the model up
		-- by however much that sine happened to be worth on that frame.
		local ramp = math.clamp((now - mover.bornAt - INTRO_TIME) / 0.5, 0, 1)
		bob = (math.sin(now * bobSpeed) * 0.5 + 0.5) * bobAmp * ramp
		if mover.wobble then
			-- The ghost rocks on its own axis as it floats — the tell that it is a loose
			-- round object being carried, not a structure being sited.
			rock = math.sin(now * WOBBLE_ROCK_SPEED) * WOBBLE_ROCK_AMP * ramp
		end
	end

	-- Rejection shake, decaying, along the ghost's own X.
	local shake = 0
	if now < mover.shakeUntil then
		local remaining = mover.shakeUntil - now
		local left = remaining / SHAKE_TIME
		-- Phase off ELAPSED time so the first frame of the shake is sin(0) = 0: starting
		-- mid-swing is a jump sideways, which reads as a glitch rather than a refusal.
		shake = math.sin((SHAKE_TIME - remaining) * SHAKE_FREQ) * SHAKE_AMP * left * left
	end

	local disp = (mover.renderCF + Vector3.new(0, lift + bob, 0))
		* CFrame.Angles(0, spin, 0)
		* CFrame.Angles(mover.tiltX, 0, mover.tiltZ + rock)
		* CFrame.new(shake, 0, 0)

	-- A settled ghost writes nothing at all — that is what keeps a 233-part model from
	-- paying for the animation while the player stands still deciding.
	if not disp:FuzzyEq(mover.lastDisp, 1e-4) then
		mover.lastDisp = disp
		writePose(mover, disp)
	end

	-- ── colour ────────────────────────────────────────────────────────────────
	local goal = mover.valid and mover.validTint or mover.invalidTint
	mover.tint = mover.tint:Lerp(goal, alpha(dt, TINT_RATE))
	local shown = mover.tint
	local flash = 0
	if now < mover.flashUntil then
		flash = (mover.flashUntil - now) / FLASH_TIME
		shown = shown:Lerp(WHITE, flash * 0.75)
	end

	-- Valid breathes slowly; invalid pulses about twice as fast and twice as deep, so
	-- the two states are told apart by MOTION as well as hue (red vs green alone is a
	-- coin flip for a colour-blind player).
	local pulse = mover.valid and (math.sin(now * 4) * 0.5 + 0.5) or (math.sin(now * 11) * 0.5 + 0.5)
	local hl = mover.highlight
	if hl then
		hl.FillColor = shown
		hl.OutlineColor = shown
		local base = mover.valid and 0.52 or 0.44
		hl.FillTransparency = math.max(0.12, base - pulse * (mover.valid and 0.06 or 0.14) - flash * 0.3)
	end
	local outline = mover.outline
	if outline then
		outline.Color3 = shown
		outline.Transparency = math.max(0, (mover.valid and 0.2 or 0.1) - pulse * 0.1 - flash * 0.2)
		outline.LineThickness = 0.055 + pulse * (mover.valid and 0.012 or 0.03)
	end

	-- ── pad ───────────────────────────────────────────────────────────────────
	local pad = mover.pad
	local padLocal = mover.padLocal
	if pad and padLocal then
		-- Driven off renderCF (no bob/tilt/shake): the pad is the flat rectangle the
		-- validity check measures, so it stays glued to the floor while the ghost
		-- hovers and leans above it — but it still GLIDES, because renderCF does.
		local world = mover.renderCF * padLocal
		local _, yaw = world:ToOrientation()
		pad.CFrame = CFrame.new(world.Position.X, mover.padY, world.Position.Z) * CFrame.Angles(0, yaw, 0)
		pad.Color = shown
		pad.Transparency = math.clamp(0.5 - pulse * 0.12, 0, 1)
		local box = mover.padBox
		if box then
			box.Color3 = shown
			box.Transparency = math.max(0, 0.15 - pulse * 0.12)
		end
	end
end

local function step(dt: number)
	local now = os.clock()
	for i = #live, 1, -1 do
		local mover = live[i]
		if not mover.instance.Parent then
			-- The controller destroyed the ghost the old way; take the pad with it.
			clearPadInternal(mover)
			table.remove(live, i)
		elseif mover.armed then
			stepMover(mover, dt, now)
		end
	end
	if #live == 0 and heartbeat then
		heartbeat:Disconnect()
		heartbeat = nil
	end
end

local function register(mover: Mover)
	for _, m in ipairs(live) do
		if m == mover then return end
	end
	table.insert(live, mover)
	if not heartbeat then
		heartbeat = RunService.RenderStepped:Connect(step)
	end
end

-- ── public API ───────────────────────────────────────────────────────────────

-- Turn an ALREADY-cloned model into a ghost (edits it in place). The caller owns the
-- clone + parents the result. Returns (model, boundingSize, mover).
function PlacementGhost.buildModel(model: Model, cfg: Config): (Model, Vector3, Mover)
	local sizeGrid = model:FindFirstChild("SizeGrid")
	if sizeGrid then sizeGrid:Destroy() end

	for _, d in ipairs(model:GetDescendants()) do
		if d:IsA("Script") or d:IsA("LocalScript") then
			d:Destroy() -- a preview must never run gameplay logic
		elseif d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide = false
			d.CanQuery = false
			d.CanTouch = false
		end
	end

	local cf, size = model:GetBoundingBox()

	local labelAnchor: BasePart? = nil
	if (cfg.pivotMode or "center") == "base" then
		-- Hidden Root at the base centre → PivotTo lands the model ON the surface, and
		-- yOffset (POSITIVE sinks DOWN) mirrors the server build's seating nudge.
		-- offsetCF is the full server-side placement offset (model = placement * offsetCF);
		-- putting its INVERSE on the root means pivoting the root to the placement point
		-- shows the model exactly where the server will build it.
		local root = Instance.new("Part")
		root.Name = "Root"
		root.Anchored = true
		root.CanCollide = false
		root.CanQuery = false
		root.CanTouch = false
		root.Transparency = 1
		root.Size = Vector3.one
		-- CARRY THE MODEL'S BAKED YAW, exactly as the server does when it stamps a
		-- template's Root. Models can be authored with a pivot yaw (±90°,
		-- 180°), and `cf` from GetBoundingBox is oriented to it. Dropping that rotation
		-- here leaves the ghost's pivot world-aligned while its geometry sits at the baked
		-- angle, so the follow lands the preview at (placementYaw + bakedYaw) — a quarter
		-- turn from both the green pad and the spot the server actually builds on.
		local _, srcYaw = cf:ToOrientation()
		local rootCF = CFrame.new(cf.Position.X, cf.Position.Y - size.Y / 2 + (cfg.yOffset or 0), cf.Position.Z)
			* CFrame.Angles(0, srcYaw, 0)
		if cfg.offsetCF then
			rootCF = rootCF * cfg.offsetCF:Inverse()
		end
		root.CFrame = rootCF
		root.Parent = model
		model.PrimaryPart = root
		labelAnchor = root
	end

	-- Invisible bounds part carries the footprint outline; the mover moves it too.
	local bounds = Instance.new("Part")
	bounds.Name = "Bounds"
	bounds.Anchored = true
	bounds.CanCollide = false
	bounds.CanQuery = false
	bounds.CanTouch = false
	bounds.Transparency = 1
	bounds.Size = size
	bounds.CFrame = cf
	bounds.Parent = model
	local outline = addOutline(bounds, cfg.validTint)

	local hl = addHighlight(model, cfg.validTint)

	if cfg.displayName then
		addLabel(labelAnchor or bounds, cfg.displayName, labelAnchor and (size.Y + 2) or 0)
	end

	local mover = buildMover(model, hl, outline, cfg)
	PlacementGhost.park(mover)
	return model, size, mover
end

-- Build a translucent box ghost (single part) — the fallback when the real
-- model can't be resolved client-side. Returns (part, size, mover).
function PlacementGhost.buildBox(size: Vector3, cfg: Config): (Part, Vector3, Mover)
	local part = Instance.new("Part")
	part.Name = "Ghost"
	part.Size = size
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.Transparency = 1
	part.Material = Enum.Material.SmoothPlastic
	part.TopSurface = Enum.SurfaceType.Smooth
	part.BottomSurface = Enum.SurfaceType.Smooth

	local hl = addHighlight(part, cfg.validTint)
	local outline = addOutline(part, cfg.validTint)
	if cfg.displayName then
		addLabel(part, cfg.displayName, 0)
	end

	local mover = buildMover(part, hl, outline, cfg)
	PlacementGhost.park(mover)
	return part, size, mover
end

-- Stash a freshly built ghost far under the map until the first move() aims it. A
-- clone starts life wherever its source model sits, so without this the player gets a
-- one-frame flash of the model standing wherever the asset happens to live.
function PlacementGhost.park(mover: Mover)
	mover.armed = false
	writePose(mover, CFrame.new(0, -10000, 0))
end

-- Aim the ghost: this is a TARGET, not a write. The heartbeat glides the preview there
-- (and runs the drop-in on the first call), so callers can keep gating this behind
-- "did the cursor actually move" without the animation stuttering.
function PlacementGhost.move(mover: Mover, pivotCF: CFrame)
	mover.targetCF = pivotCF
	if not mover.armed then
		-- First aim: snap the smoothed pose so the ghost falls in HERE rather than
		-- gliding up from the parking spot under the map.
		mover.armed = true
		mover.bornAt = os.clock()
		mover.renderCF = pivotCF
		mover.lastDisp = CFrame.new(0, -10000, 0)
		mover.tiltX, mover.tiltZ = 0, 0
		register(mover)
	end
end

-- Set validity: green = this spot works, red = it doesn't. The colour IS the placement
-- UI, so the fill, the highlight outline and the footprint box all take it — and the
-- transition is animated (crossfade + a white pop on green, a decaying shake on red)
-- so a flip registers even when the player is watching the cursor, not the model.
function PlacementGhost.setValid(mover: Mover, valid: boolean)
	if mover.valid == valid then return end
	mover.valid = valid
	local now = os.clock()
	if valid then
		mover.flashUntil = now + FLASH_TIME
	else
		mover.shakeUntil = now + SHAKE_TIME
	end
end

-- ── ground pad ────────────────────────────────────────────────────────────────
-- One flat rectangle on the deck under the ghost, in the validity colour. A tall model
-- hides its own base, so the pad is the only view of the rectangle the validity check
-- actually measures. Tall models use it; decor is small enough not to.
function PlacementGhost.setPad(mover: Mover, padCF: CFrame, sizeX: number, sizeZ: number)
	local p = mover.pad
	if not (p and p.Parent) then
		local part = Instance.new("Part")
		part.Name = PAD_NAME
		part.Anchored = true
		part.CanCollide = false
		part.CanQuery = false
		part.CanTouch = false
		part.Locked = true
		part.Material = Enum.Material.SmoothPlastic
		part.Transparency = 0.45
		part.Size = Vector3.new(1, PAD_H, 1)
		part.Parent = Workspace
		local box = Instance.new("SelectionBox")
		box.Adornee = part
		box.LineThickness = 0.05
		box.Transparency = 0.1
		box.Parent = part
		mover.pad = part
		mover.padBox = box
		p = part
	end
	p.Size = Vector3.new(sizeX, PAD_H, sizeZ)
	-- Held in the ghost's TARGET space, then replayed off its smoothed pose each frame,
	-- so pad and ghost glide together instead of the pad snapping ahead of the model.
	mover.padY = padCF.Position.Y + PAD_H / 2
	mover.padLocal = mover.targetCF:ToObjectSpace(padCF)
end

function PlacementGhost.clearPad(mover: Mover)
	clearPadInternal(mover)
end

-- ── teardown / confirm ────────────────────────────────────────────────────────

-- Kill the ghost and everything hanging off it. (Destroying the instance directly
-- still works — the heartbeat notices and cleans up — but this also takes the pad.)
function PlacementGhost.destroy(mover: Mover)
	unregister(mover)
	clearPadInternal(mover)
	if mover.instance and mover.instance.Parent then
		mover.instance:Destroy()
	end
end

-- Expanding ring on the deck: the "it landed" tell, at the footprint's own size.
-- Exported (PlacementGhost.playRing) because BuildFXController plays the same ring
-- when the SERVER's real model rises into the spot a moment later — the two effects
-- are one continuous action to the player, so they must be the same ring.
function PlacementGhost.playRing(at: Vector3, size: number, tint: Color3)
	local ring = Instance.new("Part")
	ring.Name = "__PlaceRing"
	ring.Anchored = true
	ring.CanCollide = false
	ring.CanQuery = false
	ring.CanTouch = false
	ring.Locked = true
	ring.Shape = Enum.PartType.Cylinder
	ring.Material = Enum.Material.Neon
	ring.Color = tint
	ring.Transparency = 0.25
	ring.Size = Vector3.new(0.2, size, size)
	-- A Cylinder part points along X, so stand it up to lie flat on the deck.
	ring.CFrame = CFrame.new(at) * CFrame.Angles(0, 0, math.rad(90))
	ring.Parent = Workspace

	task.spawn(function()
		local t0 = os.clock()
		while true do
			RunService.RenderStepped:Wait()
			if not ring.Parent then return end
			local p = (os.clock() - t0) / RING_TIME
			if p >= 1 then break end
			-- Ease out: fast punch outward, then it hangs and fades.
			local e = 1 - (1 - p) * (1 - p)
			local d = size * (1 + e * 1.1)
			ring.Size = Vector3.new(0.2, d, d)
			ring.Transparency = 0.25 + e * 0.75
		end
		ring:Destroy()
	end)
end

-- The confirm animation. Detaches the ghost from the follow and stamps it into the
-- deck — a quick press-down, a white flash and a shockwave ring — then destroys it,
-- by which time the server's real model has replicated in behind it. Without this the
-- ghost just blinks out and the build reads as a glitch rather than an action.
-- withRing defaults true. Decor passes FALSE: BuildFXController throws
-- the ring when the server's real model rises in a moment later, and two rings a fifth
-- of a second apart on the same spot reads as a stutter, not as impact. Keep it
-- for anything the server does not rebuild behind the ghost.
function PlacementGhost.playPlace(mover: Mover, withRing: boolean?)
	unregister(mover)
	local instance = mover.instance
	if not (instance and instance.Parent) or not mover.armed then
		-- Never aimed (or already gone): there is no pose to stamp, so just clean up.
		clearPadInternal(mover)
		if instance and instance.Parent then instance:Destroy() end
		return
	end

	-- Stamp on the TARGET, not the trailing render pose: this is the spot the server
	-- was actually told to build on, and the ghost must land on it. The catch-up is a
	-- fraction of a stud under a white flash — invisible.
	local base = mover.targetCF
	local ringSize = 0
	local ringAt = base.Position
	local pad = mover.pad
	if pad then
		ringSize = math.max(pad.Size.X, pad.Size.Z)
		ringAt = pad.Position
	end
	clearPadInternal(mover)
	if withRing ~= false and ringSize <= 0 then
		-- No pad (decor): size the ring off the ghost's own footprint.
		local bounds = instance:FindFirstChild("Bounds")
		if bounds and bounds:IsA("BasePart") then
			ringSize = math.max(bounds.Size.X, bounds.Size.Z)
		elseif instance:IsA("BasePart") then
			ringSize = math.max(instance.Size.X, instance.Size.Z)
		else
			ringSize = 6
		end
	end
	if withRing ~= false then
		PlacementGhost.playRing(ringAt, math.max(2, ringSize), mover.validTint)
	end

	local hl = mover.highlight
	local outline = mover.outline
	task.spawn(function()
		local t0 = os.clock()
		while true do
			RunService.RenderStepped:Wait()
			if not instance.Parent then return end
			local p = (os.clock() - t0) / PLACE_TIME
			if p >= 1 then break end
			-- One press down and back: sin gives the whole dip in a single term.
			local dip = -math.sin(p * math.pi) * 0.45
			local pose = base + Vector3.new(0, dip, 0)
			if mover.wobble then
				-- A wobble ghost lands on its side and rights itself: one full tip,
				-- damped out over the stamp.
				pose = pose * CFrame.Angles(0, 0, math.sin(p * math.pi * 2) * PLACE_ROCK * (1 - p))
			end
			writePose(mover, pose)
			if hl then
				hl.FillColor = mover.validTint:Lerp(WHITE, 1 - p)
				hl.OutlineColor = hl.FillColor
				hl.FillTransparency = 0.35 + p * 0.65
				hl.OutlineTransparency = p
			end
			if outline then
				outline.Transparency = math.min(1, p * 1.4)
			end
		end
		instance:Destroy()
	end)
end

return PlacementGhost
