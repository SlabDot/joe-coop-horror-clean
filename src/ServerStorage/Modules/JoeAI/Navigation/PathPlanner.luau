--!nonstrict
--!optimize 2

local PathfindingService = game:GetService("PathfindingService")
local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")
local Config = require(script.Parent.Parent.Config)
local Math = require(script.Parent.RouteMath)
local World = require(script.Parent.NavigationWorld)
local Detour = require(script.Parent.DetourPlanner)

local Planner = {}
Planner.__index = Planner

local function active(check)
	if not check then
		return true
	end
	local ok, value = pcall(check)
	return ok and value == true
end

function Planner.new(character, humanoid, root)
	local clearance = root.Size.Y / 2 + humanoid.HipHeight
	local leg = character:FindFirstChild("Left Leg")
	if humanoid.RigType == Enum.HumanoidRigType.R6 and leg then
		clearance += leg.Size.Y
	end
	local torso = character:FindFirstChild("Torso")
		or character:FindFirstChild("UpperTorso")
		or root
	local width = math.max(root.Size.X, root.Size.Z, torso.Size.X, torso.Size.Z) + 0.2
	clearance = math.max(clearance, 1)
	local height = Config.AgentParameters.AgentHeight
	local step = math.clamp(Config.PathStepHeight, 0.5, clearance)
	-- Walking probes span from the step-up height to head height: the humanoid
	-- climbs anything lower, so only geometry above it can block a walk.
	local probeHeight = math.max(1, height - step)
	return setmetatable({
		character = character,
		humanoid = humanoid,
		root = root,
		clearance = clearance,
		width = width,
		step = step,
		body = Vector3.new(
			width,
			math.max(1, math.min(height - 1, clearance * 2 - 0.5)),
			width
		),
		probe = Vector3.new(Config.PathProbeWidth, probeHeight, Config.PathProbeWidth),
		corridor = Vector3.new(Config.PathCorridorWidth, probeHeight, Config.PathCorridorWidth),
		probeLift = Vector3.yAxis * (step + probeHeight * 0.5 - clearance),
		world = World.CreateAgent(character, root.CollisionGroup),
		filtersAt = 0,
		busy = nil,
		destroyed = false,
	}, Planner)
end

function Planner:Filters()
	if not self.ray or os.clock() >= self.filtersAt then
		local excluded = { self.character }
		for _, player in Players:GetPlayers() do
			if player.Character then
				table.insert(excluded, player.Character)
			end
		end
		local ray = RaycastParams.new()
		ray.FilterType = Enum.RaycastFilterType.Exclude
		ray.FilterDescendantsInstances = excluded
		ray.RespectCanCollide = true
		ray.IgnoreWater = true
		ray.CollisionGroup = self.root.CollisionGroup
		local overlap = OverlapParams.new()
		overlap.FilterType = Enum.RaycastFilterType.Exclude
		overlap.FilterDescendantsInstances = excluded
		overlap.RespectCanCollide = true
		overlap.CollisionGroup = self.root.CollisionGroup
		self.ray, self.overlap, self.filtersAt = ray, overlap, os.clock() + 0.5
	end
	return self.ray, self.overlap
end

function Planner:Ground(position)
	if not Math.IsFiniteVector3(position) then
		return nil
	end
	local ray = self:Filters()
	local hit = Workspace:Raycast(position + Vector3.yAxis * 0.5, Vector3.yAxis * -65, ray)
	if not hit or hit.Normal.Y < 0.3 then
		return nil
	end
	return hit.Position
end

function Planner:Center(position)
	local ground = self:Ground(position)
	return ground and ground + Vector3.yAxis * self.clearance
end

function Planner:Forbidden(a, b)
	local params = self.world:GetContext().Forbidden
	if not params then
		return false
	end
	local delta = b - a
	local length = delta.Magnitude
	local frame = if length > 0.05 then CFrame.lookAlong((a + b) * 0.5, delta) else CFrame.new(a)
	local size =
		Vector3.new(self.width, Config.AgentParameters.AgentHeight, math.max(length, self.width))
	return #Workspace:GetPartBoundsInBox(frame, size, params) > 0
end

-- Broad-phase boxes include empty space above wedges and inside mesh bounds.
-- Confirm occupied space only when the cheap query reports a possible overlap.
function Planner:BodyOverlaps(center, box)
	box = box or self.body
	local _, overlap = self:Filters()
	local bounds = Workspace:GetPartBoundsInBox(CFrame.new(center), box, overlap)
	if #bounds == 0 then
		return bounds
	end
	local probe = self.overlapProbe
	if not probe then
		probe = Instance.new("Part")
		probe.Name = "JoeNavigationVolumeProbe"
		probe.Anchored = true
		probe.CanCollide, probe.CanTouch, probe.CanQuery = false, false, false
		probe.Transparency = 1
		probe.Archivable = false
		probe.Parent = Workspace.Terrain
		self.overlapProbe = probe
	end
	if probe.Size ~= box then
		probe.Size = box
	end
	probe.CFrame = CFrame.new(center)
	return Workspace:GetPartsInPart(probe, overlap)
end

function Planner:Stand(position)
	local center = self:Center(position)
	if not center or self:Forbidden(center, center) then
		return false
	end
	return #self:BodyOverlaps(center + self.probeLift, self.probe) == 0
end

-- `wide` validates a shortcut that bypasses the navmesh with the corridor probe;
-- otherwise the narrow probe checks a navmesh segment for geometry it missed.
function Planner:WalkBetween(from, destination, clearEnd, wide)
	local a, b = self:Center(from), self:Center(destination)
	if not a or not b or self:Forbidden(a, b) then
		return false
	end
	local delta = b - a
	-- A nearby point on another level still needs stairs or a jump route.
	if math.abs(delta.Y) > self.step + Math.HorizontalDistance(a, b) * Config.PathMaximumWalkGrade then
		return false
	end
	if delta.Magnitude < 0.05 then
		return not clearEnd or self:Stand(destination)
	end
	if delta.Magnitude > 64 then
		return false
	end
	local ray = self:Filters()
	if clearEnd and not self:Stand(destination) then
		return false
	end
	local box = if wide then self.corridor else self.probe
	local start = a + self.probeLift
	local direction = Math.HorizontalUnit(delta)
	if direction then
		for _, part in self:BodyOverlaps(start, box) do
			local p = part.CFrame:PointToObjectSpace(start)
			local half = part.Size / 2
			local closest = part.CFrame:PointToWorldSpace(
				Vector3.new(
					math.clamp(p.X, -half.X, half.X),
					math.clamp(p.Y, -half.Y, half.Y),
					math.clamp(p.Z, -half.Z, half.Z)
				)
			)
			local away = Math.HorizontalUnit(start - closest)
			if not away or direction:Dot(away) < -0.05 then
				return false
			end
		end
	end
	if Workspace:Blockcast(CFrame.new(start), box, delta, ray) then
		return false
	end
	local samples = math.max(1, math.ceil(Math.HorizontalDistance(a, b) / 2))
	for i = 0, samples do
		local point = a:Lerp(b, i / samples)
		local floor =
			Workspace:Raycast(point + Vector3.yAxis, Vector3.yAxis * -(self.clearance + 3), ray)
		if
			not floor
			or floor.Normal.Y < 0.3
			or math.abs(floor.Position.Y - (point.Y - self.clearance)) > self.step
		then
			return false
		end
	end
	return true
end

function Planner:JumpDirection(wanted)
	local h, root = self.humanoid, self.root
	if
		not Config.AgentParameters.AgentCanJump
		or not h:GetStateEnabled(Enum.HumanoidStateType.Jumping)
	then
		return nil
	end
	local direction = Math.HorizontalUnit(wanted)
	if not direction then
		return nil
	end
	local ray = self:Filters()
	local speed = h.WalkSpeed
	local gravity = math.max(Workspace.Gravity, 1)
	local height = if h.UseJumpPower then h.JumpPower ^ 2 / (2 * gravity) else h.JumpHeight
	if speed < 1 or height < 1 then
		return nil
	end
	local duration = 2 * math.sqrt(2 * height / gravity)
	local range = math.min(speed * duration, Config.PathMaximumJumpDistance)
	local hit = Workspace:Blockcast(
		CFrame.new(root.Position),
		self.body,
		direction * math.min(range * 0.5, 5),
		ray
	)
	if not hit or hit.Normal.Y > 0.6 then
		return nil
	end
	local candidates = { direction }
	local normal = Math.HorizontalUnit(hit.Normal)
	if normal and (-normal):Dot(direction) > 0.15 then
		table.insert(candidates, -normal)
	end
	for _, heading in candidates do
		local landing = self:Center(root.Position + heading * range)
		if
			not landing
			or math.abs(landing.Y - root.Position.Y) > 1
			or not self:Stand(landing - Vector3.yAxis * self.clearance)
			or self:Forbidden(root.Position, landing)
		then
			continue
		end
		local clear, previous = true, root.Position
		for i = 1, 10 do
			local t = i / 10
			local point = root.Position:Lerp(landing, t)
				+ Vector3.yAxis * (4 * height * t * (1 - t))
			if Workspace:Blockcast(CFrame.new(previous), self.body, point - previous, ray) then
				clear = false
				break
			end
			previous = point
		end
		if clear then
			return heading
		end
	end
	return nil
end

function Planner:VaultPlan(origin, requested, goal)
	local a, b = self:Center(origin), self:Center(goal)
	if not a or not b or not self:Stand(goal) then
		return nil
	end
	local direction, distance = Math.HorizontalUnit(b - a)
	if not direction or distance > 128 then
		return nil
	end
	local h = self.humanoid
	if not Config.AgentParameters.AgentCanJump or not h:GetStateEnabled(Enum.HumanoidStateType.Jumping) then
		return nil
	end
	local gravity = math.max(Workspace.Gravity, 1)
	local height = if h.UseJumpPower then h.JumpPower ^ 2 / (2 * gravity) else h.JumpHeight
	if height < 1 or h.WalkSpeed < 1 then
		return nil
	end
	local range = math.min(h.WalkSpeed * 2 * math.sqrt(2 * height / gravity) * 0.92, Config.PathMaximumJumpDistance)
	local shortJump = range < 7
	local launchFraction = shortJump and 0.48 or 0.52
	local margin = 0.35
	local ray, overlap = self:Filters()
	local sweep = a
	if #self:BodyOverlaps(a) > 0 then
		local retreat = self:Center(a - direction * math.max(self.width * 2, 3))
		if not retreat or not self:WalkBetween(a, retreat, true) then
			return nil
		end
		sweep = retreat
	end
	-- Scan at takeoff height; a downward sweep would hit the floor before the fence.
	local hit = Workspace:Blockcast(CFrame.new(sweep), self.body, Math.Horizontal(b - sweep), ray)
	if not hit or math.abs(hit.Normal.Y) > 0.5 then
		return nil
	end
	local normal = Math.HorizontalUnit(-hit.Normal)
	local headings = { direction }
	if normal and normal:Dot(direction) > 0.1 then
		table.insert(headings, 1, normal)
	end
	for _, heading in headings do
		-- Try nearby takeoff positions so the apex clears the full obstacle,
		-- including collision backing behind a decorative fence.
		for _, launchOffset in { 0, -1, 1 } do
			local crossing = Vector3.new(hit.Position.X, a.Y, hit.Position.Z)
			local launch = self:Center(crossing - heading * (range * launchFraction + launchOffset))
			local landing = self:Center(crossing + heading * range * (1 - launchFraction))
			-- A lower floor gives more airtime. Extend the landing instead of slowing
			-- down over the obstacle and descending onto its far edge.
			if launch and landing and landing.Y < launch.Y - 1 then
				local speedY = math.sqrt(2 * gravity * height)
				for _ = 1, 2 do
					local flight = (speedY + math.sqrt(speedY ^ 2 + 2 * gravity * (launch.Y - landing.Y))) / gravity
					local reach = math.min(h.WalkSpeed * 0.92 * flight, Config.PathMaximumJumpDistance)
					local extended = self:Center(launch + heading * reach)
					if not extended or extended.Y >= launch.Y - 1 then
						break
					end
					landing = extended
				end
			end
			if
				not launch
				or not landing
				or landing.Y - launch.Y > height - 0.25
				or launch.Y - landing.Y > Config.PathMaximumDropHeight
				or not self:WalkBetween(a, launch, true)
				or not self:WalkCorridor(landing, b)
				or not self:Stand(landing)
				or self:Forbidden(launch, landing)
			then
				continue
			end
			local runup
			local approach = Math.HorizontalUnit(launch - a)
			if approach and approach:Dot(heading) < 0.5 then
				runup = self:Center(launch - heading * math.max(3, h.WalkSpeed * 0.18))
				if not runup or not self:WalkBetween(a, runup, true) or not self:WalkBetween(runup, launch, true) then
					continue
				end
			end
			local launchSpeed = math.sqrt(2 * gravity * height)
			local discriminant = launchSpeed * launchSpeed - 2 * gravity * (landing.Y - launch.Y)
			if discriminant <= 0 then
				continue
			end
			local flight = (launchSpeed + math.sqrt(discriminant)) / gravity
			local horizontalDelta = Math.Horizontal(landing - launch)
			local jumpScale = horizontalDelta.Magnitude / (flight * h.WalkSpeed)
			if jumpScale > 1 then
				continue
			end
			local clear = true
			for _, offset in { -margin, margin } do
				local previous = launch + heading * offset
				for i = 1, 12 do
					local t = flight * i / 12
					local point = launch
						+ horizontalDelta * (t / flight)
						+ heading * offset
						+ Vector3.yAxis * (launchSpeed * t - 0.5 * gravity * t * t)
					if Workspace:Blockcast(CFrame.new(previous), self.body, point - previous, ray) then
						clear = false
						break
					end
					previous = point
				end
				if not clear then
					break
				end
			end
			if clear then
				local points = {}
				if runup then
					table.insert(
						points,
						PathWaypoint.new(runup - Vector3.yAxis * self.clearance, Enum.PathWaypointAction.Walk)
					)
				end
				table.insert(
					points,
					PathWaypoint.new(launch - Vector3.yAxis * self.clearance, Enum.PathWaypointAction.Walk)
				)
				table.insert(
					points,
					PathWaypoint.new(landing - Vector3.yAxis * self.clearance, Enum.PathWaypointAction.Jump)
				)
				table.insert(points, PathWaypoint.new(b - Vector3.yAxis * self.clearance, Enum.PathWaypointAction.Walk))
				local plan = self:MakePlan(nil, points, origin, requested, goal, false)
				plan.isVault = true
				plan.takeoffRadius = 0.2
				plan.jumpScale = jumpScale
				return plan
			end
		end
	end
	return nil
end

function Planner:WalkCorridor(from, destination)
	local segments = math.max(1, math.ceil(Math.HorizontalDistance(from, destination) / 32))
	local previous = from
	for i = 1, segments do
		local point = from:Lerp(destination, i / segments)
		if not self:WalkBetween(previous, point, true) then
			return false
		end
		previous = point
	end
	return true
end

-- Thin geometry the voxel map missed (a pillar, a cabinet side) usually sits
-- beside the corridor. Shift the waypoint sideways instead of rejecting the
-- whole route; genuine barriers such as fences leave no clear alternative.
function Planner:Sidestep(previous, point, following)
	local heading = Math.HorizontalUnit(point - previous)
	if not heading then
		return nil
	end
	local side = Vector3.new(-heading.Z, 0, heading.X)
	for _, offset in { 1.5, -1.5, 3, -3 } do
		local alternative = self:Ground(point + side * offset)
		if
			alternative
			and math.abs(alternative.Y - point.Y) <= self.step
			and self:WalkBetween(previous, alternative, false)
			and (not following or self:WalkBetween(alternative, following, false))
		then
			return alternative
		end
	end
	return nil
end

function Planner:MakePlan(path, points, origin, requested, goal, direct)
	return {
		path = path,
		waypoints = points,
		origin = origin,
		requestedGoal = requested,
		resolvedGoal = goal,
		isDirect = direct == true,
		isFallback = Math.HorizontalDistance(goal, requested) > 0.5,
		isPartial = false,
		entryIndex = 1,
		metrics = Math.Measure(points, origin, requested, goal),
	}
end

function Planner:Native(origin, goal, check, wide)
	local waitUntil = os.clock() + 3
	while self.busy do
		if self.destroyed or not active(check) then
			return nil, "cancelled"
		end
		if os.clock() > waitUntil then
			return nil, "busy"
		end
		task.wait(0.03)
	end
	if self.destroyed or not active(check) then
		return nil, "cancelled"
	end
	local params = table.clone(Config.AgentParameters)
	params.Costs = table.clone(Config.AgentParameters.Costs)
	params.AgentRadius = math.max(params.AgentRadius, self.width * 0.5) + (wide and 0.25 or 0)
	params.AgentHeight = math.ceil(params.AgentHeight)
	params.WaypointSpacing = 3
	local created, path = pcall(PathfindingService.CreatePath, PathfindingService, params)
	if not created then
		return nil, "error"
	end
	local job = { done = false, abandoned = false, path = path }
	self.busy = job
	task.spawn(function()
		job.ok = pcall(path.ComputeAsync, path, origin, goal)
		job.done = true
		if self.busy == job then
			self.busy = nil
		end
		if job.abandoned then
			path:Destroy()
		end
	end)
	local deadline = os.clock() + 3
	while not job.done do
		if self.destroyed or not active(check) or os.clock() >= deadline then
			if job.done then
				path:Destroy()
			else
				job.abandoned = true
			end
			return nil, if self.destroyed or not active(check) then "cancelled" else "busy"
		end
		task.wait(0.03)
	end
	if self.destroyed or not active(check) then
		path:Destroy()
		return nil, "cancelled"
	end
	if not job.ok or path.Status ~= Enum.PathStatus.Success then
		path:Destroy()
		return nil, "noPath"
	end
	local ok, points = pcall(path.GetWaypoints, path)
	if not ok or #points < 1 then
		path:Destroy()
		return nil, "noPath"
	end
	-- Voxel navmesh heights can lie inside sloped collision geometry.
	-- Project each point onto nearby physical support while preserving indexes/actions.
	local ray = self:Filters()
	for index, point in points do
		local hit = Workspace:Raycast(point.Position + Vector3.yAxis * 4.5, -Vector3.yAxis * 9, ray)
		if hit and hit.Normal.Y >= 0.3 and math.abs(hit.Position.Y - point.Position.Y) <= 4 then
			points[index] = PathWaypoint.new(hit.Position, point.Action, point.Label)
		end
	end
	-- Validate walking segments before moving. Thin fences can be absent from
	-- the voxel map; discovering them only at contact causes stops and U-turns.
	local previous = origin
	for index, point in points do
		if not active(check) then
			path:Destroy()
			return nil, "cancelled"
		end
		if point.Action == Enum.PathWaypointAction.Walk and not self:WalkBetween(previous, point.Position, false) then
			local following = points[index + 1]
			local sidestep = self:Sidestep(
				previous,
				point.Position,
				following and following.Action == Enum.PathWaypointAction.Walk and following.Position or nil
			)
			if not sidestep then
				path:Destroy()
				return nil, "noPath"
			end
			points[index] = PathWaypoint.new(sidestep, point.Action, point.Label)
		end
		previous = points[index].Position
		if index % 16 == 0 then
			task.wait()
		end
	end
	return { path = path, points = points }, "success"
end

-- Search physical corridors when the voxel route crosses blocking geometry.
function Planner:WalkingDetour(requested, goal, check)
	local origin = self.root.Position
	local start, finish = self:Center(origin), self:Center(goal)
	if not start or not finish then
		return nil
	end
	local ray = self:Filters()
	local points, result = Detour.Compute({
		origin = start,
		goal = finish,
		probe = { Clearance = self.clearance, Context = { Raycast = ray } },
		shouldContinue = check,
		canWalk = function(from, target)
			return self:WalkBetween(from, target, true)
		end,
		canJump = function()
			return false
		end,
	})
	if not points or #points == 0 or not active(check) then
		return nil
	end
	local resolved = points[#points].Position
	local plan = self:MakePlan(nil, points, origin, requested, resolved, false)
	plan.isContinuation = result == "partial"
	return plan
end

function Planner:Compute(goal, alternate, check, options)
	options = options or {}
	if self.destroyed or not active(check) then
		return nil, "cancelled"
	end
	if not Math.IsFiniteVector3(goal) then
		return nil, "noPath"
	end
	local origin = self.root.Position
	local requested = self:Ground(goal) or goal
	local goals = { requested }
	if Math.IsFiniteVector3(alternate) then
		local ground = self:Ground(alternate)
		if ground and (ground - requested).Magnitude > 0.5 then
			table.insert(goals, ground)
		end
	end
	local reason = "noPath"
	for _, target in goals do
		if options.direct and not options.recovery and self:WalkBetween(origin, target, true, true) then
			return self:MakePlan(
				nil,
				{ PathWaypoint.new(target, Enum.PathWaypointAction.Walk) },
				origin,
				requested,
				target,
				true
			),
				"success"
		end
		-- A physical rejection must not select the same navmesh corridor again.
		-- Thin obstacles can be absent from the voxel map despite blocking the body.
		if options.recovery then
			local vault = self:VaultPlan(origin, requested, target)
			if vault then
				return vault, "success"
			end
			local detour = self:WalkingDetour(requested, target, check)
			if detour then
				return detour, "success"
			end
			if not active(check) then
				return nil, "cancelled"
			end
		end
		local native
		native, reason = self:Native(origin, target + Vector3.yAxis * self.clearance, check, options.recovery)
		if native then
			return self:MakePlan(native.path, native.points, origin, requested, target, false), "success"
		end
		if reason ~= "noPath" then
			return nil, reason
		end
		-- Prefer the navmesh route (including stairs) before a custom vault.
		local vault = self:VaultPlan(origin, requested, target)
		if vault then
			return vault, "success"
		end
		local detour = self:WalkingDetour(requested, target, check)
		if detour then
			return detour, "success"
		end
	end
	if options.recovery then
		local native
		native, reason = self:Native(origin, requested + Vector3.yAxis * self.clearance, check, false)
		if native then
			return self:MakePlan(native.path, native.points, origin, requested, requested, false), "success"
		end
		if reason ~= "noPath" then
			return nil, reason
		end
	end
	if options.adjustGoal then
		local candidates = {}
		for i = 0, 7 do
			local angle = i * math.pi / 4
			local target = self:Ground(requested + Vector3.new(math.cos(angle), 0, math.sin(angle)) * 3)
			if target and math.abs(target.Y - requested.Y) < 2 and self:WalkBetween(requested, target, true) then
				table.insert(candidates, target)
			end
		end
		table.sort(candidates, function(a, b)
			return (a - origin).Magnitude < (b - origin).Magnitude
		end)
		for i = 1, math.min(3, #candidates) do
			local target = candidates[i]
			local native
			native, reason = self:Native(origin, target + Vector3.yAxis * self.clearance, check, false)
			if native then
				return self:MakePlan(native.path, native.points, origin, requested, target, false), "success"
			end
			if reason ~= "noPath" then
				return nil, reason
			end
		end
	end
	return nil, reason
end

function Planner:Entry(plan)
	local points, origin = plan.waypoints, self.root.Position
	if #points == 0 then
		return nil
	end
	if plan.isDirect then
		return self:WalkBetween(origin, plan.resolvedGoal, true, true) and 1 or nil
	end
	if plan.isVault and (origin - plan.origin).Magnitude <= 2 then
		if
			#points > 1
			and points[1].Action == Enum.PathWaypointAction.Walk
			and Math.HorizontalDistance(origin, points[1].Position)
				< (plan.isVault and 0.2 or 1.5)
		then
			return 2
		end
		return 1
	end
	-- Join the segment ahead of the current position; never skip a required jump.
	local limit = #points
	for i, point in points do
		if point.Action == Enum.PathWaypointAction.Jump then
			limit = i - 1
			break
		end
	end
	if limit == 0 then
		-- Some native paths begin with a jump at the start position.
		return (origin - plan.origin).Magnitude <= 2 and 1 or nil
	end
	local nearest, distance = nil, math.huge
	for i = 1, limit do
		local point = points[i]
		local d = Math.HorizontalDistance(origin, point.Position)
		if
			d < distance
			and math.abs(origin.Y - self.clearance - point.Position.Y) <= 2
			and self:WalkBetween(origin, point.Position, false)
		then
			nearest, distance = i, d
		end
	end
	if not nearest then
		return nil
	end
	local entry = nearest
	for i = nearest + 1, math.min(limit, nearest + 3) do
		local previous, point = points[i - 1].Position, points[i].Position
		local segment = Math.HorizontalUnit(point - previous)
		if not segment or Math.Horizontal(origin - previous):Dot(segment) < -0.25 then
			break
		end
		if
			Math.HorizontalDistance(origin, point) > 12
			or not self:WalkBetween(origin, point, false, true)
		then
			break
		end
		entry = i
	end
	return entry
end

-- Short validated steps keep movement alive while the full path is computing.
-- Contact with a thin obstacle can leave no valid walking entry on either side.
-- Validate a vertical takeoff followed by forward motion instead of cancelling forever.
function Planner:ContactEscape(goal, fromStall)
	local h, root = self.humanoid, self.root
	if
		not Config.AgentParameters.AgentCanJump
		or not h:GetStateEnabled(Enum.HumanoidStateType.Jumping)
		or h.WalkSpeed < 1
	then
		return nil
	end
	local origin = root.Position
	local ray, overlap = self:Filters()
	if
		not fromStall
		and #self:BodyOverlaps(origin) == 0
	then
		return nil
	end
	local gravity = math.max(Workspace.Gravity, 1)
	local height = if h.UseJumpPower then h.JumpPower ^ 2 / (2 * gravity) else h.JumpHeight
	if height < 1 then
		return nil
	end
	local launchSpeed = math.sqrt(2 * gravity * height)
	local duration = 2 * launchSpeed / gravity
	local hold = math.min(0.14, duration * 0.3)
	local range = math.min(h.WalkSpeed * (duration - hold) * 0.9, Config.PathMaximumJumpDistance)
	local toward = Math.HorizontalUnit(goal - origin) or Vector3.xAxis
	for _, angle in
		{
			0,
			math.pi / 4,
			-math.pi / 4,
			math.pi / 2,
			-math.pi / 2,
			math.pi * 0.75,
			-math.pi * 0.75,
			math.pi,
		}
	do
		local c, s = math.cos(angle), math.sin(angle)
		local direction = Vector3.new(toward.X * c - toward.Z * s, 0, toward.X * s + toward.Z * c)
		local landing = self:Center(origin + direction * range)
		if not landing or not self:Stand(landing) or self:Forbidden(origin, landing) then
			continue
		end
		local discriminant = launchSpeed ^ 2 - 2 * gravity * (landing.Y - origin.Y)
		if discriminant <= 0 then
			continue
		end
		local flight = (launchSpeed + math.sqrt(discriminant)) / gravity
		local speed = Math.HorizontalDistance(origin, landing) / math.max(flight - hold, 0.01)
		if speed > h.WalkSpeed or flight < hold + 0.1 then
			continue
		end
		local previous, clear = origin, true
		for i = 1, 18 do
			local t = flight * i / 18
			local point = origin
				+ direction * (speed * math.max(0, t - hold))
				+ Vector3.yAxis * (launchSpeed * t - 0.5 * gravity * t * t)
			if Workspace:Blockcast(CFrame.new(previous), self.body, point - previous, ray) then
				clear = false
				break
			end
			previous = point
		end
		if clear then
			local floor = landing - Vector3.yAxis * self.clearance
			local plan = self:MakePlan(
				nil,
				{ PathWaypoint.new(floor, Enum.PathWaypointAction.Jump) },
				origin,
				goal,
				floor,
				false
			)
			plan.isVault, plan.isEscape = true, true
			plan.takeoffHold, plan.jumpScale = hold, speed / h.WalkSpeed
			return plan
		end
	end
	return nil
end

function Planner:Continuation(goal, preferred)
	local origin = self.root.Position
	local heading, distance = Math.HorizontalUnit(goal - origin)
	if not heading or distance < 1.5 then
		return nil
	end
	local step = math.min(distance, math.clamp(self.humanoid.WalkSpeed * 0.3, 2, 5))
	-- While planning, only continue an established heading on the same level.
	-- Guessing a new direction toward an elevated/occluded goal caused detours
	-- followed by a U-turn as soon as the real route arrived.
	local ground = self:Ground(goal)
	if not ground or math.abs(ground.Y - (origin.Y - self.clearance)) > 1.5 then
		return nil
	end
	local previous = preferred and Math.HorizontalUnit(preferred)
	if not previous or previous:Dot(heading) <= 0.2 then
		return nil
	end
	local directions = { previous }
	for _, direction in directions do
		local destination = self:Ground(origin + direction * step)
		if destination and self:WalkBetween(origin, destination, true, true) then
			local plan = self:MakePlan(
				nil,
				{ PathWaypoint.new(destination, Enum.PathWaypointAction.Walk) },
				origin,
				goal,
				destination,
				false
			)
			plan.isContinuation = true
			return plan
		end
	end
	return nil
end

function Planner:RemainingDistance(plan, index, destination)
	local previous = self.root.Position
	local distance = 0
	for i = index, #plan.waypoints do
		local point = plan.waypoints[i].Position
		distance += Math.HorizontalDistance(previous, point)
		previous = point
	end
	if destination then
		distance += Math.HorizontalDistance(previous, destination)
	end
	return distance
end

function Planner:Release(plan)
	if plan and plan.path then
		plan.path:Destroy()
		plan.path = nil
	end
end

function Planner:Destroy()
	self.destroyed = true
	if self.overlapProbe then
		self.overlapProbe:Destroy()
		self.overlapProbe = nil
	end
	self.world:Destroy()
end

return Planner

