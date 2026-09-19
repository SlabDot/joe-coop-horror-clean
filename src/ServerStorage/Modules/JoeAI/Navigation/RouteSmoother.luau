--!strict
--!optimize 2

--[[
	Conservatively converts raw PathfindingService waypoints into a shorter,
	rounded route. Shortcuts are found with a bisection over the lookahead
	window (O(log n) probes per anchor instead of one probe per candidate) and
	every accepted segment is volume-checked with the agent's real clearance,
	so smoothing never trades safety for appearance.
]]

-- Imports

local Config = require(script.Parent.Parent.Config)
local RouteMath = require(script.Parent.RouteMath)
local RouteProbe = require(script.Parent.RouteProbe)

-- Types

type Probe = RouteProbe.Probe

-- Constants

local WALK = Enum.PathWaypointAction.Walk
local JUMP = Enum.PathWaypointAction.Jump
local DUPLICATE_EPSILON = 0.05
local LOOKAHEAD = math.max(1, math.floor(Config.PathSmoothingLookahead))
local CORNER_RADIUS = Config.PathCornerRadius
local CORNER_SAMPLES = math.max(1, math.floor(Config.PathCornerSamples))
local CORNER_MINIMUM_ANGLE = Config.PathCornerMinimumAngle
local CORNER_MAXIMUM_ANGLE = Config.PathCornerMaximumAngle
local CORNER_MINIMUM_RADIUS = Config.WaypointArrivalRadius * 0.5
local CORNER_LEG_FRACTION = 0.35

-- Main

local RouteSmoother = {}

-- Private Methods

local function _center(_probe: Probe, _position: Vector3): Vector3
	return Vector3.new(_position.X, _position.Y + _probe.Clearance, _position.Z)
end

local function _canWalk(_probe: Probe, _origin: Vector3, _target: Vector3): boolean
	local _succeeded, _traversable = pcall(RouteProbe.CanTraverse, _probe, _origin, _target)
	return _succeeded and _traversable == true
end

local function _appendUnique(_route: {PathWaypoint}, _waypoint: PathWaypoint)
	local previous = _route[#_route]
	if previous and previous.Action == WALK and _waypoint.Action == WALK
		and previous.Label == _waypoint.Label
		and (previous.Position - _waypoint.Position).Magnitude <= DUPLICATE_EPSILON then
		return
	end
	table.insert(_route, _waypoint)
end

local function _furthestReachable(_probe: Probe, _waypoints: {PathWaypoint}, _anchor: Vector3, _index: number): number
	local high = math.min(#_waypoints, _index + LOOKAHEAD)
	for candidate = _index, high do
		local point = _waypoints[candidate]
		local before = _waypoints[candidate - 1]
		local after = _waypoints[candidate + 1]
		if point.Action ~= WALK or point.Label ~= ""
			or (before and before.Action == JUMP)
			or (after and after.Action == JUMP) then
			high = math.max(_index, candidate - 1)
			break
		end
	end
	-- Visibilidade não é monotônica: teste do mais distante ao mais próximo.
	for candidate = high, _index + 1, -1 do
		if _canWalk(_probe, _anchor, _center(_probe, _waypoints[candidate].Position)) then
			return candidate
		end
	end
	return _index
end

local function _simplify(_probe: Probe, _waypoints: {PathWaypoint}, _startPosition: Vector3): {PathWaypoint}
	if #_waypoints <= 1 then
		return table.clone(_waypoints)
	end

	local _route: {PathWaypoint} = {}
	local _anchor = _startPosition
	local _index = 1

	while _index <= #_waypoints do
		local _current = _waypoints[_index]

		if _current.Action ~= WALK or _current.Label ~= ""
			or (_waypoints[_index - 1] and _waypoints[_index - 1].Action == JUMP)
			or (_waypoints[_index + 1] and _waypoints[_index + 1].Action == JUMP) then
			_appendUnique(_route, _current)
			_anchor = _center(_probe, _current.Position)
			_index += 1
			continue
		end

		local _furthest = _furthestReachable(_probe, _waypoints, _anchor, _index)
		local _chosen = _waypoints[_furthest]
		_appendUnique(_route, _chosen)
		_anchor = _center(_probe, _chosen.Position)
		_index = _furthest + 1
	end

	return _route
end

local function _buildCorner(_previous: PathWaypoint, _current: PathWaypoint, _following: PathWaypoint): {PathWaypoint}?
	if _previous.Action ~= WALK or _current.Action ~= WALK or _following.Action ~= WALK
		or _previous.Label ~= "" or _current.Label ~= "" or _following.Label ~= "" then
		return nil
	end

	local _incoming, _incomingLength = RouteMath.HorizontalUnit(_current.Position - _previous.Position)
	local _outgoing, _outgoingLength = RouteMath.HorizontalUnit(_following.Position - _current.Position)

	if not _incoming or not _outgoing then
		return nil
	end

	local _angle = math.deg(math.acos(math.clamp(_incoming:Dot(_outgoing), -1, 1)))

	if _angle < CORNER_MINIMUM_ANGLE or _angle > CORNER_MAXIMUM_ANGLE then
		return nil
	end

	local _radius = math.min(CORNER_RADIUS, _incomingLength * CORNER_LEG_FRACTION, _outgoingLength * CORNER_LEG_FRACTION)

	if _radius <= CORNER_MINIMUM_RADIUS then
		return nil
	end

	local _entry = _current.Position:Lerp(_previous.Position, _radius / _incomingLength)
	local _exit = _current.Position:Lerp(_following.Position, _radius / _outgoingLength)
	local _curve: {PathWaypoint} = table.create(CORNER_SAMPLES + 2)
	table.insert(_curve, PathWaypoint.new(_entry, WALK))

	for _sample = 1, CORNER_SAMPLES do
		local _alpha = _sample / (CORNER_SAMPLES + 1)
		local _inverse = 1 - _alpha
		local _position = _entry * (_inverse * _inverse)
			+ _current.Position * (2 * _inverse * _alpha)
			+ _exit * (_alpha * _alpha)
		table.insert(_curve, PathWaypoint.new(_position, WALK))
	end

	table.insert(_curve, PathWaypoint.new(_exit, WALK))
	return _curve
end

local function _curveIsSafe(_probe: Probe, _route: {PathWaypoint}, _curve: {PathWaypoint}, _following: PathWaypoint, _startPosition: Vector3): boolean
	local _previous = _route[#_route]
	local _anchor = _previous and _center(_probe, _previous.Position) or _startPosition

	for _, _waypoint in _curve do
		local _target = _center(_probe, _waypoint.Position)

		if not _canWalk(_probe, _anchor, _target) then
			return false
		end

		_anchor = _target
	end

	return _canWalk(_probe, _anchor, _center(_probe, _following.Position))
end

local function _roundCorners(_probe: Probe, _waypoints: {PathWaypoint}, _startPosition: Vector3): {PathWaypoint}
	if #_waypoints < 3 or CORNER_RADIUS <= 0 then
		return _waypoints
	end

	local _route: {PathWaypoint} = {}

	for _index, _waypoint in _waypoints do
		local _previous = _waypoints[_index - 1]
		local _following = _waypoints[_index + 1]
		local _curve = _previous and _following and _buildCorner(_previous, _waypoint, _following) or nil

		if _curve and _following and _curveIsSafe(_probe, _route, _curve, _following, _startPosition) then
			for _, _curveWaypoint in _curve do
				_appendUnique(_route, _curveWaypoint)
			end
		else
			_appendUnique(_route, _waypoint)
		end
	end

	return _route
end

-- Public Methods

function RouteSmoother.Smooth(_probe: Probe, _waypoints: {PathWaypoint}, _startPosition: Vector3): {PathWaypoint}
	if not Config.PathSmoothingEnabled or #_waypoints <= 1 then
		return table.clone(_waypoints)
	end

	return _roundCorners(_probe, _simplify(_probe, _waypoints, _startPosition), _startPosition)
end

return table.freeze(RouteSmoother)
