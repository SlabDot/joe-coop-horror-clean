--!strict
local Players = game:GetService("Players")
local ProximityPromptService = game:GetService("ProximityPromptService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Janitor = require(ReplicatedStorage.Packages.Janitor)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local ItemPreview = require(ReplicatedStorage.Shared.Util.ItemPreview)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local Maps = require(ReplicatedStorage.Shared.Util.Maps)
local PromptKit = require(ReplicatedStorage.Shared.Util.PromptKit)
local RoundConfig = require(ReplicatedStorage.Shared.Config.RoundConfig)
local HoldCheck = require(ServerScriptService.Modules.HoldCheck)

local Notify = Packet("Notify")

local HATCH_TAG = "JoeHatch"
local PROMPT_NAME = "HatchLockPrompt"
local BOARDS_GATE = "HatchBoards"
local REACH_SLACK = GameConfig.Interaction.ReachSlack
local PLANK_SIZE = Vector3.new(7, 0.4, 1)
local PLANK_COLOR = Color3.fromRGB(120, 85, 55)
local PADLOCK_SIZE = Vector3.new(0.8, 1, 0.4)
local PADLOCK_COLORS: { [string]: Color3 } = {
	Red = Color3.fromRGB(200, 40, 40),
	Blue = Color3.fromRGB(40, 90, 220),
	Yellow = Color3.fromRGB(235, 200, 40),
}
-- Padlocks sit around the hatch edge, far enough apart that each one's prompt is the nearest
-- to someone standing beside it.
local PADLOCK_OFFSETS = {
	Vector3.new(-2.6, 0, 0),
	Vector3.new(2.6, 0, 0),
	Vector3.new(0, 0, 2.6),
}

type Lock = {
	kind: "Boards" | "Padlock",
	color: string?,
	model: Instance,
}

local HatchService = {}

local log = Log.new("HatchService")
local janitor = Janitor.new()
local locks: { [ProximityPrompt]: Lock } = {}
local holds: { [Player]: { prompt: ProximityPrompt, startedAt: number } } = {}
local remaining = 0

local function hatchTop(): BasePart?
	for _, part in Maps.TaggedParts(HATCH_TAG) do
		if part:GetAttribute("Side") ~= "Bottom" then
			return part
		end
	end
	return nil
end

local function itemName(itemId: string): string
	return ItemPreview.DisplayName("Item", itemId)
end

local function propPart(parent: Instance, name: string, size: Vector3, color: Color3, cframe: CFrame): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Size = size
	part.Color = color
	part.Anchored = true
	part.CanCollide = false
	part.CanTouch = false
	part.CFrame = cframe
	part.Parent = parent
	return part
end

-- Art from ReplicatedStorage.Assets.Items when it exists; its pivot is the bottom centre, so it
-- sits on whatever floor point it is pivoted to.
local function template(name: string): Model?
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local items = assets and assets:FindFirstChild("Items")
	local found = items and items:FindFirstChild(name)
	if not found or not found:IsA("Model") or not found.PrimaryPart then
		return nil
	end
	local model = found:Clone()
	for _, part in model:GetDescendants() do
		if part:IsA("BasePart") then
			part.Anchored = true
			part.CanCollide = false
		end
	end
	return model
end

local function placeBoards(parent: Instance, floor: CFrame): (Model, BasePart)
	local art = template("HatchBoards")
	if art then
		art.Name = "Boards"
		art:PivotTo(floor)
		art.Parent = parent
		return art, art.PrimaryPart :: BasePart
	end
	local surface = floor * CFrame.new(0, PLANK_SIZE.Y / 2, 0)
	local boards = Instance.new("Model")
	boards.Name = "Boards"
	local first = propPart(boards, "Plank", PLANK_SIZE, PLANK_COLOR, surface * CFrame.Angles(0, math.rad(35), 0))
	propPart(boards, "Plank", PLANK_SIZE, PLANK_COLOR, surface * CFrame.Angles(0, math.rad(-35), 0))
	for _, plank in boards:GetChildren() do
		(plank :: BasePart).Material = Enum.Material.Wood
	end
	boards.PrimaryPart = first
	boards.Parent = parent
	return boards, first
end

local function placePadlock(parent: Instance, floor: CFrame, color: string): (Instance, BasePart)
	local tint = PADLOCK_COLORS[color] or Color3.new(1, 1, 1)
	local art = template("HatchPadlock")
	if art then
		art.Name = `{color}Padlock`
		local body = art:FindFirstChild("Body", true)
		if body and body:IsA("BasePart") then
			body.Color = tint
		end
		art:PivotTo(floor)
		art.Parent = parent
		return art, art.PrimaryPart :: BasePart
	end
	local padlock = propPart(parent, `{color}Padlock`, PADLOCK_SIZE, tint, floor * CFrame.new(0, PADLOCK_SIZE.Y / 2, 0))
	padlock.Material = Enum.Material.Metal
	return padlock, padlock
end

local function addPrompt(part: BasePart, lock: Lock, action: string, objectText: string, hold: number, slot: number)
	local prompt = PromptKit.new({
		name = PROMPT_NAME,
		action = action,
		object = objectText,
		hold = hold,
		slot = slot,
		parent = part,
	})
	locks[prompt] = lock
end

-- True once the boards and every padlock this stage puts on the hatch are gone.
function HatchService:IsOpen(): boolean
	return remaining <= 0
end

function HatchService:_remove(player: Player, prompt: ProximityPrompt, lock: Lock)
	locks[prompt] = nil
	local position = (prompt.Parent :: BasePart).Position
	lock.model:Destroy()
	remaining -= 1

	local gate = if lock.kind == "Boards" then BOARDS_GATE else `{lock.color}Padlock`
	Loader.ObjectiveService:CompleteGate(player, gate, position)
	if self:IsOpen() then
		for _, member in Loader.RoundService:GetPlayers() do
			if member.Parent then
				Notify:FireClient(member, { text = "The basement hatch is open!", kind = "success" })
			end
		end
		Loader.BasementService:RefreshPrompts()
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

function HatchService:_onTriggered(player: Player, prompt: ProximityPrompt): boolean
	local lock = locks[prompt]
	local part = prompt.Parent
	if not lock or not part or not part:IsA("BasePart") or not Loader.RoundService:IsInRound(player) then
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
	if (root.Position - part.Position).Magnitude > GameConfig.Interaction.Reach + REACH_SLACK then
		return false
	end

	local config = RoundConfig.Hatch
	local InventoryService = Loader.InventoryService
	if lock.kind == "Boards" then
		if not InventoryService:ConsumeCharge(player, config.Tool) then
			Notify:FireClient(player, { text = `The boards need a {itemName(config.Tool)}.`, kind = "error" })
			return false
		end
	else
		local key = config.PadlockKeys[lock.color or ""]
		local opened = (key ~= nil and InventoryService:ConsumeCharge(player, key))
			or InventoryService:ConsumeCharge(player, config.UniversalKey)
		if not opened then
			Notify:FireClient(player, {
				text = `This padlock needs the {itemName(key or "")} or a {itemName(config.UniversalKey)}.`,
				kind = "error",
			})
			return false
		end
	end
	self:_remove(player, prompt, lock)
	return true
end

function HatchService:_setup()
	self:_teardown()
	local top = hatchTop()
	if not top then
		log:Warn("no %s Top part; the hatch has no locks", HATCH_TAG)
		return
	end
	local stage = Loader.RoundService:GetStage()
	local config = RoundConfig.Hatch
	local folder = Instance.new("Folder")
	folder.Name = "HatchLocks"
	folder.Parent = Maps.MatchProps()
	janitor:Add(folder, "Destroy")

	local floor = top.CFrame * CFrame.new(0, top.Size.Y / 2, 0)
	local boards, boardsPart = placeBoards(folder, floor)
	addPrompt(
		boardsPart,
		{ kind = "Boards", model = boards },
		"Pry off boards",
		PromptKit.Needs(itemName(config.Tool)),
		config.BoardsHoldSeconds,
		1
	)
	remaining = 1

	for index, color in stage.padlocks do
		local offset = PADLOCK_OFFSETS[index] or Vector3.zero
		local padlock, padlockPart = placePadlock(folder, floor * CFrame.new(offset), color)
		local key = config.PadlockKeys[color]
		addPrompt(
			padlockPart,
			{ kind = "Padlock", color = color, model = padlock },
			`Unlock {color:lower()} padlock`,
			PromptKit.Needs(`{itemName(key)} or {itemName(config.UniversalKey)}`),
			config.PadlockHoldSeconds,
			index + 1
		)
		remaining += 1
	end

	for prompt in locks do
		janitor:Add(prompt, "Destroy")
	end
	Loader.BasementService:RefreshPrompts()
end

function HatchService:_teardown()
	janitor:Cleanup()
	table.clear(locks)
	remaining = 0
end

function HatchService:_worldUse(_player: Player, itemId: string, position: Vector3): (boolean?, string?, ProximityPrompt?)
	local config = RoundConfig.Hatch
	local nearest: ProximityPrompt? = nil
	local nearestDistance = GameConfig.Interaction.Reach + REACH_SLACK
	for prompt, lock in locks do
		local part = prompt.Parent
		if not prompt.Enabled or not part or not part:IsA("BasePart") then
			continue
		end
		local distance = (part.Position - position).Magnitude
		local fits = if lock.kind == "Boards"
			then itemId == config.Tool
			else itemId == config.UniversalKey or itemId == config.PadlockKeys[lock.color or ""]
		if fits and distance <= nearestDistance then
			nearest = prompt
			nearestDistance = distance
		end
	end
	if nearest then
		return false, "HoldPrompt", nearest
	end
	return nil
end

function HatchService:Init() end

function HatchService:Start()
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
	-- BasementService builds its hatch prompts on RoundStarted too; deferring lets them exist
	-- before the locks disable the way down.
	GameEvents.RoundStarted:Connect(function()
		task.defer(function()
			self:_setup()
		end)
	end)
	GameEvents.RoundEnded:Connect(function()
		self:_teardown()
	end)
end

return HatchService
