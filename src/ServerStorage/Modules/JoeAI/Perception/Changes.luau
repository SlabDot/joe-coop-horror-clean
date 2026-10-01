--!strict
--!optimize 2

local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local ServerStorage = game:GetService("ServerStorage")
local Workspace = game:GetService("Workspace")

local ControllerRegistry = require(script.Parent.Parent.ControllerRegistry)
local Diagnostics = require(script.Parent.Parent.Diagnostics)
local Types = require(script.Parent.Parent.Types)
local General: GeneralModule = require(ServerStorage.Modules.General) :: any
local JoeConfig = require(ReplicatedStorage.Shared.Config.JoeConfig)
local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))

type InvestigationCue = Types.InvestigationCue
type GeneralModule = {
	DoorClose: (doorModel: Instance) -> (),
	IsHolding: (doorModel: Instance, holderKey: any) -> boolean,
}
type Kind = "Door" | "Window" | "Light" | "Prop"

type Watched = {
	kind: Kind,
	instance: Instance,
	known: any,
	home: CFrame?,
	anchor: BasePart?,
	readyAt: number,
}

type FollowUp = {
	action: "close" | "reset",
	watched: Watched,
	side: number,
	expiresAt: number,
}

local Noticing = JoeConfig.Noticing

local TAGGED_KINDS: {[string]: Kind} = {
	JoeWindow = "Window",
	JoeLight = "Light",
	JoeCarryable = "Prop",
	JoePushable = "Prop",
}
local PROP_SERVICE = "PropPhysicsService"
local EYE_OFFSET = Vector3.new(0, 2, 0)
local STAND_HEIGHT = 3
local GROUND_PROBE = Vector3.new(0, -30, 0)
local WINDOW_STANDOFF = 4
local NPC_HOLDER = "npc"
-- A gap this long between scans means Joe was asleep; he wakes knowing his house as it is.
local REBASELINE_GAP = 2

local NOTICING_STATES: {[string]: boolean} = {idle = true, roaming = true}
local FOLLOW_UP_STATES: {[string]: boolean} = {idle = true, roaming = true, investigating = true}

local controllers: {[Model]: any} = setmetatable({}, {__mode = "k"}) :: any
local observing = false

local Changes = {}
Changes.__index = Changes

local function observeControllers()
	if observing then
		return
	end
	observing = true
	ControllerRegistry.Observe(function(model: Model, controller: any)
		controllers[model] = controller
	end)
end

local function findPart(instance: Instance, name: string): BasePart?
	local part = instance:FindFirstChild(name)
	return if part and part:IsA("BasePart") then part else nil
end

local function restPart(instance: Instance): BasePart?
	if instance:IsA("BasePart") then
		return instance
	end
	if instance:IsA("Model") and instance.PrimaryPart then
		return instance.PrimaryPart
	end
	return instance:FindFirstChildWhichIsA("BasePart", true)
end

-- Pushables have no PrimaryPart, so GetPivot() returns the authored WorldPivot and never follows
-- physics; a part of the welded assembly does.
local function propFrame(watched: Watched): CFrame?
	local anchor = watched.anchor
	if not anchor or not anchor:IsDescendantOf(watched.instance) and anchor ~= watched.instance then
		anchor = restPart(watched.instance)
		watched.anchor = anchor
	end
	return if anchor then anchor.CFrame else nil
end

local function samplePoint(watched: Watched): Vector3?
	local instance = watched.instance
	if watched.kind == "Prop" then
		local frame = propFrame(watched)
		return if frame then frame.Position else nil
	end
	local part = if watched.kind == "Door" then findPart(instance, "hitbox")
		elseif watched.kind == "Window" then findPart(instance, "Frame")
		elseif watched.kind == "Light" then findPart(instance, "Bulb")
		else nil
	if part then
		return part.Position
	end
	return if instance:IsA("PVInstance") then instance:GetPivot().Position else nil
end

local function readState(watched: Watched): any
	local instance = watched.instance
	if watched.kind == "Door" then
		local open = instance:FindFirstChild("Open")
		return open ~= nil and open:IsA("BoolValue") and open.Value
	elseif watched.kind == "Prop" then
		return propFrame(watched)
	elseif watched.kind == "Light" then
		return instance:GetAttribute("Lit") == true
	end
	return instance:GetAttribute("Open") == true
end

local function displaced(from: CFrame?, to: CFrame?): boolean
	if not from or not to then
		return false
	end
	return (to.Position - from.Position).Magnitude > Noticing.MoveStuds
		or from.UpVector:Dot(to.UpVector) < math.cos(math.rad(Noticing.TiltDegrees))
end

local function changed(watched: Watched, current: any): boolean
	if watched.kind == "Prop" then
		return displaced(watched.known, current)
	elseif watched.kind == "Light" then
		return current ~= watched.known
	end
	return current == true and watched.known == false
end

local function isAtRest(watched: Watched): boolean
	local part = restPart(watched.instance)
	return part == nil or part.AssemblyLinearVelocity.Magnitude <= Noticing.RestSpeed
end

local function playerNear(position: Vector3, radius: number): boolean
	for _, player in Players:GetPlayers() do
		local character = player.Character
		local root = character and character:FindFirstChild("HumanoidRootPart")
		if root and root:IsA("BasePart") and (root.Position - position).Magnitude <= radius then
			return true
		end
	end
	return false
end

local function doorOpener(door: Instance): Player?
	for _, player in Players:GetPlayers() do
		if General.IsHolding(door, player) then
			return player
		end
	end
	return nil
end

local function doorSide(hitbox: BasePart, position: Vector3): number
	return if hitbox.CFrame:PointToObjectSpace(position).Z >= 0 then 1 else -1
end

local function propService(): any
	local server = ServerScriptService:FindFirstChild("Server")
	local services = server and server:FindFirstChild("Services")
	if not services or not services:FindFirstChild(PROP_SERVICE) then
		return nil
	end
	local service = (Loader :: any)[PROP_SERVICE]
	return if type(service) == "table" then service else nil
end

local function callProp(method: string, ...: any): boolean
	local service = propService()
	if not service or type(service[method]) ~= "function" then
		return false
	end
	local ok, result = pcall(service[method], service, ...)
	return ok and result == true
end

local function canPutBack(instance: Instance): boolean
	return callProp("IsPushable", instance)
end

-- His own shoves land his chairs in front of him; that is not a change worth investigating.
local function movedByJoe(instance: Instance): boolean
	return callProp("JoeMovedRecently", instance, Noticing.SelfMoveSeconds)
end

function Changes.new(joeModel: Model): any
	observeControllers()
	local self = setmetatable({
		joeModel = joeModel,
		watched = {} :: {[Instance]: Watched},
		connections = {} :: {RBXScriptConnection},
		followUp = nil :: FollowUp?,
		accumulator = 0,
		lastScanAt = -math.huge,
		nextReactionAt = 0,
		random = Random.new(),
		groundParams = RaycastParams.new(),
	}, Changes)
	self.groundParams.FilterType = Enum.RaycastFilterType.Exclude

	for tag, kind in TAGGED_KINDS do
		for _, instance in CollectionService:GetTagged(tag) do
			self:_Watch(instance, kind :: Kind)
		end
		table.insert(self.connections, CollectionService:GetInstanceAddedSignal(tag):Connect(function(instance)
			self:_Watch(instance, kind :: Kind)
		end))
		table.insert(self.connections, CollectionService:GetInstanceRemovedSignal(tag):Connect(function(instance)
			self.watched[instance] = nil
		end))
	end
	return self
end

function Changes._Watch(self: any, instance: Instance, kind: Kind)
	if self.watched[instance] or (kind == "Prop" and not instance:IsA("PVInstance")) then
		return
	end
	local watched: Watched = {kind = kind, instance = instance, known = nil, home = nil, readyAt = 0}
	self.watched[instance] = watched
	self:_Learn(watched)
end

function Changes._Learn(self: any, watched: Watched)
	if not watched.instance:IsDescendantOf(Workspace) then
		return
	end
	watched.anchor = nil
	watched.known = readState(watched)
	if watched.kind == "Prop" then
		watched.home = watched.known
	end
end

function Changes._Baseline(self: any)
	for instance, watched in self.watched do
		if watched.kind == "Door" then
			self.watched[instance] = nil
		end
	end
	local house = Workspace:FindFirstChild("House")
	local doors = house and house:FindFirstChild("Doors")
	if doors then
		for _, door in doors:GetChildren() do
			if door:IsA("Model") and door:FindFirstChild("Open") and findPart(door, "hitbox") then
				self:_Watch(door, "Door")
			end
		end
	end
	for _, watched in self.watched do
		self:_Learn(watched)
		watched.readyAt = 0
	end
	self.followUp = nil
	self.nextReactionAt = 0
end

function Changes._CanSee(self: any, perception: any, watched: Watched, point: Vector3): boolean
	local origin = perception.rootPart.Position + EYE_OFFSET
	local offset = point - origin
	local distance = offset.Magnitude
	if distance > perception.profile.VisionRange then
		return false
	end
	if distance > 0.1 and perception.rootPart.CFrame.LookVector:Dot(offset / distance) < perception.profile.VisionDotThreshold then
		return false
	end
	local visible = perception:TracePoint(watched.instance, origin, point)
	return visible
end

function Changes._Ground(self: any, watched: Watched, point: Vector3): Vector3
	self.groundParams.FilterDescendantsInstances = {self.joeModel, watched.instance}
	local hit = Workspace:Raycast(point, GROUND_PROBE, self.groundParams)
	return if hit then hit.Position + Vector3.new(0, STAND_HEIGHT, 0) else point
end

function Changes._Spot(self: any, watched: Watched, point: Vector3, joePosition: Vector3): (Vector3, number)
	if watched.kind == "Door" then
		local hitbox = findPart(watched.instance, "hitbox") :: BasePart
		local side = doorSide(hitbox, joePosition)
		return hitbox.CFrame:PointToWorldSpace(Vector3.new(0, 0, -side * Noticing.RoomDepth)), side
	end
	if watched.kind == "Window" then
		local toward = Vector3.new(joePosition.X - point.X, 0, joePosition.Z - point.Z)
		if toward.Magnitude > 0.1 then
			point += toward.Unit * WINDOW_STANDOFF
		end
	end
	return self:_Ground(watched, point), 0
end

function Changes._IsCalm(self: any, perception: any, controller: any, now: number): boolean
	return NOTICING_STATES[controller.state] == true
		and controller.activityPlanner.currentPlan == nil
		and perception.targetPlayer == nil
		and self.followUp == nil
		and now >= self.nextReactionAt
		and perception:GetInvestigationCue() == nil
end

function Changes._React(
	self: any,
	perception: any,
	controller: any,
	watched: Watched,
	point: Vector3,
	putBack: boolean,
	now: number
): boolean
	local spot, side = self:_Spot(watched, point, perception.rootPart.Position)
	if not controller.activityPlanner:AllowsPlace(spot) then
		return false
	end

	local player = if watched.kind == "Door" then doorOpener(watched.instance) else nil
	-- No player is behind a change he only sees the result of; nothing on this path reads `player`.
	local cue: InvestigationCue = {
		kind = "visual",
		player = player :: any,
		position = spot,
		strength = 1,
		timestamp = now,
		expiresAt = now + Noticing.CueSeconds,
	}
	perception.changeCue = cue
	self.nextReactionAt = now + Noticing.Cooldown

	local followUp: FollowUp? = nil
	if watched.kind == "Door" and self.random:NextNumber() < Noticing.DoorCloseChance then
		followUp = {action = "close", watched = watched, side = side, expiresAt = now + Noticing.FollowUpSeconds}
	elseif putBack then
		followUp = {action = "reset", watched = watched, side = 0, expiresAt = now + Noticing.FollowUpSeconds}
	end
	self.followUp = followUp

	Diagnostics.Record("changeNoticed", {
		kind = watched.kind,
		name = watched.instance.Name,
		position = spot,
		followUp = followUp and followUp.action,
	})
	return true
end

function Changes._TryClose(self: any, followUp: FollowUp, joePosition: Vector3, state: string): boolean
	local door = followUp.watched.instance
	local hitbox = findPart(door, "hitbox")
	if not hitbox or readState(followUp.watched) ~= true then
		return true
	end
	if General.IsHolding(door, NPC_HOLDER)
		or (hitbox.Position - joePosition).Magnitude > Noticing.CloseReach
		or playerNear(hitbox.Position, Noticing.CloseClearance)
	then
		return false
	end
	local throughDoor = doorSide(hitbox, joePosition) == -followUp.side
	if not throughDoor and state == "investigating" then
		return false
	end
	General.DoorClose(door)
	followUp.watched.known = false
	return true
end

function Changes._TryReset(self: any, followUp: FollowUp, joePosition: Vector3): boolean
	local watched = followUp.watched
	local point = samplePoint(watched)
	if not point then
		return true
	end
	if (point - joePosition).Magnitude > Noticing.ResetReach then
		return false
	end
	if not canPutBack(watched.instance) then
		return true
	end
	if watched.home and playerNear(watched.home.Position, Noticing.CloseClearance) then
		return false
	end
	if not callProp("ResetProp", watched.instance) then
		return false
	end
	self:_Learn(watched)
	return true
end

function Changes._UpdateFollowUp(self: any, perception: any, controller: any, now: number)
	local followUp: FollowUp? = self.followUp
	if not followUp then
		return
	end
	if now > followUp.expiresAt
		or not FOLLOW_UP_STATES[controller.state]
		or perception.targetPlayer ~= nil
		or not followUp.watched.instance:IsDescendantOf(Workspace)
	then
		self.followUp = nil
		return
	end
	local joePosition = perception.rootPart.Position
	local done = if followUp.action == "close"
		then self:_TryClose(followUp, joePosition, controller.state)
		else self:_TryReset(followUp, joePosition)
	if done then
		self.followUp = nil
	end
end

function Changes._Scan(self: any, perception: any, controller: any, now: number)
	local calm = self:_IsCalm(perception, controller, now)
	for _, watched in self.watched do
		local instance = watched.instance
		if not instance:IsDescendantOf(Workspace) then
			continue
		end
		local current = readState(watched)
		if watched.kind == "Door" and General.IsHolding(instance, NPC_HOLDER) then
			watched.known = current
			continue
		end
		if watched.kind == "Prop" and not isAtRest(watched) then
			continue
		end

		local isNew = changed(watched, current)
		if isNew and watched.kind == "Prop" and movedByJoe(instance) then
			watched.known = current
			watched.home = current
			continue
		end
		local resettable = calm and watched.kind == "Prop" and canPutBack(instance)
		local outOfPlace = resettable and displaced(watched.home, current)
		if not isNew and not (outOfPlace and now >= watched.readyAt) then
			continue
		end
		local point = samplePoint(watched)
		if not point or not self:_CanSee(perception, watched, point) then
			continue
		end
		watched.known = current
		if not calm or now < watched.readyAt then
			continue
		end

		watched.readyAt = now + Noticing.ObjectCooldown
		local chance = if isNew then Noticing.Chance[watched.kind] else Noticing.PutBackChance
		if self.random:NextNumber() >= chance then
			continue
		end
		local putBack = resettable
			and (not isNew or self.random:NextNumber() < Noticing.PutBackChance)
		if self:_React(perception, controller, watched, point, putBack, now) then
			calm = false
		end
	end
end

function Changes.Update(self: any, perception: any, deltaTime: number)
	self.accumulator += deltaTime
	if self.accumulator < Noticing.ScanInterval then
		return
	end
	self.accumulator = 0
	local now = os.clock()
	if now - self.lastScanAt > REBASELINE_GAP then
		self:_Baseline()
	end
	self.lastScanAt = now

	local controller = controllers[self.joeModel]
	if not controller or controller.perception ~= perception then
		return
	end
	if not FOLLOW_UP_STATES[controller.state] then
		perception.changeCue = nil
	end
	self:_UpdateFollowUp(perception, controller, now)
	self:_Scan(perception, controller, now)
end

function Changes.Destroy(self: any)
	for _, connection in self.connections do
		connection:Disconnect()
	end
	table.clear(self.connections)
	table.clear(self.watched)
	self.followUp = nil
end

return Changes
