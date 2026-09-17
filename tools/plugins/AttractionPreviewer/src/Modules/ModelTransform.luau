--!nonstrict
--[[
	ModelTransform — moving and rotating the WHOLE staged attraction.

	Transform edits one performer; this edits the ride. The two are deliberately separate
	modules because they answer to completely different rules at save time, and conflating
	them would hide the single most important fact in this file:

	  * TRANSLATION IS PREVIEW-ONLY. AttractionService._ensureTemplates re-roots every
	    template before it seats it:
	        local cf, size = template:GetBoundingBox()
	        rootPart.CFrame = CFrame.new(cf.Position - Vector3.new(0, size.Y / 2, 0))
	    The root is placed at the bounding-box centre in X/Z and the bounding-box BOTTOM in
	    Y, then PivotTo'd onto the deck slot. Any uniform offset the author bakes into the
	    source is normalised straight back out — three models with wildly different pivots
	    all seat with their lowest geometry at exactly 0.00 on the deck. So nudging the model
	    up/down/sideways changes how it reads on the PREVIEW STAGE and nothing else, and
	    Persist deliberately never writes it back.
	  * ROTATION IS REAL. That same rootPart.CFrame is built with CFrame.new(position) —
	    identity rotation — so the model's own yaw relative to its root survives the bake and
	    DOES change which way the ride faces in game. Several authored models carry an odd
	    pivot yaw for no reason (Karaoke Lounge -122 deg, Giant Roller Coaster -45 deg).

	Every status string here restates that split, because the worst outcome this module can
	produce is an author nudging Y for ten minutes chasing a change that can never happen.

	Layer 4: Const, State, Bus (+ Stage, layer 3, for the stage-spot contract). It never
	writes to the source model — Persist reads the rotation delta back out at save time.
--]]

local Const = require(script.Parent.Const)
local State = require(script.Parent.State)
local Bus   = require(script.Parent.Bus)

local ModelTransform = {}

-- Where Stage.load parks the clone, and the zero point both the move and the turn are
-- measured against. Its rotation is IDENTITY, which is what keeps the rotation side of this
-- module stateless: the staged model's pivot rotation, read at any moment, IS the author's
-- rotation delta.
--
-- Shared via Const rather than repeated here — it used to be a second copy of the literal in
-- this file, which is a silent-corruption trap now that the delta is measured against it:
-- if the two drifted, every save would bake in the difference as a bogus offset.
local STAGE_SPOT = Const.STAGE_ORIGIN

-- Below this the rotation reads as "the author didn't rotate anything", so Persist can
-- treat an ordinary save of an unrotated model as a no-op instead of churning the asset.
local ROT_EPSILON = math.rad(0.01)

local AXIS = { X = Vector3.new(1, 0, 0), Y = Vector3.new(0, 1, 0), Z = Vector3.new(0, 0, 1) }

-- Said once, quoted everywhere: authors do not read module comments, they read the status
-- line after they click a button.
local PREVIEW_NOTE = "preview only — the game re-seats the model on the deck, so position is never saved"
local SHIPS_NOTE   = "this DOES change the ride's facing in game — Save writes it"

------------------------------------------------------------------------
-- Basics
------------------------------------------------------------------------
function ModelTransform.available()
	local m = State.stagedModel
	return (m ~= nil and m.Parent ~= nil)
end

local function needModel(what)
	if ModelTransform.available() then return State.stagedModel end
	Bus.setStatus(("Nothing to %s — load an attraction first."):format(what), "warn")
	return nil
end

local function yawOf(cf)
	local _, ry = cf:ToOrientation()
	return math.deg(ry)
end

-- Rotate the whole model by `rot` about the WORLD point `centre`. Rotating about the
-- model's own pivot is the tempting one-liner and it is wrong: plenty of these models have
-- their pivot parked out at a corner, so the ride swings across the stage instead of
-- turning on the spot, which reads as a bug and sends the author hunting for an undo.
local function rotateAbout(model, rot, centre)
	local about = CFrame.new(centre) * rot * CFrame.new(-centre)
	pcall(function() model:PivotTo(about * model:GetPivot()) end)
end

local function boundsCentre(model)
	local ok, cf = pcall(function() return model:GetBoundingBox() end)
	if ok and typeof(cf) == "CFrame" then return cf.Position end
	return model:GetPivot().Position
end

------------------------------------------------------------------------
-- Reading the pose
------------------------------------------------------------------------
function ModelTransform.get()
	local m = State.stagedModel
	if not m then return nil end
	local cf = m:GetPivot()
	local src = State.sourceModel
	return {
		x = cf.Position.X, y = cf.Position.Y, z = cf.Position.Z,
		-- Delta, not an absolute: the staging spot's rotation is identity (see STAGE_SPOT),
		-- so this is exactly how far the author has turned the ride this session.
		yaw = yawOf(cf),
		-- What is on the asset right now, i.e. what the game currently ships.
		srcYaw = src and yawOf(src:GetPivot()) or 0,
	}
end

-- How much of the staged rotation a save has ALREADY baked into the source, so hitting Save
-- twice without reloading can't apply the same turn twice and leave the ride at double the
-- angle the author dialled in. Keyed to the model instance: Stage.load/clear swap that out,
-- which re-arms the baseline for free and means nothing here can go stale.
-- The baseline is the FULL staged pose (position + rotation), not just rotation, because both
-- are saved now. It starts at Const.STAGE_ORIGIN — where Stage.load parks the clone — so a
-- freshly loaded, untouched model reports a zero delta and an ordinary Save writes nothing.
local appliedFor, appliedPose = nil, Const.STAGE_ORIGIN

local function baseline(model)
	if appliedFor ~= model then
		appliedFor, appliedPose = model, Const.STAGE_ORIGIN
	end
	return appliedPose
end

-- The rotation Persist still has to bake into the source. Exported for Persist alone, so
-- the "staged pivot rotation IS the delta" assumption lives in exactly one file.
function ModelTransform.rotationDelta()
	local m = State.stagedModel
	if not m then return nil end
	return m:GetPivot().Rotation * baseline(m).Rotation:Inverse()
end

-- How far the author has SHIFTED the model this session, as a world-space offset.
--
-- Kept separate from the rotation delta rather than folded into one CFrame because the two
-- are applied about different origins at save time: the rotation is applied about the
-- source's own bounding-box centre (so the asset turns in place instead of swinging out on
-- its pivot arm), while the translation is applied in plain world space afterwards.
function ModelTransform.translationDelta()
	local m = State.stagedModel
	if not m then return nil end
	return m:GetPivot().Position - baseline(m).Position
end

-- Persist calls this once it has committed the delta to the source.
function ModelTransform.markSaved()
	local m = State.stagedModel
	if not m then return end
	appliedFor, appliedPose = m, m:GetPivot()
end

-- Kept as the old name so nothing that only cares about rotation has to change.
ModelTransform.markRotationSaved = ModelTransform.markSaved

------------------------------------------------------------------------
-- Translation — stage dressing, never saved
------------------------------------------------------------------------
function ModelTransform.nudge(axis, amount)
	local key = tostring(axis):upper()
	local dir = AXIS[key]
	if not (dir and typeof(amount) == "number") then return end
	local m = needModel("nudge")
	if not m then return end
	pcall(function() m:PivotTo(m:GetPivot() + dir * amount) end)
	Bus.refreshInspector()
	Bus.setStatus(("Model %s %+.3f — %s."):format(key, amount, PREVIEW_NOTE), "info")
end

function ModelTransform.setAxis(axis, value)
	local key = tostring(axis):upper()
	if not (AXIS[key] and typeof(value) == "number") then return end
	local m = needModel("move")
	if not m then return end
	local cf = m:GetPivot()
	local p = cf.Position
	local np = Vector3.new(
		key == "X" and value or p.X,
		key == "Y" and value or p.Y,
		key == "Z" and value or p.Z
	)
	pcall(function() m:PivotTo(CFrame.new(np) * cf.Rotation) end)
	Bus.refreshInspector()
	Bus.setStatus(("Model %s = %.3f — %s."):format(key, value, PREVIEW_NOTE), "info")
end

------------------------------------------------------------------------
-- Ground
------------------------------------------------------------------------
-- Lowest world Y of the model's OWN geometry.
--
-- Measured from all eight corners of every part rather than the axis-aligned
-- Position.Y - Size.Y/2 shortcut: the shortcut is simply wrong for a rotated part (it
-- reports the untilted half-height) and it produced a false "this ride floats" diagnostic
-- on a model whose base plates were angled.
--
-- Preview scaffolding is excluded, or a performer rig standing in a pit would define the
-- ride's base and the whole model would jump when dropped.
local CORNERS = {
	Vector3.new(-0.5, -0.5, -0.5), Vector3.new(-0.5, -0.5, 0.5),
	Vector3.new(-0.5, 0.5, -0.5),  Vector3.new(-0.5, 0.5, 0.5),
	Vector3.new(0.5, -0.5, -0.5),  Vector3.new(0.5, -0.5, 0.5),
	Vector3.new(0.5, 0.5, -0.5),   Vector3.new(0.5, 0.5, 0.5),
}

local SCAFFOLD_ATTRS = { Const.PREVIEW_TAG, Const.FINID_ATTR, Const.CAMID_ATTR, Const.PROMPTMARK }

local function isScaffold(part, model)
	local p = part
	while p and p ~= model do
		for _, a in ipairs(SCAFFOLD_ATTRS) do
			if p:GetAttribute(a) ~= nil then return true end
		end
		p = p.Parent
	end
	return false
end

local function lowestY(model)
	local low = nil
	for _, d in ipairs(model:GetDescendants()) do
		if d:IsA("BasePart") and not isScaffold(d, model) then
			local cf, size = d.CFrame, d.Size
			for _, c in ipairs(CORNERS) do
				local y = cf:PointToWorldSpace(size * c).Y
				if low == nil or y < low then low = y end
			end
		end
	end
	return low
end

-- The ground slab is built with its TOP face exactly at the model's base (Placement.setGround),
-- so its top is the plane the runtime would seat the ride on. Without it there is no plane to
-- drop onto, and guessing one (world 0? the staging Y?) would fling the model off screen.
function ModelTransform.dropToGround()
	local m = needModel("drop")
	if not m then return end
	local g = State.ground
	if not (g and g.Parent) then
		Bus.setStatus("No preview ground to drop onto — turn Ground on in the Stage tab first.", "warn")
		return
	end
	local low = lowestY(m)
	if not low then
		Bus.setStatus("The staged model has no geometry to measure.", "warn")
		return
	end
	local top = g.Position.Y + g.Size.Y / 2
	pcall(function() m:PivotTo(m:GetPivot() + Vector3.new(0, top - low, 0)) end)
	Bus.refreshInspector()
	Bus.setStatus(("Dropped %+.3f so the model rests on the ground — %s."):format(top - low, PREVIEW_NOTE), "info")
end

-- Undo preview drift. Rotation is left alone on purpose: it is authored data, and silently
-- discarding it here would throw away the only thing on this panel that ships.
function ModelTransform.recentre()
	local m = needModel("recentre")
	if not m then return end
	pcall(function() m:PivotTo(CFrame.new(STAGE_SPOT.Position) * m:GetPivot().Rotation) end)
	Bus.refreshInspector()
	Bus.setStatus("Model back at the staging spot (rotation kept).", "ok")
end

------------------------------------------------------------------------
-- Rotation — the part that actually ships
------------------------------------------------------------------------
function ModelTransform.rotate(deg)
	if typeof(deg) ~= "number" then return end
	local m = needModel("rotate")
	if not m then return end
	rotateAbout(m, CFrame.fromAxisAngle(AXIS.Y, math.rad(deg)), boundsCentre(m))
	Bus.refreshInspector()
	Bus.setStatus(("Model yaw %+.1f deg (now %+.1f) — %s."):format(deg, yawOf(m:GetPivot()), SHIPS_NOTE), "ok")
end

function ModelTransform.setYaw(deg)
	if typeof(deg) ~= "number" then return end
	local m = needModel("rotate")
	if not m then return end
	local delta = deg - yawOf(m:GetPivot())
	rotateAbout(m, CFrame.fromAxisAngle(AXIS.Y, math.rad(delta)), boundsCentre(m))
	Bus.refreshInspector()
	Bus.setStatus(("Model yaw = %.1f deg — %s."):format(deg, SHIPS_NOTE), "ok")
end

-- Is the SOURCE asset itself turned? This is what the panel warns about: a non-zero pivot
-- yaw on the source is baked through to the deck, so a ride that looks fine here can ship
-- facing the sea. Reported off the source rather than the stage so it answers "what does
-- the game do today", not "what have I fiddled with since I hit Load".
function ModelTransform.isRotated()
	local src = State.sourceModel
	if not src then return false, 0 end
	local yaw = yawOf(src:GetPivot())
	return math.abs(math.rad(yaw)) > ROT_EPSILON, yaw
end

-- Straighten the ride. The gesture the author wants is "make the SHIPPED yaw zero", so this
-- dials in the counter-rotation that Persist will add to the source, rather than merely
-- undoing this session's fiddling. (Yaws compose additively here because these models are
-- yaw-only; a source with real pitch/roll would need the full matrix, and none have one.)
function ModelTransform.resetRotation()
	local m = needModel("straighten")
	if not m then return end
	local _, srcYaw = ModelTransform.isRotated()
	-- Rotate BY the source's yaw rather than setting the stage to an absolute angle: the
	-- delta is what reaches the asset, and after an earlier save in the same session the
	-- stage's absolute angle is no longer the same number as the delta.
	ModelTransform.rotate(-srcYaw)
	if math.abs(math.rad(srcYaw)) <= ROT_EPSILON then
		Bus.setStatus("Model was already straight — nothing to reset.", "info")
	else
		Bus.setStatus(("Straightening: source is %+.1f deg, Save will zero it — %s."):format(srcYaw, SHIPS_NOTE), "ok")
	end
end

return ModelTransform
