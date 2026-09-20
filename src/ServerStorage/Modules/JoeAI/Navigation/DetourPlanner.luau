--!strict
--!optimize 2

--[[
	Local recovery planner used only after the follower confirms a physical
	stall. It samples grounded rings around the agent and the goal, links them
	into a small graph and runs A* with a binary heap. Edges are validated
	lazily with RouteProbe (walk first, validated jump arc second) under a cast
	budget so a worst case never stalls the server.

	When the goal itself cannot be reached the search still returns the route
	to the reachable node closest to it ("partial"), so an agent chasing a
	target on top of something closes the distance instead of standing still.
]]

-- Roblox Services

local Workspace = game:GetService("Workspace")

-- Imports

local Config = require(script.Parent.Parent.Config)
local RouteMath = require(script.Parent.RouteMath)
local RouteProbe = require(script.Parent.RouteProbe)

-- Types

export type Request = {
	origin: Vector3,
	goal: Vector3,
	probe: RouteProbe.Probe,
	shouldContinue: (() -> boolean)?,
	canWalk: ((Vector3, Vector3) -> boolean)?,
	canJump: ((Vector3, Vector3) -> boolean)?,
}

type Node = {
	position: Vector3,
	neighbors: {number},
}

type Graph = {
	nodes: {Node},
	indices: {[string]: number},
}

-- Constants

local WALK = Enum.PathWaypointAction.Walk
local JUMP = Enum.PathWaypointAction.Jump
local MINIMUM_GROUND_NORMAL = 0.35
local SAMPLE_GROUND_OFFSET = 0.5
local CROSS_LINKS_PER_NODE = 4
local EDGE_KEY_STRIDE = 65536
local DIRECTION_COUNT = math.max(4, math.floor(Config.PathGoalSampleCount))
local SAMPLE_RADII = Config.PathDetourSampleRadii
local NEIGHBOR_RADIUS = Config.PathDetourNeighborRadius
local EXPANSION_BUDGET = Config.PathDetourExpansionBudget
local CAST_BUDGET = Config.PathDetourCastBudget
local JUMP_PENALTY = Config.PathDetourJumpPenalty
local PARTIAL_MINIMUM_GAIN = RouteMath.SafeNumber(Config.PathDetourPartialMinimumGain, 4, 0.5, 64)
local MAXIMUM_JUMP_DISTANCE = Config.PathMaximumJumpDistance
local GROUND_CAST = Vector3.new(0, -(Config.PathGroundCastDistance + SAMPLE_GROUND_OFFSET), 0)
local GROUND_LIFT = Vector3.new(0, SAMPLE_GROUND_OFFSET, 0)

-- Main

local DetourPlanner = {}

-- Private Methods

local function _isActive(_callback: (() -> boolean)?): boolean
	if not _callback then
		return true
	end

	local _succeeded, _active = pcall(_callback)
	return _succeeded and _active == true
end

local function _nodeKey(_position: Vector3): string
	return string.format("%d:%d:%d", math.round(_position.X * 2), math.round(_position.Y * 2), math.round(_position.Z * 2))
end

local function _groundSample(_probe: RouteProbe.Probe, _raw: Vector3): Vector3?
	local _ground = Workspace:Raycast(_raw + GROUND_LIFT, GROUND_CAST, _probe.Context.Raycast)

	if not _ground or _ground.Normal.Y < MINIMUM_GROUND_NORMAL or _ground.Position.Y > _raw.Y + SAMPLE_GROUND_OFFSET then
		return nil
	end

	return Vector3.new(_raw.X, _ground.Position.Y + _probe.Clearance, _raw.Z)
end

local function _addNode(_graph: Graph, _position: Vector3): number
	local _key = _nodeKey(_position)
	local _existing = _graph.indices[_key]

	if _existing then
		return _existing
	end

	local _index = #_graph.nodes + 1
	_graph.nodes[_index] = { position = _position, neighbors = {} }
	_graph.indices[_key] = _index
	return _index
end

local function _link(_graph: Graph, _first: number?, _second: number?)
	if not _first or not _second or _first == _second then
		return
	end

	local _nodes = _graph.nodes

	if not table.find(_nodes[_first].neighbors, _second) then
		table.insert(_nodes[_first].neighbors, _second)
	end

	if not table.find(_nodes[_second].neighbors, _first) then
		table.insert(_nodes[_second].neighbors, _first)
	end
end

local function _addSampleFamily(_graph: Graph, _request: Request, _center: Vector3, _centerIndex: number): ({number}?, string)
	local _family = { _centerIndex }
	local _previousOnSpoke: {number} = table.create(DIRECTION_COUNT, _centerIndex)
	local _previousRing: {number?}? = nil

	for _, _radius in SAMPLE_RADII do
		if not _isActive(_request.shouldContinue) then
			return nil, "cancelled"
		end

		local _ring: {number?} = table.create(DIRECTION_COUNT)

		for _direction = 1, DIRECTION_COUNT do
			local _angle = (_direction - 1) / DIRECTION_COUNT * math.pi * 2
			local _position = _groundSample(_request.probe, _center + Vector3.new(math.cos(_angle) * _radius, 0, math.sin(_angle) * _radius))

			if _position then
				local _index = _addNode(_graph, _position)
				_ring[_direction] = _index

				if not table.find(_family, _index) then
					table.insert(_family, _index)
				end

				_link(_graph, _previousOnSpoke[_direction], _index)
				_previousOnSpoke[_direction] = _index
			end
		end

		for _direction = 1, DIRECTION_COUNT do
			local _next = _direction % DIRECTION_COUNT + 1
			_link(_graph, _ring[_direction], _ring[_next])

			if _previousRing then
				_link(_graph, _previousRing[_direction], _ring[_next])
				_link(_graph, _previousRing[_next], _ring[_direction])
			end
		end

		_previousRing = _ring
	end

	return _family, "success"
end

local function _addCrossLinks(_graph: Graph, _firstFamily: {number}, _secondFamily: {number})
	local _nodes = _graph.nodes
	local _candidates: {{ index: number, distance: number }} = {}

	local function _sort(_left: { index: number, distance: number }, _right: { index: number, distance: number }): boolean
		if _left.distance == _right.distance then
			return _left.index < _right.index
		end

		return _left.distance < _right.distance
	end

	for _, _firstIndex in _firstFamily do
		table.clear(_candidates)
		local _firstPosition = _nodes[_firstIndex].position

		for _, _secondIndex in _secondFamily do
			if _firstIndex ~= _secondIndex then
				local _distance = (_nodes[_secondIndex].position - _firstPosition).Magnitude

				if _distance <= NEIGHBOR_RADIUS then
					table.insert(_candidates, { index = _secondIndex, distance = _distance })
				end
			end
		end

		table.sort(_candidates, _sort)

		for _candidate = 1, math.min(CROSS_LINKS_PER_NODE, #_candidates) do
			_link(_graph, _firstIndex, _candidates[_candidate].index)
		end
	end
end

-- Lazily validated, cached edge probe under a global cast budget.
local function _makeEdgeProbe(_request: Request, _graph: Graph)
	local _cache: {[number]: Enum.PathWaypointAction | false} = {}
	local _casts = 0
	local _probe = _request.probe
	local canWalk = _request.canWalk or function(origin: Vector3, target: Vector3): boolean
		return RouteProbe.CanTraverse(_probe, origin, target)
	end
	local canJump = _request.canJump or function(origin: Vector3, target: Vector3): boolean
		return RouteProbe.CanJump(_probe, origin, target)
	end

	return function(_first: number, _second: number): Enum.PathWaypointAction | false
		local _key = _first * EDGE_KEY_STRIDE + _second
		local _cached = _cache[_key]

		if _cached ~= nil then
			return _cached
		end

		if _casts >= CAST_BUDGET then
			return false
		end

		local _origin = _graph.nodes[_first].position
		local _target = _graph.nodes[_second].position
		local _result: Enum.PathWaypointAction | false = false

		_casts += 1
		local _walked, _canWalk = pcall(canWalk, _origin, _target)

		if _walked and _canWalk == true then
			_result = WALK
		elseif RouteMath.HorizontalDistance(_origin, _target) <= MAXIMUM_JUMP_DISTANCE then
			_casts += 1
			local _jumped, _canJump = pcall(canJump, _origin, _target)

			if _jumped and _canJump == true then
				_result = JUMP
			end
		end

		_cache[_key] = _result
		return _result
	end
end

-- Minimal binary heap keyed by f-score (ties broken by node index for determinism).
local function _heapLess(_heap: {number}, _scores: {number}, _first: number, _second: number): boolean
	local _firstIndex = _heap[_first]
	local _secondIndex = _heap[_second]
	local _firstScore = _scores[_firstIndex]
	local _secondScore = _scores[_secondIndex]
	return _firstScore < _secondScore or (_firstScore == _secondScore and _firstIndex < _secondIndex)
end

local function _heapPush(_heap: {number}, _scores: {number}, _index: number)
	-- Decrease-key: reposiciona o nó existente, sem duplicar uma chave mutável.
	local child = table.find(_heap, _index)
	if not child then
		table.insert(_heap, _index)
		child = #_heap
	end
	while child > 1 do
		local parent = child // 2
		if not _heapLess(_heap, _scores, child, parent) then
			break
		end
		_heap[child], _heap[parent] = _heap[parent], _heap[child]
		child = parent
	end
end

local function _heapPop(_heap: {number}, _scores: {number}): number?
	local _size = #_heap

	if _size == 0 then
		return nil
	end

	local _top = _heap[1]
	_heap[1] = _heap[_size]
	_heap[_size] = nil
	_size -= 1

	local _parent = 1

	while true do
		local _left = _parent * 2
		local _right = _left + 1
		local _best = _parent

		if _left <= _size and _heapLess(_heap, _scores, _left, _best) then
			_best = _left
		end

		if _right <= _size and _heapLess(_heap, _scores, _right, _best) then
			_best = _right
		end

		if _best == _parent then
			break
		end

		_heap[_parent], _heap[_best] = _heap[_best], _heap[_parent]
		_parent = _best
	end

	return _top
end

local function _reconstruct(_graph: Graph, _startIndex: number, _goalIndex: number, _cameFrom: {[number]: number}, _cameAction: {[number]: Enum.PathWaypointAction}, _clearance: number): {PathWaypoint}?
	local _reverse: {number} = {}
	local _current = _goalIndex

	while _current ~= _startIndex do
		local _previous = _cameFrom[_current]

		if not _previous or #_reverse > #_graph.nodes then
			return nil
		end

		table.insert(_reverse, _current)
		_current = _previous
	end

	local _waypoints: {PathWaypoint} = table.create(#_reverse)

	for _position = #_reverse, 1, -1 do
		local _index = _reverse[_position]
		local _center = _graph.nodes[_index].position
		local action = _cameAction[_index] or WALK
		table.insert(_waypoints, PathWaypoint.new(
			Vector3.new(_center.X, _center.Y - _clearance, _center.Z),
			action,
			if action == JUMP then "JumpLanding" else ""
		))
	end

	return _waypoints
end

local function _search(_graph: Graph, _request: Request, _startIndex: number, _goalIndex: number): ({PathWaypoint}?, string)
	local _nodes = _graph.nodes
	local _goalPosition = _nodes[_goalIndex].position
	local _probeEdge = _makeEdgeProbe(_request, _graph)
	local _heap: {number} = {}
	local _startDistance = (_goalPosition - _nodes[_startIndex].position).Magnitude
	local _gScore: {number} = { [_startIndex] = 0 }
	local _fScore: {number} = { [_startIndex] = _startDistance }
	local _closed: {[number]: boolean} = {}
	local _cameFrom: {[number]: number} = {}
	local _cameAction: {[number]: Enum.PathWaypointAction} = {}
	local _expansions = 0
	local _bestIndex = _startIndex
	local _bestDistance = _startDistance

	-- Every closed node was reached through validated edges, so the closest one
	-- is a safe destination when the goal itself turns out to be unreachable.
	local function _partial(_failure: string): ({PathWaypoint}?, string)
		if _bestIndex == _startIndex or _startDistance - _bestDistance < PARTIAL_MINIMUM_GAIN then
			return nil, _failure
		end

		local _route = _reconstruct(_graph, _startIndex, _bestIndex, _cameFrom, _cameAction, _request.probe.Clearance)
		return _route, _route and "partial" or _failure
	end

	_heapPush(_heap, _fScore, _startIndex)

	while _expansions < EXPANSION_BUDGET do
		if not _isActive(_request.shouldContinue) then
			return nil, "cancelled"
		end

		local _current = _heapPop(_heap, _fScore)

		if not _current then
			return _partial("noDetour")
		end

		if _closed[_current] then
			continue
		end

		if _current == _goalIndex then
			local _route = _reconstruct(_graph, _startIndex, _goalIndex, _cameFrom, _cameAction, _request.probe.Clearance)
			return _route, _route and "success" or "noDetour"
		end

		_closed[_current] = true
		_expansions += 1

		local _currentPosition = _nodes[_current].position
		local _currentScore = _gScore[_current]
		local _currentDistance = (_goalPosition - _currentPosition).Magnitude

		if _currentDistance < _bestDistance then
			_bestDistance = _currentDistance
			_bestIndex = _current
		end

		for _, _neighbor in _nodes[_current].neighbors do
			if _closed[_neighbor] then
				continue
			end

			local _action = _probeEdge(_current, _neighbor)

			if not _action then
				continue
			end

			local _neighborPosition = _nodes[_neighbor].position
			local _tentative = _currentScore
				+ (_neighborPosition - _currentPosition).Magnitude
				+ (if _action == JUMP then JUMP_PENALTY else 0)

			if _tentative + RouteMath.Epsilon < (_gScore[_neighbor] or math.huge) then
				_cameFrom[_neighbor] = _current
				_cameAction[_neighbor] = _action
				_gScore[_neighbor] = _tentative
				_fScore[_neighbor] = _tentative + (_goalPosition - _neighborPosition).Magnitude
				_heapPush(_heap, _fScore, _neighbor)
			end
		end
	end

	return _partial("budgetExceeded")
end

-- Public Methods

function DetourPlanner.Compute(_request: Request): ({PathWaypoint}?, string)
	local request = table.clone(_request)
	local originalCheck = _request.shouldContinue
	local deadline = os.clock() + 0.5
	local slice = os.clock()
	local expired = false

	request.shouldContinue = function(): boolean
		if not _isActive(originalCheck) then return false end
		local now = os.clock()
		if now >= deadline then expired = true; return false end
		if now - slice >= 0.003 then
			task.wait()
			slice = os.clock()
			if slice >= deadline then expired = true; return false end
			return _isActive(originalCheck)
		end
		return true
	end
	local function failure(reason: string): ({PathWaypoint}?, string)
		return nil, if expired then "budgetExceeded" else reason
	end
	if not _isActive(request.shouldContinue) then return failure("cancelled") end

	local graph: Graph = { nodes = {}, indices = {} }
	local startIndex = _addNode(graph, request.origin)
	local goalIndex = _addNode(graph, request.goal)
	if startIndex == goalIndex then return {}, "success" end
	local startFamily, reason = _addSampleFamily(graph, request, request.origin, startIndex)
	if not startFamily then return failure(reason) end
	local goalFamily, goalReason = _addSampleFamily(graph, request, request.goal, goalIndex)
	if not goalFamily then return failure(goalReason) end

	_addCrossLinks(graph, startFamily, goalFamily)
	local route, result = _search(graph, request, startIndex, goalIndex)
	if expired then return nil, "budgetExceeded" end
	return route, result
end

return table.freeze(DetourPlanner)


