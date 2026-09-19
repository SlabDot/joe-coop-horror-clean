--!strict

-- Studio-only authoring tool for the room layer that sits over Joe's route network.
-- Every action returns a one-line summary. Call them from the command bar:
--   local Tool = require(game.ServerStorage.Tools.RoomGraphBuilder)
--   print(Tool.AutoLinkDoors())

local RunService = game:GetService("RunService")

local Contract = require(script.Contract)
local Doors = require(script.Doors)
local Export = require(script.Export)
local Rooms = require(script.Rooms)
local Validate = require(script.Validate)

local RoomGraphBuilder = {}

RoomGraphBuilder.Contract = Contract
RoomGraphBuilder.Doors = Doors
RoomGraphBuilder.Export = Export
RoomGraphBuilder.Rooms = Rooms
RoomGraphBuilder.Validate = Validate

local function selected(): { Instance }
	local ok, result = pcall(function()
		return (game:GetService("Selection") :: any):Get()
	end)
	return if ok and type(result) == "table" then result else {}
end

local function cameraFocus(): CFrame
	local camera = workspace.CurrentCamera
	if not camera then
		return CFrame.new()
	end
	return camera.CFrame + camera.CFrame.LookVector * 30
end

function RoomGraphBuilder.NewRoom(selection: { Instance }?): string
	local _, message = Rooms.Create(selection or selected(), cameraFocus())
	return message
end

function RoomGraphBuilder.FitRoom(room: BasePart?, selection: { Instance }?): string
	local instances = selection or selected()
	local target = room
	if not target then
		local CollectionService = game:GetService("CollectionService")
		for _, instance in instances do
			if instance:IsA("BasePart") and CollectionService:HasTag(instance, Contract.RoomTag) then
				target = instance
				break
			end
		end
	end
	if not target then
		return "select a room plus the geometry to fit around"
	end
	return Rooms.FitToSelection(target, instances)
end

function RoomGraphBuilder.Resync(): string
	return Rooms.Resync()
end

function RoomGraphBuilder.StampNodes(): string
	return Rooms.StampNodes()
end

function RoomGraphBuilder.AutoLinkDoors(): string
	return Doors.AutoLink()
end

function RoomGraphBuilder.LinkDoor(selection: { Instance }?): string
	return Doors.LinkSelection(selection or selected())
end

function RoomGraphBuilder.DoorReport(): string
	return Doors.Report()
end

function RoomGraphBuilder.Check(): string
	local problems = Validate.Run()
	if #problems == 0 then
		return "clean - no problems found"
	end
	for _, problem in problems do
		warn("[RoomGraph] " .. problem)
	end
	return string.format("%d problems (listed in Output)", #problems)
end

function RoomGraphBuilder.WriteExport(): string
	local module, summary = Export.Write()
	if module then
		return summary .. " -> ServerStorage.RoomGraphExport"
	end
	return summary
end

-- The whole authoring pass, for after rooms have been drawn and named.
function RoomGraphBuilder.Rebuild(): string
	local lines = {
		Rooms.Resync(),
		Rooms.StampNodes(),
		Doors.AutoLink(),
		RoomGraphBuilder.WriteExport(),
		RoomGraphBuilder.Check(),
	}
	return table.concat(lines, "\n")
end

if not RunService:IsStudio() then
	warn("[RoomGraph] authoring tool required outside Studio; it does nothing at runtime")
end

return RoomGraphBuilder
