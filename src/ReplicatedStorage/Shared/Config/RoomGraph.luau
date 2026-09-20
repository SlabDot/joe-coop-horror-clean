--!strict

export type Floor = "Basement" | "Ground" | "Upper" | "Attic" | "Yard"
export type LinkKind = "Door" | "Open" | "Stairs" | "Window"

export type Room = {
	id: string,
	floor: Floor,
	indoor: boolean,
	-- Relative chance Routine picks this room before recency, adjacency and searched modifiers.
	baseWeight: number,
	-- Authored light level 0-1 used by Perception when no LightSource covers the player.
	light: number,
	hidingSpots: boolean,
	materialSpawns: boolean,
	objectives: boolean,
}

export type Link = {
	a: string,
	b: string,
	kind: LinkKind,
	doorId: string?,
	-- A window or crawl route the player may take and Joe may not. Search still lists it as an
	-- exit the target could have used; Locomotion never paths through it.
	joeCanUse: boolean,
}

local RoomGraph = {}

RoomGraph.Rooms = {
	Basement = {
		id = "Basement",
		floor = "Basement",
		indoor = true,
		baseWeight = 3,
		light = 0.25,
		hidingSpots = true,
		materialSpawns = true,
		objectives = true,
	},
	BoilerRoom = {
		id = "BoilerRoom",
		floor = "Basement",
		indoor = true,
		baseWeight = 2,
		light = 0.2,
		hidingSpots = false,
		materialSpawns = true,
		objectives = false,
	},
	StorageRoom = {
		id = "StorageRoom",
		floor = "Basement",
		indoor = true,
		baseWeight = 2,
		light = 0.2,
		hidingSpots = true,
		materialSpawns = true,
		objectives = false,
	},

	Entryway = {
		id = "Entryway",
		floor = "Ground",
		indoor = true,
		baseWeight = 8,
		light = 0.8,
		hidingSpots = false,
		materialSpawns = true,
		objectives = false,
	},
	LivingRoom = {
		id = "LivingRoom",
		floor = "Ground",
		indoor = true,
		baseWeight = 10,
		light = 1,
		hidingSpots = true,
		materialSpawns = true,
		objectives = false,
	},
	Kitchen = {
		id = "Kitchen",
		floor = "Ground",
		indoor = true,
		baseWeight = 10,
		light = 1,
		hidingSpots = true,
		materialSpawns = true,
		objectives = false,
	},
	DiningRoom = {
		id = "DiningRoom",
		floor = "Ground",
		indoor = true,
		baseWeight = 6,
		light = 0.9,
		hidingSpots = true,
		materialSpawns = true,
		objectives = false,
	},
	Hallway = {
		id = "Hallway",
		floor = "Ground",
		indoor = true,
		baseWeight = 7,
		light = 0.7,
		hidingSpots = false,
		materialSpawns = false,
		objectives = true,
	},
	Bathroom = {
		id = "Bathroom",
		floor = "Ground",
		indoor = true,
		baseWeight = 2,
		light = 0.8,
		hidingSpots = true,
		materialSpawns = true,
		objectives = false,
	},
	Study = {
		id = "Study",
		floor = "Ground",
		indoor = true,
		baseWeight = 5,
		light = 0.7,
		hidingSpots = true,
		materialSpawns = true,
		objectives = true,
	},
	Garage = {
		id = "Garage",
		floor = "Ground",
		indoor = true,
		baseWeight = 4,
		light = 0.5,
		hidingSpots = true,
		materialSpawns = true,
		objectives = true,
	},

	UpperHall = {
		id = "UpperHall",
		floor = "Upper",
		indoor = true,
		baseWeight = 6,
		light = 0.6,
		hidingSpots = false,
		materialSpawns = false,
		objectives = false,
	},
	MasterBedroom = {
		id = "MasterBedroom",
		floor = "Upper",
		indoor = true,
		baseWeight = 8,
		light = 0.8,
		hidingSpots = true,
		materialSpawns = true,
		objectives = false,
	},
	ChildBedroom = {
		id = "ChildBedroom",
		floor = "Upper",
		indoor = true,
		baseWeight = 5,
		light = 0.8,
		hidingSpots = true,
		materialSpawns = true,
		objectives = false,
	},
	UpperBathroom = {
		id = "UpperBathroom",
		floor = "Upper",
		indoor = true,
		baseWeight = 2,
		light = 0.8,
		hidingSpots = true,
		materialSpawns = true,
		objectives = false,
	},
	Office = {
		id = "Office",
		floor = "Upper",
		indoor = true,
		baseWeight = 5,
		light = 0.7,
		hidingSpots = true,
		materialSpawns = true,
		objectives = false,
	},

	Attic = {
		id = "Attic",
		floor = "Attic",
		indoor = true,
		baseWeight = 2,
		light = 0.3,
		hidingSpots = true,
		materialSpawns = true,
		objectives = false,
	},

	FrontYard = {
		id = "FrontYard",
		floor = "Yard",
		indoor = false,
		baseWeight = 3,
		light = 0.6,
		hidingSpots = true,
		materialSpawns = false,
		objectives = false,
	},
	BackYard = {
		id = "BackYard",
		floor = "Yard",
		indoor = false,
		baseWeight = 3,
		light = 0.5,
		hidingSpots = true,
		materialSpawns = true,
		objectives = false,
	},
	SideYard = {
		id = "SideYard",
		floor = "Yard",
		indoor = false,
		baseWeight = 2,
		light = 0.5,
		hidingSpots = false,
		materialSpawns = false,
		objectives = true,
	},
	Shed = {
		id = "Shed",
		floor = "Yard",
		indoor = true,
		baseWeight = 2,
		light = 0.35,
		hidingSpots = true,
		materialSpawns = true,
		objectives = false,
	},
} :: { [string]: Room }

RoomGraph.Links = {
	{ a = "FrontYard", b = "Entryway", kind = "Door", doorId = "FrontDoor", joeCanUse = true },
	{ a = "LivingRoom", b = "FrontYard", kind = "Window", doorId = "LivingRoomWindow", joeCanUse = false },
	{ a = "Entryway", b = "LivingRoom", kind = "Open", joeCanUse = true },
	{ a = "Entryway", b = "Hallway", kind = "Open", joeCanUse = true },
	{ a = "Entryway", b = "UpperHall", kind = "Stairs", joeCanUse = true },
	{ a = "LivingRoom", b = "DiningRoom", kind = "Open", joeCanUse = true },
	{ a = "DiningRoom", b = "Kitchen", kind = "Open", joeCanUse = true },
	{ a = "Kitchen", b = "Hallway", kind = "Door", doorId = "KitchenDoor", joeCanUse = true },
	{ a = "Kitchen", b = "BackYard", kind = "Door", doorId = "BackDoor", joeCanUse = true },
	{ a = "Hallway", b = "Bathroom", kind = "Door", doorId = "BathroomDoor", joeCanUse = true },
	{ a = "Hallway", b = "Study", kind = "Door", doorId = "StudyDoor", joeCanUse = true },
	{ a = "Hallway", b = "Garage", kind = "Door", doorId = "GarageDoor", joeCanUse = true },
	{ a = "Hallway", b = "Basement", kind = "Door", doorId = "BasementDoor", joeCanUse = true },
	{ a = "Garage", b = "SideYard", kind = "Door", doorId = "GarageSideDoor", joeCanUse = true },

	{ a = "Basement", b = "BoilerRoom", kind = "Open", joeCanUse = true },
	{ a = "Basement", b = "StorageRoom", kind = "Door", doorId = "StorageDoor", joeCanUse = true },

	{ a = "UpperHall", b = "MasterBedroom", kind = "Door", doorId = "MasterDoor", joeCanUse = true },
	{ a = "UpperHall", b = "ChildBedroom", kind = "Door", doorId = "ChildDoor", joeCanUse = true },
	{ a = "UpperHall", b = "UpperBathroom", kind = "Door", doorId = "UpperBathroomDoor", joeCanUse = true },
	{ a = "UpperHall", b = "Office", kind = "Door", doorId = "OfficeDoor", joeCanUse = true },
	{ a = "UpperHall", b = "Attic", kind = "Stairs", doorId = "AtticHatch", joeCanUse = true },

	{ a = "FrontYard", b = "SideYard", kind = "Open", joeCanUse = true },
	{ a = "SideYard", b = "BackYard", kind = "Open", joeCanUse = true },
	{ a = "BackYard", b = "Shed", kind = "Door", doorId = "ShedDoor", joeCanUse = true },
} :: { Link }

local function pairKey(a: string, b: string): string
	return if a < b then a .. "|" .. b else b .. "|" .. a
end

local neighbours: { [string]: { string } } = {}
local joeNeighbours: { [string]: { string } } = {}
local linkByPair: { [string]: Link } = {}

for _, link in RoomGraph.Links do
	linkByPair[pairKey(link.a, link.b)] = link
	for _, pair in { { link.a, link.b }, { link.b, link.a } } do
		local from, to = pair[1], pair[2]
		local list = neighbours[from]
		if not list then
			list = {}
			neighbours[from] = list
		end
		table.insert(list, to)
		if link.joeCanUse then
			local joeList = joeNeighbours[from]
			if not joeList then
				joeList = {}
				joeNeighbours[from] = joeList
			end
			table.insert(joeList, to)
		end
	end
end

local EMPTY: { string } = {}

function RoomGraph.Get(roomId: string): Room?
	return RoomGraph.Rooms[roomId]
end

function RoomGraph.Neighbours(roomId: string, joeOnly: boolean?): { string }
	local source = if joeOnly then joeNeighbours else neighbours
	return source[roomId] or EMPTY
end

function RoomGraph.LinkBetween(a: string, b: string): Link?
	return linkByPair[pairKey(a, b)]
end

function RoomGraph.AreAdjacent(a: string, b: string): boolean
	return linkByPair[pairKey(a, b)] ~= nil
end

function RoomGraph.RoomsOnFloor(floor: Floor): { string }
	local result = {}
	for id, room in RoomGraph.Rooms do
		if room.floor == floor then
			table.insert(result, id)
		end
	end
	table.sort(result)
	return result
end

function RoomGraph.RoomsWith(flag: "hidingSpots" | "materialSpawns" | "objectives"): { string }
	local result = {}
	for id, room in RoomGraph.Rooms do
		if (room :: any)[flag] then
			table.insert(result, id)
		end
	end
	table.sort(result)
	return result
end

-- Breadth-first room hops, not a navmesh path: Search and Routine use it to order candidate rooms,
-- Locomotion still computes the real path with PathfindingService.
function RoomGraph.Path(from: string, to: string, joeOnly: boolean?): { string }?
	if from == to then
		return { from }
	end
	if not RoomGraph.Rooms[from] or not RoomGraph.Rooms[to] then
		return nil
	end

	local cameFrom: { [string]: string } = {}
	local visited: { [string]: boolean } = { [from] = true }
	local queue = { from }
	local head = 1

	while head <= #queue do
		local current = queue[head]
		head += 1
		for _, neighbour in RoomGraph.Neighbours(current, joeOnly) do
			if visited[neighbour] then
				continue
			end
			visited[neighbour] = true
			cameFrom[neighbour] = current
			if neighbour == to then
				local path = { to }
				local step = to
				while cameFrom[step] do
					step = cameFrom[step]
					table.insert(path, 1, step)
				end
				return path
			end
			table.insert(queue, neighbour)
		end
	end

	return nil
end

function RoomGraph.Hops(from: string, to: string, joeOnly: boolean?): number?
	local path = RoomGraph.Path(from, to, joeOnly)
	return if path then #path - 1 else nil
end

-- Returns every problem in the graph itself. The house is checked separately by HouseService at
-- round start; this only catches a config that could never describe a valid house.
function RoomGraph.Validate(): { string }
	local problems = {}

	for id, room in RoomGraph.Rooms do
		if room.id ~= id then
			table.insert(problems, `room key '{id}' does not match its id field '{room.id}'`)
		end
		if #RoomGraph.Neighbours(id) == 0 then
			table.insert(problems, `room '{id}' has no links`)
		end
	end

	local seenDoors: { [string]: boolean } = {}
	for _, link in RoomGraph.Links do
		if not RoomGraph.Rooms[link.a] then
			table.insert(problems, `link references unknown room '{link.a}'`)
		end
		if not RoomGraph.Rooms[link.b] then
			table.insert(problems, `link references unknown room '{link.b}'`)
		end
		if link.a == link.b then
			table.insert(problems, `link from '{link.a}' to itself`)
		end
		local doorId = link.doorId
		if doorId then
			if seenDoors[doorId] then
				table.insert(problems, `duplicate doorId '{doorId}'`)
			end
			seenDoors[doorId] = true
		elseif link.kind == "Door" then
			table.insert(problems, `Door link '{link.a}' - '{link.b}' has no doorId`)
		end
	end

	local anyRoom: string? = nil
	for id in RoomGraph.Rooms do
		anyRoom = id
		break
	end
	if anyRoom then
		for id in RoomGraph.Rooms do
			if not RoomGraph.Path(anyRoom, id, true) then
				table.insert(problems, `room '{id}' is unreachable by Joe from '{anyRoom}'`)
			end
		end
	end

	return problems
end

export type Graph = typeof(RoomGraph)

return RoomGraph
