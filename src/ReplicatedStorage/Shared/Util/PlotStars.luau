--!strict
--[[
	PlotStars: where a plot's star badge lives and which parts to tint, shared so the server
	and client answer identically. The rating logic belongs to PlotSignService.

		Container(plotModel)      -> the folder holding Star1..Star5
		PartsFor(starsModel, i)   -> the BaseParts that make up star `i`

	Two authored shapes are supported:
	  <plot>/**/StarPlate/Stars/Star1..Star5   each StarN a BasePart
	  <plot>/Stars/Star1..Star5                each StarN a Model: Base (the mount plate)
	                                           plus the Neon parts that light up
--]]

local PlotStars = {}

-- The mount plate stays dark whether the star is lit or not; tinting it turns the badge
-- into a solid blob.
local BACKING_NAME = "Base"

-- A "Stars" node only counts if it holds Star1: a ParticleEmitter can also be named Stars,
-- and a recursive FindFirstChild("Stars") would return it.
local function holdsStars(inst: Instance?): boolean
	return inst ~= nil and inst:FindFirstChild("Star1") ~= nil
end

-- The Star1..Star5 container for a plot, or nil if this plot has no star badge.
function PlotStars.Container(plotModel: Instance?): Instance?
	if not plotModel then return nil end

	local plate = plotModel:FindFirstChild("StarPlate", true)
	local viaPlate = plate and plate:FindFirstChild("Stars")
	if holdsStars(viaPlate) then return viaPlate end

	local direct = plotModel:FindFirstChild("Stars")
	if holdsStars(direct) then return direct end

	for _, d in ipairs(plotModel:GetDescendants()) do
		if d.Name == "Stars" and holdsStars(d) then return d end
	end
	return nil
end

-- Every BasePart that should take the lit/unlit colour for star `i` (1-based).
-- Empty when that star isn't authored, so callers can loop 1..5 without guarding.
function PlotStars.PartsFor(starsModel: Instance?, i: number): { BasePart }
	if not starsModel then return {} end
	local star = starsModel:FindFirstChild("Star" .. tostring(i))
	if not star then return {} end

	if star:IsA("BasePart") then
		return { star :: BasePart }
	end

	local out: { BasePart } = {}
	for _, d in ipairs(star:GetDescendants()) do
		if d:IsA("BasePart") and d.Name ~= BACKING_NAME then
			table.insert(out, d :: BasePart)
		end
	end
	return out
end

return PlotStars
