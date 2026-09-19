--!strict

local CollectionService = game:GetService("CollectionService")

local Contract = require(script.Parent.Contract)

local PROBE_DISTANCES = { 3, 6, 10, 16 }

local Doors = {}

-- A door's thin axis is the one it swings across, so it points at the two rooms it joins.
-- Y is excluded: a door is never thinner vertically than horizontally, and a flat trapdoor
-- would otherwise resolve to the floor above and below.
local function normalOf(cf: CFrame, size: Vector3): Vector3
	if size.X <= size.Z then
		return cf.RightVector
	end
	return cf.LookVector
end

local function sortedDoors(): { Model }
	local doors = Contract.Doors()
	table.sort(doors, function(a, b)
		local pa, pb = a:GetPivot().Position, b:GetPivot().Position
		if pa.Y ~= pb.Y then
			return pa.Y < pb.Y
		end
		if pa.X ~= pb.X then
			return pa.X < pb.X
		end
		return pa.Z < pb.Z
	end)
	return doors
end

local function isInteractive(door: Model): boolean
	return door:FindFirstChild("hitbox") ~= nil
		and door:FindFirstChild("HingeConstraint") ~= nil
		and door:FindFirstChild("Open") ~= nil
end

function Doors.AutoLink(): string
	local rooms = Contract.Rooms()
	if #rooms == 0 then
		return "no rooms yet - draw rooms before linking doors"
	end

	local doors = sortedDoors()
	local linked, halfLinked, unlinked = 0, 0, 0

	for index, door in doors do
		local cf, size = door:GetBoundingBox()
		local normal = normalOf(cf, size)
		local origin = cf.Position

		local sideA: BasePart? = nil
		local sideB: BasePart? = nil
		for _, distance in PROBE_DISTANCES do
			if not sideA then
				sideA = Contract.RoomAt(origin - normal * distance, rooms)
			end
			if not sideB then
				sideB = Contract.RoomAt(origin + normal * distance, rooms)
			end
		end

		if sideA and sideB and sideA == sideB then
			sideB = nil
		end

		door:SetAttribute("DoorId", string.format("Door%02d", index))
		door:SetAttribute("RoomA", if sideA then sideA.Name else "")
		door:SetAttribute("RoomB", if sideB then sideB.Name else "")
		door:SetAttribute("Interactive", isInteractive(door))
		if door:GetAttribute("JoeCanUse") == nil then
			door:SetAttribute("JoeCanUse", Contract.DoorDefaults.JoeCanUse)
		end
		if door:GetAttribute("Locked") == nil then
			door:SetAttribute("Locked", Contract.DoorDefaults.Locked)
		end
		if door:GetAttribute("KeyItem") == nil then
			door:SetAttribute("KeyItem", Contract.DoorDefaults.KeyItem)
		end
		if door:GetAttribute("NoiseLoudness") == nil then
			door:SetAttribute("NoiseLoudness", Contract.DoorDefaults.NoiseLoudness)
		end
		CollectionService:AddTag(door, Contract.DoorTag)

		if sideA and sideB then
			linked += 1
		elseif sideA or sideB then
			halfLinked += 1
		else
			unlinked += 1
		end
	end

	return string.format("%d doors: %d linked both sides, %d one side, %d neither",
		#doors, linked, halfLinked, unlinked)
end

-- Selected door gets its two rooms from the two selected rooms, for the cases the probe
-- cannot resolve (a door opening into a stairwell, a door flush with a wall).
function Doors.LinkSelection(selection: { Instance }): string
	local door: Model? = nil
	local picked: { BasePart } = {}

	for _, instance in selection do
		if instance:IsA("Model") and instance:IsDescendantOf(Contract.DoorsFolder() or instance) then
			door = instance
		elseif instance:IsA("BasePart") and CollectionService:HasTag(instance, Contract.RoomTag) then
			table.insert(picked, instance)
		end
	end

	if not door then
		return "select one door model plus two rooms"
	end
	if #picked ~= 2 then
		return string.format("select exactly two rooms (got %d)", #picked)
	end

	door:SetAttribute("RoomA", picked[1].Name)
	door:SetAttribute("RoomB", picked[2].Name)
	door:SetAttribute("Interactive", isInteractive(door))
	CollectionService:AddTag(door, Contract.DoorTag)

	return string.format("%s joins %s and %s",
		tostring(door:GetAttribute("DoorId")), picked[1].Name, picked[2].Name)
end

function Doors.Report(): string
	local doors = Contract.Doors()
	local interactive, dead = 0, 0
	local perFloor: { [string]: number } = {}

	for _, door in doors do
		if isInteractive(door) then
			interactive += 1
		else
			dead += 1
			local floor = Contract.FloorForY(door:GetPivot().Position.Y)
			perFloor[floor] = (perFloor[floor] or 0) + 1
		end
	end

	local parts = {}
	for floor, count in perFloor do
		table.insert(parts, string.format("%s=%d", floor, count))
	end
	table.sort(parts)

	return string.format("%d doors: %d interactive, %d inert [%s]",
		#doors, interactive, dead, table.concat(parts, " "))
end

return Doors
