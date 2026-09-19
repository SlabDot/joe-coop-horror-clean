--!strict

local CollectionService = game:GetService("CollectionService")
local Workspace = game:GetService("Workspace")

export type Floor = "basement" | "ground" | "middle" | "upper" | "outside"

local Contract = {}

Contract.RoomTag = "JoeRoom"
Contract.DoorTag = "JoeDoor"

Contract.RoomsFolderName = "Rooms"

-- Y bands measured from this place: basement sits at -123..-21, ground doors at ~22,
-- middle at ~43, upper at ~67. A room's Floor is derived from its centre, never typed by hand.
Contract.FloorBands = {
	{ floor = "basement" :: Floor, maxY = 5 },
	{ floor = "ground" :: Floor, maxY = 32 },
	{ floor = "middle" :: Floor, maxY = 55 },
	{ floor = "upper" :: Floor, maxY = math.huge },
}

Contract.RoomDefaults = {
	BaseWeight = 5,
	Light = 0.8,
}

Contract.DoorDefaults = {
	SwingDegrees = 90,
	Locked = false,
	KeyItem = "",
	NoiseLoudness = 0.45,
	JoeCanUse = true,
}

function Contract.FloorForY(y: number): Floor
	for _, band in Contract.FloorBands do
		if y <= band.maxY then
			return band.floor
		end
	end
	return "upper"
end

function Contract.RoomsFolder(): Folder
	local existing = Workspace:FindFirstChild(Contract.RoomsFolderName)
	if existing and existing:IsA("Folder") then
		return existing
	end
	local folder = Instance.new("Folder")
	folder.Name = Contract.RoomsFolderName
	folder.Parent = Workspace
	return folder
end

function Contract.FloorFolder(floor: Floor): Folder
	local rooms = Contract.RoomsFolder()
	local existing = rooms:FindFirstChild(floor)
	if existing and existing:IsA("Folder") then
		return existing
	end
	local folder = Instance.new("Folder")
	folder.Name = floor
	folder.Parent = rooms
	return folder
end

function Contract.Rooms(): { BasePart }
	local result = {}
	for _, instance in CollectionService:GetTagged(Contract.RoomTag) do
		if instance:IsA("BasePart") and instance:IsDescendantOf(Workspace) then
			table.insert(result, instance)
		end
	end
	table.sort(result, function(a, b)
		return a.Name < b.Name
	end)
	return result
end

function Contract.DoorsFolder(): Folder?
	local house = Workspace:FindFirstChild("House")
	if not house then
		return nil
	end
	local doors = house:FindFirstChild("Doors")
	return if doors and doors:IsA("Folder") then doors else nil
end

function Contract.Doors(): { Model }
	local folder = Contract.DoorsFolder()
	if not folder then
		return {}
	end
	local result = {}
	for _, child in folder:GetChildren() do
		if child:IsA("Model") then
			table.insert(result, child)
		end
	end
	return result
end

function Contract.Nodes(): { BasePart }
	local folder = Workspace:FindFirstChild("PathfindingPoints")
	if not folder then
		return {}
	end
	local result = {}
	for _, descendant in folder:GetDescendants() do
		if descendant:IsA("BasePart") then
			table.insert(result, descendant)
		end
	end
	return result
end

function Contract.ContainsPoint(room: BasePart, point: Vector3): boolean
	local localPoint = room.CFrame:PointToObjectSpace(point)
	local half = room.Size * 0.5
	return math.abs(localPoint.X) <= half.X
		and math.abs(localPoint.Y) <= half.Y
		and math.abs(localPoint.Z) <= half.Z
end

function Contract.RoomAt(point: Vector3, rooms: { BasePart }?): BasePart?
	for _, room in rooms or Contract.Rooms() do
		if Contract.ContainsPoint(room, point) then
			return room
		end
	end
	return nil
end

-- Axis-aligned bounds of whatever the user selected, so a room can be drawn around real geometry.
function Contract.SelectionBounds(instances: { Instance }): (Vector3?, Vector3?)
	local min: Vector3? = nil
	local max: Vector3? = nil

	local function absorb(part: BasePart)
		local cf, size = part.CFrame, part.Size
		for x = -1, 1, 2 do
			for y = -1, 1, 2 do
				for z = -1, 1, 2 do
					local corner = cf:PointToWorldSpace(Vector3.new(x, y, z) * size * 0.5)
					min = if min
						then Vector3.new(math.min(min.X, corner.X), math.min(min.Y, corner.Y), math.min(min.Z, corner.Z))
						else corner
					max = if max
						then Vector3.new(math.max(max.X, corner.X), math.max(max.Y, corner.Y), math.max(max.Z, corner.Z))
						else corner
				end
			end
		end
	end

	for _, instance in instances do
		if instance:IsA("BasePart") then
			absorb(instance)
		else
			for _, descendant in instance:GetDescendants() do
				if descendant:IsA("BasePart") then
					absorb(descendant)
				end
			end
		end
	end

	return min, max
end

return Contract
