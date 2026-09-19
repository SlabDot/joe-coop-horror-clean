--!strict
--!optimize 2

--[[
	Pure geometry and validation helpers shared by the navigation stack.
	Everything here is allocation-light and has no side effects.
]]

-- Types

export type Metrics = {
	routeDistance: number,
	directDistance: number,
	goalError: number,
	initialDirection: Vector3,
	jumpCount: number,
	waypointCount: number,
	detourRatio: number,
}

-- Constants

local EPSILON = 1e-3

-- Main

local RouteMath = {}

-- Public Methods

function RouteMath.IsFiniteNumber(_value: any): boolean
	return type(_value) == "number" and _value == _value and _value > -math.huge and _value < math.huge
end

function RouteMath.IsFiniteVector3(_value: any): boolean
	if typeof(_value) ~= "Vector3" then
		return false
	end

	return RouteMath.IsFiniteNumber(_value.X)
		and RouteMath.IsFiniteNumber(_value.Y)
		and RouteMath.IsFiniteNumber(_value.Z)
end

function RouteMath.SafeNumber(_value: any, _fallback: number, _minimum: number, _maximum: number): number
	if not RouteMath.IsFiniteNumber(_value) then
		local _resolved = RouteMath.IsFiniteNumber(_fallback) and _fallback or _minimum
		return math.clamp(_resolved, _minimum, _maximum)
	end

	return math.clamp(_value, _minimum, _maximum)
end

function RouteMath.Horizontal(_vector: Vector3): Vector3
	return Vector3.new(_vector.X, 0, _vector.Z)
end

function RouteMath.HorizontalDistance(_first: Vector3, _second: Vector3): number
	local _x = _first.X - _second.X
	local _z = _first.Z - _second.Z
	return math.sqrt(_x * _x + _z * _z)
end

function RouteMath.HorizontalUnit(_offset: Vector3): (Vector3?, number)
	local _length = math.sqrt(_offset.X * _offset.X + _offset.Z * _offset.Z)

	if _length <= EPSILON then
		return nil, _length
	end

	return Vector3.new(_offset.X / _length, 0, _offset.Z / _length), _length
end

function RouteMath.HasReached(
	_first: Vector3,
	_second: Vector3,
	_horizontalRadius: number,
	_verticalTolerance: number
): boolean
	return RouteMath.HorizontalDistance(_first, _second) <= _horizontalRadius
		and math.abs(_first.Y - _second.Y) <= _verticalTolerance
end

function RouteMath.Measure(
	_waypoints: {PathWaypoint},
	_startPosition: Vector3,
	_requestedGoal: Vector3,
	_resolvedGoal: Vector3
): Metrics
	local _routeDistance = 0
	local _jumpCount = 0
	local _initialDirection = Vector3.zero
	local _foundDirection = false
	local _previous = _startPosition

	for _, _waypoint in _waypoints do
		local _segment = _waypoint.Position - _previous
		_routeDistance += _segment.Magnitude

		if not _foundDirection then
			local _unit = RouteMath.HorizontalUnit(_segment)

			if _unit then
				_initialDirection = _unit
				_foundDirection = true
			end
		end

		if _waypoint.Action == Enum.PathWaypointAction.Jump then
			_jumpCount += 1
		end

		_previous = _waypoint.Position
	end

	local _directDistance = (_resolvedGoal - _startPosition).Magnitude

	return {
		routeDistance = _routeDistance,
		directDistance = _directDistance,
		goalError = (_resolvedGoal - _requestedGoal).Magnitude,
		initialDirection = _initialDirection,
		jumpCount = _jumpCount,
		waypointCount = #_waypoints,
		detourRatio = _routeDistance / math.max(_directDistance, EPSILON),
	}
end

RouteMath.Epsilon = EPSILON

return table.freeze(RouteMath)

