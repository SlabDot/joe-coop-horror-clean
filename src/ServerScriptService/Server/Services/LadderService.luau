--!strict
local Players = game:GetService("Players")
local ProximityPromptService = game:GetService("ProximityPromptService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local ServerStorage = game:GetService("ServerStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Janitor = require(ReplicatedStorage.Packages.Janitor)
local CraftingConfig = require(ReplicatedStorage.Shared.Config.CraftingConfig)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local JoeConfig = require(ReplicatedStorage.Shared.Config.JoeConfig)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local Maps = require(ReplicatedStorage.Shared.Util.Maps)
local PromptKit = require(ReplicatedStorage.Shared.Util.PromptKit)
local RoundConfig = require(ReplicatedStorage.Shared.Config.RoundConfig)
local Awareness = require(ServerStorage.Modules.JoeAI.Awareness)
local HoldCheck = require(ServerScriptService.Modules.HoldCheck)

local Notify = Packet("Notify")

-- A spot is a Bottom and a Top part sharing a LadderId. The Bottom carries OpensAtStage and the
-- GateId placing the ladder completes. The ladder art (JoeLadderProp with the same LadderId) is
-- hidden until a player places a Ladder there.
local SPOT_TAG = "JoeLadderSpot"
local PROP_TAG = "JoeLadderProp"
local PROMPT_NAME = "LadderPrompt"
local PLACE_NOISE = "Scripted"
local CLIMB_NOISE = "Door"
local REACH_SLACK = GameConfig.Interaction.ReachSlack
local ARRIVAL_LIFT = 3
local STREAM_TIMEOUT = 3
local TICK_SECONDS = 1
local CALM_STATES = { roaming = true, idle = true }

type Role = "Place" | "Climb" | "Sealed"

type Spot = {
	id: string,
	bottom: BasePart?,
	top: BasePart?,
	opensAt: number,
	gateId: string?,
	placed: boolean,
	boarded: boolean,
}

local LadderService = {}

local log = Log.new("LadderService")
local janitor = Janitor.new()
local spots: { [string]: Spot } = {}
local prompts: { [ProximityPrompt]: { spot: Spot, role: Role } } = {}
local lastClimb: { [Player]: number } = {}
local holds: { [Player]: { prompt: ProximityPrompt, startedAt: number } } = {}
local savedLooks: { [BasePart]: { transparency: number, canCollide: boolean } } = {}
local joeAbove: Spot? = nil
local calmSeconds = 0
local followToken = 0
local random = Random.new()

local function rootOf(player: Player): BasePart?
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	return if root and root:IsA("BasePart") then root else nil
end

local function emit(player: Player, kind: string, position: Vector3)
	local profile = JoeConfig.Hearing[kind]
	GameEvents.NoiseEmitted:Fire(player, kind :: any, position, if profile then profile.loudness else 0.3)
end

local function ladderName(): string
	local recipe = CraftingConfig.GetRecipe(RoundConfig.Ladders.Item)
	return if recipe then recipe.Name else RoundConfig.Ladders.Item
end

local function setPropShown(id: string, shown: boolean)
	for _, prop in Maps.Tagged(PROP_TAG) do
		if prop:GetAttribute("LadderId") ~= id then
			continue
		end
		local parts: { BasePart } = if prop:IsA("BasePart") then { prop } else {}
		for _, descendant in prop:GetDescendants() do
			if descendant:IsA("BasePart") then
				table.insert(parts, descendant)
			end
		end
		for _, part in parts do
			local saved = savedLooks[part] or { transparency = part.Transparency, canCollide = part.CanCollide }
			savedLooks[part] = saved
			part.Transparency = if shown then saved.transparency else 1
			part.CanCollide = if shown then saved.canCollide else false
		end
	end
end

local function addPrompt(part: BasePart, spot: Spot, role: Role, action: string, objectText: string, hold: number)
	local prompt = PromptKit.new({
		name = PROMPT_NAME,
		action = action,
		object = objectText,
		hold = hold,
		parent = part,
	})
	janitor:Add(prompt, "Destroy")
	prompts[prompt] = { spot = spot, role = role }
end

local function clearPrompts(spot: Spot)
	for prompt, entry in prompts do
		if entry.spot == spot then
			prompts[prompt] = nil
			prompt:Destroy()
		end
	end
end

function LadderService:IsPlaced(ladderId: string): boolean
	local spot = spots[ladderId]
	return spot ~= nil and spot.placed
end

-- Joe's learning boards a ladder the team keeps using; prying the boards off reopens it. Only
-- the way up is shut, so nobody is stranded on the floor above.
function LadderService:SetBoarded(ladderId: string, boarded: boolean)
	local spot = spots[ladderId]
	if not spot then
		return
	end
	spot.boarded = boarded
	for prompt, entry in prompts do
		if entry.spot == spot and entry.role == "Climb" and prompt.Parent == spot.bottom then
			prompt.Enabled = not boarded
		end
	end
end

function LadderService:Spot(ladderId: string): Spot?
	return spots[ladderId]
end

function LadderService:_buildPrompts(spot: Spot)
	clearPrompts(spot)
	local config = RoundConfig.Ladders
	local stage = Loader.RoundService:GetStageId()
	local bottom, top = spot.bottom, spot.top
	if not bottom or not top then
		return
	end
	if stage < spot.opensAt then
		addPrompt(bottom, spot, "Sealed", "Too high to reach", `Opens in Stage {spot.opensAt}`, 0)
	elseif not spot.placed then
		addPrompt(bottom, spot, "Place", `Set up {ladderName()}`, `Needs {ladderName()}`, config.PlaceHoldSeconds)
	else
		addPrompt(bottom, spot, "Climb", "Climb up", "Ladder", config.ClimbHoldSeconds)
		addPrompt(top, spot, "Climb", "Climb down", "Ladder", config.ClimbHoldSeconds)
		self:SetBoarded(spot.id, spot.boarded)
	end
end

function LadderService:_place(player: Player, spot: Spot)
	if spot.placed then
		return
	end
	if not Loader.InventoryService:ConsumeCharge(player, RoundConfig.Ladders.Item) then
		Notify:FireClient(player, { text = `You need a {ladderName()} to climb up here.`, kind = "error" })
		return
	end
	spot.placed = true
	setPropShown(spot.id, true)
	if spot.bottom then
		emit(player, PLACE_NOISE, spot.bottom.Position)
	end
	self:_buildPrompts(spot)
	if spot.gateId then
		Loader.ObjectiveService:CompleteGate(player, spot.gateId, if spot.bottom then spot.bottom.Position else nil)
	end
	log:Info("%s placed the ladder at '%s'", player.Name, spot.id)
end

-- Joe takes the ladder after a beat, like the basement hatch, when he was close behind.
function LadderService:_sendJoe(arrival: BasePart, player: Player?, above: Spot?)
	followToken += 1
	local token = followToken
	task.delay(RoundConfig.Ladders.JoeFollowDelay, function()
		if token ~= followToken or Loader.RoundService:GetPhase() ~= "Active" then
			return
		end
		local controller = Loader.JoeService:Controller()
		if controller and controller:Relocate(arrival.Position) then
			joeAbove = above
			calmSeconds = 0
			if player and player.Parent and Loader.RoundService:IsInRound(player) then
				Awareness.ReportNoise(player, arrival.Position, 1, true)
			end
		end
	end)
end

function LadderService:_climb(player: Player, spot: Spot, from: BasePart)
	local to = if from == spot.bottom then spot.top else spot.bottom
	local root = rootOf(player)
	if not to or not root or not Loader.RoundService:IsInRound(player) then
		return
	end
	-- Anchored means a trap or Joe holds them; moving the root would free them early.
	if root.Anchored then
		return
	end
	if spot.boarded and from == spot.bottom then
		return
	end
	if (root.Position - from.Position).Magnitude > GameConfig.Interaction.Reach + REACH_SLACK then
		return
	end
	local now = os.clock()
	if now - (lastClimb[player] or -math.huge) < RoundConfig.Ladders.ClimbCooldownSeconds then
		return
	end
	lastClimb[player] = now

	local character = player.Character
	local CatchService = Loader.CatchService
	local wasInGrace = CatchService:IsInGrace(player)
	local arrival = to.CFrame + Vector3.new(0, ARRIVAL_LIFT, 0)
	pcall(function()
		player:RequestStreamAroundAsync(arrival.Position, STREAM_TIMEOUT)
	end)
	-- A catch or the round ending can move the player during the yield; climbing then would undo it.
	root = rootOf(player)
	if not character or not character.Parent or player.Character ~= character or not root then
		return
	end
	if not Loader.RoundService:IsInRound(player) or (CatchService:IsInGrace(player) and not wasInGrace) then
		return
	end
	if (root.Position - from.Position).Magnitude > GameConfig.Interaction.Reach + REACH_SLACK then
		return
	end
	emit(player, CLIMB_NOISE, from.Position)
	character:PivotTo(arrival)
	GameEvents.ShortcutUsed:Fire(player, `Ladder:{spot.id}`)

	local controller = Loader.JoeService:Controller()
	local joe = Loader.JoeService:Position()
	local hunted = controller and Loader.JoeService:IsHunting() and controller.perception:GetTargetPlayer() == player
	if hunted and joe and (joe - from.Position).Magnitude <= RoundConfig.Ladders.JoeFollowRadius then
		self:_sendJoe(to, player, if to == spot.top then spot else nil)
	end
end

-- Roblox does not enforce HoldDuration on the server, so a fired prompt would skip the hold.
local function heldLongEnough(player: Player, prompt: ProximityPrompt): boolean
	local hold = holds[player]
	holds[player] = nil
	if prompt.HoldDuration <= 0 then
		return true
	end
	return hold ~= nil and hold.prompt == prompt and os.clock() - hold.startedAt >= HoldCheck.Required(player, prompt.HoldDuration)
end

function LadderService:_onTriggered(player: Player, prompt: ProximityPrompt)
	local entry = prompts[prompt]
	local part = prompt.Parent
	if not entry or not part or not part:IsA("BasePart") or not Loader.RoundService:IsInRound(player) then
		return
	end
	if not heldLongEnough(player, prompt) then
		return
	end
	local root = rootOf(player)
	if not root or (root.Position - part.Position).Magnitude > GameConfig.Interaction.Reach + REACH_SLACK then
		return
	end
	if entry.role == "Sealed" then
		Notify:FireClient(player, { text = `Too high to reach. This opens in Stage {entry.spot.opensAt}.`, kind = "error" })
	elseif entry.role == "Place" then
		self:_place(player, entry.spot)
	else
		self:_climb(player, entry.spot, part)
	end
end

-- Calm Joe sometimes climbs a placed ladder to check the floor above, then comes back down,
-- since no walkable route joins the floors a ladder does.
function LadderService:_tick()
	if Loader.RoundService:GetPhase() ~= "Active" then
		calmSeconds = 0
		return
	end
	local controller = Loader.JoeService:Controller()
	local joe = Loader.JoeService:Position()
	-- A seated activity pivots Joe back to where he sat when it ends, which would undo a Relocate.
	if controller and controller.state == "activity" then
		return
	end
	if not controller or not joe or not CALM_STATES[controller.state] then
		calmSeconds = 0
		return
	end
	calmSeconds += TICK_SECONDS
	local config = RoundConfig.Ladders

	local above = joeAbove
	if above then
		local top, bottom = above.top, above.bottom
		if not top or not bottom or joe.Y < (top.Position.Y + bottom.Position.Y) / 2 then
			joeAbove = nil
			calmSeconds = 0
			return
		end
		if calmSeconds >= config.JoeReturnCalmSeconds and above.bottom and controller:Relocate(above.bottom.Position) then
			joeAbove = nil
			calmSeconds = 0
		end
		return
	end
	for _, spot in spots do
		local bottom, top = spot.bottom, spot.top
		if not spot.placed or spot.boarded or not bottom or not top then
			continue
		end
		local near = (joe - bottom.Position).Magnitude <= config.JoeFollowRadius
		if near and random:NextNumber() < config.JoeVisitChancePerSecond * TICK_SECONDS then
			if controller:Relocate(top.Position) then
				joeAbove = spot
				calmSeconds = 0
				log:Info("Joe climbed the ladder at '%s'", spot.id)
			end
			return
		end
	end
end

function LadderService:_setup()
	self:_teardown()
	for _, part in Maps.TaggedParts(SPOT_TAG) do
		local id = part:GetAttribute("LadderId")
		if type(id) ~= "string" then
			log:Warn("%s has no LadderId", part:GetFullName())
			continue
		end
		local spot = spots[id]
		if not spot then
			spot = { id = id, opensAt = 1, placed = false, boarded = false }
			spots[id] = spot
		end
		if part:GetAttribute("Side") == "Top" then
			spot.top = part
		else
			spot.bottom = part
			local opensAt = part:GetAttribute("OpensAtStage")
			local gateId = part:GetAttribute("GateId")
			spot.opensAt = if type(opensAt) == "number" then opensAt else 1
			spot.gateId = if type(gateId) == "string" then gateId else nil
		end
	end
	for id, spot in spots do
		if not spot.bottom or not spot.top then
			log:Warn("ladder '%s' needs a Bottom and a Top %s part", id, SPOT_TAG)
		end
		setPropShown(id, false)
		self:_buildPrompts(spot)
	end
end

function LadderService:_teardown()
	janitor:Cleanup()
	table.clear(prompts)
	table.clear(spots)
	for part, saved in savedLooks do
		if part.Parent then
			part.Transparency = saved.transparency
			part.CanCollide = saved.canCollide
		end
	end
	table.clear(savedLooks)
	joeAbove = nil
	calmSeconds = 0
	followToken += 1
end

function LadderService:_worldUse(player: Player, itemId: string, position: Vector3): (boolean?, string?, ProximityPrompt?)
	if itemId ~= RoundConfig.Ladders.Item then
		return nil
	end
	local reach = GameConfig.Interaction.Reach + REACH_SLACK
	local usable: ProximityPrompt?, usableDistance = nil, reach
	local sealed: Spot?, sealedDistance = nil, reach
	for prompt, entry in prompts do
		local part = prompt.Parent
		if not part or not part:IsA("BasePart") then
			continue
		end
		local distance = (part.Position - position).Magnitude
		if entry.role == "Place" and distance <= usableDistance then
			usable, usableDistance = prompt, distance
		elseif entry.role == "Sealed" and distance <= sealedDistance then
			sealed, sealedDistance = entry.spot, distance
		end
	end
	if usable then
		return false, "HoldPrompt", usable
	end
	if sealed then
		Notify:FireClient(player, { text = `Too high to reach. This opens in Stage {sealed.opensAt}.`, kind = "error" })
		return false, "Sealed"
	end
	return nil
end

function LadderService:Init() end

function LadderService:Start()
	Loader.CraftedItemService:DefineWorldUse(function(player, itemId, position)
		return self:_worldUse(player, itemId, position)
	end)

	ProximityPromptService.PromptButtonHoldBegan:Connect(function(prompt: ProximityPrompt, player: Player)
		if prompt.Name == PROMPT_NAME then
			holds[player] = { prompt = prompt, startedAt = os.clock() }
		end
	end)
	ProximityPromptService.PromptTriggered:Connect(function(prompt: ProximityPrompt, player: Player)
		if prompt.Name == PROMPT_NAME then
			self:_onTriggered(player, prompt)
		end
	end)
	GameEvents.RoundStarted:Connect(function()
		self:_setup()
	end)
	GameEvents.RoundEnded:Connect(function()
		self:_teardown()
	end)
	Players.PlayerRemoving:Connect(function(player)
		lastClimb[player] = nil
		holds[player] = nil
	end)

	task.spawn(function()
		while true do
			task.wait(TICK_SECONDS)
			local ok, err = pcall(function()
				self:_tick()
			end)
			if not ok then
				log:Error("tick failed: %s", tostring(err))
			end
		end
	end)
end

return LadderService
