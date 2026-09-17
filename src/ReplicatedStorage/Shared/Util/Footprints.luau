--!strict
--[[
	Footprints — "does this spot already have something on it?"

	ONE implementation, used by the server that accepts the placement
	(the placement service) and by the ghost that colours itself green or
	red (the placement controller). They used to be two copies of the same idea and
	they drifted, in both of the ways that matter:

	  * The client looked for the built folder under `boat.Parent`. That was right on a
	    legacy plot, where the build root is the `Boat` inside the plot — but the
	    ground plot builds on the plot ITSELF, so `.Parent` is the Plots folder, the
	    lookup returned nil, and the ghost reported "nothing here" over every item
	    already standing on the deck. Green, always.

	  * Both sides tested PART BOUNDS. A sparse model is mostly air: its
	    parts are a few posts and a wire, so a second item could be slid into the gaps
	    between them and every box test would honestly answer "no parts here". What a
	    player sees is one item standing inside another.

	So the test is the item's PAD — the authored FootprintX/Z rectangle, the same one
	the zone check uses — treated as solid, plus the part bounds as a backstop for
	anything whose geometry sticks out past its own footprint. Rectangles are oriented
	(placement yaw), so this is a proper 2D SAT, not an axis-aligned approximation.
--]]

local Workspace = game:GetService("Workspace")

local Footprints = {}

-- Shrunk slightly so two items may sit flush without reading as overlapping. Same
-- number both sides — it is part of the contract, not a tuning knob to nudge on one.
Footprints.MARGIN = 1.0

------------------------------------------------------------------------
-- Where built content lives
------------------------------------------------------------------------
-- The BuiltAttractions folder for a build root, whichever plot shape this is:
-- ground plot (root IS the plot) or legacy plot (root is the Boat inside it).
function Footprints.BuiltFolder(root: Instance?): Instance?
	if not root then return nil end
	local own = root:FindFirstChild("BuiltAttractions")
	if own then return own end
	local up = root.Parent
	return up and up:FindFirstChild("BuiltAttractions") or nil
end

------------------------------------------------------------------------
-- One model's pad
------------------------------------------------------------------------
--[[
	THE FOUR AUTHORED ATTRIBUTES.

	    FootprintX / FootprintZ              the pad rectangle's SIZE
	    FootprintOffsetX / FootprintOffsetZ  its CENTRE, relative to the model's pivot,
	                                         in the model's own (yaw) frame

	Size alone was not enough. The pad used to be hard-centred on the pivot, which is
	the bounding-box centre — fine for a model that is symmetric about it, wrong for one
	whose mass sits to one side. Authored in Studio against the real models, a third of
	the catalogue needed to slide its pad off centre (GlassBridge by 11 studs), and with
	no offset to store, every one of those got quietly re-centred the moment it was
	placed. Offsets default to 0, so anything not authored behaves exactly as before.

	The offset is LOCAL, so it rotates with placement yaw — otherwise an item turned 90°
	would keep shifting its pad north.
--]]

-- Authored pad size, falling back to the model's bounding box. (0, 0) is never returned
-- for a model with geometry.
function Footprints.SizeOf(model: Instance): (number?, number?)
	local fx = tonumber(model:GetAttribute("FootprintX"))
	local fz = tonumber(model:GetAttribute("FootprintZ"))
	if fx and fz then return fx, fz end
	local okBB, _, size = pcall(function()
		return (model :: any):GetBoundingBox()
	end)
	if not (okBB and typeof(size) == "Vector3") then return fx, fz end
	return fx or size.X, fz or size.Z
end

-- Authored pad offset in the model's LOCAL XZ frame. (0, 0) when unauthored.
function Footprints.OffsetOf(model: Instance): (number, number)
	return tonumber(model:GetAttribute("FootprintOffsetX")) or 0,
		tonumber(model:GetAttribute("FootprintOffsetZ")) or 0
end

-- Slide a placement pose to the pad's centre, honouring the model's yaw. Every consumer
-- that builds a rectangle from FootprintX/Z must go through this, or its rectangle sits
-- somewhere different from the one the overlap test uses.
function Footprints.Center(pose: CFrame, offX: number, offZ: number): CFrame
	if offX == 0 and offZ == 0 then return pose end
	local _, yaw = pose:ToOrientation()
	return CFrame.new(pose.Position) * CFrame.Angles(0, yaw, 0) * CFrame.new(offX, 0, offZ)
end

-- The authored footprint. Returns (cf, sizeX, sizeZ) with cf at the PAD's centre and
-- carrying the model's yaw, or nil for an empty model.
function Footprints.Of(model: Instance): (CFrame?, number?, number?)
	local okPivot, pivot = pcall(function()
		return (model :: any):GetPivot()
	end)
	if not okPivot or typeof(pivot) ~= "CFrame" then return nil end

	local fx, fz = Footprints.SizeOf(model)
	if not (fx and fz) then return nil end
	return Footprints.Center(pivot, Footprints.OffsetOf(model)), fx, fz
end

------------------------------------------------------------------------
-- Oriented rectangle overlap (2D SAT on the XZ plane)
------------------------------------------------------------------------
local function flat(v: Vector3): Vector3
	local f = Vector3.new(v.X, 0, v.Z)
	return (f.Magnitude > 1e-4) and f.Unit or Vector3.new(0, 0, 1)
end

-- Half-extent of a rect along `axis`: how far it reaches from its centre that way.
local function reach(cf: CFrame, sx: number, sz: number, axis: Vector3): number
	return math.abs(axis:Dot(flat(cf.RightVector))) * (sx / 2)
		+ math.abs(axis:Dot(flat(cf.LookVector))) * (sz / 2)
end

-- Two oriented rectangles overlap unless SOME axis separates them. Four axes suffice
-- for rectangles: each one's two edge normals.
function Footprints.RectsOverlap(
	cfA: CFrame, ax: number, az: number,
	cfB: CFrame, bx: number, bz: number
): boolean
	local delta = cfB.Position - cfA.Position
	delta = Vector3.new(delta.X, 0, delta.Z)
	for _, raw in ipairs({ cfA.RightVector, cfA.LookVector, cfB.RightVector, cfB.LookVector }) do
		local axis = flat(raw)
		if math.abs(axis:Dot(delta)) > reach(cfA, ax, az, axis) + reach(cfB, bx, bz, axis) then
			return false -- found a gap: they cannot be touching
		end
	end
	return true
end

------------------------------------------------------------------------
-- The question everyone actually asks
------------------------------------------------------------------------
--[[
	Would a footprint at `cf` (sizeX by sizeZ, `height` tall) land on top of something
	already built in `folder`?

	`ignore` skips one model — a rebuild moving an item must not collide with itself.
	Returns (true, blockingModel) so a caller can say WHAT is in the way.
]]
function Footprints.OverlapsAny(
	folder: Instance?,
	cf: CFrame,
	sizeX: number,
	sizeZ: number,
	height: number,
	ignore: Instance?
): (boolean, Instance?)
	if not folder then return false, nil end
	local margin = Footprints.MARGIN
	local sx = math.max(0.5, sizeX - margin)
	local sz = math.max(0.5, sizeZ - margin)
	local sy = math.max(1, height - 0.5)
	local _, yaw = cf:ToOrientation()
	local flatCF = CFrame.new(cf.Position) * CFrame.Angles(0, yaw, 0)

	-- 1. Pad against pad. This is the check that catches "inside another item",
	--    because a pad is solid even where the model itself is mostly air.
	for _, model in ipairs(folder:GetChildren()) do
		if model ~= ignore then
			local ocf, ox, oz = Footprints.Of(model)
			if ocf and ox and oz then
				local px = math.max(0.5, ox - margin)
				local pz = math.max(0.5, oz - margin)
				if Footprints.RectsOverlap(flatCF, sx, sz, ocf, px, pz) then
					return true, model
				end
			end
		end
	end

	-- 2. Parts as a backstop, for geometry that overhangs its own footprint (a
	--    cantilevered zipline arm, scenery bolted onto the side).
	local params = OverlapParams.new()
	params.FilterType = Enum.RaycastFilterType.Include
	params.FilterDescendantsInstances = { folder }
	local boxCF = flatCF * CFrame.new(0, sy / 2, 0)
	for _, part in ipairs(Workspace:GetPartBoundsInBox(boxCF, Vector3.new(sx, sy, sz), params)) do
		-- Walk up to the built model (a direct child of the folder) to honour `ignore`.
		local m: Instance? = part
		while m and m.Parent ~= folder do
			m = m.Parent
		end
		if m and m ~= ignore then
			return true, m
		end
	end

	return false, nil
end

return Footprints
