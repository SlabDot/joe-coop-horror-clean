--!strict
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ServerScriptService = game:GetService("ServerScriptService")
local Workspace = game:GetService("Workspace")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local BreathGame = require(ReplicatedStorage.Shared.Util.BreathGame)
local Janitor = require(ReplicatedStorage.Packages.Janitor)
local HidingDoors = require(ServerScriptService.Modules.HidingDoors)
local PacketGuard = require(ServerScriptService.Modules.PacketGuard)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local JoeConfig = require(ReplicatedStorage.Shared.Config.JoeConfig)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local Maps = require(ReplicatedStorage.Shared.Util.Maps)

local HideEnter = Packet("HideEnter")
local HideExit = Packet("HideExit")
local HidePeek = Packet("HidePeek")
local HideState = Packet("HideState")
local RequestHideState = Packet("RequestHideState")
local BreathCheck = Packet("BreathCheck")
local BreathInput = Packet("BreathInput")
local BreathResult = Packet("BreathResult")

local SPOT_TAG = "JoeHidingSpot"
-- Matches CraftedItemService: the client fires on its own frame, so the server's copy of the
-- character is a little behind where the player saw themselves.
local REACH_SLACK = GameConfig.Interaction.ReachSlack
local FLAT = Vector3.new(1, 0, 1)
local REVEAL_TICK = 0.2
local MIN_FACING_SPAN = 0.5

type Spot = {
	id: string,
	model: Model,
	enter: BasePart,
	exit: BasePart,
	facing: Vector3,
	capacity: number,
	peekAllowed: boolean,
}

type Occupancy = {
	spot: Spot,
	seen: boolean,
	peeking: boolean,
	janitor: any,
}

type Breathing = {
	state: BreathGame.State,
	holding: boolean,
	inputs: number,
	windowStart: number,
}

local HidingService = {}

local log = Log.new("HidingService")
local spots: { [string]: Spot } = {}
local occupants: { [string]: { Player } } = {}
local hiding: { [Player]: Occupancy } = {}
local lastLeft: { [Player]: number } = {}
local stepping: { [Player]: boolean } = {}
local breathing: { [Player]: Breathing } = {}

local function rootOf(player: Player): BasePart?
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	return if root and root:IsA("BasePart") then root else nil
end

local function pushState(player: Player)
	local entry = hiding[player]
	if not player.Parent then
		return
	end
	HideState:FireClient(player, {
		uid = if entry then entry.spot.id else nil,
		seen = entry ~= nil and entry.seen,
		peeking = entry ~= nil and entry.peeking,
		peekAllowed = entry ~= nil and entry.spot.peekAllowed,
	})
end

-- Facing comes from the spot's own layout (inside toward the way out), never from how the authored
-- parts happen to be rotated, so a turned or cloned locker still looks out through its door.
local function facingOf(enter: BasePart, exit: BasePart): Vector3
	local flat = (exit.Position - enter.Position) * FLAT
	if flat.Magnitude < MIN_FACING_SPAN then
		flat = enter.CFrame.LookVector * FLAT
	end
	return if flat.Magnitude > 1e-3 then flat.Unit else -Vector3.zAxis
end

local function readSpot(model: Instance): Spot?
	if not model:IsA("Model") then
		return nil
	end
	local id = model:GetAttribute("SpotId")
	local enter = model:FindFirstChild("EnterPoint")
	local exit = model:FindFirstChild("ExitPoint")
	if type(id) ~= "string" or id == "" then
		log:Warn("%s has no SpotId; ignored", model:GetFullName())
		return nil
	end
	if not (enter and enter:IsA("BasePart") and exit and exit:IsA("BasePart")) then
		log:Warn("hiding spot '%s' needs EnterPoint and ExitPoint parts; ignored", id)
		return nil
	end

	local capacity = model:GetAttribute("Capacity")
	return {
		id = id,
		model = model,
		enter = enter,
		exit = exit,
		facing = facingOf(enter, exit),
		capacity = if type(capacity) == "number" then math.max(1, capacity) else 1,
		peekAllowed = model:GetAttribute("PeekAllowed") == true,
	}
end

-- The house is rebuilt per round, so the spot table is too.
local function indexSpots()
	table.clear(spots)
	table.clear(occupants)
	for _, model in Maps.Tagged(SPOT_TAG) do
		local spot = readSpot(model)
		if spot then
			if spots[spot.id] then
				log:Warn("duplicate SpotId '%s'; the later one is ignored", spot.id)
			else
				spots[spot.id] = spot
				occupants[spot.id] = {}
				HidingDoors.Track(spot.model, spot.enter.Position, spot.exit.Position)
			end
		end
	end
	log:Info("indexed %d hiding spots", #Maps.Tagged(SPOT_TAG))
end

-- Watching a player climb into a wardrobe and then losing them is the one thing that would make
-- Joe look stupid, so an entry he had eyes on stays targetable: he walks over and opens it.
local function joeSawEntry(spot: Spot, character: Model): boolean
	local JoeService = Loader.JoeService
	local joe = JoeService and JoeService:Model()
	if not joe or not JoeService:IsHunting() then
		return false
	end

	local joeRoot = joe:FindFirstChild("HumanoidRootPart")
	if not (joeRoot and joeRoot:IsA("BasePart")) then
		return false
	end

	local delta = spot.enter.Position - joeRoot.Position
	if delta.Magnitude > JoeConfig.Hiding.SeenRadius then
		return false
	end

	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { joe, character, spot.model }
	return Workspace:Raycast(joeRoot.Position, delta, params) == nil
end

local function seat(player: Player, position: Vector3, facing: Vector3, anchored: boolean)
	local character = player.Character
	local root = rootOf(player)
	if not character or not root then
		return
	end
	character:PivotTo(CFrame.lookAt(position, position + facing))
	root.AssemblyLinearVelocity = Vector3.zero
	root.Anchored = anchored
end

function HidingService:IsHidden(player: Player): boolean
	return hiding[player] ~= nil
end

-- What perception asks: hidden, not watched in, and not leaning out.
function HidingService:IsConcealed(player: Player): boolean
	local entry = hiding[player]
	if not entry then
		return false
	end
	if entry.seen then
		return false
	end
	return not (entry.peeking and JoeConfig.Hiding.PeekExposes)
end

function HidingService:SpotOf(player: Player): string?
	local entry = hiding[player]
	return if entry then entry.spot.id else nil
end

function HidingService:Occupants(spotId: string): { Player }
	return occupants[spotId] or {}
end

-- Joe's search asks for the spots worth opening around a point.
function HidingService:SpotsNear(position: Vector3, radius: number): { string }
	local near: { string } = {}
	for id, spot in spots do
		if (spot.enter.Position - position).Magnitude <= radius then
			table.insert(near, id)
		end
	end
	return near
end

function HidingService:NearestSpot(position: Vector3, maxDistance: number): string?
	local bestId: string? = nil
	local best = maxDistance
	for id, spot in spots do
		local distance = (spot.enter.Position - position).Magnitude
		if distance <= best then
			best, bestId = distance, id
		end
	end
	return bestId
end

function HidingService:Leave(player: Player, reason: string?): boolean
	local entry = hiding[player]
	if not entry then
		return false
	end

	hiding[player] = nil
	stepping[player] = nil
	entry.janitor:Destroy()
	lastLeft[player] = os.clock()

	local list = occupants[entry.spot.id]
	if list then
		local index = table.find(list, player)
		if index then
			table.remove(list, index)
		end
	end
	HidingDoors.Swing(entry.spot.model, list ~= nil and #list > 0)

	seat(player, entry.spot.exit.Position, entry.spot.facing, false)
	pushState(player)
	GameEvents.PlayerHidden:Fire(player, entry.spot.id, false)
	log:Debug("%s left %s (%s)", player.Name, entry.spot.id, reason or "self")
	return true
end

function HidingService:Enter(player: Player, spotId: string, force: boolean?): boolean
	local RoundService = Loader.RoundService
	if not force and not (RoundService and RoundService:IsInRound(player)) then
		return false
	end
	if hiding[player] then
		return false
	end

	local left = lastLeft[player]
	if left and os.clock() - left < JoeConfig.Hiding.ReEnterCooldown then
		return false
	end

	local spot = spots[spotId]
	if not spot then
		return false
	end

	local list = occupants[spotId]
	if not list or #list >= spot.capacity then
		return false
	end

	local character = player.Character
	local root = rootOf(player)
	if not character or not root then
		return false
	end
	if (root.Position - spot.enter.Position).Magnitude > GameConfig.Interaction.Reach + REACH_SLACK then
		return false
	end

	local janitor = Janitor.new()
	janitor:Add(player.CharacterRemoving:Connect(function()
		self:Leave(player, "Respawned")
	end), "Disconnect")

	local entry: Occupancy = {
		spot = spot,
		seen = joeSawEntry(spot, character),
		peeking = false,
		janitor = janitor,
	}
	hiding[player] = entry
	table.insert(list, player)
	HidingDoors.Swing(spot.model, true)

	seat(player, spot.enter.Position, spot.facing, true)
	pushState(player)
	GameEvents.PlayerHidden:Fire(player, spot.id, true)
	log:Debug("%s entered %s (seen=%s)", player.Name, spot.id, tostring(entry.seen))
	return true
end

-- Joe opened the spot: everyone inside is out, and out in the open.
function HidingService:Reveal(spotId: string, reason: string?): { Player }
	local list = occupants[spotId]
	if not list then
		return {}
	end

	local revealed: { Player } = {}
	for _, player in table.clone(list) do
		table.insert(revealed, player)
		local entry = hiding[player]
		if entry then
			entry.seen = true
		end
		self:Leave(player, reason or "Revealed")
	end
	return revealed
end

-- Joe walked up to a spot he saw someone climb into: he opens it and they are out in front of him.
function HidingService:_revealSeen()
	local JoeService = Loader.JoeService
	local joe = JoeService and JoeService:Position()
	if not joe or not JoeService:IsHunting() then
		return
	end
	for _, entry in table.clone(hiding) do
		if entry.seen and (entry.spot.enter.Position - joe).Magnitude <= JoeConfig.Hiding.RevealRadius then
			self:Reveal(entry.spot.id, "JoeOpened")
		end
	end
end

function HidingService:SetPeeking(player: Player, peeking: boolean)
	local entry = hiding[player]
	if not entry or entry.peeking == peeking or stepping[player] then
		return
	end
	if peeking and not entry.spot.peekAllowed then
		return
	end
	entry.peeking = peeking
	HidingDoors.Peek(entry.spot.model, peeking)
	pushState(player)
end

-- The player's own way out: the doors swing wide first and they step out once they are open.
-- Anything that pulls them out sooner (Joe, the round ending) goes straight through Leave.
function HidingService:StepOut(player: Player)
	local entry = hiding[player]
	if not entry or stepping[player] then
		return
	end
	stepping[player] = true
	HidingDoors.Swing(entry.spot.model, false)
	task.delay(JoeConfig.Hiding.DoorOpenSeconds, function()
		if stepping[player] and hiding[player] == entry then
			self:Leave(player)
		end
	end)
end

-- Where Joe stands to check a spot (out in front of its door), the point he faces, and where he
-- comes in from when he has to be brought there.
function HidingService:CheckStand(spotId: string): (Vector3?, Vector3?, Vector3?)
	local spot = spots[spotId]
	if not spot then
		return nil, nil, nil
	end
	local Breath = JoeConfig.Breath
	local stand = spot.exit.Position + spot.facing * Breath.StandOffStuds
	return stand, spot.enter.Position, spot.exit.Position + spot.facing * Breath.ApproachStuds
end

-- Joe's search asks, at each waypoint, whether to check a spot near it and which one. He does not
-- know who is inside: the nearest spot he has not tried yet this search.
function HidingService:PickSpotToCheck(position: Vector3, skip: { [string]: boolean }): string?
	if math.random() >= JoeConfig.Search.CheckHidingSpotChance then
		return nil
	end
	local bestId: string? = nil
	local best = JoeConfig.Search.Radius
	for id, spot in spots do
		local distance = (spot.enter.Position - position).Magnitude
		if not skip[id] and distance <= best then
			best, bestId = distance, id
		end
	end
	return bestId
end

-- Runs one player's breath minigame from the inputs they send. True when Joe heard them.
local function holdBreath(player: Player, keepGoing: () -> boolean): boolean
	local session: Breathing = {
		state = BreathGame.new(math.random() * 1000),
		holding = false,
		inputs = 0,
		windowStart = os.clock(),
	}
	breathing[player] = session
	BreathCheck:FireClient(player, { seed = session.state.seed, seconds = JoeConfig.Breath.CheckSeconds })
	while hiding[player] and breathing[player] == session and keepGoing() do
		BreathGame.Step(session.state, session.holding, RunService.Heartbeat:Wait())
		if BreathGame.Heard(session.state) or BreathGame.Finished(session.state) then
			break
		end
	end
	if breathing[player] == session then
		breathing[player] = nil
	end
	return BreathGame.Heard(session.state)
end

-- Joe stands at a spot while everyone inside holds their breath. Anyone he hears is pulled out in
-- front of him. Yields until the check is over or keepGoing turns false.
function HidingService:CheckSpot(spotId: string, keepGoing: () -> boolean): { Player }
	local inside = table.clone(occupants[spotId] or {})
	local found: { Player } = {}
	local pending = #inside
	for _, player in inside do
		task.spawn(function()
			local heard = holdBreath(player, keepGoing)
			local entry = hiding[player]
			if heard and entry then
				entry.seen = true
				table.insert(found, player)
				self:Leave(player, "Heard")
			end
			if player.Parent then
				-- Cut short (Joe was called away, the player climbed out): nothing to announce.
				local cancelled = not heard and (not keepGoing() or hiding[player] == nil)
				BreathResult:FireClient(player, { heard = heard, cancelled = cancelled })
			end
			pending -= 1
		end)
	end

	local started = os.clock()
	while keepGoing() and (pending > 0 or os.clock() - started < JoeConfig.Breath.CheckSeconds) do
		task.wait()
	end
	return found
end

function HidingService:Init() end

function HidingService:Start()
	indexSpots()
	GameEvents.RoundStarted:Connect(indexSpots)
	GameEvents.RoundEnded:Connect(function()
		for player in hiding do
			self:Leave(player, "RoundEnded")
		end
		table.clear(spots)
		table.clear(occupants)
		table.clear(lastLeft)
	end)

	GameEvents.PlayerCaught:Connect(function(player)
		self:Leave(player, "Caught")
	end)

	GameEvents.PlayerGrabbed:Connect(function(player)
		self:Leave(player, "Caught")
	end)

	HideEnter.OnServerEvent:Connect(function(player: Player, data: any)
		if type(data) ~= "table" or type(data.uid) ~= "string" then
			return
		end
		self:Enter(player, data.uid)
	end)

	HideExit.OnServerEvent:Connect(function(player: Player)
		self:StepOut(player)
	end)

	BreathInput.OnServerEvent:Connect(function(player: Player, data: any)
		local session = breathing[player]
		if not session or type(data) ~= "table" or type(data.holding) ~= "boolean" then
			return
		end
		local now = os.clock()
		if now - session.windowStart >= 1 then
			session.windowStart, session.inputs = now, 0
		end
		session.inputs += 1
		if session.inputs > JoeConfig.Breath.MaxInputsPerSecond then
			return
		end
		session.holding = data.holding
	end)

	HidePeek.OnServerEvent:Connect(function(player: Player, data: any)
		if type(data) ~= "table" then
			return
		end
		self:SetPeeking(player, data.peeking == true)
	end)

	PacketGuard.connect(RequestHideState, "RequestHideState", 1, function(player)
		pushState(player)
	end)

	task.spawn(function()
		while true do
			task.wait(REVEAL_TICK)
			if next(hiding) then
				local ok, err = pcall(function()
					self:_revealSeen()
				end)
				if not ok then
					log:Error("reveal check failed: %s", tostring(err))
				end
			end
		end
	end)

	Players.PlayerRemoving:Connect(function(player)
		local entry = hiding[player]
		if entry then
			entry.janitor:Destroy()
			local list = occupants[entry.spot.id]
			local index = list and table.find(list, player)
			if list and index then
				table.remove(list, index)
			end
			HidingDoors.Swing(entry.spot.model, list ~= nil and #list > 0)
		end
		hiding[player] = nil
		lastLeft[player] = nil
		stepping[player] = nil
		breathing[player] = nil
	end)
end

return HidingService
