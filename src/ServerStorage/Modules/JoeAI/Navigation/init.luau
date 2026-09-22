--!nonstrict
--!optimize 2

local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")
local Config = require(script.Parent.Config)
local Diagnostics = require(script.Parent.Diagnostics)
local Planner = require(script.PathPlanner)
local Follower = require(script.PathFollower)
local Math = require(script.RouteMath)

export type NavigationResult = "arrived" | "cancelled" | "noPath" | "stuck"
export type Navigation = any
export type RouteMetrics = any
local Navigation = {}
Navigation.__index = Navigation

local function check(callback)
	if not callback then
		return true
	end
	local ok, value = pcall(callback)
	return ok and value == true
end

local function position(getter)
	if not getter then
		return nil
	end
	local ok, result = pcall(getter)
	return ok and Math.IsFiniteVector3(result) and result or nil
end

function Navigation.new(humanoid, root)
	local planner = Planner.new(root.Parent, humanoid, root)
	return setmetatable({
		_humanoid = humanoid,
		_rootPart = root,
		_token = 0,
		_destroyed = false,
		_planner = planner,
		_follower = Follower.new(humanoid, root, planner),
		_revision = 0,
		_lastRouteMetrics = nil,
		_debugFolder = nil,
		_preview = {},
		_prepared = setmetatable({}, { __mode = "k" }),
	}, Navigation)
end

function Navigation:IsTokenActive(token)
	return not self._destroyed
		and self._token == token
		and self._rootPart.Parent ~= nil
		and self._humanoid.Health > 0
end

function Navigation:NewToken()
	self:Cancel()
	return self._token
end

function Navigation:GetToken()
	return self._token
end

function Navigation:Cancel()
	self._token += 1
	self._follower:Clear(true)
	self:ClearDebugPath()
end

function Navigation:CanTraverseBetween(from, target, clearEnd, wide)
	local ok, clear = pcall(self._planner.WalkBetween, self._planner, from, target, clearEnd, wide)
	return ok and clear == true
end

function Navigation:State(state, goal, index)
	local root = self._rootPart
	if not root.Parent then
		return
	end
	if root:GetAttribute("NavigationState") ~= state then
		root:SetAttribute("NavigationState", state)
	end
	if goal then
		root:SetAttribute("NavigationGoal", goal)
	end
	if index then
		root:SetAttribute("NavigationWaypoint", index)
	end
end

function Navigation:Capture(plan)
	self._revision += 1
	local metrics = table.clone(plan.metrics)
	metrics.revision = self._revision
	metrics.requestedGoal, metrics.resolvedGoal = plan.requestedGoal, plan.resolvedGoal
	metrics.isDirect, metrics.isFallback, metrics.isPartial = plan.isDirect, plan.isFallback, false
	metrics.entryIndex, metrics.direction = plan.entryIndex, metrics.initialDirection
	self._lastRouteMetrics = metrics
	self:DrawDebugPath(plan.waypoints)
end

function Navigation:GetDebugRoute()
	local plan = self._follower.plan
	return plan and plan.waypoints, self._follower.index
end

function Navigation:GetLastRouteMetrics()
	return self._lastRouteMetrics and table.clone(self._lastRouteMetrics)
end

function Navigation:ClearDebugPath()
	if self._debugFolder then
		self._debugFolder:Destroy()
		self._debugFolder = nil
	end
end

function Navigation:DrawDebugPath(points)
	self:ClearDebugPath()
	if not Config.DebugPath then
		return
	end
	local folder = Instance.new("Folder")
	folder.Name = "JoeNavigationPath"
	for _, point in points do
		local part = Instance.new("Part")
		part.Name = "Waypoint"
		part.Anchored, part.CanCollide, part.CanQuery, part.CanTouch = true, false, false, false
		part.Shape, part.Size, part.Position = Enum.PartType.Ball, Vector3.one * 0.5, point.Position
		part.Color = if point.Action == Enum.PathWaypointAction.Jump
			then Color3.fromRGB(255, 130, 30)
			else Color3.fromRGB(0, 220, 255)
		part.Parent = folder
	end
	folder.Parent, self._debugFolder = Workspace, folder
end

function Navigation:ComputePathWithCost(goal)
	if not Math.IsFiniteVector3(goal) then
		return nil, nil, "noPath"
	end
	local token = self._token
	local function owns()
		return self:IsTokenActive(token)
	end
	if not owns() then
		return nil, nil, "cancelled"
	end
	local key = string.format("%.1f:%.1f:%.1f", goal.X, goal.Y, goal.Z)
	local cached = self._preview[key]
	if
		cached
		and os.clock() - cached.at < 1
		and (self._rootPart.Position - cached.origin).Magnitude < 2
	then
		local points = table.clone(cached.points)
		self._prepared[points] = cached.metadata
		return points, cached.cost, "arrived"
	end
	local plan, reason = self._planner:Compute(goal, nil, owns, { direct = true })
	if not owns() then
		self._planner:Release(plan)
		return nil, nil, "cancelled"
	end
	if not plan then
		return nil, nil, reason == "cancelled" and "cancelled" or "noPath"
	end
	self:Capture(plan)
	local points, cost = table.clone(plan.waypoints), plan.metrics.routeDistance
	local metadata = {
		origin = plan.origin,
		resolvedGoal = plan.resolvedGoal,
		isDirect = plan.isDirect,
		isVault = plan.isVault,
		isContinuation = plan.isContinuation,
		takeoffRadius = plan.takeoffRadius,
		takeoffHold = plan.takeoffHold,
		jumpScale = plan.jumpScale,
	}
	self._prepared[points] = metadata
	local count = 0
	for entryKey, entry in self._preview do
		if os.clock() - entry.at > 1 then
			self._preview[entryKey] = nil
		else
			count += 1
		end
	end
	if count >= 24 then
		table.clear(self._preview)
	end
	self._preview[key] =
		{ points = points, cost = cost, origin = plan.origin, at = os.clock(), metadata = metadata }
	self._planner:Release(plan)
	return points, cost, "arrived"
end

function Navigation:ComputePath(goal)
	local points = self:ComputePathWithCost(goal)
	return points
end

-- Keep a useful corridor until a different direction is necessary or consistently better.
function Navigation:ShouldReplaceRoute(route, candidate, entry, goal, now, choice, stalled, moving)
	local follower = self._follower
	local oldPoint = route and route.waypoints[follower.index]
	if not oldPoint or route.isContinuation then
		choice.changedAt, choice.pendingDirection = now, nil
		return true
	end
	local origin = self._rootPart.Position
	local oldDirection = Math.HorizontalUnit(oldPoint.Position - origin)
	local newDirection = Math.HorizontalUnit(candidate.waypoints[entry].Position - origin)
	local blocked = follower.blocked and follower.blocked <= follower.index + 1
	if stalled or blocked or not oldDirection or not newDirection then
		choice.changedAt, choice.pendingDirection = now, nil
		return true
	end
	if oldDirection:Dot(newDirection) >= 0.35 then
		choice.pendingDirection = nil
		return true
	end
	local remaining = self._planner:RemainingDistance(route, follower.index)
	if remaining <= 2 then
		choice.changedAt, choice.pendingDirection = now, nil
		return true
	end
	local oldCost = self._planner:RemainingDistance(route, follower.index, goal)
	local newCost = self._planner:RemainingDistance(candidate, entry, goal)
	local improved = oldCost - newCost >= math.max(6, oldCost * 0.2)
	if not choice.pendingDirection or choice.pendingDirection:Dot(newDirection) < 0.8 then
		choice.pendingDirection, choice.pendingSince = newDirection, now
	end
	local goalMoved = Math.HorizontalDistance(goal, route.resolvedGoal) >= 4
	-- A moving target that went another way is not corridor oscillation:
	-- holding the stale route makes the chaser overshoot, then turn back.
	if moving and (improved or (goalMoved and newCost <= oldCost + 2)) then
		choice.changedAt, choice.pendingDirection = now, nil
		return true
	end
	local stable = goalMoved
		and now - choice.pendingSince >= 0.6
		and newCost <= oldCost + math.max(4, oldCost * 0.1)
	local held = now - choice.changedAt >= 0.8
	if held and (improved or stable) then
		choice.changedAt, choice.pendingDirection = now, nil
		return true
	end
	return false
end

function Navigation:_run(getGoal, token, isActive, serverLagging, progress, options, prepared)
	options = options or {}
	local moving = options.moving == true
	local interval = Math.SafeNumber(options.replanInterval, 0.4, 0.25, 5)
	local drift = Math.SafeNumber(options.replanDistance, 4, 1, 40)
	local limit = Math.SafeNumber(options.maxFailures, moving and 6 or 4, 1, 20)
	local closed, pending, ready, route = false, false, nil, nil
	local nextRequest, failures, recoveries, attempts = 0, 0, 0, 0
	local lastMovement, anchor = os.clock(), self._rootPart.Position
	local lastRequestGoal, lastDirect, nextJump, nextState = nil, 0, 0, 0
	local waitingSince = os.clock()
	local recoveryAnchor = self._rootPart.Position
	local revision = 0
	local nextContinuation, nextEscape = 0, 0
	local previousMovement = self._humanoid.MoveDirection
	local choice = { changedAt = -math.huge, pendingSince = 0, pendingDirection = nil }
	local function owns()
		return not closed and self:IsTokenActive(token)
	end
	local function running()
		local allowed = owns() and check(isActive)
		return allowed and owns()
	end
	local function dropRoute(stop)
		if self._token == token then
			self._follower:Clear(stop)
		end
		self._planner:Release(route)
		route = nil
	end
	local function finish(success, result)
		closed = true
		if self._token == token then
			self._follower:Clear(true)
			self:State(result)
			self:ClearDebugPath()
		end
		self._planner:Release(route)
		self._planner:Release(ready)
		Diagnostics.Record("navigationResult", {
			success = success,
			result = result,
			attempts = attempts,
			failures = failures,
			recoveries = recoveries,
		})
		return success, result
	end
	local function request(goal)
		if pending or ready or not owns() or os.clock() < nextRequest then
			return
		end
		pending, nextRequest = true, os.clock() + interval
		attempts += 1
		lastRequestGoal = goal
		local alternate = position(options.getAlternatePosition)
		local recovery = recoveries > 0
		local requestRevision = revision
		task.spawn(function()
			local function validRequest()
				return owns() and revision == requestRevision
			end
			local ok, plan, reason =
				pcall(self._planner.Compute, self._planner, goal, alternate, validRequest, {
					direct = not recovery,
					recovery = recovery,
					adjustGoal = moving,
				})
			if not validRequest() then
				if ok then
					self._planner:Release(plan)
				end
				pending = false
				return
			end
			if ok and plan then
				ready = plan
			else
				if not route and reason ~= "busy" then
					failures += 1
				end
				nextRequest = os.clock() + math.min(0.15 * 2 ^ math.min(failures, 3), 1)
				self._rootPart:SetAttribute(
					"NavigationFailure",
					ok and tostring(reason) or tostring(plan)
				)
			end
			pending = false
		end)
	end
	-- Keep moving while a replacement computes: walk straight to the goal when
	-- the corridor is clear, otherwise continue the established heading.
	local function bridge(goal)
		if not owns() then
			return false
		end
		local planner = self._planner
		local plan
		if self:CanTraverseBetween(self._rootPart.Position, goal, true, true) then
			local ground = planner:Ground(goal) or goal
			plan = planner:MakePlan(
				nil,
				{ PathWaypoint.new(ground, Enum.PathWaypointAction.Walk) },
				self._rootPart.Position,
				goal,
				ground,
				true
			)
		else
			plan = planner:Continuation(goal, previousMovement)
		end
		if not plan then
			return false
		end
		route = plan
		self._follower:SetPlan(route, 1)
		self:Capture(route)
		return true
	end
	if prepared and #prepared > 0 then
		local goal = position(getGoal)
		if goal then
			local direct = #prepared == 1 and prepared[1].Action == Enum.PathWaypointAction.Walk
			local metadata = self._prepared[prepared]
			ready = self._planner:MakePlan(
				nil,
				table.clone(prepared),
				metadata and metadata.origin or self._rootPart.Position,
				goal,
				metadata and metadata.resolvedGoal or goal,
				metadata and metadata.isDirect or direct
			)
			if metadata then
				ready.isVault, ready.takeoffRadius = metadata.isVault, metadata.takeoffRadius
				ready.isContinuation = metadata.isContinuation
				ready.takeoffHold, ready.jumpScale = metadata.takeoffHold, metadata.jumpScale
			end
		end
	end
	local dt = 1 / 60
	while running() do
		local now = os.clock()
		local goal = position(getGoal)
		if not owns() then
			return finish(false, "cancelled")
		end
		if not goal then
			return finish(false, "cancelled")
		end
		local follower = self._follower
		local locked = follower:Locked()
		if Math.HorizontalDistance(self._rootPart.Position, anchor) > 0.5 then
			anchor, lastMovement = self._rootPart.Position, now
			waitingSince = now
		end
		local nextPoint = route and route.waypoints[follower.index]
		local approachingJump = nextPoint
			and (nextPoint.Action == Enum.PathWaypointAction.Jump or (route.isVault and follower.index <= 2))
			and now - lastMovement < 0.8
		if ready and not locked and not approachingJump then
			local candidate = ready
			ready = nil
			local entry = self._planner:Entry(candidate)
			if entry then
				local accept = self:ShouldReplaceRoute(
					route,
					candidate,
					entry,
					goal,
					now,
					choice,
					now - lastMovement >= 0.8,
					moving
				)
				if accept then
					local previous = route
					route = candidate
					route.entryIndex = entry
					follower:SetPlan(route, entry)
					self._planner:Release(previous)
					self:Capture(route)
					self._rootPart:SetAttribute("NavigationFailure", nil)
				else
					self._planner:Release(candidate)
				end
			else
				self._planner:Release(candidate)
				if not route then
					failures += 1
				end
				nextRequest = now + 0.1
			end
		end
		if not route and not locked then
			request(goal)
			if not ready and now >= nextContinuation then
				nextContinuation = now + 0.15
				local continuation = self._planner:Continuation(goal, previousMovement)
				if continuation then
					route = continuation
					follower:SetPlan(route, 1)
				end
			end
		end
		if not route then
			if failures >= limit or now - waitingSince > 12 then
				return finish(false, recoveries > 0 and "stuck" or "noPath")
			end
			self:State(locked and "waitingForGround" or "planning", goal)
		else
			if route.isDirect and now >= lastDirect and not locked then
				lastDirect = now + 0.12
				local destination = moving and goal or route.resolvedGoal
				if self:CanTraverseBetween(self._rootPart.Position, destination, true, true) then
					local ground = self._planner:Ground(destination) or destination
					route.resolvedGoal = ground
					route.waypoints[1] = PathWaypoint.new(ground, Enum.PathWaypointAction.Walk)
				else
					-- Continue toward the previous safe endpoint while a new route is built.
					-- If that segment is also obstructed, do not keep pushing into it.
					if
						not self:CanTraverseBetween(
							self._rootPart.Position,
							route.resolvedGoal,
							true,
							true
						)
					then
						dropRoute(false)
						nextRequest = now
						request(goal)
						if not bridge(goal) then
							self._follower:Clear(true)
						end
						dt = math.clamp(RunService.Heartbeat:Wait(), 1 / 240, 0.25)
						continue
					end
					request(goal)
				end
			end
			if follower.blocked and follower.blocked >= follower.index and not locked then
				request(goal)
			end
			local lagging = serverLagging and check(serverLagging) or false
			if not running() then
				return finish(false, "cancelled")
			end
			local status, direction = follower:Update(dt, lagging, progress, owns)
			if direction and direction.Magnitude > 0.1 then
				previousMovement = direction
			end
			if not owns() then
				return finish(false, "cancelled")
			end
			if status == "cancelled" then
				return finish(false, "cancelled")
			end
			if now >= nextState then
				self:State(locked and "jumping" or "following", goal, follower.index)
				nextState = now + 0.25
			end
			if status == "arrived" then
				local currentGoal = self._planner:Ground(goal) or goal
				local foot = self._rootPart.Position - Vector3.yAxis * self._planner.clearance
				local near = Math.HorizontalDistance(foot, currentGoal)
						<= (moving and 2 or Config.WaypointArrivalRadius)
					and math.abs(foot.Y - currentGoal.Y) <= 1.5
				if
					near and self:CanTraverseBetween(self._rootPart.Position, currentGoal, false)
				then
					return finish(true, "arrived")
				end
				local continuation = route.isContinuation or route.isEscape
				dropRoute(false)
				-- A moving target leaving the old endpoint is normal progress.
				-- Preserve both the completed replacement and an in-flight computation.
				if not moving and not continuation then
					failures += 1
					recoveries += 1
				end
				waitingSince = now
				recoveryAnchor = self._rootPart.Position
				nextRequest = now
				request(goal)
				if not bridge(goal) then
					self._follower:Clear(true)
				end
			elseif status == "recovered" then
				dropRoute(true)
				-- Entry validates the replacement against the landing position.
				nextRequest, failures = now, 0
				request(goal)
			elseif
				status == "stuck"
				or status == "blocked"
				or (not locked and now - lastMovement > 0.9 and not lagging)
			then
				local point = route.waypoints[follower.index]
				local jump = point
					and self._planner:JumpDirection(point.Position - self._rootPart.Position)
				local escape
				if now - lastMovement >= 0.8 and now >= nextEscape then
					nextEscape = now + 1.2
					escape = self._planner:ContactEscape(goal, true)
				end
				if escape then
					dropRoute(false)
					route = escape
					follower:SetPlan(route, 1)
					follower:Update(dt, lagging, progress, owns)
					lastMovement = now
					self._rootPart:SetAttribute("NavigationRecovery", "jumpFromContact")
				elseif jump and now >= nextJump and follower:Jump(jump, true) then
					nextJump, lastMovement = now + 1.2, now
				else
					dropRoute(true)
					-- Keep pending work; discarding it here prolonged every blocked route.
					recoveries += 1
					failures += 1
					recoveryAnchor = self._rootPart.Position
					nextRequest, lastMovement = now, now
					request(goal)
				end
			else
				if not locked and now >= nextJump and direction and route.isDirect then
					local jump = self._planner:JumpDirection(direction)
					if jump and follower:Jump(jump, true) then
						nextJump = now + 1.2
					end
				end
				if
					moving
					and not locked
					and lastRequestGoal
					and (
						Math.HorizontalDistance(goal, lastRequestGoal) >= drift
						or math.abs(goal.Y - lastRequestGoal.Y) >= 3
					)
				then
					request(goal)
				end
				if Math.HorizontalDistance(self._rootPart.Position, recoveryAnchor) > 6 then
					failures, recoveries = 0, 0
					recoveryAnchor = self._rootPart.Position
				end
			end
		end
		dt = math.clamp(RunService.Heartbeat:Wait(), 1 / 240, 0.25)
	end
	return finish(false, "cancelled")
end

function Navigation:FollowPath(goal, token, isActive, serverLagging, progress, prepared)
	return self:_run(function()
		return goal
	end, token, isActive, serverLagging, progress, {}, prepared)
end

function Navigation:FollowTarget(getGoal, token, isActive, serverLagging, options, progress)
	local settings = table.clone(options or {})
	settings.moving = true
	return self:_run(getGoal, token, isActive, serverLagging, progress, settings)
end

function Navigation:Destroy()
	if self._destroyed then
		return
	end
	self:Cancel()
	self._destroyed = true
	self._planner:Destroy()
	table.clear(self._preview)
	table.clear(self._prepared)
end

return Navigation

