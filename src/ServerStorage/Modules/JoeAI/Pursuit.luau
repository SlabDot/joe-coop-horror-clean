--!strict
--!optimize 2

-- // Roblox Services

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")

-- // Imports

local Config = require(script.Parent.Config)
local DynamicConfig: any = Config
local Diagnostics = require(script.Parent.Diagnostics)
local Replication = require(script.Parent.Replication)
local Types = require(script.Parent.Types)

-- // Types

type InvestigationCue = Types.InvestigationCue
type PursuitResult = Types.PursuitResult
type TargetSnapshot = Types.TargetSnapshot

type SearchPoint = {
	position: Vector3,
	key: string,
	nodeId: string?,
	score: number,
}

type RaycastCacheEntry = {
	params: RaycastParams,
	expiresAt: number,
}

-- // Main

local Pursuit = {}

local RAYCAST_CACHE_LIFETIME = 0.5
local CHASE_GOAL_CACHE_LIFETIME = 0.12
local raycastParamsCache: {[Instance]: RaycastCacheEntry} = setmetatable({}, {
	__mode = "k",
}) :: any

-- // Local Methods

local function finiteNonNegative(value: any, fallback: number): number
	if typeof(value) ~= "number"
		or value ~= value
		or value == math.huge
		or value == -math.huge
		or value < 0
	then
		return fallback
	end
	return value
end

local function isFiniteVector3(value: Vector3): boolean
	return value.X == value.X
		and value.Y == value.Y
		and value.Z == value.Z
		and math.abs(value.X) < math.huge
		and math.abs(value.Y) < math.huge
		and math.abs(value.Z) < math.huge
end

local function horizontal(vector: Vector3): Vector3
	return Vector3.new(vector.X, 0, vector.Z)
end

local function solveInterceptTime(
	relativePosition: Vector3,
	targetVelocity: Vector3,
	pursuerSpeed: number
): number?
	local a = targetVelocity:Dot(targetVelocity) - pursuerSpeed * pursuerSpeed
	local b = 2 * relativePosition:Dot(targetVelocity)
	local c = relativePosition:Dot(relativePosition)
	if math.abs(a) < 1e-5 then
		if math.abs(b) < 1e-5 then
			return nil
		end
		local time = -c / b
		return time > 0 and time or nil
	end
	local discriminant = b * b - 4 * a * c
	if discriminant < 0 then
		return nil
	end
	local root = math.sqrt(discriminant)
	local first = (-b - root) / (2 * a)
	local second = (-b + root) / (2 * a)
	if first > 0 and second > 0 then
		return math.min(first, second)
	end
	if first > 0 then
		return first
	end
	return second > 0 and second or nil
end

local function shouldInvestigateCue(context: any, visible: boolean): boolean
	local cue: InvestigationCue? = context.perception:GetInvestigationCue()
	if not cue then
		return false
	end
	if cue.kind == "visual" then
		return not visible
	end
	if context.difficulty == "Easy" then
		return true
	end
	if context.difficulty == "Medium" then
		return not visible
	end
	return false
end

local function getWorldRaycastParams(context: any): RaycastParams
	local rig: Instance = context.rig
	local cached = raycastParamsCache[rig]
	local now = os.clock()
	if cached and now < cached.expiresAt then
		return cached.params
	end

	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.RespectCanCollide = true
	params.CollisionGroup = context.rootPart.CollisionGroup

	local exclusions: {Instance} = {context.rig}
	for _, player in Players:GetPlayers() do
		if player.Character then
			table.insert(exclusions, player.Character)
		end
	end
	params.FilterDescendantsInstances = exclusions
	raycastParamsCache[rig] = {
		params = params,
		expiresAt = now + RAYCAST_CACHE_LIFETIME,
	}
	return params
end

local projectToReachableGround: (any, Vector3) -> Vector3

-- Shortens a predicted displacement so the guess never ends inside geometry.
local function clampPredictionToWorld(context: any, origin: Vector3, prediction: Vector3): Vector3
	if prediction.Magnitude <= 0.1 then
		return prediction
	end
	local hit = Workspace:Raycast(origin, prediction, getWorldRaycastParams(context))
	if hit then
		local safeDistance = math.max(0, hit.Distance - Config.AgentParameters.AgentRadius)
		prediction = prediction.Unit * math.min(prediction.Magnitude, safeDistance)
	end
	if prediction.Magnitude <= 0.1 then
		return Vector3.zero
	end
	if context.navigation:CanTraverseBetween(origin, origin + prediction) then
		return prediction
	end
	local low, high = 0, 1
	for _ = 1, 4 do
		local middle = (low + high) * 0.5
		if context.navigation:CanTraverseBetween(origin, origin + prediction * middle) then
			low = middle
		else
			high = middle
		end
	end
	return prediction * low
end

local function getChaseDestination(
	context: any,
	targetPosition: Vector3,
	estimatedVelocity: Vector3
): Vector3
	if not isFiniteVector3(targetPosition) then
		return context.rootPart.Position
	end
	local velocity = isFiniteVector3(estimatedVelocity) and horizontal(estimatedVelocity) or Vector3.zero
	if velocity.Magnitude <= 1 then
		return projectToReachableGround(context, targetPosition)
	end

	local relativePosition = horizontal(targetPosition - context.rootPart.Position)
	local pursuerSpeed = math.max(
		1,
		finiteNonNegative(
			context.humanoid.WalkSpeed,
			finiteNonNegative(context.profile.ChaseWalkSpeed, 16)
		)
	)
	local fallbackTime = finiteNonNegative(Config.ChasePredictionTime, 0.35)
	local maximumTime = math.max(
		fallbackTime,
		finiteNonNegative(DynamicConfig.ChaseMaximumInterceptTime, fallbackTime * 2.5)
	)
	local interceptTime = solveInterceptTime(relativePosition, velocity, pursuerSpeed)
	local predictionTime = math.clamp(interceptTime or fallbackTime, 0, maximumTime)
	local prediction = velocity * predictionTime
	local maximumDistance = finiteNonNegative(Config.ChaseMaxPredictionDistance, 12)
	if prediction.Magnitude > maximumDistance then
		prediction = prediction.Unit * maximumDistance
	end

	prediction = clampPredictionToWorld(context, targetPosition, prediction)
	-- Always steer toward walkable ground. Raw root height made Joe jump at
	-- walls and ledges instead of routing to stairs or another valid way up.
	local actualGround = projectToReachableGround(context, targetPosition)
	local predictedGround = projectToReachableGround(context, targetPosition + prediction)
	if math.abs(predictedGround.Y - actualGround.Y) > 1.5
		or not context.navigation:CanTraverseBetween(actualGround, predictedGround, false) then
		return actualGround
	end
	return predictedGround
end

projectToReachableGround = function(context: any, position: Vector3): Vector3
	local agentHeight = finiteNonNegative(Config.AgentParameters.AgentHeight, 5)
	local castLift = math.clamp(agentHeight * 0.25, 1, 2.5)
	local ground = Workspace:Raycast(
		position + Vector3.new(0, castLift, 0),
		Vector3.new(0, -(finiteNonNegative(Config.PathGroundCastDistance, 32) + castLift), 0),
		getWorldRaycastParams(context)
	)
	return ground and ground.Normal.Y >= 0.45 and ground.Position or position
end

-- Sight lost behind a wall, pillar or door does not end the chase: for a short
-- memory window Joe keeps running to where the player is predicted to be,
-- extrapolated along the last seen velocity and clamped so the guess never
-- crosses geometry. Regaining sight inside the window resumes seamlessly.
local function hasOcclusionMemory(context: any): boolean
	local lastSeenAt: number = context.perception:GetLastSeenAt()
	return lastSeenAt > 0
		and context.perception:GetLastSeenPosition() ~= nil
		and os.clock() - lastSeenAt <= finiteNonNegative(Config.ChaseOcclusionMemoryDuration, 0)
end

-- The real position, read through the registry so a concealed player never leaks, is tracked
-- for ChaseTrailDuration after sight is lost; after that Joe commits to the last trail point.
local function getTrailPosition(context: any): Vector3?
	local blackboard = context.blackboard
	local player: Player? = context.perception:GetTargetPlayer()
	local elapsed = os.clock() - context.perception:GetLastSeenAt()
	if player and elapsed <= finiteNonNegative(Config.ChaseTrailDuration, 0) then
		local snapshot: TargetSnapshot? = context.perception:GetSnapshot(player)
		if snapshot and isFiniteVector3(snapshot.position) then
			blackboard.trailPosition = projectToReachableGround(context, snapshot.position)
		end
	end
	return blackboard.trailPosition
end

local function getOccludedPrediction(context: any): Vector3?
	if not hasOcclusionMemory(context) then
		return nil
	end
	local trail = getTrailPosition(context)
	if trail then
		return trail
	end
	local lastSeenPosition: Vector3 = context.perception:GetLastSeenPosition()
	if not isFiniteVector3(lastSeenPosition) then
		return nil
	end

	local elapsed = os.clock() - context.perception:GetLastSeenAt()
	local velocity: Vector3 = context.perception:GetLastSeenVelocity()
	local flatVelocity = isFiniteVector3(velocity) and horizontal(velocity) or Vector3.zero
	local predictionTime = math.min(elapsed, finiteNonNegative(Config.ChaseOcclusionPredictionTime, 0))
	local prediction = flatVelocity * predictionTime
	local maximumDistance = finiteNonNegative(Config.ChaseOcclusionMaximumPredictionDistance, 12)
	if prediction.Magnitude > maximumDistance then
		prediction = prediction.Unit * maximumDistance
	end

	prediction = clampPredictionToWorld(context, lastSeenPosition, prediction)
	return projectToReachableGround(context, lastSeenPosition + prediction)
end

local function getChaseApproach(
	context: any,
	targetGround: Vector3
): Vector3
	local offset = context.rootPart.Position - targetGround
	local base = Vector3.new(offset.X, 0, offset.Z)
	base = base.Magnitude > 0.1 and base.Unit or Vector3.new(0, 0, -1)
	local radius = math.max(
		Config.AgentParameters.AgentRadius * 1.5,
		Config.CatchRange - Config.WaypointArrivalRadius - 0.75
	)
	local best: Vector3? = nil
	local bestScore = math.huge

	-- Prefer a catch-range approach on the target's floor. Sweeping both sides
	-- avoids choosing the floor below a ledge or a point inside a locker/wall.
	for _, angle in {0, math.pi / 4, -math.pi / 4, math.pi / 2, -math.pi / 2, math.pi * 0.75, -math.pi * 0.75, math.pi} do
		local cosine, sine = math.cos(angle), math.sin(angle)
		local direction = Vector3.new(
			base.X * cosine - base.Z * sine,
			0,
			base.X * sine + base.Z * cosine
		)
		local candidate = projectToReachableGround(context, targetGround + direction * radius)
		if math.abs(candidate.Y - targetGround.Y) <= Config.WaypointVerticalTolerance
			and context.navigation:CanTraverseBetween(targetGround, candidate, true) then
			local flat = Vector3.new(
				candidate.X - context.rootPart.Position.X,
				0,
				candidate.Z - context.rootPart.Position.Z
			)
			local score = flat.Magnitude + math.abs(angle) * 0.1
			if score < bestScore then
				bestScore = score
				best = candidate
			end
		end
	end
	return best or targetGround
end

local function getSearchKey(position: Vector3): string
	local quantum = math.max(0.25, finiteNonNegative(Config.SearchVisitedQuantum, 2))
	return string.format(
		"%d:%d:%d",
		math.floor(position.X / quantum + 0.5),
		math.floor(position.Y / quantum + 0.5),
		math.floor(position.Z / quantum + 0.5)
	)
end

local function addSearchPoint(
	queue: {SearchPoint},
	visited: {[string]: number},
	position: Vector3,
	nodeId: string?,
	score: number,
	limit: number
)
	if not isFiniteVector3(position) then
		return
	end
	local key = getSearchKey(position)
	local existingIndex = visited[key]
	if existingIndex then
		local existing = queue[existingIndex]
		if existing and score < existing.score then
			existing.position = position
			existing.nodeId = nodeId
			existing.score = score
		end
		return
	end
	if #queue >= limit then
		return
	end
	visited[key] = #queue + 1
	table.insert(queue, {
		position = position,
		key = key,
		nodeId = nodeId,
		score = score,
	})
end

local function buildSearchQueue(context: any): {SearchPoint}
	local lastSeenPosition: Vector3? = context.perception:GetLastSeenPosition()
	if not lastSeenPosition or not isFiniteVector3(lastSeenPosition) then
		return {}
	end

	local limit = math.clamp(
		math.floor(finiteNonNegative(context.profile.SearchRouteCount, 1)),
		1,
		64
	)
	local candidateLimit = math.min(96, math.max(8, limit * 4))
	local queue: {SearchPoint} = {}
	local visited: {[string]: number} = {}
	addSearchPoint(queue, visited, lastSeenPosition, nil, 0, candidateLimit)
	local trail: Vector3? = context.blackboard.trailPosition
	if trail and isFiniteVector3(trail) then
		addSearchPoint(queue, visited, trail, nil, -3, candidateLimit)
	end

	local velocity: Vector3 = context.perception:GetLastSeenVelocity()
	local flatVelocity = isFiniteVector3(velocity) and horizontal(velocity) or Vector3.zero
	if flatVelocity.Magnitude >= Config.SearchStationarySpeed then
		local predictionDistance = math.clamp(
			flatVelocity.Magnitude * finiteNonNegative(Config.PredictionTime, 0.5),
			0,
			finiteNonNegative(Config.SearchPredictionMaximumDistance, 16)
		)
		local predicted = projectToReachableGround(
			context,
			lastSeenPosition + flatVelocity.Unit * predictionDistance
		)
		addSearchPoint(queue, visited, predicted, nil, -2, candidateLimit)
	end

	local blocker: Instance? = context.perception:GetLastSightBlocker()
	if blocker and blocker:IsA("BasePart") and #queue < candidateLimit then
		local approach = lastSeenPosition - context.rootPart.Position
		local flatApproach = Vector3.new(approach.X, 0, approach.Z)
		local direction = flatApproach.Magnitude > 0.1
			and flatApproach.Unit
			or Vector3.new(0, 0, -1)
		local tangent = Vector3.new(-direction.Z, 0, direction.X)
		for _, side in {-1, 1} do
			local flank = projectToReachableGround(
				context,
				lastSeenPosition + tangent * Config.SearchBlockerFlankDistance * side
			)
			local flankScore = 2
				+ horizontal(flank - context.rootPart.Position).Magnitude * 0.02
			addSearchPoint(queue, visited, flank, nil, flankScore, candidateLimit)
		end
	end

	if context.routeNetwork and #queue < candidateLimit then
		local routeVisited: {[string]: boolean} = {}
		local routeNodes = context.routeNetwork:GetSearchNodes(
			lastSeenPosition,
			candidateLimit - #queue,
			routeVisited
		)
		for _, node in routeNodes do
			local nodeScore = 4
				+ horizontal(node.position - lastSeenPosition).Magnitude * 0.1
				+ horizontal(node.position - context.rootPart.Position).Magnitude * 0.02
			addSearchPoint(queue, visited, node.position, node.id, nodeScore, candidateLimit)
		end
	end
	table.sort(queue, function(first: SearchPoint, second: SearchPoint): boolean
		if first.score == second.score then
			return first.key < second.key
		end
		return first.score < second.score
	end)
	while #queue > limit do
		table.remove(queue)
	end
	return queue
end

local function chaseVisible(
	context: any,
	isActive: () -> boolean
): (string, TargetSnapshot?)
	local caughtTarget: TargetSnapshot? = nil
	local diverted = false
	local targetLost = false
	local occludedSince: number? = nil
	local cachedAt = 0
	local cachedTargetPosition: Vector3? = nil
	local cachedApproach: Vector3? = nil
	local cachedDestination: Vector3? = nil
	local smoothedVelocity = Vector3.zero
	context.blackboard.trailPosition = nil
	local velocityInitialized = false
	local lastVelocitySampleAt = os.clock()

	-- A nil velocity means the position is already a prediction (occluded
	-- target) and must not be extrapolated a second time.
	local function getCachedGoals(targetPosition: Vector3, targetVelocity: Vector3?): (Vector3, Vector3)
		local now = os.clock()
		local movementThreshold = math.max(
			0.5,
			finiteNonNegative(Config.ChaseRepathDistance, 2) * 0.25
		)
		if cachedApproach
			and cachedDestination
			and cachedTargetPosition
			and now - cachedAt < CHASE_GOAL_CACHE_LIFETIME
			and (targetPosition - cachedTargetPosition).Magnitude < movementThreshold
		then
			return cachedApproach, cachedDestination
		end

		local destination: Vector3
		if targetVelocity then
			local sampleVelocity = isFiniteVector3(targetVelocity)
				and horizontal(targetVelocity)
				or Vector3.zero
			local sampleDelta = math.max(now - lastVelocitySampleAt, 1 / 60)
			lastVelocitySampleAt = now
			if not velocityInitialized then
				smoothedVelocity = sampleVelocity
				velocityInitialized = true
			else
				local response = finiteNonNegative(DynamicConfig.ChaseVelocitySmoothing, 8)
				local alpha = 1 - math.exp(-response * sampleDelta)
				smoothedVelocity = smoothedVelocity:Lerp(sampleVelocity, math.clamp(alpha, 0, 1))
			end
			destination = getChaseDestination(context, targetPosition, smoothedVelocity)
		else
			destination = projectToReachableGround(context, targetPosition)
		end
		local approach = getChaseApproach(context, destination)
		context.blackboard.chaseGoal = destination
		context.blackboard.occluded = targetVelocity == nil
		context.blackboard.searchPoints = nil
		cachedAt = now
		cachedTargetPosition = targetPosition
		cachedApproach = approach
		cachedDestination = destination
		return approach, destination
	end

	-- Live goals while the target is visible; predicted goals while it is briefly
	-- hidden behind something; nil once the occlusion memory has run out.
	local function resolveGoals(): (Vector3?, Vector3?)
		local current: TargetSnapshot? = context.perception:GetTarget()
		if current then
			context.blackboard.trailPosition = nil
			if occludedSince then
				Diagnostics.Record("chaseReacquired", {
					occludedFor = os.clock() - occludedSince,
					distance = (context.rootPart.Position - current.position).Magnitude,
				})
				occludedSince = nil
			end
			return getCachedGoals(current.position, current.velocity)
		end

		local predicted = getOccludedPrediction(context)
		if not predicted then
			targetLost = true
			return nil, nil
		end
		if not occludedSince then
			occludedSince = os.clock()
			Diagnostics.Record("chaseOccluded", {
				predicted = predicted,
				blocker = context.perception:GetLastSightBlocker(),
			})
		end
		return getCachedGoals(predicted, nil)
	end

	local function chaseIsActive(): boolean
		if not isActive() then
			return false
		end

		local current: TargetSnapshot? = context.perception:GetTarget()
		if not current then
			if hasOcclusionMemory(context) then
				return true
			end
			targetLost = true
			return false
		end
		if shouldInvestigateCue(context, true) then
			diverted = true
			return false
		end
		if (context.rootPart.Position - current.position).Magnitude <= Config.CatchRange
			and context.perception:HasClearSight(current)
		then
			caughtTarget = current
			return false
		end
		return true
	end

	if not chaseIsActive() then
		if caughtTarget then
			return "caught", caughtTarget
		end
		if diverted then
			return "investigate", nil
		end
		return targetLost and "hidden" or "cancelled", nil
	end

	local token = context.navigation:NewToken()
	local arrived, result = context.navigation:FollowTarget(
		function(): Vector3?
			local _, destination = resolveGoals()
			return destination
		end,
		token,
		chaseIsActive,
		context.serverLagging,
		{
			getAlternatePosition = function(): Vector3?
				local approach = resolveGoals()
				return approach
			end,
			replanDistance = Config.ChaseRepathDistance,
			replanInterval = Config.ChaseRepathInterval,
			maxFailures = Config.ChasePathFailureLimit,
		}
	)

	if caughtTarget then
		return "caught", caughtTarget
	end
	if diverted then
		return "investigate", nil
	end
	if not isActive() then
		return "cancelled", nil
	end

	local current: TargetSnapshot? = context.perception:GetTarget()
	if targetLost or not current then
		return "hidden", nil
	end
	if (context.rootPart.Position - current.position).Magnitude <= Config.CatchRange
		and context.perception:HasClearSight(current)
	then
		return "caught", current
	end
	Diagnostics.Record("chasePathFailure", {
		arrived = arrived,
		result = result,
		target = current.position,
		distance = (context.rootPart.Position - current.position).Magnitude,
	})
	return "failed", nil
end

local function searchHidden(
	context: any,
	isActive: () -> boolean,
	searchDurationOverride: number?
): string
	local searchStarted = os.clock()
	local requestedDuration = finiteNonNegative(
		searchDurationOverride or context.profile.SearchDuration,
		0
	)
	local searchDuration = math.min(
		requestedDuration,
		finiteNonNegative(Config.PursuitSearchMaximumDuration, requestedDuration)
	)
	local deadline = searchStarted + searchDuration
	local pathFailures = 0
	local maximumPathFailures = math.max(
		1,
		math.floor(finiteNonNegative(context.profile.MaxSearchPathFailures, 1))
	)
	if shouldInvestigateCue(context, false) then
		return "investigate"
	end

	local queue = buildSearchQueue(context)
	local searchPoints: {Vector3} = {}
	for _, searchPoint in queue do
		table.insert(searchPoints, searchPoint.position)
	end
	context.blackboard.chaseGoal = nil
	context.blackboard.searchPoints = searchPoints
	local targetPlayer: Player? = context.perception:GetTargetPlayer()
	Diagnostics.Record("searchBegin", {
		targetUserId = targetPlayer and targetPlayer.UserId or nil,
		pointCount = #queue,
		deadline = deadline,
	})
	if #queue == 0 then
		Diagnostics.Record("searchEnd", {reason = "empty", failures = 0})
		return "lost"
	end

	for searchIndex, searchPoint in queue do
		if os.clock() >= deadline
			or pathFailures >= maximumPathFailures
		then
			break
		end
		context.blackboard.searchIndex = searchIndex

		local token = context.navigation:NewToken()
		local arrived, result = context.navigation:FollowPath(
			searchPoint.position,
			token,
			function()
				return isActive()
					and context.perception:GetTarget() == nil
					and not shouldInvestigateCue(context, false)
					and os.clock() < deadline
			end,
			context.serverLagging
		)
		if not arrived and (result == "noPath" or result == "stuck") then
			pathFailures += 1
		end

		if not isActive() then
			Diagnostics.Record("searchEnd", {reason = "cancelled", failures = pathFailures})
			return "cancelled"
		end
		if context.perception:GetTarget() then
			Diagnostics.Record("searchEnd", {reason = "reacquired", failures = pathFailures})
			return "reacquired"
		end
		if shouldInvestigateCue(context, false) then
			Diagnostics.Record("searchEnd", {reason = "cue", failures = pathFailures})
			return "investigate"
		end
		if pathFailures >= maximumPathFailures then
			break
		end

		if arrived then
			local pauseDeadline = math.min(
				os.clock() + Config.SearchPauseDuration,
				deadline
			)
			while os.clock() < pauseDeadline do
				if not isActive() then
					Diagnostics.Record("searchEnd", {reason = "cancelled", failures = pathFailures})
					return "cancelled"
				end
				if context.perception:GetTarget() then
					Diagnostics.Record("searchEnd", {reason = "reacquired", failures = pathFailures})
					return "reacquired"
				end
				if shouldInvestigateCue(context, false) then
					Diagnostics.Record("searchEnd", {reason = "cue", failures = pathFailures})
					return "investigate"
				end
				task.wait(0.1)
			end
		end
	end

	local reason = pathFailures >= maximumPathFailures
		and "failureCap"
		or (os.clock() >= deadline and "deadline" or "exhausted")
	Diagnostics.Record("searchEnd", {reason = reason, failures = pathFailures})
	return "lost"
end

-- // Public Methods

function Pursuit.Run(
	context: any,
	isActive: () -> boolean,
	searchDurationOverride: number?
): (PursuitResult, TargetSnapshot?)
	context.humanoid.AutoRotate = true
	context.humanoid.WalkSpeed = context.profile.ChaseWalkSpeed
	context.presentation:SetEmotion("angry")
	context.presentation:Play("Run", 0)
	local angrySound: Sound? = context.presentation:GetSound("angry")
	if angrySound and not angrySound.IsPlaying then
		angrySound:Play()
	end
	Replication.Cue("angry")

	local consecutiveChaseFailures = 0
	local unreachableSince: number? = nil
	while isActive() do
		local visibleResult, caughtTarget = chaseVisible(context, isActive)
		if visibleResult == "caught" then
			return "caught", caughtTarget
		end
		if visibleResult == "investigate" then
			return "investigate", nil
		end
		if visibleResult == "cancelled" then
			return "cancelled", nil
		end
		if visibleResult == "failed" then
			consecutiveChaseFailures += 1
			-- Stay in this pursuit while the same target is visible. Returning
			-- to roaming replayed the red-head/angry cycle at tight obstacles.
			local visibleTarget = context.perception:GetTarget()
			if visibleTarget then
				local stuckSince = unreachableSince or os.clock()
				unreachableSince = stuckSince
				if os.clock() - stuckSince >= Config.ChaseUnreachableGiveUpDuration then
					return "unreachable", visibleTarget
				end
				local baseDelay = math.max(
					0.05,
					finiteNonNegative(Config.ChaseNoPathRetryDelay, 0.1)
				)
				local maximumDelay = math.max(
					baseDelay,
					finiteNonNegative(Config.ChaseRepathInterval, 0.25) * 2,
					0.5
				)
				local retryDelay = math.min(
					baseDelay * (2 ^ math.min(consecutiveChaseFailures - 1, 3)),
					maximumDelay
				)
				local retryAt = os.clock() + retryDelay
				while os.clock() < retryAt do
					if not isActive() then
						return "cancelled", nil
					end
					if not context.perception:GetTarget() then
						break
					end
					task.wait(math.max(0, math.min(0.1, retryAt - os.clock())))
				end
				if context.perception:GetTarget() then
					continue
				end
			end
		else
			consecutiveChaseFailures = 0
			unreachableSince = nil
		end

		local searchResult = searchHidden(context, isActive, searchDurationOverride)
		if searchResult == "reacquired" then
			continue
		end
		if searchResult == "investigate" then
			return "investigate", nil
		end
		if searchResult == "lost" then
			return "lost", nil
		end
		return "cancelled", nil
	end

	return "cancelled", nil
end

return Pursuit