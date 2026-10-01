--!strict
local Players = game:GetService("Players")
local ProximityPromptService = game:GetService("ProximityPromptService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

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
local HoldCheck = require(ServerScriptService.Modules.HoldCheck)

local Notify = Packet("Notify")

-- Authored boards: a Model or Part with BoardsId, and optionally OpensAtStage (sealed solid in
-- earlier stages) and GateId (the objective prying them completes).
local BOARDS_TAG = "JoeBoards"
local PROMPT_NAME = "BoardsPrompt"
local PRY_NOISE = "Scripted"
local REACH_SLACK = GameConfig.Interaction.ReachSlack
-- Board parts are doorway-wide and the prompt sits at their centre, so they reach a little further.
local BOARDS_REACH = 2
local PLANK_COLOR = Color3.fromRGB(120, 85, 55)
local PLANK_THICKNESS = 0.4
local PLANK_HEIGHT = 0.9
local PLANKS = 3
-- Collides with players only (COLLISION.server.luau), so Joe walks through his own boards.
local BARRIER_GROUP = "PlayerBarrier"

type Boards = {
	id: string,
	instance: Instance,
	gateId: string?,
	-- Joe's boards are built by code and destroyed when pried; authored ones are hidden.
	madeByJoe: boolean,
	onCleared: (() -> ())?,
	prompt: ProximityPrompt?,
}

type SavedLook = { transparency: number, canCollide: boolean }

local BoardsService = {}

local log = Log.new("BoardsService")
local janitor = Janitor.new()
local byPrompt: { [ProximityPrompt]: Boards } = {}
local byId: { [string]: Boards } = {}
local savedLooks: { [BasePart]: SavedLook } = {}
local holds: { [Player]: { prompt: ProximityPrompt, startedAt: number } } = {}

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

local function anchorPart(instance: Instance): BasePart?
	if instance:IsA("BasePart") then
		return instance
	end
	if instance:IsA("Model") then
		return instance.PrimaryPart or instance:FindFirstChildWhichIsA("BasePart", true)
	end
	return nil
end

local function setShown(instance: Instance, shown: boolean)
	for _, part in partsOf(instance) do
		local saved = savedLooks[part]
		if not saved then
			saved = { transparency = part.Transparency, canCollide = part.CanCollide }
			savedLooks[part] = saved
		end
		part.Transparency = if shown then saved.transparency else 1
		part.CanCollide = if shown then saved.canCollide else false
	end
end

local function toolName(): string
	local recipe = CraftingConfig.GetRecipe(RoundConfig.Boards.Tool)
	return if recipe then recipe.Name else RoundConfig.Boards.Tool
end

local function acceptReach(): number
	return GameConfig.Interaction.Reach + BOARDS_REACH + REACH_SLACK
end

local function newPrompt(part: BasePart, boards: Boards, sealedUntil: number?): ProximityPrompt
	local prompt = PromptKit.new({
		name = PROMPT_NAME,
		action = if sealedUntil then "Boarded shut" else "Pry off boards",
		object = if sealedUntil then `Opens in Stage {sealedUntil}` else PromptKit.Needs(toolName()),
		hold = if sealedUntil then 0 else RoundConfig.Boards.HoldSeconds,
		distance = GameConfig.Interaction.Reach + BOARDS_REACH,
		parent = part,
	})
	if sealedUntil then
		prompt:SetAttribute("SealedUntil", sealedUntil)
	end
	janitor:Add(prompt, "Destroy")
	byPrompt[prompt] = boards
	boards.prompt = prompt
	return prompt
end

function BoardsService:IsBoarded(boardsId: string): boolean
	return byId[boardsId] ~= nil
end

-- Nails planks across a doorway-sized box. Used by Joe's learning; `onCleared` runs once the
-- players pry them off again.
function BoardsService:BoardUp(boardsId: string, box: CFrame, size: Vector3, onCleared: (() -> ())?): boolean
	if byId[boardsId] then
		return false
	end
	local model = Instance.new("Model")
	model.Name = `JoeBoards_{boardsId}`
	local width = math.max(size.X, size.Z)
	local facing = if size.X >= size.Z then box else box * CFrame.Angles(0, math.rad(90), 0)
	local blocker = Instance.new("Part")
	blocker.Name = "Blocker"
	blocker.Size = Vector3.new(width, size.Y, PLANK_THICKNESS)
	blocker.CFrame = facing
	blocker.Transparency = 1
	blocker.Anchored = true
	blocker.CollisionGroup = BARRIER_GROUP
	blocker.Parent = model
	local passThrough = Instance.new("PathfindingModifier")
	passThrough.PassThrough = true
	passThrough.Parent = blocker
	for index = 1, PLANKS do
		local plank = Instance.new("Part")
		plank.Name = "Plank"
		plank.Size = Vector3.new(width + 0.6, PLANK_HEIGHT, PLANK_THICKNESS)
		plank.Material = Enum.Material.Wood
		plank.Color = PLANK_COLOR
		plank.Anchored = true
		plank.CanCollide = false
		local height = (index / (PLANKS + 1) - 0.5) * size.Y
		local tilt = if index % 2 == 0 then 8 else -8
		plank.CFrame = facing * CFrame.new(0, height, 0) * CFrame.Angles(0, 0, math.rad(tilt))
		plank.Parent = model
	end
	model.PrimaryPart = blocker
	model.Parent = Maps.MatchProps()
	janitor:Add(model, "Destroy")

	local boards: Boards = { id = boardsId, instance = model, madeByJoe = true, onCleared = onCleared }
	byId[boardsId] = boards
	newPrompt(blocker, boards, nil)
	return true
end

function BoardsService:_clear(player: Player, boards: Boards)
	local prompt = boards.prompt
	if prompt then
		byPrompt[prompt] = nil
		prompt:Destroy()
	end
	byId[boards.id] = nil
	local part = anchorPart(boards.instance)
	local position = if part then part.Position else Vector3.zero
	if boards.madeByJoe then
		boards.instance:Destroy()
	else
		setShown(boards.instance, false)
	end

	local profile = JoeConfig.Hearing[PRY_NOISE]
	GameEvents.NoiseEmitted:Fire(player, PRY_NOISE :: any, position, if profile then profile.loudness else 1)
	if boards.gateId then
		Loader.ObjectiveService:CompleteGate(player, boards.gateId, position)
	end
	if boards.onCleared then
		boards.onCleared()
	end
	log:Info("%s pried the boards off '%s'", player.Name, boards.id)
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

function BoardsService:_onTriggered(player: Player, prompt: ProximityPrompt): boolean
	local boards = byPrompt[prompt]
	local part = prompt.Parent
	if not boards or not part or not part:IsA("BasePart") or not Loader.RoundService:IsInRound(player) then
		return false
	end
	local sealedUntil = prompt:GetAttribute("SealedUntil")
	if type(sealedUntil) == "number" then
		Notify:FireClient(player, { text = `Boarded shut. This opens in Stage {sealedUntil}.`, kind = "error" })
		return false
	end
	if not heldLongEnough(player, prompt) then
		return false
	end
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if not root or not root:IsA("BasePart") then
		return false
	end
	if (root.Position - part.Position).Magnitude > acceptReach() then
		return false
	end
	if not Loader.InventoryService:ConsumeCharge(player, RoundConfig.Boards.Tool) then
		Notify:FireClient(player, { text = `These boards need a {toolName()}.`, kind = "error" })
		return false
	end
	self:_clear(player, boards)
	return true
end

function BoardsService:_setup()
	self:_teardown()
	local stage = Loader.RoundService:GetStageId()
	for _, instance in Maps.Tagged(BOARDS_TAG) do
		local id = instance:GetAttribute("BoardsId")
		local part = anchorPart(instance)
		if type(id) ~= "string" or not part then
			log:Warn("%s needs a BoardsId and a part", instance:GetFullName())
			continue
		end
		local opensAt = instance:GetAttribute("OpensAtStage")
		local gateId = instance:GetAttribute("GateId")
		local boards: Boards = {
			id = id,
			instance = instance,
			gateId = if type(gateId) == "string" then gateId else nil,
			madeByJoe = false,
		}
		byId[id] = boards
		setShown(instance, true)
		newPrompt(part, boards, if type(opensAt) == "number" and stage < opensAt then opensAt else nil)
	end
end

function BoardsService:_teardown()
	janitor:Cleanup()
	table.clear(byPrompt)
	table.clear(byId)
	for part, saved in savedLooks do
		if part.Parent then
			part.Transparency = saved.transparency
			part.CanCollide = saved.canCollide
		end
	end
	table.clear(savedLooks)
end

function BoardsService:_worldUse(player: Player, itemId: string, position: Vector3): (boolean?, string?, ProximityPrompt?)
	if itemId ~= RoundConfig.Boards.Tool then
		return nil
	end
	local open: ProximityPrompt?, sealed: ProximityPrompt? = nil, nil
	local openDistance, sealedDistance = acceptReach(), acceptReach()
	for prompt in byPrompt do
		local part = prompt.Parent
		if not part or not part:IsA("BasePart") then
			continue
		end
		local distance = (part.Position - position).Magnitude
		if prompt:GetAttribute("SealedUntil") ~= nil then
			if distance <= sealedDistance then
				sealed, sealedDistance = prompt, distance
			end
		elseif distance <= openDistance then
			open, openDistance = prompt, distance
		end
	end
	if open then
		return false, "HoldPrompt", open
	end
	if sealed then
		return self:_onTriggered(player, sealed), "Sealed"
	end
	return nil
end

function BoardsService:Init() end

function BoardsService:Start()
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
	Players.PlayerRemoving:Connect(function(player)
		holds[player] = nil
	end)
	GameEvents.RoundStarted:Connect(function()
		self:_setup()
	end)
	GameEvents.RoundEnded:Connect(function()
		self:_teardown()
	end)
end

return BoardsService
