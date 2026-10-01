--!strict
local Players = game:GetService("Players")
local ProximityPromptService = game:GetService("ProximityPromptService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local Workspace = game:GetService("Workspace")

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
local HoldCheck = require(ServerScriptService.Modules.HoldCheck)

local Notify = Packet("Notify")

local LADDER_PREFIX = "Ladder:"
local PROMPT_NAME = "JoeTrapPrompt"
local TRAP_TICK = 0.1
local RELEASE_RETRY = 0.25
local TRAP_SIDE_OFFSET = 2.5
local LADDER_BOARD_SIZE = Vector3.new(4, 8, 0.4)
local REACH_SLACK = GameConfig.Interaction.ReachSlack
local TRAP_COLOR = Color3.fromRGB(60, 60, 64)
local TRAP_WARNING = Color3.fromRGB(255, 60, 40)

type Trap = {
	doorId: string,
	model: Model,
	position: Vector3,
	prompt: ProximityPrompt,
}

local JoeLearningService = {}

local log = Log.new("JoeLearningService")
local janitor = Janitor.new()
local doorUses: { [string]: number } = {}
local shortcutUses: { [string]: number } = {}
local changed: { [string]: boolean } = {}
local traps: { Trap } = {}
local held: { [Player]: BasePart } = {}
local holds: { [Player]: { prompt: ProximityPrompt, startedAt: number } } = {}
local changes = 0
local token = 0
local random = Random.new()

local function notifyTeam(text: string)
	for _, member in Loader.RoundService:GetPlayers() do
		if member.Parent then
			Notify:FireClient(member, { text = text, kind = "error" })
		end
	end
end

local function mostUsed(counts: { [string]: number }, accept: (string) -> boolean): string?
	local best: string? = nil
	local bestCount = JoeConfig.Learning.MinUses - 1
	for id, count in counts do
		if count > bestCount and not changed[id] and accept(id) then
			best, bestCount = id, count
		end
	end
	return best
end

local function floorUnder(position: Vector3, ignore: { Instance }): Vector3?
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = ignore
	local hit = Workspace:Raycast(position, Vector3.new(0, -12, 0), params)
	return if hit then hit.Position else nil
end

local function itemName(itemId: string): string
	local recipe = CraftingConfig.GetRecipe(itemId)
	return if recipe then recipe.Name else itemId
end

local function trapArt(at: Vector3): Model?
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local items = assets and assets:FindFirstChild("Items")
	local found = items and items:FindFirstChild("JoeTrap")
	if not found or not found:IsA("Model") or not found.PrimaryPart then
		return nil
	end
	local model = found:Clone()
	for _, part in model:GetDescendants() do
		if part:IsA("BasePart") then
			part.Anchored = true
			part.CanCollide = false
			part.CanTouch = false
		end
	end
	model:PivotTo(CFrame.new(at) * CFrame.Angles(0, random:NextNumber(0, math.pi * 2), 0))
	return model
end

local function trapModel(at: Vector3): Model
	local art = trapArt(at)
	if art then
		local highlight = Instance.new("Highlight")
		highlight.FillTransparency = 1
		highlight.OutlineColor = TRAP_WARNING
		highlight.DepthMode = Enum.HighlightDepthMode.Occluded
		highlight.Parent = art
		return art
	end
	local model = Instance.new("Model")
	model.Name = "JoeTrap"
	local base = Instance.new("Part")
	base.Name = "Base"
	base.Shape = Enum.PartType.Cylinder
	base.Size = Vector3.new(0.3, 2.6, 2.6)
	base.CFrame = CFrame.new(at + Vector3.new(0, 0.15, 0)) * CFrame.Angles(0, 0, math.rad(90))
	base.Color = TRAP_COLOR
	base.Material = Enum.Material.Metal
	base.Anchored = true
	base.CanCollide = false
	base.CanTouch = false
	base.Parent = model
	for side = -1, 1, 2 do
		local jaw = Instance.new("Part")
		jaw.Name = "Jaw"
		jaw.Size = Vector3.new(2.4, 0.5, 0.15)
		jaw.CFrame = CFrame.new(at + Vector3.new(0, 0.4, side * 0.9))
		jaw.Color = TRAP_COLOR
		jaw.Material = Enum.Material.Metal
		jaw.Anchored = true
		jaw.CanCollide = false
		jaw.CanTouch = false
		jaw.Parent = model
	end
	local highlight = Instance.new("Highlight")
	highlight.FillTransparency = 1
	highlight.OutlineColor = TRAP_WARNING
	highlight.DepthMode = Enum.HighlightDepthMode.Occluded
	highlight.Parent = model
	model.PrimaryPart = base
	return model
end

function JoeLearningService:_removeTrap(trap: Trap)
	local index = table.find(traps, trap)
	if index then
		table.remove(traps, index)
	end
	trap.prompt:Destroy()
	trap.model:Destroy()
end

function JoeLearningService:_spring(trap: Trap, player: Player)
	self:_removeTrap(trap)
	local config = JoeConfig.Learning.Trap
	local profile = JoeConfig.Hearing[config.Noise]
	GameEvents.NoiseEmitted:Fire(player, config.Noise :: any, trap.position, if profile then profile.loudness else 1)
	Notify:FireClient(player, { text = "You stepped in Joe's trap!", kind = "error" })

	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if not root or not root:IsA("BasePart") then
		return
	end
	-- Anchoring on the server holds the player regardless of what the sprint and stamina
	-- systems do to WalkSpeed meanwhile.
	root.Anchored = true
	held[player] = root
	task.delay(config.HoldSeconds, function()
		self:_release(player, root)
	end)
end

-- A jumpscare restores the anchor it saw when it grabbed, so a trapped player is only let go once it ends.
function JoeLearningService:_release(player: Player, root: BasePart)
	if held[player] ~= root then
		return
	end
	local controller = Loader.JoeService:Controller()
	if controller and controller.state == "jumpscare" then
		task.delay(RELEASE_RETRY, function()
			self:_release(player, root)
		end)
		return
	end
	held[player] = nil
	if root.Parent and player.Character == root.Parent and not Loader.HidingService:IsHidden(player) then
		root.Anchored = false
	end
end

function JoeLearningService:_placeTrap(doorId: string): boolean
	local door = Loader.DoorService:FindDoor(doorId)
	if not door then
		return false
	end
	local boxCFrame, size = door:GetBoundingBox()
	local across = if size.X >= size.Z then boxCFrame.LookVector else boxCFrame.RightVector
	local side = if random:NextNumber() < 0.5 then 1 else -1
	local above = boxCFrame.Position + across * TRAP_SIDE_OFFSET * side
	local floor = floorUnder(above, { door, Maps.MatchProps() })
	if not floor then
		return false
	end

	local model = trapModel(floor)
	model.Parent = Maps.MatchProps()
	janitor:Add(model, "Destroy")
	local config = JoeConfig.Learning.Trap
	local prompt = PromptKit.new({
		name = PROMPT_NAME,
		action = "Disarm trap",
		object = PromptKit.Needs(itemName(config.DisarmItem)),
		hold = config.DisarmHoldSeconds,
		parent = model.PrimaryPart,
	})
	janitor:Add(prompt, "Destroy")
	table.insert(traps, { doorId = doorId, model = model, position = floor, prompt = prompt })
	return true
end

function JoeLearningService:_boardLadder(ladderId: string): boolean
	local LadderService = Loader.LadderService
	local spot = LadderService:Spot(ladderId)
	local bottom = spot and spot.bottom
	if not spot or not bottom or not spot.placed then
		return false
	end
	local boxCFrame = bottom.CFrame + Vector3.new(0, LADDER_BOARD_SIZE.Y / 2, 0)
	local boarded = Loader.BoardsService:BoardUp(LADDER_PREFIX .. ladderId, boxCFrame, LADDER_BOARD_SIZE, function()
		LadderService:SetBoarded(ladderId, false)
	end)
	if boarded then
		LadderService:SetBoarded(ladderId, true)
	end
	return boarded
end

-- One visible change per catch: board the team's favourite shortcut or trap their favourite door.
function JoeLearningService:_learn()
	if changes >= JoeConfig.Learning.MaxChangesPerRound then
		return
	end
	local shortcut = mostUsed(shortcutUses, function(id)
		return string.sub(id, 1, #LADDER_PREFIX) == LADDER_PREFIX
	end)
	local door = mostUsed(doorUses, function(id)
		return Loader.DoorService:FindDoor(id) ~= nil
	end)
	local boardIt = shortcut ~= nil and (door == nil or random:NextNumber() < JoeConfig.Learning.BoardChance)

	if boardIt and shortcut then
		local ladderId = string.sub(shortcut, #LADDER_PREFIX + 1)
		if self:_boardLadder(ladderId) then
			changed[shortcut] = true
			changes += 1
			GameEvents.HouseChanged:Fire("Boards", shortcut)
			notifyTeam("Joe boarded up the ladder you keep using. A Crowbar will pry it open.")
			log:Info("Joe boarded '%s'", shortcut)
		end
	elseif door and self:_placeTrap(door) then
		changed[door] = true
		changes += 1
		GameEvents.HouseChanged:Fire("Trap", door)
		notifyTeam(`Joe set a trap by the {door} door. Cutters will disarm it.`)
		log:Info("Joe trapped '%s'", door)
	end
end

function JoeLearningService:_onCatch()
	if not Loader.RoundService:GetStage().joeLearns then
		return
	end
	local current = token
	task.delay(JoeConfig.Learning.DelaySeconds, function()
		if current == token and Loader.RoundService:GetPhase() == "Active" then
			self:_learn()
		end
	end)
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

function JoeLearningService:_onPrompt(player: Player, prompt: ProximityPrompt)
	for _, trap in traps do
		if trap.prompt ~= prompt then
			continue
		end
		if not heldLongEnough(player, prompt) then
			return
		end
		local character = player.Character
		local root = character and character:FindFirstChild("HumanoidRootPart")
		if not root or not root:IsA("BasePart") or not Loader.RoundService:IsInRound(player) then
			return
		end
		if (root.Position - trap.position).Magnitude > GameConfig.Interaction.Reach + REACH_SLACK then
			return
		end
		local item = JoeConfig.Learning.Trap.DisarmItem
		if not Loader.InventoryService:ConsumeCharge(player, item) then
			Notify:FireClient(player, { text = `You need {itemName(item)} to disarm it.`, kind = "error" })
			return
		end
		self:_removeTrap(trap)
		changed[trap.doorId] = nil
		Notify:FireClient(player, { text = "Trap disarmed.", kind = "success" })
		return
	end
end

function JoeLearningService:_tickTraps()
	if #traps == 0 or Loader.RoundService:GetPhase() ~= "Active" then
		return
	end
	local radius = JoeConfig.Learning.Trap.Radius
	for _, player in Loader.RoundService:GetPlayers() do
		local character = player.Character
		local root = character and character:FindFirstChild("HumanoidRootPart")
		if not root or not root:IsA("BasePart") or not Loader.RoundService:IsInRound(player) then
			continue
		end
		if root.Anchored or Loader.HidingService:IsHidden(player) then
			continue
		end
		for _, trap in traps do
			local offset = root.Position - trap.position
			if Vector3.new(offset.X, 0, offset.Z).Magnitude <= radius and math.abs(offset.Y) < 5 then
				self:_spring(trap, player)
				break
			end
		end
	end
end

function JoeLearningService:_reset()
	token += 1
	for player, root in table.clone(held) do
		held[player] = nil
		if root.Parent and player.Character == root.Parent then
			root.Anchored = false
		end
	end
	janitor:Cleanup()
	table.clear(traps)
	table.clear(doorUses)
	table.clear(shortcutUses)
	table.clear(changed)
	changes = 0
end

function JoeLearningService:_worldUse(_player: Player, itemId: string, position: Vector3): (boolean?, string?, ProximityPrompt?)
	if itemId ~= JoeConfig.Learning.Trap.DisarmItem then
		return nil
	end
	local nearest: Trap?, nearestDistance = nil, GameConfig.Interaction.Reach + REACH_SLACK
	for _, trap in traps do
		local distance = (trap.position - position).Magnitude
		if distance <= nearestDistance then
			nearest, nearestDistance = trap, distance
		end
	end
	if nearest then
		return false, "HoldPrompt", nearest.prompt
	end
	return nil
end

function JoeLearningService:Init() end

function JoeLearningService:Start()
	Loader.CraftedItemService:DefineWorldUse(function(player, itemId, position)
		return self:_worldUse(player, itemId, position)
	end)

	GameEvents.DoorUsed:Connect(function(_player: Player, doorId: string)
		doorUses[doorId] = (doorUses[doorId] or 0) + 1
	end)
	GameEvents.ShortcutUsed:Connect(function(_player: Player, shortcutId: string)
		shortcutUses[shortcutId] = (shortcutUses[shortcutId] or 0) + 1
	end)
	GameEvents.PlayerGrabbed:Connect(function()
		self:_onCatch()
	end)
	GameEvents.PlayerCaught:Connect(function()
		self:_onCatch()
	end)
	GameEvents.RoundStarted:Connect(function()
		self:_reset()
	end)
	GameEvents.RoundEnded:Connect(function()
		self:_reset()
	end)
	Players.PlayerRemoving:Connect(function(player)
		held[player] = nil
		holds[player] = nil
	end)
	ProximityPromptService.PromptButtonHoldBegan:Connect(function(prompt: ProximityPrompt, player: Player)
		if prompt.Name == PROMPT_NAME then
			holds[player] = { prompt = prompt, startedAt = os.clock() }
		end
	end)
	ProximityPromptService.PromptTriggered:Connect(function(prompt: ProximityPrompt, player: Player)
		if prompt.Name == PROMPT_NAME then
			self:_onPrompt(player, prompt)
		end
	end)
	task.spawn(function()
		while true do
			task.wait(TRAP_TICK)
			local ok, err = pcall(function()
				self:_tickTraps()
			end)
			if not ok then
				log:Error("trap tick failed: %s", tostring(err))
			end
		end
	end)
end

return JoeLearningService
