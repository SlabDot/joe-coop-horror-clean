--!strict
--!optimize 2

-- // Roblox Services

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

-- // Imports

local Diagnostics = require(script.Parent.Parent.Diagnostics)
local JoeConfig = require(ReplicatedStorage.Shared.Config.JoeConfig)

-- // Constants

local FACE_TWEEN = TweenInfo.new(0.35, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
local FLOOR_PROBE_UP = 3
local FLOOR_PROBE_DOWN = 16

-- // Main

-- Joe walking up to a hiding spot, turning to face it and listening while whoever is inside holds
-- their breath. The hiding rules live behind context.spotChecker; this is only his part.
local SpotCheck = {}

-- // Local Methods

local function floorUnder(context: any, position: Vector3): Vector3
	local ignore: {Instance} = {context.rig}
	for _, player in Players:GetPlayers() do
		if player.Character then
			table.insert(ignore, player.Character)
		end
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = ignore
	local hit = Workspace:Raycast(
		position + Vector3.new(0, FLOOR_PROBE_UP, 0),
		Vector3.new(0, -(FLOOR_PROBE_UP + FLOOR_PROBE_DOWN), 0),
		params
	)
	return if hit then hit.Position else position
end

-- Same placement as Controller.Relocate: the root stands its hip height above the floor.
local function placeAt(context: any, position: Vector3, facing: Vector3)
	local floor = floorUnder(context, position)
	local standHeight = context.humanoid.HipHeight + context.rootPart.Size.Y * 0.5
	local rootPosition = floor + Vector3.new(0, standHeight, 0)
	local flat = Vector3.new(facing.X, 0, facing.Z)
	local look = if flat.Magnitude > 0.1 then flat.Unit else context.rootPart.CFrame.LookVector
	local rootCFrame = CFrame.lookAt(rootPosition, rootPosition + look)
	context.navigation:Cancel()
	context.rig:PivotTo(rootCFrame * context.rootPart.CFrame:ToObjectSpace(context.rig:GetPivot()))
	context.rootPart.AssemblyLinearVelocity = Vector3.zero
	context.humanoid:MoveTo(rootPosition)
	Diagnostics.Record("spotCheckBrought", {position = rootPosition})
end

local function face(context: any, look: Vector3)
	local root = context.rootPart
	context.humanoid:MoveTo(root.Position)
	context.humanoid.AutoRotate = false
	local target = Vector3.new(look.X, root.Position.Y, look.Z)
	if (target - root.Position).Magnitude < 0.1 then
		return
	end
	TweenService:Create(root, FACE_TWEEN, {CFrame = CFrame.lookAt(root.Position, target)}):Play()
	task.wait(FACE_TWEEN.Time)
end

-- // Public Methods

-- Walks Joe to the spot and checks it. With `bring`, a Joe who is too far away is first placed at
-- the spot's approach point, and one with no path is placed at the spot itself, so the check
-- always happens. Returns whether he got to check.
function SpotCheck.Run(context: any, spotId: string, keepGoing: () -> boolean, bring: boolean): boolean
	local checker = context.spotChecker
	if not checker then
		return false
	end
	local stand: Vector3?, look: Vector3?, approach: Vector3? = checker.stand(spotId)
	if not stand or not look then
		return false
	end

	context.humanoid.AutoRotate = true
	local tooFar = (context.rootPart.Position - stand).Magnitude > JoeConfig.Breath.BringBeyondStuds
	if bring and approach and tooFar then
		placeAt(context, approach, stand - approach)
	end

	local token = context.navigation:NewToken()
	local arrived = context.navigation:FollowPath(floorUnder(context, stand), token, keepGoing, context.serverLagging)
	if not keepGoing() then
		return false
	end
	if not arrived then
		if not bring then
			return false
		end
		placeAt(context, stand, look - stand)
	end

	face(context, look)
	if not keepGoing() then
		context.humanoid.AutoRotate = true
		return false
	end
	Diagnostics.Record("spotCheck", {spotId = spotId})
	checker.check(spotId, keepGoing)
	context.humanoid.AutoRotate = true
	return true
end

return SpotCheck
