--!strict
--!optimize 2

-- // Roblox Services

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")

-- // Imports

local Config = require(script.Parent.Config)
local Diagnostics = require(script.Parent.Diagnostics)
local Types = require(script.Parent.Types)

-- // Types

type DifficultyProfile = Types.DifficultyProfile
type InvestigationCue = Types.InvestigationCue
type NoiseCue = Types.NoiseCue
type TargetSnapshot = Types.TargetSnapshot

type SightRecord = {
	character: Model,
	confidence: number,
	cueIssued: boolean,
	confirmed: boolean,
	lastVisiblePosition: Vector3?,
	lastFraction: number?,
}

type PlayerRegistry = {
	GetPlayers: (self: any) -> {Player},
	GetSnapshot: (self: any, player: Player) -> TargetSnapshot?,
	GetSnapshots: (self: any) -> {TargetSnapshot},
}

-- // Main

local Perception = {}
Perception.__index = Perception

-- // Local Methods

local function getSightPositions(snapshot: TargetSnapshot): {Vector3}
	local positions: {Vector3} = {snapshot.rootPart.Position}
	local head = snapshot.character:FindFirstChild("Head")
	local torso = snapshot.character:FindFirstChild("UpperTorso")
		or snapshot.character:FindFirstChild("Torso")
	if head and head:IsA("BasePart") then
		table.insert(positions, head.Position)
	end
	if torso and torso:IsA("BasePart") then
		table.insert(positions, torso.Position)
	end
	return positions
end

local function getDistanceMultiplier(distance: number, maximumDistance: number): number
	local alpha = math.clamp(distance / maximumDistance, 0, 1)
	return Config.VisionDistanceMultiplierNear
		+ (Config.VisionDistanceMultiplierFar - Config.VisionDistanceMultiplierNear) * alpha
end

-- // Public Methods

function Perception.new(
	joeModel: Model,
	rootPart: BasePart,
	registry: PlayerRegistry,
	profile: DifficultyProfile
): any
	local raycastParams = RaycastParams.new()
	raycastParams.FilterType = Enum.RaycastFilterType.Exclude
	raycastParams.FilterDescendantsInstances = {joeModel}

	return setmetatable({
		joeModel = joeModel,
		rootPart = rootPart,
		registry = registry,
		profile = profile,
		raycastParams = raycastParams,
		extraExclusions = {},
		scanAccumulator = math.random() * Config.VisionScanInterval,
		targetPlayer = nil,
		targetCharacter = nil,
		visibleTarget = nil,
		lastSeenPosition = nil,
		lastSeenVelocity = Vector3.zero,
		lastSeenAt = 0,
		lastSightBlocker = nil,
		smoothedVelocity = Vector3.zero,
		velocityHistory = {},
		sightRecords = {},
		noiseCue = nil,
		visualCue = nil,
	}, Perception)
end

function Perception.GetSnapshot(self: any, player: Player): TargetSnapshot?
	return self.registry:GetSnapshot(player)
end

function Perception.TracePoint(
	self: any,
	character: Model,
	origin: Vector3,
	targetPosition: Vector3
): (boolean, Instance?)
	local offset = targetPosition - origin
	local distance = offset.Magnitude
	if distance <= 0.1 then
		return true, nil
	end

	local direction = offset / distance
	local exclusions: {Instance} = {self.joeModel}
	for _, exclusion in self.extraExclusions do
		table.insert(exclusions, exclusion)
	end

	local scanOrigin = origin
	local remaining = distance
	for _ = 1, Config.VisionPierceLimit do
		self.raycastParams.FilterDescendantsInstances = exclusions
		local result = Workspace:Raycast(scanOrigin, direction * remaining, self.raycastParams)
		if not result then
			return true, nil
		end

		local hit = result.Instance
		local hitCharacter = hit:FindFirstAncestorOfClass("Model") :: Model?
		if hit:IsDescendantOf(character) then
			return true, nil
		end

		local isPlayerPart = hitCharacter and Players:GetPlayerFromCharacter(hitCharacter) ~= nil
		local canPierce = hit:IsA("BasePart")
			and hit.Name ~= "pathfind_barrier"
			and not isPlayerPart
			and hit.Transparency >= 1
		if not canPierce then
			return false, hit
		end

		table.insert(exclusions, hit)
		local step = (result.Position - scanOrigin).Magnitude + 0.05
		remaining -= step
		if remaining <= 0 then
			return false, hit
		end
		scanOrigin = result.Position + direction * 0.05
	end

	return false, nil
end

function Perception.CanSeePoint(
	self: any,
	character: Model,
	origin: Vector3,
	targetPosition: Vector3
): boolean
	local visible = self:TracePoint(character, origin, targetPosition)
	return visible
end

function Perception.MeasureVisibility(
	self: any,
	snapshot: TargetSnapshot,
	requireFieldOfView: boolean
): (number, number, number, Instance?, Vector3?)
	local origin = self.rootPart.Position + Vector3.new(0, 2, 0)
	local offset = snapshot.rootPart.Position - origin
	local distance = offset.Magnitude
	local positions = getSightPositions(snapshot)
	if distance > self.profile.VisionRange then
		return 0, #positions, distance, nil, nil
	end
	if requireFieldOfView and distance > 0.1 then
		local lookVector = self.rootPart.CFrame.LookVector
		if lookVector:Dot(offset / distance) < self.profile.VisionDotThreshold then
			return 0, #positions, distance, nil, nil
		end
	end

	local visibleCount = 0
	local blocker: Instance? = nil
	local visiblePosition: Vector3? = nil
	for _, position in positions do
		local visible, pointBlocker = self:TracePoint(snapshot.character, origin, position)
		if visible then
			visibleCount += 1
			visiblePosition = visiblePosition or position
		elseif not blocker and pointBlocker then
			blocker = pointBlocker
		end
	end
	return visibleCount, #positions, distance, blocker, visiblePosition
end

function Perception.CanSeeSnapshot(
	self: any,
	snapshot: TargetSnapshot,
	requireFieldOfView: boolean
): boolean
	local visibleCount = self:MeasureVisibility(snapshot, requireFieldOfView)
	return visibleCount > 0
end

function Perception.UpdateVelocity(self: any, player: Player, velocity: Vector3)
	if self.targetPlayer ~= player then
		table.clear(self.velocityHistory)
		self.smoothedVelocity = Vector3.zero
	end

	table.insert(self.velocityHistory, velocity)
	if #self.velocityHistory > Config.VelocityHistorySize then
		table.remove(self.velocityHistory, 1)
	end

	local sum = Vector3.zero
	for _, sample in self.velocityHistory do
		sum += sample
	end
	self.smoothedVelocity = sum / #self.velocityHistory
end

function Perception.UpdateSightRecord(
	self: any,
	snapshot: TargetSnapshot,
	record: SightRecord,
	scanDelta: number,
	requireFieldOfView: boolean,
	locked: boolean
): (boolean, number, Instance?)
	local visibleCount, totalCount, distance, blocker, visiblePosition = self:MeasureVisibility(
		snapshot,
		requireFieldOfView
	)
	local fraction = totalCount > 0 and visibleCount / totalCount or 0
	local previousConfidence = record.confidence
	record.lastFraction = fraction

	if fraction > 0 then
		local flatVelocity = Vector3.new(snapshot.velocity.X, 0, snapshot.velocity.Z)
		local movementBonus = math.min(flatVelocity.Magnitude / 16, 1)
			* Config.VisionMovementBonusMaximum
		local signal = fraction * getDistanceMultiplier(distance, self.profile.VisionRange)
			+ movementBonus
		record.confidence = math.clamp(
			record.confidence + scanDelta / self.profile.SightConfirmationDuration * signal,
			0,
			1
		)
		record.lastVisiblePosition = visiblePosition
	else
		record.confidence = math.clamp(
			record.confidence
				- scanDelta / self.profile.SightConfirmationDuration * Config.VisionConfidenceDecay,
			0,
			1
		)
	end

	if not record.cueIssued
		and previousConfidence < Config.VisionInvestigationThreshold
		and record.confidence >= Config.VisionInvestigationThreshold
		and record.lastVisiblePosition
	then
		record.cueIssued = true
		self.visualCue = {
			kind = "visual",
			player = snapshot.player,
			position = record.lastVisiblePosition,
			strength = fraction,
			timestamp = os.clock(),
			expiresAt = os.clock() + Config.VisionInvestigationDuration,
		}
		Diagnostics.Record("perceptionThreshold", {
			threshold = "investigate",
			userId = snapshot.player.UserId,
			confidence = record.confidence,
			position = record.lastVisiblePosition,
		})
	elseif record.cueIssued and record.confidence < 0.25 then
		record.cueIssued = false
		Diagnostics.Record("perceptionThreshold", {
			threshold = "reset",
			userId = snapshot.player.UserId,
			confidence = record.confidence,
		})
	end

	local confirmed = fraction > 0
		and (
			locked
			or distance <= Config.VisionImmediateRange
			or record.confidence >= 1
		)
	if confirmed and not record.confirmed then
		Diagnostics.Record("perceptionThreshold", {
			threshold = "confirmed",
			userId = snapshot.player.UserId,
			confidence = record.confidence,
			position = snapshot.position,
		})
	end
	record.confirmed = confirmed
	return confirmed, distance, blocker
end

function Perception.Update(self: any, deltaTime: number): (TargetSnapshot?, InvestigationCue?)
	self.scanAccumulator += deltaTime
	if self.scanAccumulator < Config.VisionScanInterval then
		return self:GetTarget(), nil
	end
	local scanDelta = math.min(self.scanAccumulator, Config.VisionScanInterval * 2)
	self.scanAccumulator %= Config.VisionScanInterval

	local snapshots: {TargetSnapshot} = self.registry:GetSnapshots()
	local eligible: {[Player]: boolean} = {}
	for _, snapshot in snapshots do
		eligible[snapshot.player] = true
	end
	for player in self.sightRecords do
		if not eligible[player] then
			self.sightRecords[player] = nil
		end
	end

	local lockedPlayer: Player? = self.targetPlayer
	local lockedSnapshot = lockedPlayer and self:GetSnapshot(lockedPlayer) or nil
	if lockedPlayer and (not lockedSnapshot or lockedSnapshot.character ~= self.targetCharacter) then
		self:ForgetTarget()
		lockedPlayer = nil
	end

	local selected: TargetSnapshot? = nil
	local lockedConfirmed: TargetSnapshot? = nil
	local lockedDistance = math.huge
	local nearestOther: TargetSnapshot? = nil
	local nearestOtherDistance = math.huge
	local newVisualCue: InvestigationCue? = nil
	for _, snapshot in snapshots do
		local record: SightRecord? = self.sightRecords[snapshot.player]
		if not record or record.character ~= snapshot.character then
			record = {
				character = snapshot.character,
				confidence = 0,
				cueIssued = false,
				confirmed = false,
				lastVisiblePosition = nil,
			}
			self.sightRecords[snapshot.player] = record
		end

		local isLocked = snapshot.player == lockedPlayer
		local distance = (snapshot.position - self.rootPart.Position).Magnitude
		local canChallengeLock = lockedPlayer ~= nil
			and not isLocked
			and distance <= Config.CatchRange
		local priorCue = self.visualCue
		local confirmed, measuredDistance, blocker = self:UpdateSightRecord(
			snapshot,
			record,
			scanDelta,
			not isLocked and not canChallengeLock,
			isLocked
		)
		if self.visualCue ~= priorCue then
			newVisualCue = self.visualCue
		end
		if isLocked then
			self.lastSightBlocker = if confirmed then nil else blocker
			if confirmed then
				lockedConfirmed = snapshot
				lockedDistance = measuredDistance
			end
		elseif confirmed and measuredDistance < nearestOtherDistance then
			nearestOther = snapshot
			nearestOtherDistance = measuredDistance
		end
	end

	if lockedConfirmed then
		selected = lockedConfirmed
		if nearestOther
			and nearestOtherDistance <= Config.CatchRange
			and nearestOtherDistance < lockedDistance
		then
			selected = nearestOther
		end
	else
		selected = nearestOther
	end
	if selected and selected.player ~= lockedPlayer then
		self.lastSightBlocker = nil
	end

	self.visibleTarget = selected
	if selected then
		self:UpdateVelocity(selected.player, selected.velocity)
		self.targetPlayer = selected.player
		self.targetCharacter = selected.character
		selected.velocity = self.smoothedVelocity
		self.lastSeenPosition = selected.position
		self.lastSeenVelocity = self.smoothedVelocity
		self.lastSeenAt = os.clock()
		local record: SightRecord? = self.sightRecords[selected.player]
		if record then
			record.confidence = 1
			record.cueIssued = true
			record.confirmed = true
		end
		if self.visualCue and self.visualCue.player == selected.player then
			self.visualCue = nil
			newVisualCue = nil
		end
	end

	return selected, newVisualCue
end

function Perception.GetTarget(self: any): TargetSnapshot?
	local target: TargetSnapshot? = self.visibleTarget
	if not target then
		return nil
	end
	local current = self:GetSnapshot(target.player)
	if not current or current.character ~= target.character
		or current.humanoid.Health <= 0 or not current.character:IsDescendantOf(Workspace) then
		self:ForgetTarget()
		return nil
	end
	-- Validate and return the same current snapshot; sight memory is updated by scans.
	current.velocity = self.smoothedVelocity
	return current
end

function Perception.GetSightRecord(self: any, player: Player): SightRecord?
	return self.sightRecords[player]
end

function Perception.GetTargetPlayer(self: any): Player?
	return self.targetPlayer
end

function Perception.GetLastSeenPosition(self: any): Vector3?
	return self.lastSeenPosition
end

function Perception.GetLastSeenVelocity(self: any): Vector3
	return self.lastSeenVelocity
end

function Perception.GetLastSeenAt(self: any): number
	return self.lastSeenAt
end

function Perception.GetLastSightBlocker(self: any): Instance?
	return self.lastSightBlocker
end

function Perception.GetSmoothedVelocity(self: any): Vector3
	return self.smoothedVelocity
end

function Perception.HasClearSight(self: any, snapshot: TargetSnapshot): boolean
	return self:CanSeeSnapshot(snapshot, false)
end

function Perception.ForgetTarget(self: any)
	local targetPlayer: Player? = self.targetPlayer
	self.targetPlayer = nil
	self.targetCharacter = nil
	self.visibleTarget = nil
	self.lastSeenPosition = nil
	self.lastSeenVelocity = Vector3.zero
	self.lastSeenAt = 0
	self.lastSightBlocker = nil
	self.smoothedVelocity = Vector3.zero
	table.clear(self.velocityHistory)
	if targetPlayer then
		local record: SightRecord? = self.sightRecords[targetPlayer]
		if record then
			record.confidence = 0
			record.cueIssued = false
			record.confirmed = false
		end
	end
end

function Perception.HearNoise(self: any, cue: NoiseCue): boolean
	if (cue.position - self.rootPart.Position).Magnitude > self.profile.HearingRange * cue.strength then
		return false
	end
	local current = self:GetNoiseCue()
	if current and current.strength > cue.strength then
		return false
	end

	local angle = math.random() * math.pi * 2
	local radius = math.random() * Config.NoisePositionUncertainty
	self.noiseCue = {
		kind = "sound",
		player = cue.player,
		position = cue.position + Vector3.new(math.cos(angle) * radius, 0, math.sin(angle) * radius),
		strength = cue.strength,
		timestamp = cue.timestamp,
		expiresAt = cue.timestamp + Config.NoiseCueLifetime,
	}
	Diagnostics.Record("contactAccepted", {
		kind = "sound",
		userId = cue.player.UserId,
		position = self.noiseCue.position,
	})
	return true
end

function Perception.GetNoiseCue(self: any): NoiseCue?
	local cue: InvestigationCue? = self.noiseCue
	if cue and os.clock() > cue.expiresAt then
		self.noiseCue = nil
		return nil
	end
	return cue
end

function Perception.ConsumeNoiseCue(self: any): NoiseCue?
	local cue = self:GetNoiseCue()
	self.noiseCue = nil
	return cue
end

function Perception.GetInvestigationCue(self: any): InvestigationCue?
	local now = os.clock()
	local visualCue: InvestigationCue? = self.visualCue
	if visualCue and now > visualCue.expiresAt then
		self.visualCue = nil
		visualCue = nil
	end
	local noiseCue: InvestigationCue? = self.noiseCue
	if noiseCue and now > noiseCue.expiresAt then
		self.noiseCue = nil
		noiseCue = nil
	end
	if visualCue and noiseCue then
		return visualCue.timestamp >= noiseCue.timestamp and visualCue or noiseCue
	end
	return visualCue or noiseCue
end

function Perception.ConsumeInvestigationCue(self: any): InvestigationCue?
	local cue = self:GetInvestigationCue()
	if cue == self.visualCue then
		self.visualCue = nil
	elseif cue == self.noiseCue then
		self.noiseCue = nil
	end
	return cue
end

function Perception.ClearCues(self: any)
	self.visualCue = nil
	self.noiseCue = nil
end

function Perception.SetVisionExclusions(self: any, exclusions: {Instance})
	self.extraExclusions = table.clone(exclusions)
end

function Perception.Destroy(self: any)
	self:ForgetTarget()
	self.noiseCue = nil
	self.visualCue = nil
	table.clear(self.sightRecords)
	table.clear(self.extraExclusions)
end

return Perception
