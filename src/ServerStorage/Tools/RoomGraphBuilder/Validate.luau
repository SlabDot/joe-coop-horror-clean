--!strict

local CollectionService = game:GetService("CollectionService")

local Contract = require(script.Parent.Contract)

local Validate = {}

local function connectivity(rooms: { BasePart }): { [string]: boolean }
	local neighbours: { [string]: { string } } = {}

	local function join(a: string, b: string)
		local list = neighbours[a]
		if not list then
			list = {}
			neighbours[a] = list
		end
		table.insert(list, b)
	end

	for _, door in Contract.Doors() do
		local a = door:GetAttribute("RoomA")
		local b = door:GetAttribute("RoomB")
		if type(a) == "string" and type(b) == "string" and a ~= "" and b ~= "" then
			join(a, b)
			join(b, a)
		end
	end

	local reached: { [string]: boolean } = {}
	if #rooms == 0 then
		return reached
	end

	local queue = { rooms[1].Name }
	reached[rooms[1].Name] = true
	local head = 1
	while head <= #queue do
		local current = queue[head]
		head += 1
		for _, neighbour in neighbours[current] or {} do
			if not reached[neighbour] then
				reached[neighbour] = true
				table.insert(queue, neighbour)
			end
		end
	end

	return reached
end

function Validate.Run(): { string }
	local problems = {}
	local rooms = Contract.Rooms()

	if #rooms == 0 then
		table.insert(problems, "no rooms tagged " .. Contract.RoomTag)
		return problems
	end

	local byName: { [string]: number } = {}
	for _, room in rooms do
		byName[room.Name] = (byName[room.Name] or 0) + 1
	end
	for name, count in byName do
		if count > 1 then
			table.insert(problems, string.format("duplicate room name '%s' (%d parts)", name, count))
		end
	end

	for _, room in rooms do
		if room:GetAttribute("RoomId") ~= room.Name then
			table.insert(problems, string.format("room '%s' RoomId is stale - run Resync", room.Name))
		end
		if room.CanCollide then
			table.insert(problems, string.format("room '%s' is collidable and will block pathfinding", room.Name))
		end
	end

	local nodes = Contract.Nodes()
	local roomsWithNodes: { [string]: boolean } = {}
	local unmatchedNodes = 0
	for _, node in nodes do
		local roomId = node:GetAttribute("RoomId")
		if type(roomId) == "string" then
			roomsWithNodes[roomId] = true
		elseif node:GetAttribute("Environment") == "indoor" then
			unmatchedNodes += 1
		end
	end

	if unmatchedNodes > 0 then
		table.insert(problems, string.format("%d indoor route nodes sit outside every room", unmatchedNodes))
	end

	for _, room in rooms do
		if not roomsWithNodes[room.Name] then
			table.insert(problems, string.format("room '%s' contains no route node - Joe can never go there", room.Name))
		end
	end

	local linkedDoors, taggedDoors = 0, 0
	for _, door in Contract.Doors() do
		if CollectionService:HasTag(door, Contract.DoorTag) then
			taggedDoors += 1
			local a = door:GetAttribute("RoomA")
			local b = door:GetAttribute("RoomB")
			if a == "" or b == "" or a == nil or b == nil then
				table.insert(problems, string.format("door '%s' is not linked to two rooms",
					tostring(door:GetAttribute("DoorId"))))
			else
				linkedDoors += 1
				if not byName[a :: string] then
					table.insert(problems, string.format("door '%s' names unknown room '%s'",
						tostring(door:GetAttribute("DoorId")), tostring(a)))
				end
				if not byName[b :: string] then
					table.insert(problems, string.format("door '%s' names unknown room '%s'",
						tostring(door:GetAttribute("DoorId")), tostring(b)))
				end
			end
			if door:GetAttribute("Interactive") == false then
				table.insert(problems, string.format("door '%s' has no hinge - Joe cannot open it",
					tostring(door:GetAttribute("DoorId"))))
			end
		end
	end

	if taggedDoors == 0 then
		table.insert(problems, "no doors tagged - run Auto-link doors")
	end

	local reached = connectivity(rooms)
	for _, room in rooms do
		if not reached[room.Name] then
			table.insert(problems, string.format("room '%s' is not reachable through any door link", room.Name))
		end
	end

	return problems
end

return Validate
