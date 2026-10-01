--!strict
local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
local Janitor = require(ReplicatedStorage.Packages.Janitor)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local JoeConfig = require(ReplicatedStorage.Shared.Config.JoeConfig)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local PropsConfig = require(ReplicatedStorage.Shared.Config.PropsConfig)

local DOOR_TAG = "JoeDoor"
local MODIFIER_NAME = "PushableModifier"
local FORBIDDEN_TAGS = {
	"JoeObjective",
	"JoeHidingSpot",
	"JoeDoor",
	"JoeCarryable",
	"JoeLadderProp",
	"JoeItemSpawn",
	"JoeSecretProp",
	"JoeBoards",
	"JoeSabotage",
	"JoeSlideDoor",
}
local SAME_FLOOR_HEIGHT = 5

type SavedPart = {
	cframe: CFrame,
	anchored: boolean,
	collisionGroup: string,
	physical: PhysicalProperties?,
}

type Prop = {
	instance: Instance,
	root: BasePart,
	parts: { BasePart },
	saved: { [BasePart]: SavedPart },
	radius: number,
	homeY: number,
	janitor: any,
	live: boolean,
	lastNoise: number,
	lastToucher: Player?,
	touchedAt: number,
	lastSpeed: number,
	lastJoePush: number,
	blockedSince: number?,
	nudged: boolean,
}

type DoorGap = { cframe: CFrame, halfWidth: number, halfHeight: number, halfDepth: number, depthAxis: Vector3 }

local PropPhysicsService = {}

local log = Log.new("PropPhysicsService")
local props: { [Instance]: Prop } = {}
local doorGaps: { DoorGap } = {}
local roundLive = false
local scanClock = 0

local function partsOf(instance: Instance): { BasePart }
	local parts: { BasePart } = {}
	if instance:IsA("BasePart") then
		table.insert(parts, instance)
	end
	for _, descendant in instance:GetDescendants() do
		if descendant:IsA("BasePart") then
			table.insert(parts, descendant)
		end
	end
	return parts
end

local function hasForbiddenTag(instance: Instance): boolean
	for _, tag in FORBIDDEN_TAGS do
		if CollectionService:HasTag(instance, tag) then
			return true
		end
	end
	return false
end

local function forbiddenReason(instance: Instance): string?
	local ancestor: Instance? = instance
	while ancestor and ancestor ~= Workspace do
		if hasForbiddenTag(ancestor) then
			return `tagged {ancestor:GetFullName()}`
		end
		ancestor = ancestor.Parent
	end
	for _, descendant in instance:GetDescendants() do
		if hasForbiddenTag(descendant) or descendant:IsA("ProximityPrompt") then
			return `interactive child {descendant.Name}`
		end
	end
	return nil
end

local function biggestPart(parts: { BasePart }): BasePart
	local best = parts[1]
	for _, part in parts do
		if part.Size.Magnitude > best.Size.Magnitude then
			best = part
		end
	end
	return best
end

local function flat(v: Vector3): Vector3
	return Vector3.new(v.X, 0, v.Z)
end

local function emitNoise(prop: Prop, player: Player)
	local now = os.clock()
	if now - prop.lastNoise < PropsConfig.NoiseCooldown then
		return
	end
	prop.lastNoise = now
	local profile = JoeConfig.Hearing[PropsConfig.NoiseKind]
	GameEvents.NoiseEmitted:Fire(
		player,
		PropsConfig.NoiseKind :: any,
		prop.root.Position,
		if profile then profile.loudness else 0.2
	)
end

local function onTouched(prop: Prop, hit: BasePart)
	local character = hit:FindFirstAncestorOfClass("Model")
	local player = character and Players:GetPlayerFromCharacter(character)
	if not character or not player then
		return
	end
	prop.lastToucher = player
	prop.touchedAt = os.clock()
	-- Swinging limbs outpace the body, so a plain walk would read as a bump.
	local hrp = character:FindFirstChild("HumanoidRootPart")
	local mover = if hrp and hrp:IsA("BasePart") then hrp else hit
	local relative = (prop.root.AssemblyLinearVelocity - mover.AssemblyLinearVelocity).Magnitude
	if relative >= PropsConfig.BumpNoiseSpeed then
		emitNoise(prop, player)
	end
end

local function setNetworkOwner(prop: Prop)
	local ok, err = pcall(function()
		prop.root:SetNetworkOwner(nil)
	end)
	if not ok then
		log:Warn("network owner for %s: %s", prop.instance:GetFullName(), tostring(err))
	end
end

local function physicalWithDensity(density: number): PhysicalProperties
	return PhysicalProperties.new(density, PropsConfig.Friction, PropsConfig.Elasticity)
end

local function activate(prop: Prop)
	if prop.live then
		return
	end
	for _, part in prop.parts do
		prop.saved[part] = {
			cframe = part.CFrame,
			anchored = part.Anchored,
			collisionGroup = part.CollisionGroup,
			physical = part.CustomPhysicalProperties,
		}
	end
	prop.homeY = prop.root.Position.Y

	local physical = physicalWithDensity(PropsConfig.Density)
	for _, part in prop.parts do
		if part ~= prop.root then
			local weld = Instance.new("WeldConstraint")
			weld.Part0 = prop.root
			weld.Part1 = part
			weld.Parent = prop.root
			prop.janitor:Add(weld, "Destroy")
		end
		part.CustomPhysicalProperties = physical
		part.CollisionGroup = PropsConfig.CollisionGroup
		part.Anchored = false
		prop.janitor:Add(part.Touched:Connect(function(hit)
			onTouched(prop, hit)
		end))
	end

	local mass = prop.root.AssemblyMass
	if mass > PropsConfig.MaxMass then
		local lighter = physicalWithDensity(math.max(0.01, PropsConfig.Density * PropsConfig.MaxMass / mass))
		for _, part in prop.parts do
			part.CustomPhysicalProperties = lighter
		end
	end
	setNetworkOwner(prop)

	prop.live = true
	prop.lastToucher = nil
	prop.lastSpeed = 0
	prop.blockedSince = nil
	prop.nudged = false
end

local function placeHome(prop: Prop)
	for _, part in prop.parts do
		part.Anchored = true
	end
	for part, saved in prop.saved do
		part.CFrame = saved.cframe
		part.AssemblyLinearVelocity = Vector3.zero
		part.AssemblyAngularVelocity = Vector3.zero
	end
end

local function homeOccupied(prop: Prop): boolean
	local blockers: { Instance } = {}
	for _, player in Players:GetPlayers() do
		if player.Character then
			table.insert(blockers, player.Character)
		end
	end
	local joe = Loader.JoeService:Model()
	if joe then
		table.insert(blockers, joe)
	end
	if #blockers == 0 then
		return false
	end
	local params = OverlapParams.new()
	params.FilterType = Enum.RaycastFilterType.Include
	params.FilterDescendantsInstances = blockers
	for part, saved in prop.saved do
		if #Workspace:GetPartBoundsInBox(saved.cframe, part.Size, params) > 0 then
			return true
		end
	end
	return false
end

local function sendHome(prop: Prop): boolean
	if homeOccupied(prop) then
		return false
	end
	placeHome(prop)
	for _, part in prop.parts do
		part.Anchored = false
	end
	setNetworkOwner(prop)
	prop.lastSpeed = 0
	prop.blockedSince = nil
	prop.nudged = false
	return true
end

local function reset(prop: Prop)
	if not prop.live then
		return
	end
	placeHome(prop)
	prop.janitor:Cleanup()
	for part, saved in prop.saved do
		part.CollisionGroup = saved.collisionGroup
		part.CustomPhysicalProperties = saved.physical
		part.Anchored = saved.anchored
	end
	table.clear(prop.saved)
	prop.live = false
	prop.lastToucher = nil
end

local function addPassThrough(parts: { BasePart })
	for _, part in parts do
		if part.CanCollide and not part:FindFirstChildWhichIsA("PathfindingModifier") then
			local modifier = Instance.new("PathfindingModifier")
			modifier.Name = MODIFIER_NAME
			modifier.PassThrough = true
			modifier.Parent = part
		end
	end
end

local function register(instance: Instance)
	if props[instance] or not instance:IsDescendantOf(Workspace) then
		return
	end
	local reason = forbiddenReason(instance)
	if reason then
		log:Warn("%s is not pushable: %s", instance:GetFullName(), reason)
		return
	end
	local parts = partsOf(instance)
	if #parts == 0 then
		log:Warn("%s has no parts", instance:GetFullName())
		return
	end
	local root = if instance:IsA("Model") and instance.PrimaryPart then instance.PrimaryPart else biggestPart(parts)
	if instance:IsA("Model") and not instance.PrimaryPart then
		instance.PrimaryPart = root
	end
	local size = if instance:IsA("Model") then instance:GetExtentsSize() else root.Size
	addPassThrough(parts)
	local prop: Prop = {
		instance = instance,
		root = root,
		parts = parts,
		saved = {},
		radius = math.max(size.X, size.Z) / 2,
		homeY = root.Position.Y,
		janitor = Janitor.new(),
		live = false,
		lastNoise = 0,
		lastToucher = nil,
		touchedAt = 0,
		lastSpeed = 0,
		lastJoePush = 0,
		blockedSince = nil,
		nudged = false,
	}
	props[instance] = prop
	if roundLive then
		activate(prop)
	end
end

local function unregister(instance: Instance)
	local prop = props[instance]
	if not prop then
		return
	end
	reset(prop)
	prop.janitor:Destroy()
	props[instance] = nil
end

local function recordDoorGaps()
	table.clear(doorGaps)
	for _, door in CollectionService:GetTagged(DOOR_TAG) do
		local box = door:FindFirstChild("hitbox")
		if not box or not box:IsA("BasePart") then
			log:Warn("%s has no hitbox part, so props can block it", door:GetFullName())
			continue
		end
		-- The hitbox's local X is the doorway's width and its local Z already spans the swing.
		table.insert(doorGaps, {
			cframe = box.CFrame,
			halfWidth = box.Size.X / 2 + PropsConfig.DoorGapPadding,
			halfHeight = box.Size.Y / 2,
			halfDepth = box.Size.Z / 2 + PropsConfig.DoorGapPadding,
			depthAxis = Vector3.zAxis,
		})
	end
end

local function blockingGap(position: Vector3): DoorGap?
	for _, gap in doorGaps do
		local localPos = gap.cframe:PointToObjectSpace(position)
		local across = if gap.depthAxis == Vector3.zAxis then localPos.X else localPos.Z
		local depth = localPos:Dot(gap.depthAxis)
		if math.abs(across) <= gap.halfWidth and math.abs(localPos.Y) <= gap.halfHeight
			and math.abs(depth) <= gap.halfDepth then
			return gap
		end
	end
	return nil
end

local function clearDoorway(prop: Prop, now: number)
	local gap = blockingGap(prop.root.Position)
	if not gap then
		prop.blockedSince = nil
		prop.nudged = false
		return
	end
	local since = prop.blockedSince
	if not since then
		prop.blockedSince = now
		return
	end
	if now - since >= PropsConfig.DoorBlockSeconds * 2 then
		sendHome(prop)
	elseif now - since >= PropsConfig.DoorBlockSeconds and not prop.nudged then
		prop.nudged = true
		local depth = gap.cframe:PointToObjectSpace(prop.root.Position):Dot(gap.depthAxis)
		local side = if depth >= 0 then 1 else -1
		local away = gap.cframe:VectorToWorldSpace(gap.depthAxis) * side
		prop.root:ApplyImpulse(away * PropsConfig.DoorNudgeSpeed * prop.root.AssemblyMass)
	end
end

local function joeRoot(): BasePart?
	local model = Loader.JoeService:Model()
	local root = model and model:FindFirstChild("HumanoidRootPart")
	return if root and root:IsA("BasePart") then root else nil
end

local function shoveFromJoe(prop: Prop, joe: BasePart, ignore: { Instance }, now: number)
	local joeVelocity = flat(joe.AssemblyLinearVelocity)
	if joeVelocity.Magnitude < PropsConfig.JoeMinSpeed or now - prop.lastJoePush < PropsConfig.JoePushCooldown then
		return
	end
	local offset = prop.root.Position - joe.Position
	if math.abs(offset.Y) > SAME_FLOOR_HEIGHT then
		return
	end
	local toProp = flat(offset)
	if toProp.Magnitude > PropsConfig.JoePushRadius + prop.radius or toProp.Magnitude < 1e-3 then
		return
	end
	local heading = joeVelocity.Unit
	if heading:Dot(toProp.Unit) <= 0 then
		return
	end
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	local exclude = table.clone(ignore)
	table.insert(exclude, prop.instance)
	params.FilterDescendantsInstances = exclude
	if Workspace:Raycast(joe.Position, offset, params) then
		return
	end
	prop.lastJoePush = now
	local push = (toProp.Unit + heading).Unit * PropsConfig.JoePushSpeed + Vector3.yAxis * PropsConfig.JoePushLift
	prop.root:ApplyImpulse(push * prop.root.AssemblyMass)
end

local function checkLanding(prop: Prop, now: number)
	local speed = prop.root.AssemblyLinearVelocity.Magnitude
	local landed = prop.lastSpeed >= PropsConfig.ImpactNoiseSpeed and speed < prop.lastSpeed * 0.4
	prop.lastSpeed = speed
	local blamed = prop.lastToucher
	if landed and blamed and blamed.Parent and now - prop.touchedAt <= PropsConfig.BlameSeconds then
		emitNoise(prop, blamed)
	end
end

local function scan()
	local now = os.clock()
	local joe = joeRoot()
	local ignore: { Instance } = {}
	if joe then
		table.insert(ignore, joe.Parent :: Instance)
		for _, player in Players:GetPlayers() do
			if player.Character then
				table.insert(ignore, player.Character)
			end
		end
	end
	for _, prop in props do
		if not prop.live then
			continue
		end
		if prop.root.Position.Y < prop.homeY - PropsConfig.FallLimit then
			sendHome(prop)
			continue
		end
		checkLanding(prop, now)
		if joe then
			shoveFromJoe(prop, joe, ignore, now)
		end
		clearDoorway(prop, now)
	end
end

function PropPhysicsService:IsPushable(instance: Instance): boolean
	return props[instance] ~= nil
end

function PropPhysicsService:JoeMovedRecently(instance: Instance, seconds: number): boolean
	local prop = props[instance]
	return prop ~= nil and os.clock() - prop.lastJoePush <= seconds
end

-- Joe putting a moved prop back where it belongs, mid-round; it stays a live physics prop.
function PropPhysicsService:ResetProp(instance: Instance): boolean
	local prop = props[instance]
	if not prop or not prop.live then
		return false
	end
	return sendHome(prop)
end

function PropPhysicsService:ResetAll()
	for _, prop in props do
		reset(prop)
	end
end

function PropPhysicsService:Init() end

function PropPhysicsService:Start()
	recordDoorGaps()
	for _, instance in CollectionService:GetTagged(PropsConfig.Tag) do
		register(instance)
	end
	CollectionService:GetInstanceAddedSignal(PropsConfig.Tag):Connect(register)
	CollectionService:GetInstanceRemovedSignal(PropsConfig.Tag):Connect(unregister)

	GameEvents.RoundStarted:Connect(function()
		roundLive = true
		for _, prop in props do
			activate(prop)
		end
	end)
	GameEvents.RoundEnded:Connect(function()
		roundLive = false
		self:ResetAll()
	end)

	RunService.Heartbeat:Connect(function(dt)
		if not roundLive then
			return
		end
		scanClock += dt
		if scanClock < PropsConfig.ScanInterval then
			return
		end
		scanClock = 0
		scan()
	end)

	Players.PlayerRemoving:Connect(function(player)
		for _, prop in props do
			if prop.lastToucher == player then
				prop.lastToucher = nil
			end
		end
	end)
end

return PropPhysicsService
