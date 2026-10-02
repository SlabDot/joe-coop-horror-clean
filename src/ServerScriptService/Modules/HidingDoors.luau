--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local JoeConfig = require(ReplicatedStorage.Shared.Config.JoeConfig)

local DOOR_PATTERN = "^Door%d*$"
local FLAT = Vector3.new(1, 0, 1)

type Door = {
	angle: NumberValue,
}

type Swing = {
	doors: { Door },
	generation: number,
	tweens: { Tween },
}

-- Swings a hiding spot's doors. Each door turns about its outer edge, the one away from the spot's
-- middle, and opens toward the way out.
local HidingDoors = {}

local swings: { [Model]: Swing } = {}

local function boxOf(instance: PVInstance): (CFrame, Vector3)
	if instance:IsA("Model") then
		return instance:GetBoundingBox()
	end
	local part = instance :: BasePart
	return part.CFrame, part.Size
end

local function flatDistance(a: Vector3, b: Vector3): number
	return ((a - b) * FLAT).Magnitude
end

local function readDoor(instance: PVInstance, inside: Vector3, outside: Vector3): Door
	local box, size = boxOf(instance)
	local widthAxis, width, depthAxis, depth = box.RightVector, size.X, box.LookVector, size.Z
	if size.Z > size.X then
		widthAxis, width, depthAxis, depth = box.LookVector, size.Z, box.RightVector, size.X
	end
	if depthAxis:Dot(outside - box.Position) < 0 then
		depthAxis = -depthAxis
	end

	local edgeA = box.Position + widthAxis * width / 2
	local edgeB = box.Position - widthAxis * width / 2
	local edge = if flatDistance(edgeA, inside) > flatDistance(edgeB, inside) then edgeA else edgeB
	local hinge = CFrame.new(edge + depthAxis * depth / 2)

	local opened = hinge * CFrame.Angles(0, math.rad(90), 0) * hinge:Inverse() * box
	local sign = if flatDistance(opened.Position, outside) < flatDistance(box.Position, outside) then 1 else -1

	local closed = hinge:Inverse() * instance:GetPivot()
	local angle = Instance.new("NumberValue")
	angle.Changed:Connect(function(degrees)
		instance:PivotTo(hinge * CFrame.Angles(0, math.rad(degrees) * sign, 0) * closed)
	end)
	return { angle = angle }
end

local function stop(swing: Swing)
	swing.generation += 1
	for _, tween in swing.tweens do
		tween:Cancel()
	end
	table.clear(swing.tweens)
end

-- Reads the doors once, while they are shut as authored, then stands them open: an empty spot
-- waits open.
function HidingDoors.Track(model: Model, inside: Vector3, outside: Vector3)
	if swings[model] then
		return
	end
	local doors: { Door } = {}
	for _, child in model:GetChildren() do
		if child:IsA("PVInstance") and string.match(child.Name, DOOR_PATTERN) then
			table.insert(doors, readDoor(child, inside, outside))
		end
	end
	if #doors == 0 then
		return
	end
	for _, door in doors do
		door.angle.Value = JoeConfig.Hiding.DoorOpenDegrees
	end
	local swing: Swing = { doors = doors, generation = 0, tweens = {} }
	swings[model] = swing
	model.Destroying:Once(function()
		stop(swing)
		for _, door in doors do
			door.angle:Destroy()
		end
		swings[model] = nil
	end)
end

local function turn(swing: Swing, degrees: number, seconds: number)
	local info = TweenInfo.new(seconds, Enum.EasingStyle.Quad, Enum.EasingDirection.InOut)
	table.clear(swing.tweens)
	for _, door in swing.doors do
		local tween = TweenService:Create(door.angle, info, { Value = degrees })
		table.insert(swing.tweens, tween)
		tween:Play()
	end
	if swing.tweens[1] then
		swing.tweens[1].Completed:Wait()
	end
end

-- Swings the doors wide; with someone inside they then pull to, short of shut.
function HidingDoors.Swing(model: Model, occupied: boolean)
	local swing = swings[model]
	if not swing then
		return
	end
	stop(swing)
	local generation = swing.generation
	local Hiding = JoeConfig.Hiding
	task.spawn(function()
		turn(swing, Hiding.DoorOpenDegrees, Hiding.DoorOpenSeconds)
		if not occupied or swing.generation ~= generation then
			return
		end
		turn(swing, Hiding.DoorAjarDegrees, Hiding.DoorCloseSeconds)
	end)
end

-- Leaning out pushes the doors wider; leaning back lets them fall to ajar.
function HidingDoors.Peek(model: Model, peeking: boolean)
	local swing = swings[model]
	if not swing then
		return
	end
	stop(swing)
	local Hiding = JoeConfig.Hiding
	task.spawn(turn, swing, if peeking then Hiding.DoorPeekDegrees else Hiding.DoorAjarDegrees, Hiding.DoorPeekSeconds)
end

return HidingDoors
