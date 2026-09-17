-- Tags the plot template's placement zones per docs/WORLD.md. Paste into the Studio command bar; safe to re-run.

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Selection = game:GetService("Selection")

local TAG = "BuildZone"
local LAND_PLOT_COUNT = 5
-- Land Plot purposes are an open question in WORLD.md; "Any" zones only take decor until each is decided.
local LAND_PLOT_KINDS = { "Any", "Any", "Any", "Any", "Any" }
local ZONE_ATTRIBUTES = { "CanPlace", "ZoneKind", "Unlock", "BuildZone", "ZoneLevel", "SectionIndex", "Unlocked" }

local REQUIRED = {
	{ "PlotOrigin" },
	{ "Spawner" },
	{ "Lot", "Truck", "ServingWindow" },
	{ "Lot", "CustomerEntrance" },
	{ "Lot", "CustomerExit" },
	{ "Lot", "ShopStall" },
	{ "Lot", "StaffSpawn" },
}

local ZONES = {
	{ path = { "Lot", "Truck", "TruckKitchen" }, kind = "Kitchen" },
	{ path = { "Lot", "Patio" }, kind = "Patio" },
	{ path = { "Lot", "Farm" }, kind = "Farm", unlock = "Farm" },
	{ path = { "Lot", "Ranch" }, kind = "Ranch", unlock = "Animals" },
}
for n = 1, LAND_PLOT_COUNT do
	table.insert(REQUIRED, { "LandPlot" .. n, "Locked" })
	table.insert(ZONES, { path = { "LandPlot" .. n, "Zone" }, kind = LAND_PLOT_KINDS[n], unlock = "LandPlot" .. n })
end

local function findTemplate(): Model?
	local selected = Selection:Get()
	if #selected == 1 and selected[1]:IsA("Model") then
		return selected[1]
	end
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local template = assets and assets:FindFirstChild("PlotTemplate")
	return if template and template:IsA("Model") then template else nil
end

local function findPath(root: Instance, path: { string }): Instance?
	local node: Instance? = root
	for _, name in ipairs(path) do
		node = node and node:FindFirstChild(name)
	end
	return node
end

local function zoneParts(node: Instance): { BasePart }
	if node:IsA("BasePart") then
		return { node }
	end
	local parts = {}
	for _, d in ipairs(node:GetDescendants()) do
		if d:IsA("BasePart") then
			table.insert(parts, d)
		end
	end
	return parts
end

local function clearZone(inst: Instance): boolean
	local had = CollectionService:HasTag(inst, TAG)
	CollectionService:RemoveTag(inst, TAG)
	for _, attr in ipairs(ZONE_ATTRIBUTES) do
		if inst:GetAttribute(attr) ~= nil then
			had = true
			inst:SetAttribute(attr, nil)
		end
	end
	return had
end

local function tagZone(part: BasePart, kind: string, unlock: string?)
	CollectionService:AddTag(part, TAG)
	part:SetAttribute("CanPlace", true)
	part:SetAttribute("ZoneKind", kind)
	part:SetAttribute("Unlock", unlock)
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.CastShadow = false
	part.Transparency = 1
end

local template = findTemplate()
assert(template, "[TagBuildZones] Select the plot template Model, or put it at ReplicatedStorage.Assets.PlotTemplate")

local cleared = 0
for _, d in ipairs(template:GetDescendants()) do
	if clearZone(d) then
		cleared += 1
	end
end

for _, path in ipairs(REQUIRED) do
	if not findPath(template, path) then
		warn(("[TagBuildZones] missing %s"):format(table.concat(path, ".")))
	end
end

local tagged = 0
for _, zone in ipairs(ZONES) do
	local node = findPath(template, zone.path)
	local label = table.concat(zone.path, ".")
	if not node then
		warn(("[TagBuildZones] missing zone %s"):format(label))
		continue
	end
	local parts = zoneParts(node)
	if #parts == 0 then
		warn(("[TagBuildZones] zone %s has no BaseParts"):format(label))
		continue
	end
	for _, part in ipairs(parts) do
		tagZone(part, zone.kind, zone.unlock)
	end
	tagged += #parts
	print(("[TagBuildZones] %s: %d part(s) ZoneKind=%s Unlock=%s"):format(
		label, #parts, zone.kind, tostring(zone.unlock)))
end

print(("[TagBuildZones] %s: cleared %d instance(s), tagged %d zone part(s)"):format(
	template:GetFullName(), cleared, tagged))
