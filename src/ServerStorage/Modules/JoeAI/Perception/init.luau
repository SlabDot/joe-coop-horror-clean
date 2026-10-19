--!strict
--!optimize 2

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local StimulusKit = require(ReplicatedStorage.Shared.Util.StimulusKit)
local Config = require(script.Parent.Config)
local Diagnostics = require(script.Parent.Diagnostics)
local Types = require(script.Parent.Types)
local Changes = require(script.Changes)
local Sight = require(script.Sight)

type DifficultyProfile = Types.DifficultyProfile
type InvestigationCue = Types.InvestigationCue
type NoiseCue = Types.NoiseCue
type TargetSnapshot = Types.TargetSnapshot
type SightRecord = Sight.SightRecord

type PlayerRegistry = {
	GetPlayers: (self: any) -> {Player},
	GetSnapshot: (self: any, player: Player) -> TargetSnapshot?,
	GetSnapshots: (self: any) -> {TargetSnapshot},
}

local Stimulus = Config.Stimulus

local Perception = {}
Perception.__index = Perception

for name, method in Sight do
	Perception[name] = method
end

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
		noiseQueue = {},
		sourceHeardAt = {},
		playerHeardAt = {},
		lastReanchorAt = -math.huge,
		onEdgeUntil = -math.huge,
		visualCue = nil,
		changeCue = nil,
		changes = Changes.new(joeModel),
	}, Perception)
end

function Perception.GetSnapshot(self: any, player: Player): TargetSnapshot?
	return self.registry:GetSnapshot(player)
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

function Perception.Update(self: any, deltaTime: number): (TargetSnapshot?, InvestigationCue?)
	self.changes:Update(self, deltaTime)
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
		self.changeCue = nil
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

local function sourceKey(kind: string, position: Vector3): string
	local grid = Stimulus.SourceGrid
	return string.format(
		"%s@%d,%d,%d",
		kind,
		math.floor(position.X / grid),
		math.floor(position.Y / grid),
		math.floor(position.Z / grid)
	)
end

local function pruneStamps(stamps: {[string]: number}, now: number, window: number)
	for key, at in stamps do
		if now - at >= window then
			stamps[key] = nil
		end
	end
end

function Perception._ScoreNoise(self: any, cue: InvestigationCue, now: number): number
	local loudness = cue.loudness or Stimulus.UnknownLoudness
	if os.clock() < self.onEdgeUntil then
		loudness *= Config.OnEdgeHearingMul
	end
	if cue.global then
		return loudness * math.clamp(1 - (now - cue.timestamp) / Stimulus.TtlSeconds, 0, 1)
	end
	local distance = (cue.position - self.rootPart.Position).Magnitude
	return StimulusKit.Score(loudness, distance, cue.reach or 0, now - cue.timestamp, Stimulus.TtlSeconds)
end

function Perception._PruneNoise(self: any, now: number)
	local queue: {InvestigationCue} = self.noiseQueue
	for index = #queue, 1, -1 do
		if now - queue[index].timestamp >= Stimulus.TtlSeconds then
			table.remove(queue, index)
		end
	end
	while #queue > Stimulus.QueueSize do
		local weakest, weakestScore = 1, math.huge
		for index, cue in queue do
			local score = self:_ScoreNoise(cue, now)
			if score < weakestScore then
				weakest, weakestScore = index, score
			end
		end
		table.remove(queue, weakest)
	end
	pruneStamps(self.sourceHeardAt, now, Stimulus.SourceCooldown)
	pruneStamps(self.playerHeardAt, now, Stimulus.PlayerCooldown)
end

-- Joe weighs only the single loudest surviving noise, never a sum.
function Perception._BestNoise(self: any, now: number): (InvestigationCue?, number)
	self:_PruneNoise(now)
	local best: InvestigationCue? = nil
	local bestScore = 0
	for _, cue in self.noiseQueue do
		local score = self:_ScoreNoise(cue, now)
		if score > bestScore then
			best, bestScore = cue, score
		end
	end
	if bestScore < Stimulus.HearingFloor then
		best = nil
	end
	self.noiseCue = best
	if best then
		best.strength = bestScore
	end
	return best, bestScore
end

function Perception.HearNoise(self: any, cue: NoiseCue): boolean
	local now = os.clock()
	local kind = cue.kind or "Unknown"
	local source = sourceKey(kind, cue.position)
	local playerKey = string.format("%d:%s", cue.player.UserId, kind)
	if now - (self.sourceHeardAt[source] or -math.huge) < Stimulus.SourceCooldown
		or now - (self.playerHeardAt[playerKey] or -math.huge) < Stimulus.PlayerCooldown
	then
		return false
	end

	local profile = cue.kind and Config.Hearing[cue.kind]
	local angle = math.random() * math.pi * 2
	local radius = math.random() * Config.NoisePositionUncertainty
	local heard: InvestigationCue = {
		kind = "sound",
		player = cue.player,
		position = cue.position + Vector3.new(math.cos(angle) * radius, 0, math.sin(angle) * radius),
		strength = 0,
		timestamp = cue.timestamp,
		expiresAt = cue.timestamp + Stimulus.TtlSeconds,
		global = cue.global,
		linger = cue.linger,
		noiseKind = cue.kind,
		loudness = if profile then profile.loudness else Stimulus.UnknownLoudness,
		reach = self.profile.HearingRange * cue.strength,
	}
	local score = self:_ScoreNoise(heard, now)
	if score < Stimulus.HearingFloor then
		return false
	end

	self.sourceHeardAt[source] = now
	self.playerHeardAt[playerKey] = now
	heard.strength = score
	table.insert(self.noiseQueue, heard)
	self:_PruneNoise(now)
	Diagnostics.Record("contactAccepted", {
		kind = "sound",
		userId = cue.player.UserId,
		position = heard.position,
	})
	return true
end

function Perception.GetNoiseCue(self: any, threshold: number?): InvestigationCue?
	local cue, score = self:_BestNoise(os.clock())
	if cue and score >= (threshold or Stimulus.InterruptIdle) then
		return cue
	end
	return nil
end

-- Whether a heard noise should pull Joe off the cue he is already walking to. Without the travel
-- and time gates, two noises on either side of him make him pivot on the spot forever.
function Perception.ShouldReanchor(self: any, current: InvestigationCue, startedAt: number, travelled: number): boolean
	local now = os.clock()
	if now - self.lastReanchorAt < Stimulus.ReactCooldown then
		return false
	end
	if travelled < Stimulus.MinTravelBeforeSwitch and now - startedAt < Stimulus.MinSecondsBeforeSwitch then
		return false
	end
	local best, score = self:_BestNoise(now)
	if not best or best == current or score < Stimulus.InterruptAlert then
		return false
	end
	local currentScore = if current.kind == "sound" then self:_ScoreNoise(current, now) else 1
	return score >= currentScore * Stimulus.OutrankFactor
end

-- Joe knows who hurt him: their suspicion jumps and he gets a glimpse to walk to.
function Perception.Provoke(self: any, player: Player, position: Vector3, suspicion: number)
	local record: SightRecord? = self.sightRecords[player]
	if record then
		record.confidence = math.max(record.confidence, suspicion)
		record.lastSeenAt = os.clock()
	end
	local now = os.clock()
	self.visualCue = {
		kind = "visual",
		player = player,
		position = position,
		strength = 1,
		timestamp = now,
		expiresAt = now + Config.VisionInvestigationDuration * 3,
	}
end

function Perception.SetOnEdge(self: any, seconds: number)
	self.onEdgeUntil = os.clock() + seconds
end

function Perception.MarkReanchor(self: any)
	self.lastReanchorAt = os.clock()
end

function Perception.GetInvestigationCue(self: any, noiseThreshold: number?): InvestigationCue?
	local now = os.clock()
	local visualCue: InvestigationCue? = self.visualCue
	if visualCue and now > visualCue.expiresAt then
		self.visualCue = nil
		visualCue = nil
	end
	local noiseCue: InvestigationCue? = self:GetNoiseCue(noiseThreshold)
	if visualCue and noiseCue then
		return visualCue.timestamp >= noiseCue.timestamp and visualCue or noiseCue
	end
	return visualCue or noiseCue or self:_GetChangeCue(now)
end

function Perception._GetChangeCue(self: any, now: number): InvestigationCue?
	local changeCue: InvestigationCue? = self.changeCue
	if changeCue and now > changeCue.expiresAt then
		self.changeCue = nil
		return nil
	end
	return if self.targetPlayer == nil then changeCue else nil
end

function Perception.ConsumeInvestigationCue(self: any): InvestigationCue?
	local cue = self:GetInvestigationCue()
	if cue == self.visualCue then
		self.visualCue = nil
	elseif cue and cue.kind == "sound" then
		local index = table.find(self.noiseQueue, cue)
		if index then
			table.remove(self.noiseQueue, index)
		end
		self.noiseCue = nil
	elseif cue == self.changeCue then
		self.changeCue = nil
	end
	return cue
end

function Perception.ClearCues(self: any)
	self.visualCue = nil
	self.noiseCue = nil
	table.clear(self.noiseQueue)
	table.clear(self.sourceHeardAt)
	table.clear(self.playerHeardAt)
	self.lastReanchorAt = -math.huge
	self.onEdgeUntil = -math.huge
	self.changeCue = nil
end

function Perception.SetVisionExclusions(self: any, exclusions: {Instance})
	self.extraExclusions = table.clone(exclusions)
end

function Perception.Destroy(self: any)
	self:ForgetTarget()
	self.noiseCue = nil
	table.clear(self.noiseQueue)
	self.visualCue = nil
	self.changeCue = nil
	self.changes:Destroy()
	table.clear(self.sightRecords)
	table.clear(self.extraExclusions)
end

return Perception
