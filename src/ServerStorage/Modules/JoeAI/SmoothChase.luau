--!optimize 2

-- <- Roblox Services -> --

local PathfindingService = game:GetService("PathfindingService")

-- <- Main -> --

local SmoothChase = {}

-- <- Local Methods -> --
	
local function reached(rootPart, position, radius)
	local offset = rootPart.Position - position
	local horizontal = Vector3.new(offset.X, 0, offset.Z).Magnitude

	return horizontal <= radius and math.abs(offset.Y) <= 6
end

local function follow(entity, serial, target, generation)
	local humanoid = entity.Humanoid
	local rootPart = entity.RootPart

	if entity.MaxDistance < math.huge
		and (target - rootPart.Position).Magnitude > entity.MaxDistance
	then
		entity.Info = "Stopped"
		return
	end

	local path = PathfindingService:CreatePath({
		AgentRadius = entity.AgentRadius,
		AgentHeight = 5,
		AgentCanJump = entity.AgentCanJump,
		AgentCanClimb = false,
		WaypointSpacing = 4,
		Costs = entity.Costs,
	})

	local succeeded = pcall(function()
		path:ComputeAsync(rootPart.Position, target)
	end)

	if entity.Serial ~= serial
		or entity.Generation ~= generation
		or entity.Target ~= target
		or entity.Destroyed
	then
		path:Destroy()
		return
	end

	if not succeeded or path.Status ~= Enum.PathStatus.Success then
		path:Destroy()
		entity.Info = "Stopped"
		return
	end

	local waypoints = path:GetWaypoints()
	path:Destroy()

	if #waypoints == 0 then
		entity.Info = "Stopped"
		return
	end

	entity.Info = "Moving"

	for _, waypoint in waypoints do
		if entity.Serial ~= serial
			or entity.Generation ~= generation
			or entity.Target ~= target
			or entity.Destroyed
		then
			return
		end

		if reached(rootPart, waypoint.Position, entity.AgentRadius) then
			continue
		end

		if waypoint.Action == Enum.PathWaypointAction.Jump then
			humanoid.Jump = true
			humanoid:ChangeState(Enum.HumanoidStateType.Jumping)
		end

		humanoid:MoveTo(waypoint.Position)

		local distance = (waypoint.Position - rootPart.Position).Magnitude
		local deadline = os.clock()
			+ math.max(1.5, distance / math.max(humanoid.WalkSpeed, 1) * 2 + 1)

		local arrived = false

		while os.clock() < deadline do
			if entity.Serial ~= serial
				or entity.Generation ~= generation
				or entity.Target ~= target
				or entity.Destroyed
			then
				return
			end

			if reached(rootPart, waypoint.Position, entity.AgentRadius) then
				arrived = true
				break
			end

			task.wait(0.05)
		end

		if not arrived then
			entity.Info = "Stopped"
			return
		end
	end

	if entity.Serial == serial
		and entity.Generation == generation
		and entity.Target == target
		and not entity.Destroyed
	then
		entity.Info = "Arrived"
	end
end

-- <- Public Methods -> --

function SmoothChase.CreateChase(
	character,
	agentRadius,
	agentCanJump,
	maxDistance,
	costs
)
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	local rootPart = character:FindFirstChild("HumanoidRootPart")

	assert(humanoid, "SmoothChase requires a Humanoid")
	assert(rootPart and rootPart:IsA("BasePart"), "SmoothChase requires a HumanoidRootPart")

	local entity = {
		Humanoid = humanoid,
		RootPart = rootPart,

		AgentRadius = agentRadius or 2,
		AgentCanJump = agentCanJump ~= false,
		MaxDistance = maxDistance or math.huge,
		Costs = costs or {},

		Target = nil,
		Generation = 0,
		Info = "Stopped",

		Serial = 0,
		Destroyed = false,
	}

	task.spawn(function()
		local lastTarget = nil
		local lastGeneration = entity.Generation

		while not entity.Destroyed do
			local target = entity.Target
			local generation = entity.Generation

			if not target then
				if lastTarget ~= nil then
					entity.Serial += 1
					entity.Info = "Stopped"

					if rootPart.Parent then
						humanoid:MoveTo(rootPart.Position)
					end
				end

				lastTarget = nil
				lastGeneration = generation
			elseif target ~= lastTarget or generation ~= lastGeneration then
				lastTarget = target
				lastGeneration = generation

				entity.Serial += 1
				local serial = entity.Serial

				task.spawn(follow, entity, serial, target, generation)
			end

			task.wait(0.05)
		end
	end)

	return entity
end

function SmoothChase.Destroy(entity)
	if not entity or entity.Destroyed then
		return
	end

	entity.Destroyed = true
	entity.Serial += 1
	entity.Target = nil
	entity.Info = "Stopped"

	if entity.RootPart and entity.RootPart.Parent then
		entity.Humanoid:MoveTo(entity.RootPart.Position)
	end
end

return SmoothChase