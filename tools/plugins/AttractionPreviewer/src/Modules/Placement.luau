--!nonstrict
--[[
	Placement — "preview how it will look placed down".

	The staged clone is dropped at (0, 12, -200) with nothing under it, so an attraction
	is judged floating in a void: you can't tell whether it reads at the right scale,
	whether it sits ON the deck or hovers, or how much of the plot it eats. This module
	puts it in context.

	Everything here matches the SHIPPED seating rules rather than approximating them
	(see AttractionService._ensureTemplates):
	  * the runtime bakes a base-centred Root at cf.Position - (0, size.Y/2, 0) and
	    PivotTos that onto the deck — so "placed down" means the model's bounding-box
	    BOTTOM sits exactly on the deck surface. That Y is where the ground plane goes.
	  * the placement rectangle is FootprintX/FootprintZ (falling back to size.X/size.Z),
	    which is what PlotService:ClassifyPlacement tests against the Open/Covered build
	    zones and what the guest navmesh wall frame is built from.

	None of this is ever saved: it all parents under the stage folder and dies with
	Stage.clear(). Lighting is the ONE global it touches, so it snapshots ClockTime and
	Brightness on the first change and restores them on clear/unload — leaking a modified
	Lighting into the author's place would be a real edit to their file.

	Layer 4: Const, State, Stage, Bus (+ Rig, lower layer, for the reference dummy).
--]]

local Workspace = game:GetService("Workspace")
local Lighting  = game:GetService("Lighting")
local RunService = game:GetService("RunService")

local Const = require(script.Parent.Const)
local Bus   = require(script.Parent.Bus)
local State = require(script.Parent.State)
local Rig   = require(script.Parent.Rig)
local Stage = require(script.Parent.Stage)

local Placement = {}

local GROUND_COLOR   = Color3.fromRGB(196, 168, 128)
local BACKDROP_DECK  = Color3.fromRGB(168, 140, 104)
local BACKDROP_GRID  = Color3.fromRGB(78, 82, 92)
local FOOT_EXPLICIT  = Color3.fromRGB(90, 200, 255)  -- authored FootprintX/Z
local FOOT_DERIVED   = Color3.fromRGB(255, 175, 60)  -- implicit, taken from the bounds

local GROUND_MARGIN = 8 -- studs of deck visible past the model on every side

------------------------------------------------------------------------
-- Scaffolding container
------------------------------------------------------------------------
-- One folder for all of it, so nothing collides with the staged model's own descendants
-- and a query for preview rigs can never pick a ground plane up.
local function holder(create)
	local f = Stage.folder(create)
	if not f then return nil end
	local g = f:FindFirstChild(Const.GROUND_NAME)
	if not g and create then
		g = Instance.new("Folder")
		g.Name = Const.GROUND_NAME
		g.Parent = f
	end
	return g
end

local function killPiece(name)
	local g = holder(false)
	local p = g and g:FindFirstChild(name)
	if p then p:Destroy() end
end

local function newPart(name, parent)
	local p = Instance.new("Part")
	p.Name = name
	p.Anchored = true
	p.CanCollide = false
	p.CanQuery = false
	p.CanTouch = false
	p.Locked = true -- so a drag-select of the attraction never grabs the scenery
	p.Massless = true
	p.CastShadow = false
	p.TopSurface = Enum.SurfaceType.Smooth
	p.BottomSurface = Enum.SurfaceType.Smooth
	p.Parent = parent
	return p
end

-- Bounding box of the staged model, plus the Y the runtime would seat it at.
local function bounds()
	local m = State.stagedModel
	if not m then return nil end
	local ok, cf, size = pcall(function() return m:GetBoundingBox() end)
	if not (ok and typeof(cf) == "CFrame" and typeof(size) == "Vector3") then return nil end
	return { cf = cf, size = size, baseY = cf.Position.Y - size.Y / 2 }
end

------------------------------------------------------------------------
-- Ground plane
------------------------------------------------------------------------
-- A slab whose TOP face is exactly the model's bounding-box bottom, i.e. physically the
-- same seating the runtime gives it on the deck.
function Placement.setGround(on)
	-- The flag is the author's INTENT, kept separate from the piece itself: Stage.load wipes
	-- the scaffolding with the rest of the stage, and StagePanel.refresh rebuilds whatever
	-- these flags say should exist — so the preview context survives flipping attractions.
	State.previewGround = on and true or nil
	if not on then
		killPiece("Ground")
		State.ground = nil
		return
	end
	local b = bounds()
	if not b then Bus.setStatus("Load an attraction before turning ground on.", "warn"); return end
	killPiece("Ground")
	local g = holder(true)
	local p = newPart("Ground", g)
	p.Size = Vector3.new(b.size.X + GROUND_MARGIN * 2, 1, b.size.Z + GROUND_MARGIN * 2)
	p.Material = Enum.Material.WoodPlanks
	p.Color = GROUND_COLOR
	p.CFrame = CFrame.new(b.cf.Position.X, b.baseY - 0.5, b.cf.Position.Z)
	State.ground = p
	Bus.setStatus("Ground on — the model's base sits on it exactly as it will on the deck.", "ok")
end

------------------------------------------------------------------------
-- Backdrop
------------------------------------------------------------------------
-- A larger plane UNDER the ground slab: "Deck" reads like the ship, "Grid" is a studded
-- reference surface for eyeballing how much plot the ride eats.
function Placement.setBackdrop(mode)
	mode = mode or "None"
	killPiece("Backdrop")
	State.backdrop = (mode ~= "None") and mode or nil
	if mode == "None" then return end
	local b = bounds()
	if not b then Bus.setStatus("Load an attraction before setting a backdrop.", "warn"); return end
	local g = holder(true)
	local p = newPart("Backdrop", g)
	local span = math.max(b.size.X, b.size.Z) * 3 + 40
	p.Size = Vector3.new(span, 1, span)
	if mode == "Grid" then
		p.Material = Enum.Material.Metal
		p.Color = BACKDROP_GRID
		-- Studs give a free 1-stud-per-pip ruler for reading footprint size off the plane.
		p.TopSurface = Enum.SurfaceType.Studs
	else
		p.Material = Enum.Material.WoodPlanks
		p.Color = BACKDROP_DECK
	end
	-- Sits a hair below the ground slab so the two never z-fight.
	p.CFrame = CFrame.new(b.cf.Position.X, b.baseY - 1.55, b.cf.Position.Z)
	Bus.setStatus("Backdrop: " .. mode, "info")
end

------------------------------------------------------------------------
-- Footprint rectangle
------------------------------------------------------------------------
-- The actual placement rectangle the game tests against the build zones. Explicit
-- FootprintX/Z is authored data; when it's absent the runtime falls back to the bounding
-- box, so the outline is tinted differently to say so — an author seeing "derived from
-- bounds" knows the footprint is implicit, which is itself worth surfacing.
function Placement.setFootprint(on)
	State.previewFootprint = on and true or nil -- intent flag; see setGround
	if not on then
		killPiece("Footprint")
		return
	end
	local b = bounds()
	if not b then Bus.setStatus("Load an attraction before showing the footprint.", "warn"); return end
	killPiece("Footprint")

	local m = State.stagedModel
	local ax, az = m:GetAttribute("FootprintX"), m:GetAttribute("FootprintZ")
	local explicit = (typeof(ax) == "number" and ax > 0) and (typeof(az) == "number" and az > 0)
	local fx = (typeof(ax) == "number" and ax > 0) and ax or b.size.X
	local fz = (typeof(az) == "number" and az > 0) and az or b.size.Z
	local col = explicit and FOOT_EXPLICIT or FOOT_DERIVED

	local g = holder(true)
	local model = Instance.new("Model")
	model.Name = "Footprint"
	model.Parent = g

	local y = b.baseY + 0.06 -- just clear of the ground slab
	local t = 0.25           -- edge thickness
	local cx, cz = b.cf.Position.X, b.cf.Position.Z
	local edges = {
		{ Vector3.new(fx, 0.08, t), Vector3.new(cx, y, cz - fz / 2) },
		{ Vector3.new(fx, 0.08, t), Vector3.new(cx, y, cz + fz / 2) },
		{ Vector3.new(t, 0.08, fz), Vector3.new(cx - fx / 2, y, cz) },
		{ Vector3.new(t, 0.08, fz), Vector3.new(cx + fx / 2, y, cz) },
	}
	local first
	for i, e in ipairs(edges) do
		local p = newPart("Edge" .. i, model)
		p.Size = e[1]
		p.CFrame = CFrame.new(e[2])
		p.Material = Enum.Material.Neon
		p.Color = col
		p.Transparency = 0.2
		first = first or p
	end
	model.PrimaryPart = first

	local bb = Instance.new("BillboardGui")
	bb.Size = UDim2.fromOffset(150, 30)
	bb.AlwaysOnTop = true
	bb.StudsOffset = Vector3.new(0, 1.4, 0)
	bb.Parent = first
	local tl = Instance.new("TextLabel")
	tl.Size = UDim2.fromScale(1, 1)
	tl.BackgroundTransparency = 1
	tl.TextColor3 = col
	tl.Font = Enum.Font.GothamBold
	tl.TextSize = 12
	tl.Text = explicit
		and ("%.4g x %.4g"):format(fx, fz)
		or ("%.4g x %.4g\nderived from bounds"):format(fx, fz)
	tl.Parent = bb

	Bus.setStatus(("Footprint %.4g x %.4g studs%s"):format(fx, fz, explicit and "" or " (derived from bounds — no FootprintX/Z authored)"),
		explicit and "ok" or "warn")
end

------------------------------------------------------------------------
-- Human scale reference
------------------------------------------------------------------------
-- A default R15 avatar standing beside the model. This is the fastest way to judge
-- whether an attraction reads at the right scale — numbers in studs don't.
function Placement.setScaleRef(on)
	State.previewScaleRef = on and true or nil -- intent flag; see setGround
	if not on then
		killPiece("ScaleRef")
		return
	end
	local b = bounds()
	if not b then Bus.setStatus("Load an attraction before adding the scale reference.", "warn"); return end
	killPiece("ScaleRef")
	local dummy = Rig.makeDummy()
	if not dummy then Bus.setStatus("Couldn't build a reference avatar.", "error"); return end
	dummy.Name = "ScaleRef"
	for _, d in ipairs(dummy:GetDescendants()) do
		if d:IsA("BasePart") then
			d.Anchored = true
			d.CanCollide = false
			d.CanQuery = false
			d.Locked = true
			d.CastShadow = false
		end
	end
	local hum = dummy:FindFirstChildOfClass("Humanoid")
	-- Edit mode won't simulate it, but an active state machine on a plugin-spawned rig
	-- still burns CPU for nothing.
	if hum then pcall(function() hum:SetStateEnabled(Enum.HumanoidStateType.Physics, false) end) end
	dummy.Parent = holder(true)

	-- Stand it just off the model's +X side, feet on the same plane the model sits on,
	-- facing the attraction so it reads as a player walking up to it.
	local ok, dcf, dsize = pcall(function() return dummy:GetBoundingBox() end)
	local half = (ok and typeof(dsize) == "Vector3") and dsize.Y / 2 or 3
	local pos = Vector3.new(b.cf.Position.X + b.size.X / 2 + 3, b.baseY + half, b.cf.Position.Z)
	pcall(function()
		dummy:PivotTo(CFrame.lookAt(pos, Vector3.new(b.cf.Position.X, pos.Y, b.cf.Position.Z)))
	end)
	if ok and dcf then
		-- PivotTo lands the PIVOT, which isn't the feet on a rig with no PrimaryPart, so
		-- correct with the measured bounding box afterwards.
		local nowOk, nowCF, nowSize = pcall(function() return dummy:GetBoundingBox() end)
		if nowOk and typeof(nowSize) == "Vector3" then
			local feet = nowCF.Position.Y - nowSize.Y / 2
			pcall(function() dummy:PivotTo(dummy:GetPivot() + Vector3.new(0, b.baseY - feet, 0)) end)
		end
	end
	Bus.setStatus("Scale reference on — a default avatar for size comparison.", "ok")
end

------------------------------------------------------------------------
-- Reapply after a stage swap
------------------------------------------------------------------------
-- Rebuild whatever scaffolding the intent flags say should exist but a Stage.load wiped.
-- Idempotent and cheap: pieces that already exist are left alone, so this is safe to call
-- from every panel refresh. Goes through the same setters as the toggles so the pieces
-- can't drift from what a hand-toggle builds (their status lines do replace "Loaded <ride>"
-- in the footer — a fair trade for the context following you between rides).
function Placement.reapply()
	if not State.stagedModel then return end
	local g = holder(false)
	local function missing(name) return not (g and g:FindFirstChild(name)) end
	local rebuilt = false
	if State.previewGround and missing("Ground") then Placement.setGround(true); rebuilt = true end
	if State.previewFootprint and missing("Footprint") then Placement.setFootprint(true); rebuilt = true end
	if State.previewScaleRef and missing("ScaleRef") then Placement.setScaleRef(true); rebuilt = true end
	if State.backdrop and missing("Backdrop") then Placement.setBackdrop(State.backdrop); rebuilt = true end
	return rebuilt
end

------------------------------------------------------------------------
-- Camera
------------------------------------------------------------------------
-- Preset views. "Eye" is the one that matters most: player eye height looking at the
-- ride, i.e. the view the game actually gives.
local PRESETS = {
	Front = Vector3.new(0, 0.35, 1),
	Back  = Vector3.new(0, 0.35, -1),
	Left  = Vector3.new(-1, 0.35, 0),
	Right = Vector3.new(1, 0.35, 0),
	Top   = Vector3.new(0.01, 1, 0.01),
	Iso   = Vector3.new(0.8, 0.6, 0.8),
}

function Placement.focus(preset)
	local cam = Workspace.CurrentCamera
	local b = bounds()
	if not (cam and b) then Bus.setStatus("Load an attraction first.", "warn"); return end
	local centre = b.cf.Position
	local dist = math.clamp(b.size.Magnitude * 0.9, 12, 120)

	if preset == "Eye" then
		-- Player eye height (~5 studs above the deck), standing back far enough that the
		-- whole ride fits — this is what the attraction has to read well from.
		local eye = Vector3.new(centre.X, b.baseY + 5, centre.Z + math.max(b.size.Z, b.size.X) * 0.9 + 8)
		cam.CFrame = CFrame.lookAt(eye, Vector3.new(centre.X, b.baseY + 4, centre.Z))
		Bus.setStatus("View: Eye (player height)", "info")
		return
	end

	local dir = PRESETS[preset] or PRESETS.Iso
	cam.CFrame = CFrame.lookAt(centre + dir.Unit * dist, centre)
	Bus.setStatus("View: " .. tostring(preset), "info")
end

------------------------------------------------------------------------
-- Orbit
------------------------------------------------------------------------
-- Slow auto-orbit, so an attraction can be judged from every side without dragging the
-- viewport. Purely a camera move — nothing in the world is touched.
local ORBIT_SPEED = math.rad(18) -- degrees/sec

function Placement.orbit(on)
	if State.orbitConn then
		State.orbitConn:Disconnect()
		State.orbitConn = nil
	end
	if not on then return end
	local b = bounds()
	local cam = Workspace.CurrentCamera
	if not (b and cam) then Bus.setStatus("Load an attraction before orbiting.", "warn"); return end
	local centre = b.cf.Position
	local dist = math.clamp(b.size.Magnitude * 0.9, 12, 120)
	local height = b.baseY + math.max(b.size.Y * 0.7, 4)
	local angle = 0
	State.orbitConn = RunService.Heartbeat:Connect(function(dt)
		local c = Workspace.CurrentCamera
		if not c then return end
		angle += ORBIT_SPEED * dt
		local pos = centre + Vector3.new(math.cos(angle) * dist, 0, math.sin(angle) * dist)
		c.CFrame = CFrame.lookAt(Vector3.new(pos.X, height, pos.Z), centre)
	end)
	Bus.setStatus("Orbit on.", "info")
end

------------------------------------------------------------------------
-- Lighting
--
-- The one global this module touches. The snapshot is taken on the FIRST change only, so
-- repeated scrubs can't overwrite it with an already-modified value, and restore is
-- idempotent — Stage.clear() and plugin.Unloading both call it.
------------------------------------------------------------------------
local savedClock, savedBrightness = nil, nil

function Placement.setTime(hour)
	local h = math.clamp(tonumber(hour) or 14, 0, 24)
	if savedClock == nil then
		savedClock = Lighting.ClockTime
		savedBrightness = Lighting.Brightness
	end
	Lighting.ClockTime = h
	-- Night needs a nudge of ambient brightness or the preview is unreadably dark, which
	-- tells the author nothing about the attraction.
	local night = (h < 6 or h > 18)
	Lighting.Brightness = night and math.max(savedBrightness or 2, 2.5) or (savedBrightness or 2)
	Bus.setStatus(("Time %02d:%02d"):format(math.floor(h), math.floor((h % 1) * 60)), "info")
end

function Placement.restoreLighting()
	if savedClock == nil then return end
	pcall(function()
		Lighting.ClockTime = savedClock
		Lighting.Brightness = savedBrightness
	end)
	savedClock, savedBrightness = nil, nil
end

------------------------------------------------------------------------
-- Teardown
--
-- Stage is L3 and can't require this module, so the teardown is registered rather than
-- called: clearing the stage destroys the folder (taking ground/backdrop/footprint/
-- scale-ref with it) and this hook kills the two things that live outside it — the orbit
-- connection and the Lighting override.
------------------------------------------------------------------------
Stage.onClear(function()
	if State.orbitConn then
		State.orbitConn:Disconnect()
		State.orbitConn = nil
	end
	-- The part died with the stage folder; a dangling reference here would read as
	-- "ground is on" to anything testing State.ground ~= nil. The INTENT flags
	-- (previewGround & co.) deliberately survive — they're what reapply() rebuilds from.
	State.ground = nil
	Placement.restoreLighting()
end)

return Placement
