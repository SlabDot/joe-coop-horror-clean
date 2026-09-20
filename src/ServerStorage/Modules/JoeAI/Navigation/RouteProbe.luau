--!strict
--!optimize 2

--[[
	Physical validation of route segments with the agent's real volume.
	Pass-through parts are excluded up-front by NavigationWorld, so every probe
	is a single cast instead of an iterative re-cast loop, and forbidden areas
	are tested with an inclusive filter that only contains the forbidden parts.
]]

-- Roblox Services

local Workspace = game:GetService("Workspace")

-- Imports

local Config = require(script.Parent.Parent.Config)
local NavigationWorld = require(script.Parent.NavigationWorld)
local RouteMath = require(script.Parent.RouteMath)

-- Types

export type Probe = {
	Context: NavigationWorld.ProbeContext,
	Clearance: number,
	JumpHeight: number,
	WalkSpeed: number?,
	CastSize: Vector3,
	LookaheadCastSize: Vector3,
}

-- Constants

local AGENT = Config.AgentParameters
local MINIMUM_GROUND_NORMAL = 0.35
local FLOOR_HEIGHT_TOLERANCE = 1.75
local FLOOR_SAMPLE_SPACING = math.max(AGENT.AgentRadius * 1.5, 2)
local JUMP_PROBE_SEGMENTS = 8
local MINIMUM_CAST_DISTANCE = 0.05
local INTO_PART_DOT = -0.05
local CAST_SIZE = Vector3.new(AGENT.AgentRadius * 1.8, math.max(1, AGENT.AgentHeight - 1.5), AGENT.AgentRadius * 1.8)
local LOOKAHEAD_WIDTH_SCALE = math.clamp(RouteMath.SafeNumber(Config.PathRouteProbeWidthScale, 0.7, 0.25, 1), 0.25, 1)
local LOOKAHEAD_CAST_SIZE = Vector3.new(CAST_SIZE.X * LOOKAHEAD_WIDTH_SCALE, CAST_SIZE.Y, CAST_SIZE.Z * LOOKAHEAD_WIDTH_SCALE)
local VERTICAL_TOLERANCE = Config.WaypointVerticalTolerance
local MAXIMUM_WALK_GRADE = Config.PathMaximumWalkGrade
local JUMP_HEIGHT_MARGIN = Config.PathJumpHeightMargin
local MAXIMUM_DROP_HEIGHT = Config.PathMaximumDropHeight
local UP = Vector3.yAxis

-- Main

local RouteProbe = {}

-- Private Methods

local function _blockcast(_probe: Probe, _origin: Vector3, _offset: Vector3): RaycastResult?
	return Workspace:Blockcast(CFrame.new(_origin), _probe.CastSize, _offset, _probe.Context.Raycast)
end

-- Blockcast ignores geometry already overlapping its start volume. That happens
-- exactly when the agent touches a fence or a corner, so the initial volume is
-- inspected separately and only movement pressing further into a part is rejected.
local function _horizontalExit(_part: BasePart, _origin: Vector3): Vector3?
	local _closest = _part:GetClosestPointOnSurface(_origin)
	local _away, _length = RouteMath.HorizontalUnit(_origin - _closest)

	if _away and _length > MINIMUM_CAST_DISTANCE then
		return _away
	end

	local _local = _part.CFrame:PointToObjectSpace(_origin)
	local _half = _part.Size * 0.5
	local _xPenetration = _half.X - math.abs(_local.X)
	local _zPenetration = _half.Z - math.abs(_local.Z)
	local _localExit = if _xPenetration <= _zPenetration
		then Vector3.new(if _local.X >= 0 then 1 else -1, 0, 0)
		else Vector3.new(0, 0, if _local.Z >= 0 then 1 else -1)
	local _exit = RouteMath.HorizontalUnit(_part.CFrame:VectorToWorldSpace(_localExit))

	return _exit
end

local function _isMovingInto(_part: BasePart, _origin: Vector3, _direction: Vector3): boolean
	local _exit = _horizontalExit(_part, _origin)

	if not _exit then
		return true
	end

	return _direction:Dot(_exit) < INTO_PART_DOT
end

local function _initialOverlapBlocksWalk(_probe: Probe, _origin: Vector3, _offset: Vector3): boolean
	local _direction = RouteMath.HorizontalUnit(_offset)

	if not _direction then
		return false
	end

	for _, _part in Workspace:GetPartBoundsInBox(CFrame.new(_origin), _probe.CastSize, _probe.Context.Overlap) do
		if _isMovingInto(_part, _origin, _direction) then
			return true
		end
	end

	return false
end

local function _worldTop(_part: BasePart): number
	local _half = _part.Size * 0.5
	local _frame = _part.CFrame
	local _extent = math.abs(_frame.RightVector.Y) * _half.X
		+ math.abs(_frame.UpVector.Y) * _half.Y
		+ math.abs(_frame.LookVector.Y) * _half.Z

	return _part.Position.Y + _extent
end

local function _initialOverlapBlocksJump(_probe: Probe, _origin: Vector3, _target: Vector3): boolean
	local _direction = RouteMath.HorizontalUnit(_target - _origin)

	if not _direction then
		return false
	end

	local _apexY = _origin.Y + math.max(_probe.JumpHeight, 0)
	local _bottomAtApex = _apexY - _probe.CastSize.Y * 0.5

	for _, _part in Workspace:GetPartBoundsInBox(CFrame.new(_origin), _probe.CastSize, _probe.Context.Overlap) do
		if _isMovingInto(_part, _origin, _direction) and _worldTop(_part) + JUMP_HEIGHT_MARGIN >= _bottomAtApex then
			return true
		end
	end

	return false
end

local function _crossesForbidden(_probe: Probe, _origin: Vector3, _target: Vector3): boolean
	local _forbidden = _probe.Context.Forbidden

	if not _forbidden then
		return false
	end

	local _offset = _target - _origin
	local _length = _offset.Magnitude

	if _length <= 0.1 then
		return false
	end

	local _size = Vector3.new(AGENT.AgentRadius * 2, AGENT.AgentHeight, _length)
	local _corridor = CFrame.lookAlong(_origin + _offset * 0.5, _offset / _length)

	return #Workspace:GetPartBoundsInBox(_corridor, _size, _forbidden) > 0
end

local function _hasContinuousFloor(_probe: Probe, _origin: Vector3, _target: Vector3): boolean
	local _horizontal = RouteMath.HorizontalDistance(_origin, _target)
	local _samples = math.max(1, math.ceil(_horizontal / FLOOR_SAMPLE_SPACING))
	local _clearance = _probe.Clearance
	local _castLength = -(_clearance + FLOOR_HEIGHT_TOLERANCE + 1)
	local _params = _probe.Context.Raycast

	for _index = 0, _samples do
		local _sample = _origin:Lerp(_target, _index / _samples)
		local _ground = Workspace:Raycast(_sample + UP, Vector3.new(0, _castLength, 0), _params)

		if not _ground or _ground.Normal.Y < MINIMUM_GROUND_NORMAL then
			return false
		end

		if math.abs(_ground.Position.Y - (_sample.Y - _clearance)) > FLOOR_HEIGHT_TOLERANCE then
			return false
		end
	end

	return true
end

-- Public Methods

function RouteProbe.NewProbe(_context: NavigationWorld.ProbeContext, _clearance: number, _jumpHeight: number, _walkSpeed: number?): Probe
	return {
		Context = _context,
		Clearance = _clearance,
		JumpHeight = _jumpHeight,
		WalkSpeed = _walkSpeed,
		CastSize = CAST_SIZE,
		LookaheadCastSize = LOOKAHEAD_CAST_SIZE,
	}
end

-- Walkable corridor with a continuous floor. Positions are agent centers.
function RouteProbe.CanTraverse(_probe: Probe, _origin: Vector3, _target: Vector3): boolean
	local _vertical = math.abs(_origin.Y - _target.Y)
	local _horizontal = RouteMath.HorizontalDistance(_origin, _target)

	if _vertical > VERTICAL_TOLERANCE and (_horizontal <= 0.1 or _vertical / _horizontal > MAXIMUM_WALK_GRADE) then
		return false
	end

	local _offset = _target - _origin

	-- Arrival tolerance belongs to the follower. A short edge can still point
	-- straight through the fence currently touching the agent.
	if _offset.Magnitude <= MINIMUM_CAST_DISTANCE then
		return true
	end

	if _crossesForbidden(_probe, _origin, _target)
		or _initialOverlapBlocksWalk(_probe, _origin, _offset)
		or _blockcast(_probe, _origin, _offset) then
		return false
	end

	return _hasContinuousFloor(_probe, _origin, _target)
end

-- Obstruction-only test for a corridor the planner already validated. No floor
-- sampling or grade limit, so ramps and stairs are never reported as blocked,
-- and the narrower volume tolerates navmesh waypoints that hug corners.
-- Geometry already overlapping the start volume is ignored on purpose: it is
-- the wall the agent is brushing, not something new in the way.
function RouteProbe.IsCorridorClear(_probe: Probe, _origin: Vector3, _target: Vector3): boolean
	local _offset = _target - _origin

	if _offset.Magnitude <= MINIMUM_CAST_DISTANCE then
		return true
	end

	return Workspace:Blockcast(CFrame.new(_origin), _probe.LookaheadCastSize, _offset, _probe.Context.Raycast) == nil
end

-- Walkable corridor without floor sampling (graph edges already sit on ground).
function RouteProbe.CanTraverseSegment(_probe: Probe, _origin: Vector3, _target: Vector3): boolean
	local _vertical = math.abs(_origin.Y - _target.Y)

	if _vertical > VERTICAL_TOLERANCE then
		local _horizontal = RouteMath.HorizontalDistance(_origin, _target)

		if _horizontal <= 0.1 or _vertical / _horizontal > MAXIMUM_WALK_GRADE then
			return false
		end
	end

	local _offset = _target - _origin

	if _offset.Magnitude <= MINIMUM_CAST_DISTANCE then
		return true
	end

	return not _crossesForbidden(_probe, _origin, _target)
		and not _initialOverlapBlocksWalk(_probe, _origin, _offset)
		and _blockcast(_probe, _origin, _offset) == nil
end

function RouteProbe.GetJumpDuration(_probe: Probe, _origin: Vector3, _target: Vector3): number?
	local rise = _target.Y - _origin.Y
	local height = math.max(_probe.JumpHeight, 0)
	if height <= JUMP_HEIGHT_MARGIN or rise > height - JUMP_HEIGHT_MARGIN
		or -rise > MAXIMUM_DROP_HEIGHT then
		return nil
	end
	local gravity = math.max(Workspace.Gravity, 0.001)
	local launchSpeed = math.sqrt(2 * gravity * height)
	return (launchSpeed + math.sqrt(math.max(0, launchSpeed * launchSpeed - 2 * gravity * rise))) / gravity
end

-- Parabolic jump arc validated with the agent volume, including the landing.
function RouteProbe.CanJump(_probe: Probe, _origin: Vector3, _target: Vector3): boolean
	local _flightTime = RouteProbe.GetJumpDuration(_probe, _origin, _target)
	if not _flightTime then
		return false
	end
	local _gravity = math.max(Workspace.Gravity, 0.001)
	local _walkSpeed = _probe.WalkSpeed
	local _maximumDistance = math.min(Config.PathMaximumJumpDistance, if _walkSpeed then math.max(0, _walkSpeed) * _flightTime else math.huge)

	if RouteMath.HorizontalDistance(_origin, _target) > _maximumDistance
		or not _hasContinuousFloor(_probe, _target, _target) then
		return false
	end

	if _crossesForbidden(_probe, _origin, _target) or _initialOverlapBlocksJump(_probe, _origin, _target) then
		return false
	end

	local _previous = _origin

	for _index = 1, JUMP_PROBE_SEGMENTS do
		local _alpha = _index / JUMP_PROBE_SEGMENTS
		local _lift = 0.5 * _gravity * _flightTime * _flightTime * _alpha * (1 - _alpha)
		local _sample = _origin:Lerp(_target, _alpha) + Vector3.new(0, _lift, 0)
		local _offset = _sample - _previous

		if _offset.Magnitude >= MINIMUM_CAST_DISTANCE and _blockcast(_probe, _previous, _offset) then
			return false
		end

		_previous = _sample
	end

	return true
end

return table.freeze(RouteProbe)
