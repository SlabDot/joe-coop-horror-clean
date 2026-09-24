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
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local JoeConfig = require(ReplicatedStorage.Shared.Config.JoeConfig)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local Maps = require(ReplicatedStorage.Shared.Util.Maps)
local RoundConfig = require(ReplicatedStorage.Shared.Config.RoundConfig)

local ObjectiveSnapshot = Packet("ObjectiveSnapshot")
local RequestObjectives = Packet("RequestObjectives")
local ObjectiveResult = Packet("ObjectiveResult")
local Notify = Packet("Notify")

local NODE_TAG = "JoeObjective"
local ID_ATTRIBUTE = "ObjectiveId"
local PROMPT_NAME = "ObjectivePrompt"
local REACH_SLACK = 4
-- The client finishes the hold a frame or two before the server hears about it.
local HOLD_SLACK = 0.35

export type ObjectiveStatus = "Locked" | "Available" | "Done"

type Hold = {
	prompt: ProximityPrompt,
	startedAt: number,
}

local ObjectiveService = {}

local log = Log.new("ObjectiveService")
local janitor = Janitor.new()
local byId: { [string]: RoundConfig.Objective } = {}
local done: { [string]: boolean } = {}
local prompts: { [ProximityPrompt]: string } = {}
local holds: { [Player]: Hold } = {}
local active = false
local required = 0
local completed = 0

for _, objective in RoundConfig.Objectives do
	byId[objective.id] = objective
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

local function requiredFor(partySize: number): number
	local row = RoundConfig.HouseScaling[math.clamp(partySize, 1, #RoundConfig.HouseScaling)]
	return math.min(row.objectivesRequired, #RoundConfig.Objectives)
end

local function snapshot(): { [string]: any }
	local list = {}
	for _, objective in RoundConfig.Objectives do
		table.insert(list, {
			id = objective.id,
			name = objective.name,
			state = statusOf(objective),
			requiresItem = objective.requiresItem,
		})
	end
	return {
		active = active,
		objectives = list,
		required = required,
		completed = completed,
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

local function refreshPrompts()
	for prompt, id in prompts do
		prompt.Enabled = statusOf(byId[id]) == "Available"
	end
end

local function nodePart(instance: Instance): BasePart?
	if instance:IsA("BasePart") then
		return instance
	end
	if instance:IsA("Model") then
		return instance.PrimaryPart or instance:FindFirstChildWhichIsA("BasePart", true)
	end
	return nil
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

function ObjectiveService:ExitsOpen(): boolean
	return active and required > 0 and completed >= required
end

function ObjectiveService:IsComplete(objectiveId: string): boolean
	return done[objectiveId] == true
end

function ObjectiveService:CompletedCount(): number
	return completed
end

function ObjectiveService:RequiredCount(): number
	return required
end

function ObjectiveService:_complete(player: Player, objective: RoundConfig.Objective, position: Vector3)
	done[objective.id] = true
	completed += 1

	local profile = JoeConfig.Hearing[objective.noise]
	if profile then
		GameEvents.NoiseEmitted:Fire(player, objective.noise :: any, position, profile.loudness)
	end

	GameEvents.ObjectiveCompleted:Fire(player, objective.id, completed)
	ObjectiveResult:FireClient(player, { objectiveId = objective.id, ok = true })
	log:Info("%s completed '%s' (%d/%d)", player.Name, objective.id, completed, required)

	refreshPrompts()
	broadcast()

	if completed == required then
		notifyTeam("The exits are open! Get out!", "success")
	else
		notifyTeam(`{player.DisplayName}: {objective.name}`, "success")
	end
end

function ObjectiveService:_onHoldBegan(player: Player, prompt: ProximityPrompt)
	local id = prompts[prompt]
	if not id then
		return
	end
	holds[player] = { prompt = prompt, startedAt = os.clock() }

	local item = byId[id].requiresItem
	if item and not Loader.InventoryService:FindItem(player, item) then
		reject(player, id, "MissingItem", `You need a {item}`)
	end
end

function ObjectiveService:_onTriggered(player: Player, prompt: ProximityPrompt)
	local id = prompts[prompt]
	if not id or not active then
		return
	end
	local objective = byId[id]
	local hold = holds[player]
	holds[player] = nil

	if not Loader.RoundService:IsInRound(player) then
		return
	end
	if statusOf(objective) ~= "Available" then
		reject(player, id, "Locked")
		return
	end
	if not hold or hold.prompt ~= prompt or os.clock() - hold.startedAt < objective.holdSeconds - HOLD_SLACK then
		log:Debug("%s finished '%s' without a full hold", player.Name, id)
		return
	end

	local part = prompt.Parent
	if not part or not part:IsA("BasePart") or not inReach(player, part) then
		reject(player, id, "OutOfReach")
		return
	end

	local item = objective.requiresItem
	if item and not Loader.InventoryService:ConsumeCharge(player, item) then
		reject(player, id, "MissingItem", `You need a {item}`)
		return
	end

	self:_complete(player, objective, part.Position)
end

function ObjectiveService:_setup(partySize: number)
	self:_teardown()
	active = true
	required = requiredFor(partySize)

	local placed: { [string]: boolean } = {}
	for _, instance in Maps.Tagged(NODE_TAG) do
		local id = instance:GetAttribute(ID_ATTRIBUTE)
		if type(id) ~= "string" or not byId[id] then
			log:Warn("node '%s' at %s has no Objectives config row", tostring(id), instance:GetFullName())
			continue
		end
		if placed[id] then
			log:Warn("duplicate ObjectiveNode for '%s' at %s", id, instance:GetFullName())
			continue
		end
		local part = nodePart(instance)
		if not part then
			log:Warn("ObjectiveNode %s has no BasePart to hold a prompt", instance:GetFullName())
			continue
		end
		placed[id] = true

		local objective = byId[id]
		local prompt = Instance.new("ProximityPrompt")
		prompt.Name = PROMPT_NAME
		prompt.ActionText = objective.name
		prompt.ObjectText = if objective.requiresItem then `Needs {objective.requiresItem}` else "Objective"
		prompt.HoldDuration = objective.holdSeconds
		prompt.MaxActivationDistance = GameConfig.Interaction.Reach
		prompt.RequiresLineOfSight = false
		prompt.Parent = part
		janitor:Add(prompt, "Destroy")
		prompts[prompt] = id
	end

	for index, objective in RoundConfig.Objectives do
		if not placed[objective.id] and index <= required then
			log:Warn("objective '%s' has no ObjectiveNode in the house; the exits can never open", objective.id)
		end
	end

	refreshPrompts()
	broadcast()
end

function ObjectiveService:_teardown()
	janitor:Cleanup()
	table.clear(prompts)
	table.clear(holds)
	table.clear(done)
	active = false
	required = 0
	completed = 0
end

function ObjectiveService:Init() end

function ObjectiveService:Start()
	PacketGuard.connect(RequestObjectives, "RequestObjectives", 1, function(player)
		ObjectiveSnapshot:FireClient(player, snapshot())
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

	GameEvents.RoundStarted:Connect(function(_matchId: number, players: { Player })
		self:_setup(#players)
	end)

	GameEvents.RoundEnded:Connect(function()
		self:_teardown()
		broadcast()
	end)

	Players.PlayerRemoving:Connect(function(player)
		holds[player] = nil
	end)
end

return ObjectiveService
