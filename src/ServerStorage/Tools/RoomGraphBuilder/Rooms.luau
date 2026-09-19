--!strict

local CollectionService = game:GetService("CollectionService")

local Contract = require(script.Parent.Contract)

local DEFAULT_SIZE = Vector3.new(24, 14, 24)
local PADDING = Vector3.new(1, 1, 1)

local Rooms = {}

local function uniqueName(base: string): string
	local taken: { [string]: boolean } = {}
	for _, room in Contract.Rooms() do
		taken[room.Name] = true
	end
	if not taken[base] then
		return base
	end
	local index = 2
	while taken[base .. index] do
		index += 1
	end
	return base .. index
end

local function applyAttributes(room: BasePart)
	local floor = Contract.FloorForY(room.Position.Y)
	room:SetAttribute("RoomId", room.Name)
	room:SetAttribute("Floor", floor)
	room:SetAttribute("Indoor", floor ~= "outside")
	if room:GetAttribute("BaseWeight") == nil then
		room:SetAttribute("BaseWeight", Contract.RoomDefaults.BaseWeight)
	end
	if room:GetAttribute("Light") == nil then
		room:SetAttribute("Light", Contract.RoomDefaults.Light)
	end
	room.Parent = Contract.FloorFolder(floor)
end

function Rooms.Create(selection: { Instance }, focus: CFrame): (BasePart, string)
	local room = Instance.new("Part")
	room.Name = uniqueName("Room")
	room.Anchored = true
	room.CanCollide = false
	room.CanQuery = false
	room.CanTouch = false
	room.Transparency = 0.75
	room.Color = Color3.fromRGB(80, 170, 255)
	room.Material = Enum.Material.SmoothPlastic
	room.TopSurface = Enum.SurfaceType.Smooth
	room.BottomSurface = Enum.SurfaceType.Smooth

	local min, max = Contract.SelectionBounds(selection)
	if min and max then
		local size = max - min
		room.Size = Vector3.new(math.max(size.X, 4), math.max(size.Y, 4), math.max(size.Z, 4)) + PADDING * 2
		room.CFrame = CFrame.new((min + max) * 0.5)
	else
		room.Size = DEFAULT_SIZE
		room.CFrame = CFrame.new(focus.Position)
	end

	CollectionService:AddTag(room, Contract.RoomTag)
	applyAttributes(room)

	local floor = room:GetAttribute("Floor") :: string
	return room, string.format("created %s on %s", room.Name, floor)
end

function Rooms.FitToSelection(room: BasePart, selection: { Instance }): string
	local filtered = {}
	for _, instance in selection do
		if instance ~= room then
			table.insert(filtered, instance)
		end
	end

	local min, max = Contract.SelectionBounds(filtered)
	if not min or not max then
		return "select the geometry to fit around, plus the room"
	end

	local size = max - min
	room.Size = Vector3.new(math.max(size.X, 4), math.max(size.Y, 4), math.max(size.Z, 4)) + PADDING * 2
	room.CFrame = CFrame.new((min + max) * 0.5)
	applyAttributes(room)
	return string.format("fitted %s to %d instances", room.Name, #filtered)
end

-- Names are the authoring surface: rename the part in the Explorer, then resync so RoomId,
-- Floor and the folder it lives under all follow.
function Rooms.Resync(): string
	local rooms = Contract.Rooms()
	local moved = 0
	local seen: { [string]: BasePart } = {}
	local duplicates = 0

	for _, room in rooms do
		local previousFloor = room:GetAttribute("Floor")
		applyAttributes(room)
		if room:GetAttribute("Floor") ~= previousFloor then
			moved += 1
		end
		if seen[room.Name] then
			duplicates += 1
		end
		seen[room.Name] = room
	end

	return string.format("resynced %d rooms, %d changed floor, %d duplicate names", #rooms, moved, duplicates)
end

-- Writes the containing RoomId onto every route node, so Strategy and ActivityPlanner can ask
-- which room a node is in without the navigation code learning about rooms.
function Rooms.StampNodes(): string
	local rooms = Contract.Rooms()
	local nodes = Contract.Nodes()
	local stamped, cleared = 0, 0

	for _, node in nodes do
		local room = Contract.RoomAt(node.Position, rooms)
		if room then
			if node:GetAttribute("RoomId") ~= room.Name then
				stamped += 1
			end
			node:SetAttribute("RoomId", room.Name)
		elseif node:GetAttribute("RoomId") ~= nil then
			node:SetAttribute("RoomId", nil)
			cleared += 1
		end
	end

	local unmatched = 0
	for _, node in nodes do
		if node:GetAttribute("RoomId") == nil then
			unmatched += 1
		end
	end

	return string.format("stamped %d nodes, cleared %d, %d of %d still outside every room",
		stamped, cleared, unmatched, #nodes)
end

return Rooms
