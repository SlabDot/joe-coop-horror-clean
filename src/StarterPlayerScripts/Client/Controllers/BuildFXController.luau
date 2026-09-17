--!strict
--[[
	BuildFXController (client) — the BUILD-IN animation: the moment the server's real
	model appears on your plot, it DROPS IN FROM THE SKY, slams into the ground, throws
	dust and a shockwave ring, kicks the camera, and settles with two shrinking bounces.

	Why this exists as its own controller
	─────────────────────────────────────
	Placing something used to end like this: the ghost vanished, and a fraction of a
	second later a finished item was simply *there*. Nothing animated, because nothing
	could — the model is spawned by the server (DecorService), so the placement
	controller that ran the ghost never touches it and has already torn itself down by
	the time it replicates in.

	So the flow is split in two, and this is the second half:

	    confirm ──▶ PlacementGhost.playPlace   (the ghost stamps itself into the ground)
	            └─▶ BuildFXController:Expect   (…and the real item falls in on that spot)

	The handover is a POSITION, not a promise: :Expect(worldPos) says "something is
	about to appear near here — animate whatever shows up". That keeps this controller
	free of every placement path's specifics, and it means an item the server refuses
	simply never animates instead of leaving something half-played on screen.

	Why an expectation window at all, rather than animating everything new: the plot
	rebuilds its entire contents on join. Without the window, every rejoin would rain
	every placed item out of the sky at once.

	The shape of the drop
	─────────────────────
	    fall (0.30s, accelerating — it is FALLING, so it must speed up, not ease out)
	      → impact: ring + dust + camera kick + thud
	      → settle (0.30s): two shrinking bounces, so the thing lands with weight

	A ground shadow darkens under it the whole way down. That is the part that makes
	the fall read as height rather than as a model sliding down the screen — without it
	there is nothing to tell you where it is going to land.

	How the motion is done
	──────────────────────
	The parts are ANCHORED and server-owned, so the client can move them freely — the
	writes are local-only and the server never sees them — as long as we put every part
	back on EXACTLY the CFrame we found it on. That is why the original CFrames are
	captured up front and re-written verbatim on the last frame (and on bail-out), and
	why the whole thing is a translate: no pivots, no scaling, nothing that has to be
	recomputed to be undone.

	Unanchored parts are left alone. A placed item can carry a rig; dragging
	an unanchored part around by CFrame fights the physics that owns it.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local Debris = game:GetService("Debris")
local Workspace = game:GetService("Workspace")

local Sfx = require(ReplicatedStorage.Shared.Util.Sfx)
-- Maps is a pure shared resolver, so it is required DIRECTLY rather than pulled off the
-- ModuleLoader: this controller then has no load-order dependency on anything, and it
-- resolves the build root identically to DecorController (same call, same answer — the
-- two must never disagree about which plot is yours).
local Maps = require(ReplicatedStorage.Shared.Util.Maps)
local PlacementGhost = require(script.Parent:WaitForChild("PlacementGhost"))

local LocalPlayer = Players.LocalPlayer

local BuildFXController = {}

-- Folders the server parents freshly placed items into (DecorService getPlacedFolder).
local WATCH_FOLDERS = { "PlacedDecor" }

local FALL_TIME = 0.30 -- sky → ground
local SETTLE_TIME = 0.30 -- the bounces after it lands
local MATCH_RADIUS = 26 -- studs: how close a new model must be to the expected spot
local WINDOW = 8 -- seconds an expectation stays open (server round-trip + replication)
local SHAKE_RANGE = 160 -- studs: past this the camera kick is skipped entirely
local TINT = Color3.fromRGB(120, 255, 130) -- same green the ghost used to say "yes"

type Expectation = {
	pos: Vector3,
	radius: number,
	expires: number,
}

local pending: { Expectation } = {}
local hooks: { RBXScriptConnection } = {}
local animating: { [Instance]: boolean } = {}

-- ── impact dressing ───────────────────────────────────────────────────────────

-- A short, sharp camera kick. Shares the camera's `_ActiveShakeId` attribute with
-- PlotUnlockEffectController so two shakes can never drive the camera at once — the
-- newer one takes the attribute and the older one sees it change and stands down.
local function cameraKick(at: Vector3, intensity: number)
	local camera = Workspace.CurrentCamera
	if not camera then return end
	if (camera.CFrame.Position - at).Magnitude > SHAKE_RANGE then return end

	local startClock = os.clock()
	local id = "buildDrop_" .. tostring(startClock)
	camera:SetAttribute("_ActiveShakeId", id)

	local DURATION = 0.26
	local TRANSLATE_PEAK = 0.22 * intensity
	local ROT_PEAK = math.rad(0.5) * intensity

	local conn: RBXScriptConnection
	conn = RunService.RenderStepped:Connect(function()
		if camera:GetAttribute("_ActiveShakeId") ~= id then
			conn:Disconnect()
			return
		end
		local elapsed = os.clock() - startClock
		local t = elapsed / DURATION
		if t >= 1 then
			conn:Disconnect()
			if camera:GetAttribute("_ActiveShakeId") == id then
				camera:SetAttribute("_ActiveShakeId", nil)
			end
			return
		end
		local decay = (1 - t) * (1 - t)
		local freq = elapsed * 34
		camera.CFrame = camera.CFrame
			* CFrame.new(
				math.sin(freq * 1.1 + 0.3) * TRANSLATE_PEAK * decay,
				math.sin(freq * 1.7 + 1.1) * TRANSLATE_PEAK * decay,
				math.sin(freq * 1.3 + 2.0) * TRANSLATE_PEAK * decay
			)
			* CFrame.Angles(
				math.sin(freq * 1.9 + 0.8) * ROT_PEAK * decay,
				math.sin(freq * 2.3 + 1.7) * ROT_PEAK * decay,
				math.sin(freq * 2.1 + 2.4) * ROT_PEAK * decay
			)
	end)
end

-- One burst of dust kicked outward along the ground. A one-shot emitter on a throwaway
-- anchored part, :Emit'd once and left to Debris — nothing to clean up by hand, and
-- nothing that can outlive the effect if the model is dismantled underneath it.
local function dustBurst(at: Vector3, spread: number)
	local host = Instance.new("Part")
	host.Name = "__BuildDust"
	host.Anchored = true
	host.CanCollide = false
	host.CanQuery = false
	host.CanTouch = false
	host.Locked = true
	host.Transparency = 1
	host.Size = Vector3.one
	host.CFrame = CFrame.new(at)
	host.Parent = Workspace

	local emitter = Instance.new("ParticleEmitter")
	emitter.Texture = "rbxasset://textures/particles/smoke_main.dds"
	emitter.Color = ColorSequence.new(Color3.fromRGB(214, 205, 187))
	emitter.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.35),
		NumberSequenceKeypoint.new(0.6, 0.7),
		NumberSequenceKeypoint.new(1, 1),
	})
	emitter.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, math.max(1.5, spread * 0.18)),
		NumberSequenceKeypoint.new(1, math.max(3, spread * 0.4)),
	})
	emitter.Lifetime = NumberRange.new(0.35, 0.7)
	emitter.Speed = NumberRange.new(spread * 0.5, spread * 0.9)
	emitter.SpreadAngle = Vector2.new(180, 180)
	emitter.Rotation = NumberRange.new(0, 360)
	emitter.RotSpeed = NumberRange.new(-60, 60)
	emitter.Drag = 6 -- so it puffs out and stops, instead of drifting off
	emitter.Acceleration = Vector3.new(0, -8, 0)
	emitter.Rate = 0
	emitter.Enabled = false
	emitter.Parent = host
	emitter:Emit(math.clamp(math.floor(spread * 1.6), 12, 40))

	Debris:AddItem(host, 1.5)
end

-- The circle of shade the falling model throws on the ground: it is the ONLY thing
-- telling you where the drop is going to land, and it darkens and tightens as the
-- model closes in. Returned so the caller can drive and then dispose of it.
local function makeShadow(at: Vector3, size: number): BasePart
	local p = Instance.new("Part")
	p.Name = "__BuildShadow"
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.Locked = true
	p.Shape = Enum.PartType.Cylinder
	p.Material = Enum.Material.SmoothPlastic
	p.Color = Color3.fromRGB(0, 0, 0)
	p.Transparency = 1
	p.Size = Vector3.new(0.05, size, size)
	-- A Cylinder part points along X, so stand it up to lie flat on the ground.
	p.CFrame = CFrame.new(at) * CFrame.Angles(0, 0, math.rad(90))
	p.Parent = Workspace
	return p
end

-- ── the drop ──────────────────────────────────────────────────────────────────

local function dropIn(model: Model, retried: boolean?)
	if animating[model] then return end

	local parts: { BasePart } = {}
	local origin: { CFrame } = {}
	for _, d in ipairs(model:GetDescendants()) do
		if d:IsA("BasePart") and d.Anchored then
			table.insert(parts, d)
			table.insert(origin, d.CFrame)
		end
	end
	if #parts == 0 then
		-- Nothing to move yet. The model normally replicates in as a whole unit, which is
		-- why this runs synchronously with ChildAdded (a deferred start would show one
		-- frame of the finished item sitting there before it jumped into the sky) — but on
		-- a slow connection the descendants can trail the model by a frame, so give it one.
		if not retried then
			task.defer(function()
				if model.Parent then dropIn(model, true) end
			end)
		end
		return
	end

	local ok, cf, size = pcall(function()
		return model:GetBoundingBox()
	end)
	if not ok or typeof(size) ~= "Vector3" then return end
	local height = math.max(size.Y, 1)
	local footprint = math.max(size.X, size.Z)
	local groundY = cf.Position.Y - size.Y / 2
	local landing = Vector3.new(cf.Position.X, groundY, cf.Position.Z)

	-- Tall things fall from higher up, but within limits: too low and there is no drop
	-- to see, too high and the model is off-screen for most of the animation.
	local dropHeight = math.clamp(height * 1.3, 14, 34)
	-- The bounce scales with the thing that landed, so a lamp post ticks and a coaster
	-- thuds — but never so much that the second bounce looks like a second placement.
	local bounce = math.clamp(height * 0.09, 0.3, 1.5)
	local shadowSize = math.max(2, footprint * 0.95)

	animating[model] = true

	local shadow = makeShadow(Vector3.new(landing.X, groundY + 0.06, landing.Z), shadowSize)

	-- Flash the silhouette on the way down so the eye tracks it, and again on impact.
	local hl = Instance.new("Highlight")
	hl.Name = "__BuildFlash"
	hl.FillColor = TINT
	hl.OutlineColor = TINT
	hl.FillTransparency = 0.75
	hl.OutlineTransparency = 0.4
	hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
	hl.Adornee = model
	hl.Parent = model

	local scratch = table.create(#parts)

	local function writeOffset(offset: number): boolean
		for i = 1, #parts do
			scratch[i] = origin[i] + Vector3.new(0, offset, 0)
		end
		return (pcall(function()
			Workspace:BulkMoveTo(parts, scratch, Enum.BulkMoveMode.FireCFrameChanged)
		end))
	end

	local function finish()
		-- Put every part back on the exact CFrame it replicated in on. This is the whole
		-- safety contract of animating server-owned geometry from the client, so it runs
		-- under a pcall and clears the flag either way: a part destroyed mid-drop (the
		-- Dismantle tool) must not be able to strand the rest of the model in the air.
		if model.Parent then
			pcall(function()
				Workspace:BulkMoveTo(parts, origin, Enum.BulkMoveMode.FireCFrameChanged)
			end)
		end
		if hl.Parent then hl:Destroy() end
		if shadow.Parent then shadow:Destroy() end
		animating[model] = nil
	end

	local function abandon()
		-- Model gone mid-animation (dismantled, streamed out): nothing to put back, but
		-- our own scaffolding still has to go.
		if hl.Parent then hl:Destroy() end
		if shadow.Parent then shadow:Destroy() end
		animating[model] = nil
	end

	-- Get it into the sky THIS frame, before anything renders it standing on the ground.
	if not writeOffset(dropHeight) then
		finish()
		return
	end

	task.spawn(function()
		-- ── fall ──────────────────────────────────────────────────────────────
		local t0 = os.clock()
		while true do
			RunService.RenderStepped:Wait()
			if not model.Parent then
				abandon()
				return
			end
			local p = (os.clock() - t0) / FALL_TIME
			if p >= 1 then break end
			-- Squared, not eased: a falling object ACCELERATES. An ease-out here is the
			-- single thing that makes a drop look like a UI animation instead of weight.
			if not writeOffset(dropHeight * (1 - p * p)) then break end
			hl.FillTransparency = 0.75 - p * 0.25
			-- Shadow tightens and darkens as it closes in — the height cue for the drop.
			local tight = shadowSize * (1 - 0.25 * p)
			shadow.Size = Vector3.new(0.05, tight, tight)
			shadow.Transparency = 1 - 0.55 * p
		end

		if not model.Parent then
			abandon()
			return
		end

		-- ── impact ────────────────────────────────────────────────────────────
		writeOffset(0)
		PlacementGhost.playRing(Vector3.new(landing.X, groundY + 0.1, landing.Z), math.max(2, footprint), TINT)
		dustBurst(Vector3.new(landing.X, groundY + 0.4, landing.Z), math.max(3, footprint * 0.6))
		cameraKick(landing, math.clamp(height / 12, 0.5, 1.6))
		Sfx.PlayAt("Impact", landing)
		hl.FillTransparency = 0.25

		-- ── settle ────────────────────────────────────────────────────────────
		local t1 = os.clock()
		while true do
			RunService.RenderStepped:Wait()
			if not model.Parent then
				abandon()
				return
			end
			local u = (os.clock() - t1) / SETTLE_TIME
			if u >= 1 then break end
			-- Two shrinking hops: |sin| gives the bounce shape, (1-u)^2 kills it fast.
			local decay = (1 - u) * (1 - u)
			if not writeOffset(math.abs(math.sin(u * math.pi * 2)) * bounce * decay) then break end
			hl.FillTransparency = 0.25 + u * 0.75
			hl.OutlineTransparency = 0.4 + u * 0.6
			shadow.Transparency = 0.45 + u * 0.55
		end
		finish()
	end)
end

-- ── matching new models to an expectation ─────────────────────────────────────

local function consume(model: Model)
	if #pending == 0 or animating[model] then return end
	local ok, pivot = pcall(function()
		return model:GetPivot().Position
	end)
	if not ok then return end
	local now = os.clock()
	for i = #pending, 1, -1 do
		local e = pending[i]
		if now > e.expires then
			table.remove(pending, i)
		elseif (Vector3.new(pivot.X, e.pos.Y, pivot.Z) - e.pos).Magnitude <= e.radius then
			table.remove(pending, i)
			dropIn(model)
			return
		end
	end
end

local function onChildAdded(child: Instance)
	if child:IsA("Model") then
		consume(child) -- synchronous on purpose: see the retry note in dropIn
	end
end

local function unhook()
	for _, c in ipairs(hooks) do
		c:Disconnect()
	end
	table.clear(hooks)
end

-- Hook every folder the server builds into, on both the build root and the plot above
-- it (the ground plot IS the build root; a plot with a separate build root holds it).
local function hook()
	unhook()
	local root = Maps.OwnedBuildRoot(LocalPlayer.UserId)
	if not root then return end

	local containers = { root }
	if root.Parent and root.Parent ~= Workspace then table.insert(containers, root.Parent) end

	for _, container in ipairs(containers) do
		-- The folders are created lazily by the server on the first build, so watch the
		-- container itself too: the very first item a player places arrives WITH its
		-- PlacedDecor folder, and hooking only what already exists would miss it.
		table.insert(hooks, container.ChildAdded:Connect(function(child)
			if child:IsA("Folder") and table.find(WATCH_FOLDERS, child.Name) then
				table.insert(hooks, child.ChildAdded:Connect(onChildAdded))
				for _, existing in ipairs(child:GetChildren()) do
					onChildAdded(existing)
				end
			end
		end))
		for _, name in ipairs(WATCH_FOLDERS) do
			local folder = container:FindFirstChild(name)
			if folder then
				table.insert(hooks, folder.ChildAdded:Connect(onChildAdded))
			end
		end
	end
end

-- ── Public API ────────────────────────────────────────────────────────────────

--[[
	"Something is about to be built at `worldPos` — animate whatever turns up there."
	Called by the placement controllers the instant they fire their Place packet, so the
	ghost's stamp and the real model's drop read as one action. Harmless if the server
	says no: the expectation just times out.
]]
function BuildFXController:Expect(worldPos: Vector3, radius: number?)
	table.insert(pending, {
		pos = worldPos,
		radius = radius or MATCH_RADIUS,
		expires = os.clock() + WINDOW,
	})
	hook() -- (re)bind: the plot's folders may not have existed until this very build
end

function BuildFXController:Init() end

function BuildFXController:Start()
	-- The plot doesn't exist yet at ignite (it streams in after the join handshake), so
	-- the hooks are bound on the first :Expect. Nothing to do here but stay quiet: with
	-- no expectation pending, a new model animates nothing, which is exactly what a
	-- rejoin's whole-plot rebuild should do.
end

return BuildFXController
