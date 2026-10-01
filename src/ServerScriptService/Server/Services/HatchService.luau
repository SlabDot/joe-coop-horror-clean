--!strict
local ProximityPromptService = game:GetService("ProximityPromptService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Janitor = require(ReplicatedStorage.Packages.Janitor)
local CraftingConfig = require(ReplicatedStorage.Shared.Config.CraftingConfig)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local Maps = require(ReplicatedStorage.Shared.Util.Maps)
local RoundConfig = require(ReplicatedStorage.Shared.Config.RoundConfig)

local Notify = Packet("Notify")

local HATCH_TAG = "JoeHatch"
local PROMPT_NAME = "HatchLockPrompt"
local BOARDS_GATE = "HatchBoards"
local REACH_SLACK = 4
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
	local recipe = CraftingConfig.GetRecipe(itemId)
	return if recipe then recipe.Name else itemId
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

local function addPrompt(part: BasePart, lock: Lock, action: string, objectText: string, hold: number)
	local prompt = Instance.new("ProximityPrompt")
	prompt.Name = PROMPT_NAME
	prompt.ActionText = action
	prompt.ObjectText = objectText
	prompt.HoldDuration = hold
	prompt.MaxActivationDistance = GameConfig.Interaction.Reach
	prompt.RequiresLineOfSight = false
	prompt.Parent = part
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

function HatchService:_onTriggered(player: Player, prompt: ProximityPrompt)
	local lock = locks[prompt]
	local part = prompt.Parent
	if not lock or not part or not part:IsA("BasePart") or not Loader.RoundService:IsInRound(player) then
		return
	end
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if not root or not root:IsA("BasePart") then
		return
	end
	if (root.Position - part.Position).Magnitude > GameConfig.Interaction.Reach + REACH_SLACK then
		return
	end

	local config = RoundConfig.Hatch
	local InventoryService = Loader.InventoryService
	if lock.kind == "Boards" then
		if not InventoryService:ConsumeCharge(player, config.Tool) then
			Notify:FireClient(player, { text = `The boards need a {itemName(config.Tool)}.`, kind = "error" })
			return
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
			return
		end
	end
	self:_remove(player, prompt, lock)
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

	local surface = top.CFrame * CFrame.new(0, top.Size.Y / 2 + PLANK_SIZE.Y / 2, 0)
	local boards = Instance.new("Model")
	boards.Name = "Boards"
	local first = propPart(boards, "Plank", PLANK_SIZE, PLANK_COLOR, surface * CFrame.Angles(0, math.rad(35), 0))
	propPart(boards, "Plank", PLANK_SIZE, PLANK_COLOR, surface * CFrame.Angles(0, math.rad(-35), 0))
	for _, plank in boards:GetChildren() do
		(plank :: BasePart).Material = Enum.Material.Wood
	end
	boards.PrimaryPart = first
	boards.Parent = folder
	addPrompt(first, { kind = "Boards", model = boards }, "Pry off boards", `Needs {itemName(config.Tool)}`, config.BoardsHoldSeconds)
	remaining = 1

	for index, color in stage.padlocks do
		local offset = PADLOCK_OFFSETS[index] or Vector3.zero
		local padlock = propPart(
			folder,
			`{color}Padlock`,
			PADLOCK_SIZE,
			PADLOCK_COLORS[color] or Color3.new(1, 1, 1),
			surface * CFrame.new(offset + Vector3.new(0, PADLOCK_SIZE.Y / 2, 0))
		)
		padlock.Material = Enum.Material.Metal
		local key = config.PadlockKeys[color]
		addPrompt(
			padlock,
			{ kind = "Padlock", color = color, model = padlock },
			`Unlock {color:lower()} padlock`,
			`Needs {itemName(key)}`,
			config.PadlockHoldSeconds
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

function HatchService:Init() end

function HatchService:Start()
	ProximityPromptService.PromptTriggered:Connect(function(prompt: ProximityPrompt, player: Player)
		if prompt.Name == PROMPT_NAME then
			self:_onTriggered(player, prompt)
		end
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
