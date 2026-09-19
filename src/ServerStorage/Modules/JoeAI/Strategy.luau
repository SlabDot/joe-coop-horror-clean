--!strict
--!optimize 2

-- // Roblox Services

local Workspace = game:GetService("Workspace")

-- // Imports

local Config = require(script.Parent.Config)
local Diagnostics = require(script.Parent.Diagnostics)
local Types = require(script.Parent.Types)

-- // Types

type DifficultyProfile = Types.DifficultyProfile
type Evidence = Types.Evidence
type StrategicIntent = Types.StrategicIntent
type TargetSnapshot = Types.TargetSnapshot

type PlayerRecord = {
	lastPosition: Vector3,
	lastActiveAt: number,
	lastSeenAt: number,
	lastHeardAt: number,
	lastPressuredAt: number,
	sectorId: string?,
	territoryBand: string?,
	readyAtByArea: {[string]: number},
	pressuredAtByArea: {[string]: number},
	unreachableUntilByArea: {[string]: number},
}

type Area = {
	environment: string,
	floor: string,
	cellX: number,
	cellZ: number,
	center: Vector3,
}

type StrategicGroup = {
	id: number,
	players: {Player},
	snapshots: {TargetSnapshot},
	area: Area,
	sectorId: string,
	territoryBand: string,
	activeFraction: number,
	lastSeenAt: number,
	lastHeardAt: number,
	leastPressuredAt: number,
	unreachableUntil: number,
	createdAt: number,
	jitter: number,
}

-- // Constants

local SECTOR_PRIORITY = table.freeze({"north", "east", "south", "west"})

-- // Main

local Strategy = {}
Strategy.__index = Strategy

-- // Local Methods

local function getFloor(position: Vector3): string
	local boundaries = Config.StrategicFloorBoundaries
	if position.Y < boundaries[1] then
		return "basement"
	end
	if position.Y < boundaries[2] then
		return "ground"
	end
	if position.Y < boundaries[3] then
		return "middle"
	end
	return "upper"
end

local function getOverlap(left: StrategicGroup, rightPlayers: {Player}): number
	local overlap = 0
	for _, player in rightPlayers do
		if table.find(left.players, player) then
			overlap += 1
		end
	end
	return overlap
end

local function getGroupCenter(snapshots: {TargetSnapshot}): Vector3
	local center = Vector3.zero
	for _, snapshot in snapshots do
		center += snapshot.position
	end
	return center / #snapshots
end

local function getTerritoryBand(position: Vector3): string
	local center = Config.StrategicSectorCenter
	local offset = position - center
	local distance = Vector3.new(offset.X, 0, offset.Z).Magnitude
	if distance <= Config.StrategicCoreRadius then
		return "core"
	end
	if distance <= Config.StrategicOuterRadius then
		return "outer"
	end
	return "beyond"
end

local function getReachabilityKey(environment: string, floor: string, sectorId: string): string
	return table.concat({environment, floor, sectorId}, ":")
end

local function getActive(record: PlayerRecord, now: number): boolean
	return now - record.lastActiveAt <= Config.StrategicInactiveDuration
end

local function getEvidence(group: StrategicGroup, now: number): (Evidence, number)
	local seenAge = now - group.lastSeenAt
	local heardAge = now - group.lastHeardAt
	if seenAge <= Config.StrategicEvidenceSightDuration and seenAge <= heardAge then
		return "seen", seenAge
	end
	if heardAge <= Config.StrategicEvidenceHearingDuration then
		return "heard", heardAge
	end
	return "none", math.huge
end

local function getGroupSector(players: {Player}, records: {[Player]: PlayerRecord}, environment: string): string
	if environment == "indoor" then
		return "indoor"
	end
	local counts: {[string]: number} = {}
	for _, player in players do
		local sectorId = records[player].sectorId or "north"
		counts[sectorId] = (counts[sectorId] or 0) + 1
	end
	local selected = "north"
	local bestCount = -1
	for _, sectorId in SECTOR_PRIORITY do
		local count = counts[sectorId] or 0
		if count > bestCount then
			selected = sectorId
			bestCount = count
		end
	end
	return selected
end

local function getSegmentDistance(point: Vector3, startPosition: Vector3, endPosition: Vector3): number
	local segment = endPosition - startPosition
	local lengthSquared = segment:Dot(segment)
	if lengthSquared <= 0.01 then
		return (point - startPosition).Magnitude
	end
	local alpha = math.clamp((point - startPosition):Dot(segment) / lengthSquared, 0, 1)
	return (point - (startPosition + segment * alpha)).Magnitude
end

-- // Public Methods

function Strategy.new(registry: any, profile: DifficultyProfile, routeNetwork: any): any
	local configuredSeed = Diagnostics.GetSeed()
	return setmetatable({
		registry = registry,
		profile = profile,
		routeNetwork = routeNetwork,
		playerRecords = {},
		groups = {},
		currentGroupId = nil,
		focusStartedAt = 0,
		updateAccumulator = profile.StrategicUpdateInterval,
		nextGroupId = 1,
		random = configuredSeed and Random.new(configuredSeed) or Random.new(),
	}, Strategy)
end

function Strategy.ClassifyArea(self: any, position: Vector3): Area
	local filters: {Instance} = {}
	local house = Workspace:FindFirstChild("House")
	local roof = Workspace:FindFirstChild("Roof")
	if house then
		table.insert(filters, house)
	end
	if roof then
		table.insert(filters, roof)
	end

	local indoors = false
	if #filters > 0 then
		local params = RaycastParams.new()
		params.FilterType = Enum.RaycastFilterType.Include
		params.FilterDescendantsInstances = filters
		indoors = Workspace:Raycast(
			position + Vector3.new(0, 2, 0),
			Vector3.new(0, Config.StrategicIndoorRayHeight, 0),
			params
		) ~= nil
	end

	local cellSize = Config.StrategicCellSize
	local cellX = math.floor(position.X / cellSize + 0.5)
	local cellZ = math.floor(position.Z / cellSize + 0.5)
	return {
		environment = indoors and "indoor" or "outdoor",
		floor = indoors and getFloor(position) or "outside",
		cellX = cellX,
		cellZ = cellZ,
		center = Vector3.new(cellX * cellSize, position.Y, cellZ * cellSize),
	}
end

function Strategy.UpdatePlayerRecords(self: any, snapshots: {TargetSnapshot}, now: number)
	local present: {[Player]: boolean} = {}
	for _, player in self.registry:GetPlayers() do
		present[player] = true
	end

	for _, snapshot in snapshots do
		local player = snapshot.player
		local record: PlayerRecord? = self.playerRecords[player]
		if not record then
			record = {
				lastPosition = snapshot.position,
				lastActiveAt = now,
				lastSeenAt = -math.huge,
				lastHeardAt = -math.huge,
				lastPressuredAt = now,
				sectorId = nil,
				territoryBand = nil,
				readyAtByArea = {},
				pressuredAtByArea = {},
				unreachableUntilByArea = {},
			}
			self.playerRecords[player] = record
		elseif (snapshot.position - record.lastPosition).Magnitude >= Config.StrategicMovementThreshold then
			record.lastPosition = snapshot.position
			record.lastActiveAt = now
		end

		local area = self:ClassifyArea(snapshot.position)
		if area.environment == "outdoor" then
			record.sectorId = self.routeNetwork:GetSector(snapshot.position, record.sectorId)
			record.territoryBand = getTerritoryBand(snapshot.position)
		else
			record.sectorId = "indoor"
			record.territoryBand = "core"
		end
	end

	for player in self.playerRecords do
		if not present[player] then
			self.playerRecords[player] = nil
		end
	end
end

function Strategy.BuildGroups(self: any, snapshots: {TargetSnapshot}, now: number)
	local previousGroups: {StrategicGroup} = self.groups
	local assigned: {[Player]: boolean} = {}
	local clusters: {{TargetSnapshot}} = {}
	local areas: {[Player]: Area} = {}
	for _, snapshot in snapshots do
		areas[snapshot.player] = self:ClassifyArea(snapshot.position)
	end

	for _, seed in snapshots do
		if assigned[seed.player] then
			continue
		end

		local cluster = {seed}
		assigned[seed.player] = true
		local index = 1
		while index <= #cluster do
			local current = cluster[index]
			local currentArea = areas[current.player]
			for _, candidate in snapshots do
				if assigned[candidate.player] then
					continue
				end
				local candidateArea = areas[candidate.player]
				local adjacentCell = math.abs(currentArea.cellX - candidateArea.cellX)
					+ math.abs(currentArea.cellZ - candidateArea.cellZ) <= 1
				if currentArea.environment == candidateArea.environment
					and currentArea.floor == candidateArea.floor
					and (
						(current.position - candidate.position).Magnitude <= Config.StrategicGroupMergeDistance
						or adjacentCell
					)
				then
					assigned[candidate.player] = true
					table.insert(cluster, candidate)
				end
			end
			index += 1
		end
		table.insert(clusters, cluster)
	end

	local groups: {StrategicGroup} = {}
	local usedPrevious: {[number]: boolean} = {}
	for _, cluster in clusters do
		local players: {Player} = {}
		for _, snapshot in cluster do
			table.insert(players, snapshot.player)
		end

		local matched: StrategicGroup? = nil
		local bestOverlap = 0
		for _, previous in previousGroups do
			if usedPrevious[previous.id] then
				continue
			end
			local overlap = getOverlap(previous, players)
			if overlap > bestOverlap then
				bestOverlap = overlap
				matched = previous
			end
		end

		local groupId: number
		local unreachableUntil = 0
		local createdAt = now
		if matched then
			groupId = matched.id
			createdAt = matched.createdAt
			usedPrevious[groupId] = true
		else
			groupId = self.nextGroupId
			self.nextGroupId += 1
		end

		local exactCenter = getGroupCenter(cluster)
		local area = self:ClassifyArea(exactCenter)
		local memberArea = areas[cluster[1].player]
		area.environment = memberArea.environment
		area.floor = memberArea.floor
		local sectorId = getGroupSector(players, self.playerRecords, area.environment)
		local reachabilityKey = getReachabilityKey(area.environment, area.floor, sectorId)
		local territoryCounts: {[string]: number} = {}
		local activeCount = 0
		local lastSeenAt = -math.huge
		local lastHeardAt = -math.huge
		local leastPressuredAt = now
		for _, player in players do
			local record: PlayerRecord = self.playerRecords[player]
			unreachableUntil = math.max(
				unreachableUntil,
				record.unreachableUntilByArea[reachabilityKey] or 0
			)
			local band = record.territoryBand or "core"
			territoryCounts[band] = (territoryCounts[band] or 0) + 1
			if getActive(record, now) then
				activeCount += 1
			end
			lastSeenAt = math.max(lastSeenAt, record.lastSeenAt)
			lastHeardAt = math.max(lastHeardAt, record.lastHeardAt)
			leastPressuredAt = math.min(leastPressuredAt, record.lastPressuredAt)
		end

		local territoryBand = "core"
		if (territoryCounts.beyond or 0) > 0 then
			territoryBand = "beyond"
		elseif (territoryCounts.outer or 0) > (territoryCounts.core or 0) then
			territoryBand = "outer"
		end

		table.insert(groups, {
			id = groupId,
			players = players,
			snapshots = cluster,
			area = area,
			sectorId = sectorId,
			territoryBand = territoryBand,
			activeFraction = activeCount / #players,
			lastSeenAt = lastSeenAt,
			lastHeardAt = lastHeardAt,
			leastPressuredAt = leastPressuredAt,
			unreachableUntil = unreachableUntil,
			createdAt = createdAt,
			jitter = self.random:NextNumber(-Config.StrategicScoreJitter, Config.StrategicScoreJitter),
		})
	end
	self.groups = groups

	if Diagnostics.IsEnabled() then
		local summary = {}
		for _, group in groups do
			local memberUserIds = {}
			for _, player in group.players do
				table.insert(memberUserIds, player.UserId)
			end
			table.insert(summary, {
				id = group.id,
				sector = group.sectorId,
				territoryBand = group.territoryBand,
				memberUserIds = memberUserIds,
			})
		end
		Diagnostics.Record("groupBuilt", {groupCount = #groups, groups = summary})
	end
end

function Strategy.GetGroup(self: any, groupId: number?): StrategicGroup?
	if not groupId then
		return nil
	end
	for _, group in self.groups do
		if group.id == groupId then
			return group
		end
	end
	return nil
end

function Strategy.GetCurrentGroup(self: any): StrategicGroup?
	return self:GetGroup(self.currentGroupId)
end

function Strategy.GetGroups(self: any): {StrategicGroup}
	return self.groups
end

function Strategy.GetGroupForPlayer(self: any, player: Player): StrategicGroup?
	for _, group in self.groups do
		if table.find(group.players, player) then
			return group
		end
	end
	return nil
end

function Strategy.GetMemberUserIds(self: any, groupId: number): {number}
	local group = self:GetGroup(groupId)
	local result: {number} = {}
	if group then
		for _, player in group.players do
			table.insert(result, player.UserId)
		end
	end
	return result
end

function Strategy.GetPressureKey(self: any, group: StrategicGroup): string
	if group.area.environment == "outdoor" then
		return "outdoor:" .. group.sectorId
	end
	return "indoor"
end

function Strategy.GetReadyAt(self: any, record: PlayerRecord, group: StrategicGroup, now: number): number
	local key = getReachabilityKey(group.area.environment, group.area.floor, group.sectorId)
	local readyAt = record.readyAtByArea[key]
	if readyAt then
		return readyAt
	end
	local minimum = self.profile.SilentCoreDelayMinimum
	local maximum = self.profile.SilentCoreDelayMaximum
	if group.territoryBand == "beyond" then
		minimum = self.profile.SilentOutskirtsDelayMinimum
		maximum = self.profile.SilentOutskirtsDelayMaximum
	end
	readyAt = now + self.random:NextNumber(minimum, maximum)
	record.readyAtByArea[key] = readyAt
	return readyAt
end

function Strategy.IsGroupPressureEligible(self: any, group: StrategicGroup, now: number): boolean
	if now < group.unreachableUntil then
		return false
	end
	local evidence = getEvidence(group, now)
	local key = self:GetPressureKey(group)
	local reachabilityKey = getReachabilityKey(group.area.environment, group.area.floor, group.sectorId)
	for _, player in group.players do
		local record: PlayerRecord? = self.playerRecords[player]
		if not record or now < (record.unreachableUntilByArea[reachabilityKey] or 0) then
			return false
		end
		if evidence == "none" and now < self:GetReadyAt(record, group, now) then
			return false
		end
		local cooldown = getActive(record, now)
			and self.profile.ActivePressureCooldown
			or self.profile.InactivePressureCooldown
		if now - (record.pressuredAtByArea[key] or -math.huge) < cooldown then
			return false
		end
	end
	return true
end

function Strategy.GetIntentForGroup(self: any, group: StrategicGroup, now: number): StrategicIntent
	local memberUserIds: {number} = {}
	for _, player in group.players do
		table.insert(memberUserIds, player.UserId)
	end
	local evidence, evidenceAge = getEvidence(group, now)
	return {
		groupId = group.id,
		memberUserIds = memberUserIds,
		environment = group.area.environment,
		floor = group.area.floor,
		sectorId = group.sectorId,
		territoryBand = group.territoryBand,
		activeFraction = group.activeFraction,
		evidence = evidence,
		evidenceAge = evidenceAge,
		outskirts = group.territoryBand == "beyond",
		pressureEligible = self:IsGroupPressureEligible(group, now),
	}
end

function Strategy.GetCurrentIntent(self: any): StrategicIntent?
	local group = self:GetCurrentGroup()
	return group and self:GetIntentForGroup(group, os.clock()) or nil
end

function Strategy.GetIntentForPlayer(self: any, player: Player): StrategicIntent?
	local group = self:GetGroupForPlayer(player)
	return group and self:GetIntentForGroup(group, os.clock()) or nil
end

function Strategy.ScoreGroup(self: any, group: StrategicGroup, joePosition: Vector3, now: number): number
	local neglect = now - group.leastPressuredAt
	local score = math.clamp(neglect / self.profile.MaximumGroupNeglectDuration, 0, 2) * 4
	score += group.activeFraction * 1.5
	score += math.min(math.log(#group.players + 1) * 0.3, 0.6)

	local anchor = self.routeNetwork:GetGateway(group.sectorId)
	if group.area.environment == "indoor" then
		local routeId = group.area.floor == "ground" and "IndoorGround" or "IndoorMiddle"
		anchor = self.routeNetwork:GetRoute(routeId)[1]
	end
	if anchor then
		score -= math.clamp((joePosition - anchor.position).Magnitude / Config.StrategicDistanceScale, 0, 2) * 1.25
	end

	if now - group.lastSeenAt <= Config.StrategicRecentSeenDuration then
		score += 2
	end
	if now - group.lastHeardAt <= Config.StrategicRecentHeardDuration then
		score += 1
	end
	if now < group.unreachableUntil then
		score -= 3
	end
	if group.id == self.currentGroupId then
		local focusedFor = now - self.focusStartedAt
		score += focusedFor < self.profile.MaximumGroupFocusDuration and 0.75 or -0.75
	end

	-- // onyx: for later

	return score + group.jitter
end

function Strategy.SelectGroup(self: any, joePosition: Vector3, now: number): StrategicGroup?
	if #self.groups == 0 then
		self.currentGroupId = nil
		return nil
	end

	local current = self:GetCurrentGroup()
	local scores: {[number]: number} = {}
	local bestEligible: StrategicGroup? = nil
	local bestEligibleScore = -math.huge
	local bestAny: StrategicGroup? = nil
	local bestAnyScore = -math.huge
	local overdue: StrategicGroup? = nil
	local overdueAge = -math.huge

	for _, group in self.groups do
		local score = self:ScoreGroup(group, joePosition, now)
		scores[group.id] = score
		if score > bestAnyScore then
			bestAny = group
			bestAnyScore = score
		end
		if self:IsGroupPressureEligible(group, now) then
			if score > bestEligibleScore then
				bestEligible = group
				bestEligibleScore = score
			end
			local age = now - group.leastPressuredAt
			if age >= self.profile.MaximumGroupNeglectDuration and age > overdueAge then
				overdue = group
				overdueAge = age
			end
		end
	end

	local selected = overdue or bestEligible or bestAny
	if current and now - self.focusStartedAt >= self.profile.MaximumGroupFocusDuration then
		local alternate: StrategicGroup? = nil
		local alternateScore = -math.huge
		for _, group in self.groups do
			if group.id ~= current.id
				and self:IsGroupPressureEligible(group, now)
				and (scores[group.id] or -math.huge) > alternateScore
			then
				alternate = group
				alternateScore = scores[group.id]
			end
		end
		if alternate and (not overdue or overdue.id == current.id) then
			selected = alternate
		end
	end
	if not selected then
		return current
	end

	local shouldSwitch = current == nil or now < current.unreachableUntil
	if current and selected.id ~= current.id and not shouldSwitch then
		local selectedEligible = self:IsGroupPressureEligible(selected, now)
		local focusedFor = now - self.focusStartedAt
		if focusedFor >= self.profile.MaximumGroupFocusDuration and selectedEligible then
			shouldSwitch = true
		elseif overdue and overdue.id == selected.id then
			shouldSwitch = true
		elseif focusedFor >= self.profile.MinimumGroupFocusDuration and selectedEligible then
			shouldSwitch = (scores[selected.id] or -math.huge)
				>= (scores[current.id] or -math.huge) + self.profile.GroupSwitchMargin
		end
	end

	if shouldSwitch or not current then
		local previousId = self.currentGroupId
		self.currentGroupId = selected.id
		self.focusStartedAt = now
		Diagnostics.Record("groupSelected", {
			previousGroupId = previousId,
			groupId = selected.id,
			sector = selected.sectorId,
			scores = scores,
			reason = overdue and overdue.id == selected.id and "neglect" or "score",
		})
		return selected
	end
	return current
end

function Strategy.Update(self: any, deltaTime: number, joePosition: Vector3): StrategicIntent?
	self.updateAccumulator += deltaTime
	if self.updateAccumulator < self.profile.StrategicUpdateInterval then
		return self:GetCurrentIntent()
	end
	self.updateAccumulator = 0

	local now = os.clock()
	local snapshots: {TargetSnapshot} = self.registry:GetSnapshots()
	self:UpdatePlayerRecords(snapshots, now)
	self:BuildGroups(snapshots, now)
	local group = self:SelectGroup(joePosition, now)
	return group and self:GetIntentForGroup(group, now) or nil
end

function Strategy.RecordSeen(self: any, player: Player)
	local now = os.clock()
	local record: PlayerRecord? = self.playerRecords[player]
	if not record then
		local snapshot = self.registry:GetSnapshot(player)
		if snapshot then
			self:UpdatePlayerRecords({snapshot}, now)
			record = self.playerRecords[player]
		end
	end
	if record then
		record.lastSeenAt = now
	end
end

function Strategy.RecordHeard(self: any, player: Player)
	local now = os.clock()
	local record: PlayerRecord? = self.playerRecords[player]
	if not record then
		local snapshot = self.registry:GetSnapshot(player)
		if snapshot then
			self:UpdatePlayerRecords({snapshot}, now)
			record = self.playerRecords[player]
		end
	end
	if record then
		record.lastHeardAt = now
	end
end

function Strategy.RecordPressure(
	self: any,
	groupId: number,
	sectorId: string,
	memberUserIds: {number}
)
	local group = self:GetGroup(groupId)
	local now = os.clock()
	local charged: {[number]: boolean} = {}
	for _, userId in memberUserIds do
		charged[userId] = true
	end

	local chargedUserIds: {number} = {}
	for player, record in self.playerRecords do
		if not charged[player.UserId] then
			continue
		end
		local activeGroup = self:GetGroupForPlayer(player)
		if not activeGroup or activeGroup.id ~= groupId or activeGroup.sectorId ~= sectorId then
			continue
		end
		local key = self:GetPressureKey(activeGroup)
		record.pressuredAtByArea[key] = now
		record.lastPressuredAt = now
		table.insert(chargedUserIds, player.UserId)
	end
	if group and #chargedUserIds > 0 then
		group.leastPressuredAt = now
	end
	Diagnostics.Record("pressureRecorded", {
		groupId = groupId,
		sector = sectorId,
		memberUserIds = chargedUserIds,
	})
end

function Strategy.SetGroupUnreachable(self: any, groupId: number?, duration: number?)
	local group = self:GetGroup(groupId)
	if not group then
		return
	end
	local unreachableUntil = os.clock() + (duration or self.profile.FailedAreaCooldown)
	local key = getReachabilityKey(group.area.environment, group.area.floor, group.sectorId)
	group.unreachableUntil = math.max(group.unreachableUntil, unreachableUntil)
	for _, player in group.players do
		local record: PlayerRecord? = self.playerRecords[player]
		if record then
			record.unreachableUntilByArea[key] = math.max(
				record.unreachableUntilByArea[key] or 0,
				unreachableUntil
			)
		end
	end
end

function Strategy.RecordFailure(self: any, groupId: number?)
	self:SetGroupUnreachable(groupId, self.profile.FailedAreaCooldown)
end

function Strategy.HasOverdueAlternate(self: any, groupId: number): boolean
	local now = os.clock()
	for _, group in self.groups do
		if group.id ~= groupId
			and self:IsGroupPressureEligible(group, now)
			and now - group.leastPressuredAt >= self.profile.MaximumGroupNeglectDuration
		then
			return true
		end
	end
	return false
end

function Strategy.IsOnlyEligibleOutdoorGroup(self: any, groupId: number): boolean
	local group = self:GetGroup(groupId)
	if not group or group.area.environment ~= "outdoor" or #self.groups ~= 1 then
		return false
	end
	return not self:HasOverdueAlternate(groupId)
end

function Strategy.ValidateFixedRoute(self: any, destination: Vector3, waypoints: {any}?): boolean
	for _, snapshot in self.registry:GetSnapshots() do
		if (snapshot.position - destination).Magnitude < Config.StrategicDestinationClearance then
			return false
		end
		if waypoints then
			for _, waypoint in waypoints do
				local position = waypoint.Position or waypoint.position
				if typeof(position) == "Vector3"
					and (snapshot.position - position).Magnitude < Config.StrategicPathClearance
				then
					return false
				end
			end
		end
	end
	return true
end

function Strategy.ValidateStrategicProgress(
	self: any,
	origin: Vector3,
	destination: Vector3,
	finalDestination: Vector3?
): boolean
	local fixedDestination = finalDestination or destination
	for _, snapshot in self.registry:GetSnapshots() do
		if (snapshot.position - fixedDestination).Magnitude < Config.StrategicDestinationClearance
			or (snapshot.position - origin).Magnitude < Config.StrategicPathClearance
			or getSegmentDistance(snapshot.position, origin, destination) < Config.StrategicPathClearance
		then
			return false
		end
	end
	return true
end

function Strategy.ValidateRetreat(
	self: any,
	groupId: number,
	destination: Vector3,
	waypoints: {any}?,
	origin: Vector3?,
	progressDestination: Vector3?
): boolean
	local group = self:GetGroup(groupId)
	local snapshots: {TargetSnapshot} = self.registry:GetSnapshots()
	for _, snapshot in snapshots do
		local destinationDistance = (snapshot.position - destination).Magnitude
		local requiredDistance = group and table.find(group.players, snapshot.player)
			and Config.StrategicRetreatDistance
			or Config.StrategicDestinationClearance
		if destinationDistance < requiredDistance then
			return false
		end

		if origin then
			local segmentDestination = progressDestination or destination
			local originDistance = (snapshot.position - origin).Magnitude
			local progressDistance = (snapshot.position - segmentDestination).Magnitude
			if originDistance >= Config.StrategicPathClearance then
				if getSegmentDistance(snapshot.position, origin, segmentDestination)
					< Config.StrategicPathClearance
				then
					return false
				end
			elseif progressDistance + 1 < originDistance
				or (segmentDestination - origin):Dot(origin - snapshot.position) < 0
			then
				return false
			end
		end

		if waypoints then
			local previousDistance: number? = nil
			for _, waypoint in waypoints do
				local position = waypoint.Position or waypoint.position
				if typeof(position) ~= "Vector3" then
					continue
				end
				local distance = (snapshot.position - position).Magnitude
				if previousDistance
					and previousDistance < Config.StrategicPathClearance
					and distance + 1 < previousDistance
				then
					return false
				end
				if previousDistance
					and previousDistance >= Config.StrategicPathClearance
					and distance < Config.StrategicPathClearance
				then
					return false
				end
				previousDistance = distance
			end
		end
	end
	return true
end

function Strategy.Destroy(self: any)
	table.clear(self.playerRecords)
	table.clear(self.groups)
	self.currentGroupId = nil
end

return Strategy
