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
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local ItemPreview = require(ReplicatedStorage.Shared.Util.ItemPreview)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local Maps = require(ReplicatedStorage.Shared.Util.Maps)
local PromptKit = require(ReplicatedStorage.Shared.Util.PromptKit)
local RoundConfig = require(ReplicatedStorage.Shared.Config.RoundConfig)
local HoldCheck = require(ServerScriptService.Modules.HoldCheck)

local Notify = Packet("Notify")
local DropSecret = Packet("DropSecret")

local SPOT_TAG = "JoeSecretSpot"
local ASSET_NAME = "JoeSecret"
local VAULT_ASSET_NAME = "JoeSecretVault"
local PROMPT_NAME = "JoeSecretPrompt"
local CARRY_ATTRIBUTE = "CarryingSecret"
local REACH_SLACK = GameConfig.Interaction.ReachSlack
local DROP_RAY = 20
local PROP_COLOR = Color3.fromRGB(170, 60, 255)
local VAULT_COLOR = Color3.fromRGB(70, 74, 82)
local VAULT_SIZE = Vector3.new(4, 5, 4)

type PromptRole = "Take" | "Keycard" | "Cut"

local JoeSecretService = {}

local log = Log.new("JoeSecretService")
local janitor = Janitor.new()
local prop: Model? = nil
local vault: Model? = nil
local carrier: Player? = nil
local carried: Model? = nil
local delivered = false
local taken = false
local vaultOpen = true
local regrabAt = 0
local prompts: { [ProximityPrompt]: PromptRole } = {}
local holds: { [Player]: { prompt: ProximityPrompt, startedAt: number } } = {}

local function assetTemplate(name: string): Model?
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local items = assets and assets:FindFirstChild("Items")
	local template = items and items:FindFirstChild(name)
	return if template and template:IsA("Model") then template else nil
end

local function placeholderSecret(): Model
	local model = Instance.new("Model")
	model.Name = ASSET_NAME
	local box = Instance.new("Part")
	box.Name = "Box"
	box.Size = Vector3.new(1.4, 1, 1)
	box.Color = Color3.fromRGB(60, 40, 30)
	box.Material = Enum.Material.Wood
	box.Parent = model
	local core = Instance.new("Part")
	core.Name = "Core"
	core.Shape = Enum.PartType.Ball
	core.Size = Vector3.new(0.7, 0.7, 0.7)
	core.Color = PROP_COLOR
	core.Material = Enum.Material.Neon
	core.CFrame = box.CFrame + Vector3.new(0, 0.7, 0)
	core.Parent = model
	local light = Instance.new("PointLight")
	light.Color = PROP_COLOR
	light.Range = 10
	light.Brightness = 2
	light.Parent = core
	model.PrimaryPart = box
	box.PivotOffset = CFrame.new(0, -box.Size.Y / 2, 0)
	return model
end

local function placeholderVault(): Model
	local model = Instance.new("Model")
	model.Name = VAULT_ASSET_NAME
	local cage = Instance.new("Part")
	cage.Name = "Cage"
	cage.Size = VAULT_SIZE
	cage.Color = VAULT_COLOR
	cage.Material = Enum.Material.DiamondPlate
	cage.Transparency = 0.35
	cage.Parent = model
	model.PrimaryPart = cage
	cage.PivotOffset = CFrame.new(0, -VAULT_SIZE.Y / 2, 0)
	return model
end

local function prepare(model: Model, anchored: boolean)
	for _, part in model:GetDescendants() do
		if part:IsA("BasePart") then
			part.Anchored = anchored
			part.CanCollide = false
			part.CanTouch = false
			part.Massless = not anchored
		end
	end
	local primary = model.PrimaryPart
	if primary then
		for _, part in model:GetDescendants() do
			if part:IsA("BasePart") and part ~= primary then
				local weld = Instance.new("WeldConstraint")
				weld.Part0 = primary
				weld.Part1 = part
				weld.Parent = primary
			end
		end
	end
end

local function newModel(name: string, fallback: () -> Model): Model
	local template = assetTemplate(name)
	local model = if template then template:Clone() else fallback()
	if not model.PrimaryPart then
		model.PrimaryPart = model:FindFirstChildWhichIsA("BasePart", true)
	end
	return model
end

local function rootOf(player: Player): BasePart?
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	return if root and root:IsA("BasePart") then root else nil
end

local function notifyTeam(text: string, kind: string)
	for _, member in Loader.RoundService:GetPlayers() do
		if member.Parent then
			Notify:FireClient(member, { text = text, kind = kind })
		end
	end
end

local function addPrompt(part: BasePart, role: PromptRole, action: string, object: string, hold: number, slot: number?)
	local prompt = PromptKit.new({
		name = PROMPT_NAME,
		action = action,
		object = object,
		hold = hold,
		slot = slot,
		parent = part,
	})
	prompts[prompt] = role
	janitor:Add(prompt, "Destroy")
	return prompt
end

local function spotFor(stageId: number): BasePart?
	local best: BasePart? = nil
	local bestStage = -math.huge
	for _, spot in Maps.TaggedParts(SPOT_TAG) do
		local stage = spot:GetAttribute("Stage")
		local value = if type(stage) == "number" then stage else 1
		if value <= stageId and value > bestStage then
			best, bestStage = spot, value
		end
	end
	return best
end

local function floorBelow(position: Vector3, ignore: { Instance }): Vector3
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = ignore
	local hit = Workspace:Raycast(position, Vector3.new(0, -DROP_RAY, 0), params)
	return if hit then hit.Position else position
end

function JoeSecretService:Carrier(): Player?
	return carrier
end

function JoeSecretService:IsDelivered(): boolean
	return delivered
end

function JoeSecretService:ExitsOpen(): boolean
	return carrier ~= nil or delivered
end

function JoeSecretService:Snapshot(): { [string]: any }
	return {
		carrierUserId = if carrier then carrier.UserId else nil,
		taken = taken,
		delivered = delivered,
		vaultOpen = vaultOpen,
	}
end

function JoeSecretService:_placeProp(at: CFrame)
	local model = newModel(ASSET_NAME, placeholderSecret)
	prepare(model, true)
	model:PivotTo(at)
	model.Parent = Maps.MatchProps()
	janitor:Add(model, "Destroy")
	prop = model
	local part = model.PrimaryPart
	if part then
		local prompt = addPrompt(part, "Take", "Take", "Joe's secret", RoundConfig.Secret.PickupHoldSeconds)
		prompt.Enabled = vaultOpen
	end
end

function JoeSecretService:_attach(player: Player)
	local character = player.Character
	local torso = character and (character:FindFirstChild("UpperTorso") or character:FindFirstChild("Torso"))
	if not torso or not torso:IsA("BasePart") then
		return
	end
	local model = newModel(ASSET_NAME, placeholderSecret)
	prepare(model, false)
	model.Name = "CarriedSecret"
	model:PivotTo(torso.CFrame * CFrame.new(0, -0.6, torso.Size.Z / 2 + 0.6))
	local primary = model.PrimaryPart
	if primary then
		local weld = Instance.new("WeldConstraint")
		weld.Part0 = torso
		weld.Part1 = primary
		weld.Parent = primary
	end
	model.Parent = character
	carried = model
end

function JoeSecretService:_clearCarry()
	if carried then
		carried:Destroy()
		carried = nil
	end
	if carrier then
		carrier:SetAttribute(CARRY_ATTRIBUTE, nil)
	end
	carrier = nil
end

function JoeSecretService:_take(player: Player, part: BasePart)
	if carrier or delivered or not vaultOpen or os.clock() < regrabAt then
		return
	end
	local root = rootOf(player)
	if not root or not Loader.RoundService:IsInRound(player) then
		return
	end
	if (root.Position - part.Position).Magnitude > GameConfig.Interaction.Reach + REACH_SLACK then
		return
	end

	if prop then
		prop:Destroy()
		prop = nil
	end
	carrier = player
	player:SetAttribute(CARRY_ATTRIBUTE, true)
	self:_attach(player)

	local first = not taken
	taken = true
	if first then
		Loader.ObjectiveService:CompleteGate(player, "TakeSecret", part.Position)
		GameEvents.SecretTaken:Fire(player)
		Loader.DoorService:ReleaseExitDoors()
		notifyTeam(`{player.DisplayName} has Joe's secret! Get it to the exit.`, "success")
	else
		notifyTeam(`{player.DisplayName} picked up Joe's secret.`, "info")
	end
	log:Info("%s took the secret", player.Name)
	Loader.ObjectiveService:Broadcast()
end

-- The secret is never used up: it lands where its carrier stood, for anyone to pick up.
function JoeSecretService:Drop(player: Player, at: Vector3?): boolean
	if carrier ~= player then
		return false
	end
	local root = rootOf(player)
	local spot = spotFor(Loader.RoundService:GetStageId())
	local from = at or (if root then root.Position elseif spot then spot.Position else nil)
	self:_clearCarry()
	if not from then
		return false
	end
	local ignore: { Instance } = { Maps.MatchProps() }
	if player.Character then
		table.insert(ignore, player.Character)
	end
	regrabAt = os.clock() + RoundConfig.Secret.RegrabSeconds
	self:_placeProp(CFrame.new(floorBelow(from, ignore)))
	notifyTeam(`{player.DisplayName} dropped Joe's secret.`, "error")
	Loader.ObjectiveService:Broadcast()
	return true
end

function JoeSecretService:_openVault(player: Player, role: PromptRole, part: BasePart)
	if vaultOpen or not Loader.RoundService:IsInRound(player) then
		return
	end
	local root = rootOf(player)
	if not root or (root.Position - part.Position).Magnitude > GameConfig.Interaction.Reach + REACH_SLACK then
		return
	end
	local config = RoundConfig.Secret
	local InventoryService = Loader.InventoryService
	if role == "Keycard" then
		if not InventoryService:ConsumeCharge(player, config.VaultKeycard) then
			Notify:FireClient(player, { text = "You need the keycard from the Second Key Room.", kind = "error" })
			return
		end
	else
		if not InventoryService:ConsumeCharge(player, config.VaultCutter) then
			Notify:FireClient(player, { text = "You need Cutters to cut the vault wiring.", kind = "error" })
			return
		end
		Loader.PuzzleService:RaiseAlarm(player, part.Position)
		GameEvents.ShortcutUsed:Fire(player, "VaultCut")
		notifyTeam("The vault alarm is ringing. Joe is on his way down!", "error")
	end

	vaultOpen = true
	if vault then
		vault:Destroy()
		vault = nil
	end
	for prompt, promptRole in prompts do
		if promptRole == "Take" then
			prompt.Enabled = true
		end
	end
	Loader.ObjectiveService:CompleteGate(player, "Vault", part.Position)
end

function JoeSecretService:_buildVault(at: CFrame)
	local model = newModel(VAULT_ASSET_NAME, placeholderVault)
	prepare(model, true)
	model:PivotTo(at)
	model.Parent = Maps.MatchProps()
	janitor:Add(model, "Destroy")
	vault = model
	local part = model.PrimaryPart
	if not part then
		return
	end
	local config = RoundConfig.Secret
	local keycard = PromptKit.Needs(ItemPreview.DisplayName("Item", config.VaultKeycard))
	local cutter = PromptKit.Needs(ItemPreview.DisplayName("Item", config.VaultCutter))
	addPrompt(part, "Keycard", "Swipe keycard", keycard, config.VaultKeycardHoldSeconds, 1)
	addPrompt(part, "Cut", "Cut the wiring (loud)", cutter, config.VaultCutHoldSeconds, 2)
end

function JoeSecretService:_setup()
	self:_teardown()
	local stageId = Loader.RoundService:GetStageId()
	local spot = spotFor(stageId)
	if not spot then
		log:Warn("no %s part for stage %d; the round cannot be won", SPOT_TAG, stageId)
		return
	end
	local vaultGate = Loader.ObjectiveService:Get("Vault")
	vaultOpen = not (vaultGate and vaultGate.stage <= stageId)
	local floor = spot.CFrame * CFrame.new(0, -spot.Size.Y / 2, 0)
	if not vaultOpen then
		self:_buildVault(floor)
	end
	self:_placeProp(floor)
end

function JoeSecretService:_teardown()
	self:_clearCarry()
	janitor:Cleanup()
	table.clear(prompts)
	prop = nil
	vault = nil
	delivered = false
	taken = false
	vaultOpen = true
	regrabAt = 0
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

function JoeSecretService:_worldUse(_player: Player, itemId: string, position: Vector3): (boolean?, string?, ProximityPrompt?)
	local config = RoundConfig.Secret
	local part = vault and vault.PrimaryPart
	if vaultOpen or not part or (itemId ~= config.VaultKeycard and itemId ~= config.VaultCutter) then
		return nil
	end
	if (part.Position - position).Magnitude > GameConfig.Interaction.Reach + REACH_SLACK then
		return nil
	end
	local role: PromptRole = if itemId == config.VaultKeycard then "Keycard" else "Cut"
	for prompt, promptRole in prompts do
		if promptRole == role and prompt.Parent == part then
			return false, "HoldPrompt", prompt
		end
	end
	return nil
end

function JoeSecretService:Init() end

function JoeSecretService:Start()
	Loader.CraftedItemService:DefineWorldUse(function(player, itemId, position)
		return self:_worldUse(player, itemId, position)
	end)

	ProximityPromptService.PromptButtonHoldBegan:Connect(function(prompt: ProximityPrompt, player: Player)
		if prompts[prompt] then
			holds[player] = { prompt = prompt, startedAt = os.clock() }
		end
	end)
	ProximityPromptService.PromptTriggered:Connect(function(prompt: ProximityPrompt, player: Player)
		local role = prompts[prompt]
		local part = prompt.Parent
		if not role or not part or not part:IsA("BasePart") then
			return
		end
		if not heldLongEnough(player, prompt) then
			return
		end
		if role == "Take" then
			self:_take(player, part)
		else
			self:_openVault(player, role, part)
		end
	end)

	DropSecret.OnServerEvent:Connect(function(player)
		if Loader.RoundService:IsInRound(player) then
			self:Drop(player)
		end
	end)

	-- PlayerGrabbed fires before the catch sends the player back to the yard, so the secret
	-- lands where Joe caught them.
	GameEvents.PlayerGrabbed:Connect(function(player: Player)
		self:Drop(player)
	end)
	GameEvents.PlayerCaught:Connect(function(player: Player)
		self:Drop(player)
	end)

	GameEvents.PlayerEscaped:Connect(function(player: Player)
		if carrier ~= player then
			return
		end
		self:_clearCarry()
		delivered = true
		Loader.ObjectiveService:CompleteGate(player, "Deliver")
		GameEvents.SecretDelivered:Fire(player)
		notifyTeam(`{player.DisplayName} got Joe's secret out! Everyone, escape!`, "success")
	end)

	GameEvents.RoundStarted:Connect(function()
		self:_setup()
	end)
	GameEvents.RoundEnded:Connect(function()
		self:_teardown()
	end)

	Players.PlayerRemoving:Connect(function(player)
		holds[player] = nil
		self:Drop(player)
	end)
end

return JoeSecretService
