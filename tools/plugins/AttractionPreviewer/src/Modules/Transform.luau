--!nonstrict
--[[
	Transform — numeric editing of whatever is selected in the viewport.

	Studio's drag handles are the wrong tool for this job: a performer has to land on a
	deck to the quarter-stud and face a machine to the degree, and dragging a rig by its
	torso gets you neither. Everything here is typed-in or stepped: nudge Y by 0.25, set
	yaw to 90, snap the feet to the point, face the attraction, mirror to the other side.

	Two rules make it safe:
	  * A rig is NEVER moved by PivotTo — it goes through Rig.poseRigAt so the Motor6D'd
	    body follows the root, and so the pose we read back is the HumanoidRootPart's
	    (Rig.facingCF), which is what StandRel actually encodes. GetPivot on a rig with no
	    PrimaryPart is axis-aligned and would silently rotate the saved facing.
	  * Nothing here writes to the source model. Rigs and markers are staged scaffolding;
	    Persist reads their pose at save time.

	Layer 4: State, Rig, Stage, Markers, Bus, Const (+ Gizmos, layer 2, to keep the facing
	arrows glued to a rig we just moved). Never touches a panel — refreshes go via Bus.
--]]

local Selection = game:GetService("Selection")

local Const   = require(script.Parent.Const)
local State   = require(script.Parent.State)
local Bus     = require(script.Parent.Bus)
local Rig     = require(script.Parent.Rig)
local Gizmos  = require(script.Parent.Gizmos)
local Stage   = require(script.Parent.Stage)
local Markers = require(script.Parent.Markers)

local Transform = {}

-- Pose-only clipboard: position + rotation + scale of one target. Deliberately separate
-- from State.clipboard, which Persist owns and which carries rig/anim/sfx but NEVER a
-- pose (where a performer stands is a fact about one attraction's geometry). This one is
-- the opposite: pose and nothing else, for "make this rig sit exactly like that one".
local poseClip = nil

------------------------------------------------------------------------
-- Target resolution
------------------------------------------------------------------------
-- Priority: preview rig -> finish marker -> cam marker -> prompt marker -> the point.
-- The rig wins because it's the thing the author grabs; the point is last because
-- selecting it is the deliberate "move the record itself" case.
local KIND_ORDER = { "rig", "finish", "cam", "prompt", "point" }

local function kindOf(p)
	if p:IsA("Model") then
		if p:GetAttribute(Const.PREVIEW_TAG) then return "rig" end
		if p:GetAttribute(Const.FINID_ATTR) then return "finish" end
		if p:GetAttribute(Const.CAMID_ATTR) then return "cam" end
		if p:GetAttribute(Const.PROMPTMARK) then return "prompt" end
	elseif p:IsA("Attachment") and p.Name == Const.START_NAME then
		return "point"
	end
	return nil
end

-- Every distinct thing the selection resolves to, bucketed by kind.
local function resolveSelection()
	local buckets, seen = {}, {}
	for _, s in ipairs(Selection:Get()) do
		local p = s
		while p and p ~= game do
			local k = kindOf(p)
			if k then
				if not seen[p] then
					seen[p] = true
					buckets[k] = buckets[k] or {}
					table.insert(buckets[k], p)
				end
				break
			end
			p = p.Parent
		end
	end
	return buckets
end

-- All targets of the highest-priority kind present. Ops apply across the whole set, so
-- "select three rigs, nudge Y" does the obvious thing.
local function targets()
	local buckets = resolveSelection()
	for _, k in ipairs(KIND_ORDER) do
		local b = buckets[k]
		if b and #b > 0 then return b, k end
	end
	-- Fallback: the inspector's own notion of "the selected performer" (a rig or finish
	-- marker whose owning point we can find), so the transform panel keeps working when
	-- the author has clicked something inside the staged model that isn't a marker.
	local kind, pt = Stage.selectedStaged()
	if kind == "performer" and pt then
		local rig = Stage.rigForPoint(pt)
		if rig then return { rig }, "rig" end
		return { pt }, "point"
	end
	return {}, nil
end

function Transform.target()
	local list, kind = targets()
	return list[1], kind
end

local function noTarget(what)
	Bus.setStatus(("Nothing to %s — select a preview rig, an END / CAM / E marker, or a performer point."):format(what), "warn")
end

------------------------------------------------------------------------
-- Reading / writing a target's pose
------------------------------------------------------------------------
-- Rigs report their HumanoidRootPart (see Rig.facingCF); marker Models report their
-- pivot; a point reports its WorldCFrame.
local function readCF(inst, kind)
	if kind == "rig" then return Rig.facingCF(inst) end
	if inst:IsA("Attachment") then return inst.WorldCFrame end
	if inst:IsA("Model") then return inst:GetPivot() end
	return Rig.facingCF(inst)
end

local function writeCF(inst, kind, cf)
	if kind == "rig" then
		Rig.poseRigAt(inst, cf)
	elseif inst:IsA("Attachment") then
		-- An Attachment only has a real WorldCFrame under a BasePart; some points are
		-- parented straight to the Model, and there WorldCFrame IS CFrame.
		if inst.Parent and inst.Parent:IsA("BasePart") then
			inst.WorldCFrame = cf
		else
			inst.CFrame = cf
		end
	else
		pcall(function() inst:PivotTo(cf) end)
	end
end

-- One mutation pass: map every target's CFrame through `fn`, then tell the world.
local function apply(what, fn)
	local list, kind = targets()
	if #list == 0 then noTarget(what); return false end
	local movedRig = false
	for _, inst in ipairs(list) do
		if inst.Parent then
			local cf = readCF(inst, kind)
			local newCF = fn(cf, inst, kind)
			if newCF then
				writeCF(inst, kind, newCF)
				if kind == "rig" then movedRig = true end
			end
		end
	end
	if movedRig then Gizmos.refresh() end
	Bus.refreshInspector()
	return true, kind, #list
end

local function degOf(cf)
	local rx, ry, rz = cf:ToOrientation()
	return math.deg(rx), math.deg(ry), math.deg(rz)
end

-- Rebuild a CFrame from a position and pitch/yaw/roll in degrees. ToOrientation is
-- YXZ-ordered and fromOrientation is its exact inverse, so a read/modify/write round
-- trip through these two never drifts.
local function fromDeg(pos, pitch, yaw, roll)
	return CFrame.new(pos) * CFrame.fromOrientation(math.rad(pitch), math.rad(yaw), math.rad(roll))
end

function Transform.get()
	local inst, kind = Transform.target()
	if not inst then return nil end
	local cf = readCF(inst, kind)
	local pitch, yaw, roll = degOf(cf)
	local scale = 1
	if inst:IsA("Model") then scale = Rig.scaleOf(inst) end
	return {
		x = cf.Position.X, y = cf.Position.Y, z = cf.Position.Z,
		yaw = yaw, pitch = pitch, roll = roll,
		scale = scale, kind = kind, inst = inst,
	}
end

------------------------------------------------------------------------
-- Translation
------------------------------------------------------------------------
local AXIS = { X = Vector3.new(1, 0, 0), Y = Vector3.new(0, 1, 0), Z = Vector3.new(0, 0, 1) }

function Transform.nudge(axis, amount)
	local dir = AXIS[tostring(axis):upper()]
	if not (dir and typeof(amount) == "number") then return end
	local ok, _, n = apply("nudge", function(cf)
		return cf + dir * amount
	end)
	if ok then Bus.setStatus(("Nudged %d target(s) %s by %+.3f"):format(n, tostring(axis):upper(), amount), "ok") end
end

function Transform.setAxis(axis, value)
	local key = tostring(axis):upper()
	if not (AXIS[key] and typeof(value) == "number") then return end
	local ok, _, n = apply("move", function(cf)
		local p = cf.Position
		local np = Vector3.new(
			key == "X" and value or p.X,
			key == "Y" and value or p.Y,
			key == "Z" and value or p.Z
		)
		return cf.Rotation + np
	end)
	if ok then Bus.setStatus(("%s = %.3f on %d target(s)"):format(key, value, n), "ok") end
end

------------------------------------------------------------------------
-- Rotation. Always about a WORLD axis through the target's own position, so a rig spins
-- on the spot instead of orbiting the stage origin.
------------------------------------------------------------------------
function Transform.rotate(deg, axis)
	if typeof(deg) ~= "number" then return end
	local key = tostring(axis or "Y"):upper()
	if not AXIS[key] then key = "Y" end
	local dir = AXIS[key]
	local ok, _, n = apply("rotate", function(cf)
		local rot = CFrame.fromAxisAngle(dir, math.rad(deg))
		return CFrame.new(cf.Position) * rot * cf.Rotation
	end)
	if ok then Bus.setStatus(("Rotated %d target(s) %+.1f° about %s"):format(n, deg, key), "ok") end
end

function Transform.setYaw(deg)
	if typeof(deg) ~= "number" then return end
	local ok, _, n = apply("rotate", function(cf)
		local pitch, _, roll = degOf(cf)
		return fromDeg(cf.Position, pitch, deg, roll)
	end)
	if ok then Bus.setStatus(("Yaw = %.1f° on %d target(s)"):format(deg, n), "ok") end
end

------------------------------------------------------------------------
-- Scale (rigs only — RigScale is read off the staged rig at save time, so scaling the
-- preview IS the authoring gesture; there is nothing to scale on a marker pad).
------------------------------------------------------------------------
function Transform.setScale(s)
	if typeof(s) ~= "number" then return end
	local list, kind = targets()
	if #list == 0 then noTarget("scale"); return end
	if kind ~= "rig" then
		Bus.setStatus("Scale applies to preview rigs only — select the performer's rig.", "warn")
		return
	end
	local clamped = math.clamp(s, 0.1, 5)
	for _, rig in ipairs(list) do
		if rig.Parent then
			-- Keep the root where it is: ScaleTo grows the model about its pivot, which
			-- would otherwise walk the performer off their mark.
			local keep = Rig.facingCF(rig)
			pcall(function() rig:ScaleTo(clamped) end)
			Rig.poseRigAt(rig, keep)
		end
	end
	Gizmos.refresh()
	Bus.refreshInspector()
	Bus.setStatus(("Scale = %.2f on %d rig(s)"):format(clamped, #list), "ok")
end

------------------------------------------------------------------------
-- Snapping
------------------------------------------------------------------------
-- Shift the preview rig vertically so its feet rest exactly on the point (clearance 0). Save
-- then captures the new StandRel from the rig. For performers meant to sit ABOVE the deck (a
-- chair, a raised stage) you leave this alone — it's for the in-floor / floating cases.
function Transform.snapToGround()
	local list, kind = targets()
	if #list == 0 then noTarget("snap"); return end

	-- Accept either end of the pair: grabbing the rig or the point both mean "put these
	-- feet on that spot".
	local pairs_ = {}
	for _, inst in ipairs(list) do
		if kind == "rig" then
			local pt = Stage.pointForRig(inst)
			if pt then table.insert(pairs_, { rig = inst, pt = pt }) end
		elseif kind == "point" then
			local rig = Stage.rigForPoint(inst)
			if rig then table.insert(pairs_, { rig = rig, pt = inst }) end
		end
	end
	-- A finish marker has no feet, but "drop it back onto the deck" is the same gesture:
	-- level its Y with the point it belongs to.
	if #pairs_ == 0 and kind == "finish" then
		local moved = 0
		for _, fm in ipairs(list) do
			local pt = Markers.pointForFinId(fm:GetAttribute(Const.FINID_ATTR))
			if pt then
				local cf = fm:GetPivot()
				pcall(function() fm:PivotTo(cf.Rotation + Vector3.new(cf.Position.X, pt.WorldPosition.Y, cf.Position.Z)) end)
				moved += 1
			end
		end
		Bus.refreshInspector()
		Bus.setStatus(("Levelled %d END marker(s) with their point."):format(moved), "ok")
		return
	end

	if #pairs_ == 0 then
		Bus.setStatus("Snap to ground needs a preview rig and its point — markers have no feet.", "warn")
		return
	end

	local done = 0
	for _, p in ipairs(pairs_) do
		local c = Rig.footClearance(p.rig, p.pt)
		if c then
			Rig.poseRigAt(p.rig, Rig.facingCF(p.rig) + Vector3.new(0, -c, 0))
			done += 1
		end
	end
	Gizmos.refresh()
	Bus.refreshInspector()
	Bus.setStatus(("Feet snapped to the point on %d performer(s)."):format(done), "ok")
end

local function roundTo(v, step)
	if not (typeof(step) == "number" and step > 0) then return v end
	return math.floor(v / step + 0.5) * step
end

function Transform.snapToStep()
	local step, rot = State.step or 0.25, State.rotStep or 15
	local ok, _, n = apply("snap", function(cf)
		local p = cf.Position
		local pitch, yaw, roll = degOf(cf)
		return fromDeg(
			Vector3.new(roundTo(p.X, step), roundTo(p.Y, step), roundTo(p.Z, step)),
			pitch, roundTo(yaw, rot), roll
		)
	end)
	if ok then Bus.setStatus(("Snapped %d target(s) to %.3f studs / %.0f°"):format(n, step, rot), "ok") end
end

------------------------------------------------------------------------
-- Aiming / mirroring, both measured against the staged attraction's bounding-box centre.
------------------------------------------------------------------------
local function modelCentre()
	if not State.stagedModel then return nil end
	local ok, cf = pcall(function() return State.stagedModel:GetBoundingBox() end)
	if ok and typeof(cf) == "CFrame" then return cf.Position end
	return State.stagedModel:GetPivot().Position
end

function Transform.faceAttraction()
	local centre = modelCentre()
	if not centre then Bus.setStatus("Load an attraction first.", "warn"); return end
	local ok, _, n = apply("aim", function(cf)
		-- Yaw only: tipping a performer to look UP at the centre of a tall ride would be
		-- nonsense, so the aim is flattened onto the deck plane.
		local from = cf.Position
		local flat = Vector3.new(centre.X, from.Y, centre.Z)
		if (flat - from).Magnitude < 1e-3 then return nil end
		local look = CFrame.lookAt(from, flat)
		local _, yaw = degOf(look)
		local pitch, _, roll = degOf(cf)
		return fromDeg(from, pitch, yaw, roll)
	end)
	if ok then Bus.setStatus(("Faced %d target(s) at the attraction centre."):format(n), "ok") end
end

function Transform.mirror()
	local centre = modelCentre()
	if not centre then Bus.setStatus("Load an attraction first.", "warn"); return end
	local ok, _, n = apply("mirror", function(cf)
		local p = cf.Position
		local pitch, yaw, roll = degOf(cf)
		-- Reflecting through the plane x = centre.X flips the look vector's X component,
		-- which for a yaw is exactly a sign flip.
		return fromDeg(Vector3.new(2 * centre.X - p.X, p.Y, p.Z), pitch, -yaw, roll)
	end)
	if ok then Bus.setStatus(("Mirrored %d target(s) across the attraction centre."):format(n), "ok") end
end

------------------------------------------------------------------------
-- Pose clipboard
------------------------------------------------------------------------
function Transform.copyPose()
	local inst, kind = Transform.target()
	if not inst then noTarget("copy"); return end
	poseClip = {
		cf = readCF(inst, kind),
		scale = inst:IsA("Model") and Rig.scaleOf(inst) or nil,
		kind = kind,
	}
	Bus.setStatus(("Pose copied from the selected %s."):format(kind), "ok")
end

function Transform.hasPose()
	return poseClip ~= nil
end

function Transform.pastePose()
	if not poseClip then Bus.setStatus("No pose copied yet.", "warn"); return end
	local list, kind = targets()
	if #list == 0 then noTarget("paste onto"); return end
	for _, inst in ipairs(list) do
		if inst.Parent then
			writeCF(inst, kind, poseClip.cf)
			if kind == "rig" and poseClip.scale then
				pcall(function() inst:ScaleTo(poseClip.scale) end)
				Rig.poseRigAt(inst, poseClip.cf)
			end
		end
	end
	if kind == "rig" then Gizmos.refresh() end
	Bus.refreshInspector()
	Bus.setStatus(("Pose pasted onto %d target(s)."):format(#list), "ok")
end

return Transform
