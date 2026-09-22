--!strict
--!optimize 2

-- // Roblox Services

local Workspace = game:GetService("Workspace")

-- // Imports

local ActivitySpot = require(script.Parent.Events.ActivitySpot)
local Config = require(script.Parent.Config)
local Diagnostics = require(script.Parent.Diagnostics)
local Types = require(script.Parent.Types)

-- // Types

type ActivityChoice = Types.ActivityChoice
type DifficultyProfile = Types.DifficultyProfile
type NavigationResult = Types.NavigationResult
type PressurePhase = Types.PressurePhase
type PressureAuthorization = "hidden" | "heard" | "seen"
type RouteNode = Types.RouteNode
type StrategicIntent = Types.StrategicIntent

type PressurePlan = {
	id: number,
	groupId: number,
	memberUserIds: {number},
	sectorId: string,
	phase: PressurePhase,
	routeId: string,
	approachNodeId: string,
	sweepNodeIds: {string},
	nodeIndex: number,
	retreatNodeId: string,
	sweepDeadline: number,
	authorization: PressureAuthorization,
	pressureAllowed: boolean,
	pressureRecorded: boolean,
}

type AmbientPlan = {
	id: number,
	phase: PressurePhase,
	nodeIds: {string},
	nodeIndex: number,
	isStaging: boolean?,
}

-- // Constants

local AMBIENT_ROUTE_SEQUENCE = table.freeze({
	"HouseRing",
	"IndoorGround",
	"OuterRing",
	"IndoorMiddle",
	"OuterRing",
})

-- // Main

local ActivityPlanner = {}
ActivityPlanner.__index = ActivityPlanner

-- // Local Methods

local function getPathResult(planner: any, position: Vector3): ({PathWaypoint}?, number?, NavigationResult)
	local generation = planner.generation
	if planner.destroyed then
		return nil, nil, "cancelled"
	end
	local waypoints, cost, result = planner.navigation:ComputePathWithCost(position)
	if planner.destroyed or planner.generation ~= generation then
		return nil, nil, "cancelled"
	end
	return waypoints, cost, result
end

local function contains(values: {string}, value: string): boolean
	return table.find(values, value) ~= nil
end

local function getPressureDeferralKey(userId: number, sectorId: string): string
	return tostring(userId) .. ":" .. sectorId
end

-- // Public Methods

function ActivityPlanner.new(
	rootPart: BasePart,
	navigation: any,
	strategy: any,
	profile: DifficultyProfile,
	routeNetwork: any
): any
	local configuredSeed = Diagnostics.GetSeed()
	return setmetatable({
		rootPart = rootPart,
		navigation = navigation,
		strategy = strategy,
		profile = profile,
		routeNetwork = routeNetwork,
		currentPlan = nil,
		ambientPlan = nil,
		generation = 0,
		destroyed = false,
		upperFloorCheck = nil,
		nextPlanId = 1,
		lastAmbientRouteId = nil,
		ambientRouteIndex = 0,
		ambientNextIndexByRoute = {},
		ambientDirectionByRoute = {},
		pressureDeferredUntilByMemberSector = {},
		lastNodeIds = {},
		lastUsed = {},
		failedUntilByNode = {},
		spotUsedAt = setmetatable({}, {__mode = "k"}),
		random = configuredSeed and Random.new(configuredSeed + 101) or Random.new(),
	}, ActivityPlanner)
end

function ActivityPlanner.IsNodeCooling(self: any, nodeId: string): boolean
	return os.clock() < (self.failedUntilByNode[nodeId] or 0)
end

function ActivityPlanner.PushNodeHistory(self: any, nodeId: string)
	table.insert(self.lastNodeIds, nodeId)
	while #self.lastNodeIds > Config.StrategicRouteHistorySize do
		table.remove(self.lastNodeIds, 1)
	end
end

function ActivityPlanner.GetPressureDeferredUntil(self: any, intent: StrategicIntent): number
	local now = os.clock()
	for key, deferredUntil in self.pressureDeferredUntilByMemberSector do
		if deferredUntil <= now then
			self.pressureDeferredUntilByMemberSector[key] = nil
		end
	end
	local deferredUntil = 0
	for _, userId in intent.memberUserIds do
		local key = getPressureDeferralKey(userId, intent.sectorId)
		deferredUntil = math.max(
			deferredUntil,
			self.pressureDeferredUntilByMemberSector[key] or 0
		)
	end
	return deferredUntil
end

function ActivityPlanner.DeferPressure(self: any, intent: StrategicIntent, reason: string)
	local deferredUntil = os.clock() + Config.StrategicPressureRetryDelay
	for _, userId in intent.memberUserIds do
		local key = getPressureDeferralKey(userId, intent.sectorId)
		self.pressureDeferredUntilByMemberSector[key] = math.max(
			self.pressureDeferredUntilByMemberSector[key] or 0,
			deferredUntil
		)
	end
	Diagnostics.Record("pressureDeferred", {
		groupId = intent.groupId,
		sector = intent.sectorId,
		reason = reason,
	})
end

function ActivityPlanner.RecordPhase(
	self: any,
	plan: PressurePlan,
	fromPhase: PressurePhase,
	toPhase: PressurePhase
)
	Diagnostics.Record("phaseChanged", {
		from = fromPhase,
		to = toPhase,
		groupId = plan.groupId,
		sector = plan.sectorId,
		memberUserIds = plan.memberUserIds,
		planId = plan.id,
	})
end

function ActivityPlanner.SetPhase(self: any, plan: PressurePlan, phase: PressurePhase)
	local previous = plan.phase
	if previous == phase then
		return
	end
	plan.phase = phase
	self:RecordPhase(plan, previous, phase)
end

function ActivityPlanner.GetReachableNode(
	self: any,
	nodes: {RouteNode},
	requireRetreatForGroupId: number?,
	maximumCost: number?
): (RouteNode?, number?)
	local generation = self.generation
	for _, node in nodes do
		if self.destroyed or self.generation ~= generation then
			return nil, nil
		end
		if self:IsNodeCooling(node.id)
			or (not requireRetreatForGroupId and contains(self.lastNodeIds, node.id))
		then
			continue
		end
		local waypoints, cost, result = getPathResult(self, node.position)
		if result == "cancelled" then
			return nil, nil
		end
		self.routeNetwork:RecordPathResult(node.id, result, cost)
		if not waypoints or not cost then
			self.failedUntilByNode[node.id] = os.clock() + self.profile.FailedAreaCooldown
			Diagnostics.Record("navigationFailure", {
				nodeId = node.id,
				result = result,
				phase = requireRetreatForGroupId and "disengage" or "selection",
			})
			continue
		end
		if maximumCost and cost > maximumCost then
			continue
		end
		local safe: boolean
		if requireRetreatForGroupId then
			safe = self.strategy:ValidateRetreat(requireRetreatForGroupId, node.position, waypoints)
		else
			safe = self.strategy:ValidateFixedRoute(node.position, waypoints)
		end
		if safe then
			return node, cost
		end
	end
	return nil, nil
end

function ActivityPlanner.GetSweepNodes(
	self: any,
	intent: StrategicIntent,
	routeId: string,
	approachNodeId: string
): {string}
	local route: {RouteNode} = self.routeNetwork:GetRoute(routeId)
	if #route == 0 then
		return {}
	end

	if routeId == "OuterRing" then
		local limit = math.min(self.profile.MaxSweepLegs, 1)
		if intent.territoryBand == "beyond" and intent.evidence == "none" then
			limit = 0
		end
		local result: {string} = {}
		for _, node in self.routeNetwork:GetRoute(routeId, intent.sectorId) do
			if #result >= limit then
				break
			end
			if node.id ~= approachNodeId
				and not self:IsNodeCooling(node.id)
				and not contains(self.lastNodeIds, node.id)
			then
				table.insert(result, node.id)
			end
		end
		return result
	end

	local startIndex = 1
	for index, node in route do
		if node.id == approachNodeId then
			startIndex = index
			break
		end
	end
	local direction = self.random:NextNumber() < 0.5 and -1 or 1
	local result: {string} = {}
	for _, sameSector in {true, false} do
		for offset = 1, #route - 1 do
			if #result >= self.profile.MaxSweepLegs then
				break
			end
			local index = ((startIndex - 1 + offset * direction) % #route) + 1
			local node = route[index]
			if (node.sectorId == intent.sectorId) == sameSector
				and node.id ~= approachNodeId
				and not self:IsNodeCooling(node.id)
				and not contains(self.lastNodeIds, node.id)
				and not contains(result, node.id)
			then
				table.insert(result, node.id)
			end
		end
	end
	return result
end

function ActivityPlanner.BuildPressurePlan(self: any, intent: StrategicIntent): PressurePlan?
	local now = os.clock()
	if not intent.pressureEligible
		or now < self:GetPressureDeferredUntil(intent)
	then
		return nil
	end

	local approachNode: RouteNode? = nil
	local routeId = "HouseRing"
	local pressureAllowed = true
	local approachCandidates: {RouteNode} = {}
	if intent.environment == "indoor" then
		routeId = intent.floor == "ground" and "IndoorGround" or "IndoorMiddle"
		approachCandidates = self.routeNetwork:GetRoute(routeId)
		if #approachCandidates == 0 then
			routeId = "IndoorGround"
			approachCandidates = self.routeNetwork:GetRoute(routeId)
		end
		pressureAllowed = intent.floor == "ground" or intent.floor == "middle"
		if intent.floor == "middle" and routeId == "IndoorMiddle" then
			table.sort(approachCandidates, function(left: RouteNode, right: RouteNode)
				if left.role == "Landing" then
					return false
				end
				if right.role == "Landing" then
					return true
				end
				return left.order < right.order
			end)
		end
	elseif intent.territoryBand == "core" then
		local gateway = self.routeNetwork:GetGateway(intent.sectorId)
		if gateway then
			table.insert(approachCandidates, gateway)
		end
		for _, node in self.routeNetwork:GetRoute(routeId, intent.sectorId) do
			if not gateway or node.id ~= gateway.id then
				table.insert(approachCandidates, node)
			end
		end
	else
		routeId = "OuterRing"
		approachCandidates = self.routeNetwork:GetRoute(routeId, intent.sectorId)
		if #approachCandidates == 2 and self.random:NextNumber() < 0.5 then
			approachCandidates[1], approachCandidates[2] = approachCandidates[2], approachCandidates[1]
		end
	end
	approachNode = self:GetReachableNode(
		approachCandidates,
		nil,
		self.profile.MaxApproachPath
	)
	if not approachNode then
		local uncappedApproach = self:GetReachableNode(approachCandidates, nil, nil)
		if uncappedApproach then
			return nil
		end
		local allCooling = #approachCandidates > 0
		for _, node in approachCandidates do
			if not self:IsNodeCooling(node.id) then
				allCooling = false
				break
			end
		end
		if allCooling then
			self.strategy:SetGroupUnreachable(intent.groupId, self.profile.FailedAreaCooldown)
		end
		self:DeferPressure(intent, allCooling and "cooling" or "unsafe")
		return nil
	end

	local sweepNodeIds = self:GetSweepNodes(intent, routeId, approachNode.id)

	local retreatNode: RouteNode? = nil
	for _, node in self.routeNetwork:GetRetreatNodes(approachNode.position) do
		if node.id == approachNode.id or contains(sweepNodeIds, node.id) or self:IsNodeCooling(node.id) then
			continue
		end
		local verified = self:GetReachableNode({node}, intent.groupId, nil)
		if verified then
			retreatNode = verified
			break
		end
	end
	if not retreatNode then
		self:DeferPressure(intent, "noRetreat")
		return nil
	end

	local authorization: PressureAuthorization
	if intent.evidence == "none" then
		authorization = "hidden"
	else
		authorization = intent.evidence
	end

	local plan: PressurePlan = {
		id = self.nextPlanId,
		groupId = intent.groupId,
		memberUserIds = table.clone(intent.memberUserIds),
		sectorId = intent.sectorId,
		phase = "approach",
		routeId = routeId,
		approachNodeId = approachNode.id,
		sweepNodeIds = sweepNodeIds,
		nodeIndex = 1,
		retreatNodeId = retreatNode.id,
		sweepDeadline = 0,
		authorization = authorization,
		pressureAllowed = pressureAllowed,
		pressureRecorded = false,
	}
	self.nextPlanId += 1
	self.currentPlan = plan
	self:RecordPhase(plan, "ambient", "approach")
	Diagnostics.Record("planCreated", {
		planId = plan.id,
		groupId = plan.groupId,
		sector = plan.sectorId,
		routeId = plan.routeId,
		authorization = plan.authorization,
	})
	return plan
end

function ActivityPlanner.GetIndoorStagingCandidate(self: any, intent: StrategicIntent): RouteNode?
	local generation = self.generation
	if self.destroyed or intent.environment ~= "indoor" then
		return nil
	end

	local targetRouteId = intent.floor == "ground" and "IndoorGround" or "IndoorMiddle"
	local targetRoute: {RouteNode} = self.routeNetwork:GetRoute(targetRouteId)
	if #targetRoute == 0 then
		return nil
	end

	local targetNode = targetRoute[1]
	for _, node in targetRoute do
		if node.role == "Landing" then
			targetNode = node
			break
		end
	end

	local candidates: {RouteNode} = {}
	for _, node in self.routeNetwork:GetRoute("IndoorTransit") do
		table.insert(candidates, node)
	end
	if targetRouteId == "IndoorMiddle" then
		for _, node in self.routeNetwork:GetRoute("IndoorGround") do
			table.insert(candidates, node)
		end
	end
	for _, node in self.routeNetwork:GetRoute("HouseRing") do
		table.insert(candidates, node)
	end
	table.sort(candidates, function(left: RouteNode, right: RouteNode)
		return (left.position - targetNode.position).Magnitude
			< (right.position - targetNode.position).Magnitude
	end)

	local rootDistance = (self.rootPart.Position - targetNode.position).Magnitude
	for _, node in candidates do
		if self:IsNodeCooling(node.id)
			or contains(self.lastNodeIds, node.id)
			or (node.position - targetNode.position).Magnitude + 5 >= rootDistance
		then
			continue
		end
		if self.generation ~= generation then
			return nil
		end
		local waypoints, cost, result = getPathResult(self, node.position)
		if result == "cancelled" then
			return nil
		end
		if waypoints
			and cost
			and cost <= self.profile.MaxApproachPath
			and self.strategy:ValidateFixedRoute(node.position, waypoints)
		then
			return node
		end
	end

	return nil
end

function ActivityPlanner.ShouldPrioritizeUpperFloor(self: any, intent: StrategicIntent): boolean
	if not intent.pressureEligible
		or intent.environment ~= "indoor"
		or intent.floor ~= "middle"
		or not self.ambientPlan
		or self.ambientPlan.isStaging
	then
		return false
	end

	local nodeId = self.ambientPlan.nodeIds[self.ambientPlan.nodeIndex]
	local node: RouteNode? = nodeId and self.routeNetwork:GetNode(nodeId) or nil
	if not node
		or node.routeId == "IndoorTransit"
		or node.routeId == "IndoorMiddle"
	then
		return false
	end

	if self.destroyed then
		return false
	end
	local plan = self.ambientPlan
	local cached = self.upperFloorCheck
	if cached and cached.plan == plan and cached.groupId == intent.groupId
		and (cached.pending or os.clock() < cached.expiresAt) then
		return cached.reachable
	end
	local generation = self.generation
	local check = {
		plan = plan,
		groupId = intent.groupId,
		pending = true,
		reachable = false,
		expiresAt = 0,
	}
	self.upperFloorCheck = check
	task.defer(function()
		if self.destroyed or self.upperFloorCheck ~= check then
			return
		end
		local succeeded, candidate = pcall(self.GetIndoorStagingCandidate, self, intent)
		if self.destroyed or self.generation ~= generation
			or self.upperFloorCheck ~= check or self.ambientPlan ~= plan then
			return
		end
		check.pending = false
		check.reachable = succeeded and candidate ~= nil
		check.expiresAt = os.clock() + self.profile.StrategicUpdateInterval
		if not succeeded then
			Diagnostics.Record("planningFailure", {phase = "upperFloor", reason = tostring(candidate)})
		end
	end)
	return false
end

function ActivityPlanner.BuildStagingPlan(self: any, intent: StrategicIntent): AmbientPlan?
	if os.clock() < self:GetPressureDeferredUntil(intent) then
		return nil
	end
	if intent.environment == "indoor" then
		local candidate = self:GetIndoorStagingCandidate(intent)
		if not candidate then
			return nil
		end
		local verified = self:GetReachableNode({candidate}, nil, self.profile.MaxApproachPath)
		if not verified then
			return nil
		end
		local targetRouteId = intent.floor == "ground" and "IndoorGround" or "IndoorMiddle"
		local plan: AmbientPlan = {
			id = self.nextPlanId,
			phase = "ambient",
			nodeIds = {verified.id},
			nodeIndex = 1,
			isStaging = true,
		}
		self.nextPlanId += 1
		self.ambientPlan = plan
		Diagnostics.Record("stagingPlanCreated", {
			planId = plan.id,
			groupId = intent.groupId,
			floor = intent.floor,
			routeId = targetRouteId,
			nodeId = verified.id,
		})
		return plan
	end
	if intent.environment ~= "outdoor" then
		return nil
	end
	local route: {RouteNode} = self.routeNetwork:GetRoute("HouseRing")
	local gateway = self.routeNetwork:GetGateway(intent.sectorId)
	if not gateway or #route == 0 then
		return nil
	end

	local currentIndex = 1
	local currentDistance = math.huge
	local gatewayIndex = table.find(route, gateway) or 1
	for index, node in route do
		local distance = (self.rootPart.Position - node.position).Magnitude
		if distance < currentDistance then
			currentIndex = index
			currentDistance = distance
		end
	end
	if currentIndex == gatewayIndex then
		return nil
	end

	local clockwise = (gatewayIndex - currentIndex) % #route
	local counterClockwise = (currentIndex - gatewayIndex) % #route
	local direction = clockwise <= counterClockwise and 1 or -1
	for step = 1, math.min(3, #route - 1) do
		local index = ((currentIndex - 1 + step * direction) % #route) + 1
		local node = route[index]
		local verified = self:GetReachableNode({node}, nil, self.profile.MaxApproachPath)
		if verified then
			local plan: AmbientPlan = {
				id = self.nextPlanId,
				phase = "ambient",
				nodeIds = {verified.id},
				nodeIndex = 1,
				isStaging = true,
			}
			self.nextPlanId += 1
			self.ambientPlan = plan
			Diagnostics.Record("stagingPlanCreated", {
				planId = plan.id,
				groupId = intent.groupId,
				sector = intent.sectorId,
				nodeId = verified.id,
			})
			return plan
		end
	end
	return nil
end

function ActivityPlanner.BuildAmbientPlan(self: any): AmbientPlan?
	-- Choose a nearby entry point first. Cycling route names before considering
	-- reachability regularly selected another floor or the far side of the map,
	-- leaving Joe stationary while several doomed paths were evaluated.
	local routeCandidates = {}
	local seenRoutes: {[string]: boolean} = {}
	local minimumDistance = Config.WaypointArrivalRadius * 2

	for _, routeId in AMBIENT_ROUTE_SEQUENCE do
		if seenRoutes[routeId] then
			continue
		end
		seenRoutes[routeId] = true
		local route: {RouteNode} = self.routeNetwork:GetRoute(routeId)
		local bestIndex: number? = nil
		local bestScore = math.huge
		for index, node in route do
			if self:IsNodeCooling(node.id) or contains(self.lastNodeIds, node.id) then
				continue
			end
			local distance = (self.rootPart.Position - node.position).Magnitude
			if distance < minimumDistance then
				continue
			end
			local repeatPenalty = routeId == self.lastAmbientRouteId and 24 or 0
			local score = distance + repeatPenalty
			if score < bestScore then
				bestIndex = index
				bestScore = score
			end
		end
		if bestIndex then
			table.insert(routeCandidates, {
				routeId = routeId,
				route = route,
				startIndex = bestIndex,
				score = bestScore,
			})
		end
	end

	table.sort(routeCandidates, function(left, right)
		return left.score < right.score
	end)
	local selected = routeCandidates[1]
	if not selected then
		-- History is a variety hint, never a reason to freeze. Once every nearby
		-- node was used or cooled, forget history and retry on the next frame.
		table.clear(self.lastNodeIds)
		return nil
	end

	local routeId: string = selected.routeId
	local route: {RouteNode} = selected.route
	local startIndex: number = selected.startIndex
	local previousIndex = ((startIndex - 2) % #route) + 1
	local nextIndex = (startIndex % #route) + 1
	local previousDistance = (route[previousIndex].position - self.rootPart.Position).Magnitude
	local nextDistance = (route[nextIndex].position - self.rootPart.Position).Magnitude
	local direction = nextDistance <= previousDistance and 1 or -1
	self.ambientDirectionByRoute[routeId] = direction

	local legCount = self.random:NextInteger(
		Config.StrategicAmbientLegMinimum,
		Config.StrategicAmbientLegMaximum
	)
	local nodeIds: {string} = {}
	local traversed = 0
	for offset = 0, #route - 1 do
		if #nodeIds >= legCount then
			break
		end
		traversed = offset + 1
		local index = ((startIndex - 1 + offset * direction) % #route) + 1
		local node = route[index]
		if not self:IsNodeCooling(node.id) and not contains(self.lastNodeIds, node.id) then
			table.insert(nodeIds, node.id)
		end
	end
	if #nodeIds == 0 then
		return nil
	end

	self.ambientNextIndexByRoute[routeId] = (
		(startIndex - 1 + math.max(traversed, 1) * direction) % #route
	) + 1
	local plan: AmbientPlan = {
		id = self.nextPlanId,
		phase = "ambient",
		nodeIds = nodeIds,
		nodeIndex = 1,
	}
	self.nextPlanId += 1
	self.ambientPlan = plan
	self.lastAmbientRouteId = routeId
	Diagnostics.Record("ambientPlanCreated", {
		planId = plan.id,
		routeId = routeId,
		legCount = #nodeIds,
		entryDistance = selected.score,
	})
	return plan
end

function ActivityPlanner.SelectEvent(self: any, intent: StrategicIntent?): ActivityChoice?
	if not intent then
		return nil
	end
	local now = os.clock()
	local events = Workspace.PathfindingPoints.Event
	if intent.environment == "indoor"
		and intent.floor == "ground"
		and now - (self.lastUsed["event:TV"] or -math.huge) >= 45
		and self.random:NextNumber() < 0.2
	then
		local point = events.TV
		assert(point:IsA("BasePart"), "Joe TV event point missing")
		local waypoints, _, result = getPathResult(self, point.Position)
		if result == "cancelled" then
			return nil
		end
		if waypoints and self.strategy:ValidateFixedRoute(point.Position, waypoints) then
			return {
				key = "event:TV",
				state = "tvEvent",
				position = point.Position,
				groupId = intent.groupId,
				duration = 0,
				phase = "ambient",
				appliesPressure = false,
				destinationSource = "eventPoint",
				preparedWaypoints = waypoints,
			}
		end
	end

	if Config.CarEventEnabled
		and intent.environment == "outdoor"
		and self.strategy:IsOnlyEligibleOutdoorGroup(intent.groupId)
		and now - (self.lastUsed["event:CAR"] or -math.huge) >= 120
		and self.random:NextNumber() < 0.1
	then
		local point = events.CAR
		assert(point:IsA("BasePart"), "Joe car event point missing")
		local waypoints, _, result = getPathResult(self, point.Position)
		if result == "cancelled" then
			return nil
		end
		if waypoints and self.strategy:ValidateFixedRoute(point.Position, waypoints) then
			return {
				key = "event:CAR",
				state = "carEvent",
				position = point.Position,
				groupId = intent.groupId,
				duration = 0,
				phase = "ambient",
				appliesPressure = false,
				destinationSource = "eventPoint",
				preparedWaypoints = waypoints,
			}
		end
	end
	return nil
end

function ActivityPlanner.SelectSpot(self: any, intent: StrategicIntent?): ActivityChoice?
	if self.random:NextNumber() >= Config.ActivitySpotChance then
		return nil
	end
	local now = os.clock()
	local candidates: {{spot: BasePart, weight: number}} = {}
	local totalWeight = 0
	for _, spot in ActivitySpot.GetSpots() do
		local usedAt = self.spotUsedAt[spot]
		if usedAt and now - usedAt < Config.ActivitySpotCooldown then
			continue
		end
		local weight = ActivitySpot.Weight(spot)
		if weight <= 0 or (spot.Position - self.rootPart.Position).Magnitude > Config.ActivitySpotMaxDistance then
			continue
		end
		totalWeight += weight
		table.insert(candidates, {spot = spot, weight = weight})
	end

	for _ = 1, math.min(3, #candidates) do
		local roll = self.random:NextNumber() * totalWeight
		local index = #candidates
		for candidateIndex, candidate in candidates do
			roll -= candidate.weight
			if roll <= 0 then
				index = candidateIndex
				break
			end
		end
		local candidate = table.remove(candidates, index) :: {spot: BasePart, weight: number}
		totalWeight -= candidate.weight
		local spot = candidate.spot
		self.spotUsedAt[spot] = now

		local position = ActivitySpot.ApproachPosition(spot)
		local waypoints, _, result = getPathResult(self, position)
		if result == "cancelled" then
			return nil
		end
		if waypoints and self.strategy:ValidateFixedRoute(position, waypoints) then
			Diagnostics.Record("activitySelected", {
				groupId = intent and intent.groupId or 0,
				phase = "ambient",
				position = position,
				destinationSource = "eventPoint",
				state = "activity",
			})
			return {
				key = "spot:" .. spot:GetFullName(),
				state = "activity",
				position = position,
				groupId = intent and intent.groupId or 0,
				duration = 0,
				phase = "ambient",
				appliesPressure = false,
				cancelOnGroupChange = false,
				destinationSource = "eventPoint",
				preparedWaypoints = waypoints,
				spot = spot,
			}
		end
	end
	return nil
end

function ActivityPlanner.GetPlanChoice(self: any, plan: PressurePlan, attempt: number?): ActivityChoice?
	if self.destroyed or self.currentPlan ~= plan or (attempt or 0) >= 8 then
		return nil
	end
	local nextAttempt = (attempt or 0) + 1
	local nodeId: string
	if plan.phase == "approach" then
		nodeId = plan.approachNodeId
	elseif plan.phase == "sweep" then
		if os.clock() >= plan.sweepDeadline or plan.nodeIndex > #plan.sweepNodeIds then
			self:SetPhase(plan, "disengage")
			nodeId = plan.retreatNodeId
		else
			nodeId = plan.sweepNodeIds[plan.nodeIndex]
		end
	elseif plan.phase == "disengage" then
		nodeId = plan.retreatNodeId
	else
		self.currentPlan = nil
		return nil
	end

	local node: RouteNode? = self.routeNetwork:GetNode(nodeId)
	if not node or self:IsNodeCooling(nodeId) then
		if plan.phase ~= "disengage" then
			self:SetPhase(plan, "disengage")
			return self:GetPlanChoice(plan, nextAttempt)
		end
		self.currentPlan = nil
		return nil
	end

	local waypoints, cost, result = getPathResult(self, node.position)
	if result == "cancelled" or self.currentPlan ~= plan then
		return nil
	end
	self.routeNetwork:RecordPathResult(node.id, result, cost)
	local choiceContext: ActivityChoice = {
		key = "node:" .. node.id,
		state = "roaming",
		position = node.position,
		groupId = plan.groupId,
		duration = 0,
		planId = plan.id,
		phase = plan.phase,
		nodeId = node.id,
		appliesPressure = false,
	}
	if not waypoints or not cost then
		self:RecordFailure(choiceContext, result)
		if self.currentPlan then
			return self:GetPlanChoice(self.currentPlan, nextAttempt)
		end
		return nil
	end
	if plan.phase ~= "disengage" and cost > self.profile.MaxApproachPath then
		self:SetPhase(plan, "disengage")
		return self:GetPlanChoice(plan, nextAttempt)
	end

	local safe: boolean
	if plan.phase == "disengage" then
		safe = self.strategy:ValidateRetreat(plan.groupId, node.position, waypoints)
	else
		safe = self.strategy:ValidateFixedRoute(node.position, waypoints)
	end
	if not safe then
		self:AbortForSafety(choiceContext)
		if self.currentPlan then
			return self:GetPlanChoice(self.currentPlan, nextAttempt)
		end
		return nil
	end

	local choice: ActivityChoice = {
		key = "node:" .. node.id,
		state = "roaming",
		position = node.position,
		groupId = plan.groupId,
		duration = 0,
		planId = plan.id,
		phase = plan.phase,
		nodeId = node.id,
		deadline = plan.phase == "sweep" and plan.sweepDeadline or nil,
		appliesPressure = false,
		memberUserIds = plan.memberUserIds,
		sectorId = plan.sectorId,
		cancelOnGroupChange = plan.phase ~= "disengage",
		destinationSource = "authoredNode",
		preparedWaypoints = waypoints,
	}
	Diagnostics.Record("activitySelected", {
		planId = plan.id,
		groupId = plan.groupId,
		sector = plan.sectorId,
		phase = plan.phase,
		nodeId = node.id,
		position = node.position,
		destinationSource = "authoredNode",
	})
	return choice
end

function ActivityPlanner.GetAmbientChoice(self: any, plan: AmbientPlan): ActivityChoice?
	if self.destroyed or self.ambientPlan ~= plan then
		return nil
	end
	local nodeId = plan.nodeIds[plan.nodeIndex]
	local node: RouteNode? = nodeId and self.routeNetwork:GetNode(nodeId) or nil
	if not node or self:IsNodeCooling(node.id) then
		self.ambientPlan = nil
		return nil
	end
	local waypoints, cost, result = getPathResult(self, node.position)
	if result == "cancelled" or self.ambientPlan ~= plan then
		return nil
	end
	self.routeNetwork:RecordPathResult(node.id, result, cost)
	local choiceContext: ActivityChoice = {
		key = "node:" .. node.id,
		state = "roaming",
		position = node.position,
		groupId = 0,
		duration = 0,
		planId = plan.id,
		phase = "ambient",
		nodeId = node.id,
		appliesPressure = false,
	}
	if not waypoints then
		self:RecordFailure(choiceContext, result)
		return nil
	end
	if not self.strategy:ValidateFixedRoute(node.position, waypoints) then
		self:AbortForSafety(choiceContext)
		return nil
	end
	local intent: StrategicIntent? = self.strategy:GetCurrentIntent()
	local choice: ActivityChoice = {
		key = "node:" .. node.id,
		state = "roaming",
		position = node.position,
		groupId = intent and intent.groupId or 0,
		-- Patrol nodes hand off immediately. Random dwell made navigation look as
		-- though it had stalled while the planner was actually waiting by design.
		duration = node.canDwell
			and Config.AmbientDwellMaximum > 0
			and self.random:NextNumber(
				Config.AmbientDwellMinimum,
				Config.AmbientDwellMaximum
			)
			or 0,
		planId = plan.id,
		phase = "ambient",
		nodeId = node.id,
		appliesPressure = false,
		cancelOnGroupChange = false,
		destinationSource = "authoredNode",
		preparedWaypoints = waypoints,
	}
	Diagnostics.Record("activitySelected", {
		planId = plan.id,
		groupId = choice.groupId,
		phase = "ambient",
		nodeId = node.id,
		position = node.position,
		destinationSource = "authoredNode",
	})
	return choice
end

function ActivityPlanner.Select(self: any): ActivityChoice?
	if self.destroyed then
		return nil
	end
	local generation = self.generation
	if self.currentPlan then
		return self:GetPlanChoice(self.currentPlan)
	end
	local intent: StrategicIntent? = self.strategy:GetCurrentIntent()
	-- Checked before resuming a patrol plan so a visit can land between any two legs; the
	-- interrupted plan is kept and picks up where it left off.
	local spotChoice = self:SelectSpot(intent)
	if self.destroyed or self.generation ~= generation then
		return nil
	end
	if spotChoice then
		return spotChoice
	end
	if self.ambientPlan then
		return self:GetAmbientChoice(self.ambientPlan)
	end

	if intent and intent.pressureEligible then
		local pressurePlan = self:BuildPressurePlan(intent)
		if self.destroyed or self.generation ~= generation then
			return nil
		end
		if pressurePlan then
			return self:GetPlanChoice(pressurePlan)
		end
		local stagingPlan = self:BuildStagingPlan(intent)
		if self.destroyed or self.generation ~= generation then
			return nil
		end
		if stagingPlan then
			return self:GetAmbientChoice(stagingPlan)
		end
	end
	local eventChoice = self:SelectEvent(intent)
	if self.destroyed or self.generation ~= generation then
		return nil
	end
	if eventChoice then
		Diagnostics.Record("activitySelected", {
			groupId = eventChoice.groupId,
			phase = "ambient",
			position = eventChoice.position,
			destinationSource = "eventPoint",
			state = eventChoice.state,
		})
		return eventChoice
	end
	local ambientPlan = self:BuildAmbientPlan()
	return ambientPlan and self:GetAmbientChoice(ambientPlan) or nil
end

function ActivityPlanner.GetContinuityPosition(self: any): Vector3?
	-- Keep momentum while the next route is being validated. Existing plans are
	-- preferred; otherwise aim briefly at the nearest eligible authored node.
	local nodeId: string? = nil
	local ambientPlan: AmbientPlan? = self.ambientPlan
	if ambientPlan then
		nodeId = ambientPlan.nodeIds[ambientPlan.nodeIndex]
	end
	local pressurePlan: PressurePlan? = self.currentPlan
	if pressurePlan then
		if pressurePlan.phase == "approach" then
			nodeId = pressurePlan.approachNodeId
		elseif pressurePlan.phase == "sweep" then
			nodeId = pressurePlan.sweepNodeIds[pressurePlan.nodeIndex]
				or pressurePlan.retreatNodeId
		elseif pressurePlan.phase == "disengage" then
			nodeId = pressurePlan.retreatNodeId
		end
	end
	local plannedNode: RouteNode? = nodeId and self.routeNetwork:GetNode(nodeId) or nil
	if plannedNode and not self:IsNodeCooling(plannedNode.id) then
		return plannedNode.position
	end

	local bestPosition: Vector3? = nil
	local bestScore = math.huge
	for _, node in self.routeNetwork:GetAmbientNodes() do
		if self:IsNodeCooling(node.id) then
			continue
		end
		local distance = (node.position - self.rootPart.Position).Magnitude
		if distance <= Config.WaypointArrivalRadius * 2 then
			continue
		end
		local historyPenalty = contains(self.lastNodeIds, node.id) and 20 or 0
		local score = distance + historyPenalty
		if score < bestScore then
			bestScore = score
			bestPosition = node.position
		end
	end
	return bestPosition
end

function ActivityPlanner.MarkUsed(self: any, choice: ActivityChoice)
	self.lastUsed[choice.key] = os.clock()
	if choice.nodeId then
		self:PushNodeHistory(choice.nodeId)
	end
end

function ActivityPlanner.Complete(self: any, choice: ActivityChoice): (boolean, boolean)
	if not choice.planId then
		return false, false
	end

	local pressurePlan: PressurePlan? = self.currentPlan
	if pressurePlan and pressurePlan.id == choice.planId then
		if pressurePlan.phase == "approach" then
			if pressurePlan.pressureAllowed then
				pressurePlan.sweepDeadline = os.clock() + self.profile.SweepDuration
				self:SetPhase(pressurePlan, "sweep")
				local startsPressure = not pressurePlan.pressureRecorded
				pressurePlan.pressureRecorded = true
				return true, startsPressure
			end
			self.strategy:SetGroupUnreachable(
				pressurePlan.groupId,
				self.profile.FailedAreaCooldown
			)
			self:SetPhase(pressurePlan, "disengage")
			return true, false
		elseif pressurePlan.phase == "sweep" then
			pressurePlan.nodeIndex += 1
			if pressurePlan.nodeIndex > #pressurePlan.sweepNodeIds
				or os.clock() >= pressurePlan.sweepDeadline
			then
				self:SetPhase(pressurePlan, "disengage")
			end
			return true, false
		elseif pressurePlan.phase == "disengage" then
			self:SetPhase(pressurePlan, "cooldown")
			self.currentPlan = nil
			return false, false
		end
	end

	local ambientPlan: AmbientPlan? = self.ambientPlan
	if ambientPlan and ambientPlan.id == choice.planId then
		ambientPlan.nodeIndex += 1
		if ambientPlan.nodeIndex <= #ambientPlan.nodeIds then
			return true, false
		end
		self.ambientPlan = nil
	end
	return false, false
end

function ActivityPlanner.SelectAlternateRetreat(
	self: any,
	plan: PressurePlan,
	excludedNodeId: string?
): boolean
	for _, node in self.routeNetwork:GetRetreatNodes(self.rootPart.Position) do
		if node.id == excludedNodeId or self:IsNodeCooling(node.id) then
			continue
		end
		local verified = self:GetReachableNode({node}, plan.groupId, nil)
		if verified then
			plan.retreatNodeId = verified.id
			Diagnostics.Record("retreatReplanned", {
				planId = plan.id,
				groupId = plan.groupId,
				nodeId = verified.id,
			})
			return true
		end
	end
	return false
end

function ActivityPlanner.AbortForSafety(self: any, choice: ActivityChoice)
	Diagnostics.Record("safetyCancelled", {
		groupId = choice.groupId,
		planId = choice.planId,
		phase = choice.phase,
		nodeId = choice.nodeId,
	})
	local pressurePlan: PressurePlan? = self.currentPlan
	if pressurePlan and choice.planId == pressurePlan.id then
		if pressurePlan.phase == "disengage" then
			if not self:SelectAlternateRetreat(pressurePlan, choice.nodeId) then
				self.currentPlan = nil
			end
		else
			self:SetPhase(pressurePlan, "disengage")
		end
		return
	end

	local ambientPlan: AmbientPlan? = self.ambientPlan
	if ambientPlan and choice.planId == ambientPlan.id then
		self.ambientPlan = nil
		local intent: StrategicIntent? = self.strategy:GetCurrentIntent()
		if intent then
			self:RequestDisengage(intent)
		end
	end
end

function ActivityPlanner.RecordFailure(
	self: any,
	choice: ActivityChoice,
	result: NavigationResult
)
	if result == "cancelled" or self.destroyed then
		return
	end
	if choice.nodeId then
		self.failedUntilByNode[choice.nodeId] = os.clock() + self.profile.FailedAreaCooldown
	end
	Diagnostics.Record("navigationFailure", {
		groupId = choice.groupId,
		planId = choice.planId,
		phase = choice.phase,
		nodeId = choice.nodeId,
		result = result,
	})

	local pressurePlan: PressurePlan? = self.currentPlan
	if pressurePlan and choice.planId == pressurePlan.id then
		if pressurePlan.phase == "disengage" then
			if not self:SelectAlternateRetreat(pressurePlan, choice.nodeId) then
				self.strategy:SetGroupUnreachable(
					pressurePlan.groupId,
					self.profile.FailedAreaCooldown
				)
				self.currentPlan = nil
			end
		else
			self:SetPhase(pressurePlan, "disengage")
		end
	end
	local ambientPlan: AmbientPlan? = self.ambientPlan
	if ambientPlan and choice.planId == ambientPlan.id then
		self.ambientPlan = nil
	end
end

function ActivityPlanner.RequestDisengage(self: any, intent: StrategicIntent): boolean
	self:Interrupt()
	local retreatNode = self:GetReachableNode(
		self.routeNetwork:GetRetreatNodes(self.rootPart.Position),
		intent.groupId,
		nil
	)
	if not retreatNode then
		return false
	end
	local plan: PressurePlan = {
		id = self.nextPlanId,
		groupId = intent.groupId,
		memberUserIds = table.clone(intent.memberUserIds),
		sectorId = intent.sectorId,
		phase = "disengage",
		routeId = "HouseRing",
		approachNodeId = retreatNode.id,
		sweepNodeIds = {},
		nodeIndex = 1,
		retreatNodeId = retreatNode.id,
		sweepDeadline = 0,
		authorization = intent.evidence,
		pressureAllowed = false,
		pressureRecorded = true,
	}
	self.nextPlanId += 1
	self.currentPlan = plan
	self:RecordPhase(plan, "search", "disengage")
	return true
end

function ActivityPlanner.Interrupt(self: any)
	self.generation += 1
	self.upperFloorCheck = nil
	self.currentPlan = nil
	self.ambientPlan = nil
end

function ActivityPlanner.GetCurrentPhase(self: any): string?
	if self.currentPlan then
		return self.currentPlan.phase
	end
	if self.ambientPlan then
		return "ambient"
	end
	return nil
end

function ActivityPlanner.Destroy(self: any)
	if self.destroyed then
		return
	end
	self.destroyed = true
	self:Interrupt()
	table.clear(self.ambientNextIndexByRoute)
	table.clear(self.ambientDirectionByRoute)
	table.clear(self.pressureDeferredUntilByMemberSector)
	table.clear(self.lastNodeIds)
	table.clear(self.lastUsed)
	table.clear(self.failedUntilByNode)
end

return ActivityPlanner
