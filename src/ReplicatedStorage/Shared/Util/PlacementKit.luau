--!strict
-- Placement rules shared by server and client: yaw-only lot-relative CFrames, tagged build zones, footprints, overlap.
local CollectionService = game:GetService("CollectionService")

local Footprints = require(script.Parent.Footprints)

local ZONE_TAG = "BuildZone"
local ANY_ZONE = "Any"
local COMPONENT_COUNT = 12
local DEFAULT_Y_BAND = 8
local DEFAULT_EDGE_SLACK = 0.5

export type Zone = {
	part: BasePart,
	kind: string,
	unlock: string?,
	unlocked: boolean,
	headroom: number?,
}

export type Footprint = {
	cf: CFrame,
	sizeX: number,
	sizeZ: number,
	height: number,
}

export type Options = {
	ZoneYBand: number?,
	ZoneEdgeSlack: number?,
}

local PlacementKit = {}
PlacementKit.ZoneTag = ZONE_TAG

function PlacementKit.Encode(cf: CFrame): { number }
	return { cf:GetComponents() }
end

-- Accepts 12 finite numbers and flattens the result to position + yaw, so a client can't save a tilted item.
function PlacementKit.Decode(components: any): CFrame?
	if type(components) ~= "table" or #components ~= COMPONENT_COUNT then
		return nil
	end
	local c: { number } = {}
	for i = 1, COMPONENT_COUNT do
		local n = components[i]
		if type(n) ~= "number" or n ~= n or math.abs(n) == math.huge then
			return nil
		end
		c[i] = n
	end
	local cf = CFrame.new(c[1], c[2], c[3], c[4], c[5], c[6], c[7], c[8], c[9], c[10], c[11], c[12])
	local _, yaw = cf:ToOrientation()
	return CFrame.new(cf.Position) * CFrame.Angles(0, yaw, 0)
end

-- A template's pivot is its Footprint part, which sits on the floor, so lift it by half its height.
function PlacementKit.ModelPivot(placement: CFrame, template: Model): CFrame
	local primary = template.PrimaryPart
	return placement * CFrame.new(0, if primary then primary.Size.Y / 2 else 0, 0)
end

function PlacementKit.HeightOf(template: Model): number
	local height = tonumber(template:GetAttribute("Height"))
	if height then
		return height
	end
	local _, size = template:GetBoundingBox()
	return size.Y
end

function PlacementKit.FootprintAt(placement: CFrame, template: Model): Footprint
	local sizeX, sizeZ = Footprints.SizeOf(template)
	local offsetX, offsetZ = Footprints.OffsetOf(template)
	return {
		cf = Footprints.Center(placement, offsetX, offsetZ),
		sizeX = sizeX or 1,
		sizeZ = sizeZ or 1,
		height = PlacementKit.HeightOf(template),
	}
end

function PlacementKit.CollectZones(root: Instance): { Zone }
	local zones = {}
	for _, tagged in ipairs(CollectionService:GetTagged(ZONE_TAG)) do
		if tagged:IsA("BasePart") and tagged:GetAttribute("CanPlace") == true and tagged:IsDescendantOf(root) then
			local unlock = tagged:GetAttribute("Unlock")
			table.insert(zones, {
				part = tagged,
				kind = tostring(tagged:GetAttribute("ZoneKind") or ANY_ZONE),
				unlock = if type(unlock) == "string" then unlock else nil,
				unlocked = tagged:GetAttribute("Unlocked") == true,
				headroom = tonumber(tagged:GetAttribute("Headroom")),
			})
		end
	end
	return zones
end

-- An item fits a zone when its zone is Any or matches the zone's kind (docs/WORLD.md).
function PlacementKit.Fits(itemZone: string, zoneKind: string): boolean
	return itemZone == ANY_ZONE or itemZone == zoneKind
end

local function contains(part: BasePart, position: Vector3, yBand: number, edge: number): boolean
	local lp = part.CFrame:PointToObjectSpace(position)
	local half = part.Size / 2
	return math.abs(lp.X) <= half.X + edge and math.abs(lp.Z) <= half.Z + edge and math.abs(lp.Y) <= half.Y + yBand
end

local function samplePoints(footprint: Footprint): { Vector3 }
	local hx, hz = footprint.sizeX / 2, footprint.sizeZ / 2
	local offsets = {
		Vector3.zero,
		Vector3.new(hx, 0, hz),
		Vector3.new(-hx, 0, hz),
		Vector3.new(hx, 0, -hz),
		Vector3.new(-hx, 0, -hz),
	}
	local points = {}
	for _, offset in ipairs(offsets) do
		table.insert(points, (footprint.cf * CFrame.new(offset)).Position)
	end
	return points
end

-- The centre and four corners must each sit in an open zone that takes the item's zone kind and fits its height.
function PlacementKit.CheckZones(zones: { Zone }, footprint: Footprint, itemZone: string, options: Options?): (boolean, string?)
	local yBand = if options and options.ZoneYBand then options.ZoneYBand else DEFAULT_Y_BAND
	local edge = if options and options.ZoneEdgeSlack then options.ZoneEdgeSlack else DEFAULT_EDGE_SLACK
	for _, point in ipairs(samplePoints(footprint)) do
		local reason = "OffZone"
		local fits = false
		for _, zone in ipairs(zones) do
			if contains(zone.part, point, yBand, edge) then
				if not PlacementKit.Fits(itemZone, zone.kind) then
					if reason == "OffZone" then
						reason = "WrongZone"
					end
				elseif zone.unlock and not zone.unlocked then
					reason = "Locked"
				elseif zone.headroom and footprint.height > zone.headroom then
					reason = "TooTall"
				else
					fits = true
					break
				end
			end
		end
		if not fits then
			return false, reason
		end
	end
	return true
end

-- Fallback for a plot with no tagged zones yet: the footprint only has to sit inside the plot's bounding box.
function PlacementKit.InsideBounds(root: Model, footprint: Footprint): boolean
	local boxCF, size = root:GetBoundingBox()
	for _, point in ipairs(samplePoints(footprint)) do
		local lp = boxCF:PointToObjectSpace(point)
		if math.abs(lp.X) > size.X / 2 or math.abs(lp.Z) > size.Z / 2 or math.abs(lp.Y) > size.Y / 2 then
			return false
		end
	end
	return true
end

function PlacementKit.Overlaps(folder: Instance?, footprint: Footprint, ignore: Instance?): (boolean, Instance?)
	return Footprints.OverlapsAny(folder, footprint.cf, footprint.sizeX, footprint.sizeZ, footprint.height, ignore)
end

return PlacementKit
