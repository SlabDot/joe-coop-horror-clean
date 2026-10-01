--!strict
local Players = game:GetService("Players")
local ProximityPromptService = game:GetService("ProximityPromptService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Janitor = require(ReplicatedStorage.Packages.Janitor)
local PacketGuard = require(ServerScriptService.Modules.PacketGuard)
local CraftingConfig = require(ReplicatedStorage.Shared.Config.CraftingConfig)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local JoeConfig = require(ReplicatedStorage.Shared.Config.JoeConfig)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local Maps = require(ReplicatedStorage.Shared.Util.Maps)
local PromptKit = require(ReplicatedStorage.Shared.Util.PromptKit)
local RoundConfig = require(ReplicatedStorage.Shared.Config.RoundConfig)
local WorldLabel = require(ReplicatedStorage.Shared.Util.WorldLabel)
local HoldCheck = require(ServerScriptService.Modules.HoldCheck)

local ObjectiveSnapshot = Packet("ObjectiveSnapshot")
local RequestObjectives = Packet("RequestObjectives")
local ObjectiveResult = Packet("ObjectiveResult")
local SubmitCode = Packet("SubmitCode")
local Notify = Packet("Notify")

local NODE_TAG = "JoeObjective"
local PROP_TAG = "JoeObjectiveProp"
local CLUE_TAG = "JoeCodeClue"
local ID_ATTRIBUTE = "ObjectiveId"
local ON_COMPLETE_ATTRIBUTE = "OnComplete"
local PROMPT_NAME = "ObjectivePrompt"
local REACH_SLACK = GameConfig.Interaction.ReachSlack
local MAX_CODE_LENGTH = 8
local WORLD_HOLD_CHECK_SECONDS = 0.25

export type ObjectiveStatus = "Locked" | "Available" | "Done"

type Hold = {
	prompt: ProximityPrompt,
	startedAt: number,
}

type Code = {
	answer: string,
	sums: { { number } },
}

type SavedLook = {
	transparency: number,
	canCollide: boolean,
}

local ObjectiveService = {}

local log = Log.new("ObjectiveService")
local janitor = Janitor.new()
local byId: { [string]: RoundConfig.Objective } = {}
local done: { [string]: boolean } = {}
local prompts: { [ProximityPrompt]: string } = {}
local nodeParts: { [string]: BasePart } = {}
local holds: { [Player]: Hold } = {}
local codes: { [string]: Code } = {}
local retryAt: { [Player]: number } = {}
local savedLooks: { [BasePart]: SavedLook } = {}
local active = false
local stageId = 1
local holders: { [string]: Player } = {}
-- A returned key can be taken again; it pays and counts toward quests only the first time.
local everCompleted: { [string]: boolean } = {}
local worldHolds: { [Player]: string } = {}
local roundToken = 0

for _, objective in RoundConfig.Objectives do
	byId[objective.id] = objective
end

local function inStage(objective: RoundConfig.Objective): boolean
	return objective.stage <= stageId
end

local function statusOf(objective: RoundConfig.Objective): ObjectiveStatus
	if done[objective.id] then
		return "Done"
	end
	for _, prerequisite in objective.requires do
		if not done[prerequisite] then
			return "Locked"
		end
	end
	return "Available"
end

local function snapshot(): { [string]: any }
	local list = {}
	for _, objective in RoundConfig.Objectives do
		if not inStage(objective) then
			continue
		end
		table.insert(list, {
			id = objective.id,
			name = objective.name,
			needs = objective.needs,
			kind = objective.kind,
			state = statusOf(objective),
			requiresItem = objective.requiresItem,
		})
	end
	local JoeSecretService = Loader.JoeSecretService
	return {
		active = active,
		stage = stageId,
		objectives = list,
		secret = if JoeSecretService then JoeSecretService:Snapshot() else nil,
		exitsOpen = ObjectiveService:ExitsOpen(),
	}
end

local function broadcast()
	ObjectiveSnapshot:Fire(snapshot())
end

local function notifyTeam(text: string, kind: string)
	for _, member in Loader.RoundService:GetPlayers() do
		if member.Parent then
			Notify:FireClient(member, { text = text, kind = kind })
		end
	end
end

local function lockedNeeds(objective: RoundConfig.Objective): string?
	if objective.needs then
		return objective.needs
	end
	for _, prerequisite in objective.requires do
		if not done[prerequisite] and byId[prerequisite] then
			return byId[prerequisite].name
		end
	end
	return nil
end

local function refreshPrompts()
	for prompt, id in prompts do
		local objective = byId[id]
		local status = statusOf(objective)
		-- KeypadController opens the keypad on any code prompt, so a locked one stays hidden.
		local showLocked = status == "Locked" and objective.kind ~= "Code"
		prompt.Enabled = status == "Available" or showLocked
		PromptKit.SetLocked(prompt, showLocked, lockedNeeds(objective))
	end
end

local function firstPart(instance: Instance): BasePart?
	if instance:IsA("BasePart") then
		return instance
	end
	if instance:IsA("Model") then
		return instance.PrimaryPart or instance:FindFirstChildWhichIsA("BasePart", true)
	end
	return instance:FindFirstChildWhichIsA("BasePart", true)
end

local function inReach(player: Player, part: BasePart): boolean
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if not root or not root:IsA("BasePart") then
		return false
	end
	return (root.Position - part.Position).Magnitude <= GameConfig.Interaction.Reach + REACH_SLACK
end

local function reject(player: Player, id: string, reason: string, text: string?)
	ObjectiveResult:FireClient(player, { objectiveId = id, ok = false, reason = reason })
	if text then
		Notify:FireClient(player, { text = text, kind = "error" })
	end
end

local function itemName(itemId: string): string
	local recipe = CraftingConfig.GetRecipe(itemId)
	return if recipe then recipe.Name else itemId
end

-- Props are the world half of an objective: a key that vanishes when taken, lasers that go dark.
-- Their authored look is saved the first time they change and put back when the round ends.
local function setShown(instance: Instance, shown: boolean)
	local parts: { BasePart } = {}
	if instance:IsA("BasePart") then
		table.insert(parts, instance)
	end
	for _, descendant in instance:GetDescendants() do
		if descendant:IsA("BasePart") then
			table.insert(parts, descendant)
		elseif descendant:IsA("Highlight") or descendant:IsA("Light") or descendant:IsA("ParticleEmitter") then
			(descendant :: any).Enabled = shown
		end
	end
	for _, part in parts do
		local saved = savedLooks[part]
		if not saved then
			saved = { transparency = part.Transparency, canCollide = part.CanCollide }
			savedLooks[part] = saved
		end
		part.Transparency = if shown then saved.transparency else 1
		part.CanCollide = if shown then saved.canCollide else false
	end
end

local function applyProps(objectiveId: string, completed: boolean)
	for _, prop in Maps.Tagged(PROP_TAG) do
		if prop:GetAttribute(ID_ATTRIBUTE) ~= objectiveId then
			continue
		end
		local showOnComplete = prop:GetAttribute(ON_COMPLETE_ATTRIBUTE) == "Show"
		setShown(prop, completed == showOnComplete)
	end
end

local function restoreProps()
	for part, saved in savedLooks do
		if part.Parent then
			part.Transparency = saved.transparency
			part.CanCollide = saved.canCollide
		end
	end
	table.clear(savedLooks)
	for _, prop in Maps.Tagged(PROP_TAG) do
		for _, descendant in prop:GetDescendants() do
			if descendant:IsA("Highlight") or descendant:IsA("Light") or descendant:IsA("ParticleEmitter") then
				(descendant :: any).Enabled = true
			end
		end
	end
end

local function newCode(): Code
	local max = RoundConfig.Puzzles.CodeAddendMax
	local sums = {}
	local answer = ""
	for _ = 1, 2 do
		local a, b = math.random(1, max), math.random(1, max)
		table.insert(sums, { a, b })
		answer ..= tostring(a + b)
	end
	return { answer = answer, sums = sums }
end

local function drawClue(part: BasePart, code: Code)
	local gui = Instance.new("SurfaceGui")
	gui.Name = "CodeClue"
	gui.Face = Enum.NormalId.Front
	gui.SizingMode = Enum.SurfaceGuiSizingMode.PixelsPerStud
	gui.PixelsPerStud = 40
	gui.LightInfluence = 0
	local lines = {}
	for _, sum in code.sums do
		table.insert(lines, `{sum[1]} + {sum[2]} = ?`)
	end
	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.Size = UDim2.fromScale(1, 1)
	label.Font = WorldLabel.Font
	label.TextScaled = true
	label.TextColor3 = WorldLabel.Face
	label.Text = table.concat(lines, "\n")
	label.Parent = gui
	gui.Parent = part
	janitor:Add(gui, "Destroy")
end

-- Exits open once someone carries Joe's secret; that is the whole match's goal.
function ObjectiveService:ExitsOpen(): boolean
	local JoeSecretService = Loader.JoeSecretService
	return active and JoeSecretService ~= nil and JoeSecretService:ExitsOpen()
end

function ObjectiveService:IsComplete(objectiveId: string): boolean
	return done[objectiveId] == true
end

function ObjectiveService:IsInStage(objectiveId: string): boolean
	local objective = byId[objectiveId]
	return objective ~= nil and inStage(objective)
end

function ObjectiveService:Get(objectiveId: string): RoundConfig.Objective?
	return byId[objectiveId]
end

function ObjectiveService:Broadcast()
	if active then
		broadcast()
	end
end

-- For gates another system opens: boards, padlocks, ladders, the vault, the secret.
function ObjectiveService:CompleteGate(player: Player, objectiveId: string, position: Vector3?): boolean
	local objective = byId[objectiveId]
	if not active or not objective or not inStage(objective) or done[objectiveId] then
		return false
	end
	local root = player.Character and player.Character:FindFirstChild("HumanoidRootPart")
	local at = position or (if root and root:IsA("BasePart") then root.Position else Vector3.zero)
	self:_complete(player, objective, at)
	return true
end

function ObjectiveService:_complete(player: Player, objective: RoundConfig.Objective, position: Vector3)
	done[objective.id] = true

	local profile = JoeConfig.Hearing[objective.noise]
	if profile then
		GameEvents.NoiseEmitted:Fire(player, objective.noise :: any, position, profile.loudness)
	end
	if objective.alarmUnless and not done[objective.alarmUnless] then
		Loader.PuzzleService:RaiseAlarm(player, position)
		GameEvents.ShortcutUsed:Fire(player, objective.id)
		Notify:FireClient(player, { text = "The alarm went off! Joe is coming.", kind = "error" })
	end
	applyProps(objective.id, true)
	if objective.unlocksDoor then
		Loader.DoorService:ReleaseById(objective.unlocksDoor)
	end
	local item = objective.grantsItem
	if item then
		local recipe = CraftingConfig.GetRecipe(item)
		Loader.InventoryService:AddItem(player, item, if recipe then recipe.Charges else 1)
		holders[objective.id] = player
	end

	if not everCompleted[objective.id] then
		everCompleted[objective.id] = true
		GameEvents.ObjectiveCompleted:Fire(player, objective.id, 0)
	end
	ObjectiveResult:FireClient(player, { objectiveId = objective.id, ok = true })
	log:Info("%s completed '%s'", player.Name, objective.id)

	refreshPrompts()
	broadcast()

	if item then
		notifyTeam(`{player.DisplayName} has the {itemName(item)}`, "success")
	else
		notifyTeam(`{player.DisplayName}: {objective.name}`, "success")
	end
end

-- A player leaving the round with a key nobody has used yet would make the round unwinnable,
-- so the key goes back where it was found.
function ObjectiveService:ReturnItems(player: Player)
	if not active then
		return
	end
	local returned = false
	for id, holder in holders do
		local objective = byId[id]
		if holder ~= player or not objective then
			continue
		end
		holders[id] = nil
		if objective.spentBy and done[objective.spentBy] then
			continue
		end
		if objective.grantsItem and player.Parent then
			Loader.InventoryService:RemoveItem(player, objective.grantsItem)
		end
		done[id] = nil
		applyProps(id, false)
		returned = true
		notifyTeam(`The {itemName(objective.grantsItem or id)} is back where it was found.`, "info")
	end
	if returned then
		refreshPrompts()
		broadcast()
	end
end

function ObjectiveService:_onHoldBegan(player: Player, prompt: ProximityPrompt)
	local id = prompts[prompt]
	if not id then
		return
	end
	holds[player] = { prompt = prompt, startedAt = os.clock() }

	local objective = byId[id]
	local item = objective.requiresItem
	if item and not Loader.InventoryService:FindItem(player, item) then
		reject(player, id, "MissingItem", `You need a {itemName(item)}`)
	elseif objective.grantsItem and not Loader.InventoryService:HasItemSpace(player) then
		reject(player, id, "NoItemSpace", "Your hands are full. Drop a tool first.")
	end
end

function ObjectiveService:_onTriggered(player: Player, prompt: ProximityPrompt)
	local id = prompts[prompt]
	if not id or not active then
		return
	end
	local objective = byId[id]
	-- A code prompt only opens the keypad on the client; the answer arrives as SubmitCode.
	if objective.kind == "Code" then
		return
	end
	local hold = holds[player]
	holds[player] = nil

	if not Loader.RoundService:IsInRound(player) then
		return
	end
	if statusOf(objective) ~= "Available" then
		reject(player, id, "Locked")
		return
	end
	if not hold or hold.prompt ~= prompt or os.clock() - hold.startedAt < HoldCheck.Required(player, objective.holdSeconds) then
		log:Debug("%s finished '%s' without a full hold", player.Name, id)
		return
	end

	local part = prompt.Parent
	if not part or not part:IsA("BasePart") or not inReach(player, part) then
		reject(player, id, "OutOfReach")
		return
	end
	if objective.grantsItem and not Loader.InventoryService:HasItemSpace(player) then
		reject(player, id, "NoItemSpace", "Your hands are full. Drop a tool first.")
		return
	end

	local item = objective.requiresItem
	if item and not Loader.InventoryService:ConsumeCharge(player, item) then
		reject(player, id, "MissingItem", `You need a {itemName(item)}`)
		return
	end

	self:_complete(player, objective, part.Position)
end

function ObjectiveService:_onCode(player: Player, objectiveId: string, attempt: string)
	local objective = byId[objectiveId]
	local code = codes[objectiveId]
	local part = nodeParts[objectiveId]
	if not active or not objective or objective.kind ~= "Code" or not code or not part then
		return
	end
	if not Loader.RoundService:IsInRound(player) or statusOf(objective) ~= "Available" then
		return
	end
	if not inReach(player, part) then
		reject(player, objectiveId, "OutOfReach")
		return
	end
	local now = os.clock()
	if now < (retryAt[player] or 0) then
		reject(player, objectiveId, "Cooldown")
		return
	end

	if attempt ~= code.answer then
		retryAt[player] = now + RoundConfig.Puzzles.CodeRetrySeconds
		local profile = JoeConfig.Hearing.Door
		GameEvents.NoiseEmitted:Fire(player, "Door", part.Position, profile.loudness)
		reject(player, objectiveId, "WrongCode", "Wrong code.")
		return
	end
	self:_complete(player, objective, part.Position)
end

-- A gate whose door was forced or picked is open, whatever opened it.
function ObjectiveService:_onDoorOpened(player: Player?, doorId: string)
	if not active or not player then
		return
	end
	for _, objective in RoundConfig.Objectives do
		local doorIds = objective.doorIds
		if doorIds and table.find(doorIds, doorId) and inStage(objective) and not done[objective.id] then
			local door = Loader.DoorService:FindDoor(doorId)
			self:_complete(player, objective, if door then door:GetPivot().Position else Vector3.zero)
		end
	end
end

function ObjectiveService:_buildPrompt(id: string, part: BasePart)
	local objective = byId[id]
	local prompt = PromptKit.new({
		name = PROMPT_NAME,
		action = if objective.kind == "Code" then "Enter code" else objective.name,
		object = if objective.requiresItem
			then PromptKit.Needs(itemName(objective.requiresItem))
			else objective.needs,
		hold = objective.holdSeconds,
		parent = part,
	})
	prompt:SetAttribute(ID_ATTRIBUTE, id)
	prompt:SetAttribute("ObjectiveKind", objective.kind)
	janitor:Add(prompt, "Destroy")
	prompts[prompt] = id
end

function ObjectiveService:_setup()
	self:_teardown()
	active = true
	stageId = Loader.RoundService:GetStageId()

	for _, objective in RoundConfig.Objectives do
		if objective.kind == "Code" and inStage(objective) then
			codes[objective.id] = newCode()
		end
	end

	for _, instance in Maps.Tagged(NODE_TAG) do
		local id = instance:GetAttribute(ID_ATTRIBUTE)
		if type(id) ~= "string" or not byId[id] then
			log:Warn("node '%s' at %s has no Objectives config row", tostring(id), instance:GetFullName())
			continue
		end
		if not inStage(byId[id]) then
			continue
		end
		if nodeParts[id] then
			log:Warn("duplicate ObjectiveNode for '%s' at %s", id, instance:GetFullName())
			continue
		end
		local part = firstPart(instance)
		if not part then
			log:Warn("ObjectiveNode %s has no BasePart to hold a prompt", instance:GetFullName())
			continue
		end
		nodeParts[id] = part
		self:_buildPrompt(id, part)
	end

	for _, clue in Maps.Tagged(CLUE_TAG) do
		local id = clue:GetAttribute(ID_ATTRIBUTE)
		local code = if type(id) == "string" then codes[id] else nil
		local part = firstPart(clue)
		if code and part then
			drawClue(part, code)
		end
	end

	for _, objective in RoundConfig.Objectives do
		applyProps(objective.id, false)
		local needsNode = objective.kind == "Hold" or objective.kind == "Code"
		if needsNode and inStage(objective) and not nodeParts[objective.id] then
			log:Warn("objective '%s' has no ObjectiveNode in the house", objective.id)
		end
	end

	refreshPrompts()
	broadcast()
end

function ObjectiveService:_teardown()
	janitor:Cleanup()
	restoreProps()
	table.clear(prompts)
	table.clear(nodeParts)
	table.clear(holds)
	table.clear(codes)
	table.clear(retryAt)
	table.clear(done)
	table.clear(holders)
	table.clear(everCompleted)
	table.clear(worldHolds)
	roundToken += 1
	active = false
end

function ObjectiveService:_finishWorldUse(player: Player, objective: RoundConfig.Objective, part: BasePart): boolean
	if statusOf(objective) ~= "Available" or not Loader.RoundService:IsInRound(player) then
		return false
	end
	if not inReach(player, part) then
		reject(player, objective.id, "OutOfReach", "You moved away.")
		return false
	end
	if objective.grantsItem and not Loader.InventoryService:HasItemSpace(player) then
		reject(player, objective.id, "NoItemSpace", "Your hands are full. Drop a tool first.")
		return false
	end
	local item = objective.requiresItem
	if item and not Loader.InventoryService:ConsumeCharge(player, item) then
		reject(player, objective.id, "MissingItem", `You need a {itemName(item)}`)
		return false
	end
	self:_complete(player, objective, part.Position)
	return true
end

-- The server times the hold itself, so a key press (or a forged UseItem) takes as long as the prompt.
function ObjectiveService:_startWorldHold(player: Player, objective: RoundConfig.Objective, part: BasePart)
	local token = roundToken
	worldHolds[player] = objective.id
	Notify:FireClient(player, { text = `{objective.name}... stay close.`, kind = "info" })
	task.spawn(function()
		local endsAt = os.clock() + objective.holdSeconds
		while os.clock() < endsAt do
			task.wait(WORLD_HOLD_CHECK_SECONDS)
			if roundToken ~= token or worldHolds[player] ~= objective.id then
				return
			end
			if not inReach(player, part) then
				worldHolds[player] = nil
				reject(player, objective.id, "OutOfReach", "You moved away.")
				return
			end
		end
		worldHolds[player] = nil
		self:_finishWorldUse(player, objective, part)
	end)
end

-- Pressing the needed tool's key at a gate starts the same hold its prompt would.
function ObjectiveService:_worldUse(player: Player, itemId: string, position: Vector3): (boolean?, string?)
	if not active then
		return nil
	end
	local reach = GameConfig.Interaction.Reach + REACH_SLACK
	local objective: RoundConfig.Objective?, part: BasePart?, nearest = nil, nil, reach
	local anyLocked = false
	for prompt, id in prompts do
		local candidate = byId[id]
		local candidatePart = prompt.Parent
		if candidate.requiresItem ~= itemId or not candidatePart or not candidatePart:IsA("BasePart") then
			continue
		end
		local distance = (candidatePart.Position - position).Magnitude
		if distance > reach then
			continue
		end
		if statusOf(candidate) ~= "Available" then
			anyLocked = true
		elseif distance <= nearest then
			objective, part, nearest = candidate, candidatePart, distance
		end
	end
	if not objective or not part then
		if anyLocked then
			return false, "Locked"
		end
		return nil
	end
	if worldHolds[player] then
		return false, "Holding"
	end
	if objective.grantsItem and not Loader.InventoryService:HasItemSpace(player) then
		Notify:FireClient(player, { text = "Your hands are full. Drop a tool first.", kind = "error" })
		return false, "NoItemSpace"
	end
	if objective.holdSeconds > 0 then
		self:_startWorldHold(player, objective, part)
		return false, "Holding"
	end
	return self:_finishWorldUse(player, objective, part), nil
end

function ObjectiveService:Init() end

function ObjectiveService:Start()
	Loader.CraftedItemService:DefineWorldUse(function(player, itemId, position)
		return self:_worldUse(player, itemId, position)
	end)

	PacketGuard.connect(RequestObjectives, "RequestObjectives", 1, function(player)
		ObjectiveSnapshot:FireClient(player, snapshot())
	end)

	-- An action endpoint: it validates reach, state and a per-player retry timer itself.
	SubmitCode.OnServerEvent:Connect(function(player: Player, data: any)
		if type(data) ~= "table" or type(data.objectiveId) ~= "string" or type(data.code) ~= "string" then
			return
		end
		if #data.code > MAX_CODE_LENGTH or string.find(data.code, "%D") then
			return
		end
		self:_onCode(player, data.objectiveId, data.code)
	end)

	ProximityPromptService.PromptButtonHoldBegan:Connect(function(prompt: ProximityPrompt, player: Player)
		if prompt.Name == PROMPT_NAME then
			self:_onHoldBegan(player, prompt)
		end
	end)

	ProximityPromptService.PromptTriggered:Connect(function(prompt: ProximityPrompt, player: Player)
		if prompt.Name == PROMPT_NAME then
			self:_onTriggered(player, prompt)
		end
	end)

	GameEvents.DoorOpened:Connect(function(player: Player?, doorId: string)
		self:_onDoorOpened(player, doorId)
	end)

	-- Runs after the other house systems have reset, so the first snapshot already shows the
	-- secret and the stage's padlocks.
	GameEvents.RoundStarted:Connect(function()
		task.defer(function()
			self:_setup()
		end)
	end)

	GameEvents.RoundEnded:Connect(function()
		self:_teardown()
		broadcast()
	end)

	GameEvents.PlayerCaught:Connect(function(player: Player)
		self:ReturnItems(player)
	end)

	Players.PlayerRemoving:Connect(function(player)
		self:ReturnItems(player)
		holds[player] = nil
		retryAt[player] = nil
		worldHolds[player] = nil
	end)
end

return ObjectiveService
