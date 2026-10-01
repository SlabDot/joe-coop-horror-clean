--!strict
local Debris = game:GetService("Debris")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local Workspace = game:GetService("Workspace")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
local Janitor = require(ReplicatedStorage.Packages.Janitor)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local CosmeticsConfig = require(ReplicatedStorage.Shared.Config.CosmeticsConfig)
local PlayerProfile = require(ServerScriptService.Modules.PlayerProfile)

local EQUIPPED_KEY = "EquippedCosmetics"
local TRAIL_TOP = "CosmeticTrailTop"
local TRAIL_BOTTOM = "CosmeticTrailBottom"

local BODY_COLOR_FIELDS: { [string]: { string } } = {
	head = { "HeadColor3" },
	torso = { "TorsoColor3" },
	arms = { "LeftArmColor3", "RightArmColor3" },
	legs = { "LeftLegColor3", "RightLegColor3" },
}

local CosmeticService = {}

type Worn = {
	character: Model,
	janitor: any,
}

local log = Log.new("CosmeticService")
local worn: { [Player]: Worn } = {}
local generation: { [Player]: number } = {}

local function assetFolder(): Instance?
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	return assets and assets:FindFirstChild(CosmeticsConfig.AssetFolder)
end

local function findAsset(cosmeticId: string): Instance?
	local folder = assetFolder()
	local asset = folder and folder:FindFirstChild(cosmeticId)
	if not asset then
		log:Warn("no asset '%s' in ReplicatedStorage.Assets.%s", cosmeticId, CosmeticsConfig.AssetFolder)
	end
	return asset
end

local function bodyGroup(partName: string): string?
	if partName == "Head" then
		return "head"
	elseif string.find(partName, "Torso") then
		return "torso"
	elseif string.find(partName, "Arm") or string.find(partName, "Hand") then
		return "arms"
	elseif string.find(partName, "Leg") or string.find(partName, "Foot") then
		return "legs"
	end
	return nil
end

local function stillWorn(character: Model): boolean
	return character.Parent ~= nil
end

local function stash(janitor: any, character: Model, instance: Instance)
	local parent = instance.Parent
	instance.Parent = nil
	janitor:Add(function()
		if stillWorn(character) and parent and parent.Parent ~= nil then
			pcall(function()
				instance.Parent = parent
			end)
		else
			instance:Destroy()
		end
	end, true)
end

local function applySkin(janitor: any, character: Model, skin: CosmeticsConfig.Skin)
	local bodyColors = character:FindFirstChildOfClass("BodyColors")
	if bodyColors then
		local colors = bodyColors :: any
		local original: { [string]: Color3 } = {}
		for group, fields in BODY_COLOR_FIELDS do
			local color = (skin :: any)[group]
			if color then
				for _, field in fields do
					original[field] = colors[field]
					colors[field] = color
				end
			end
		end
		janitor:Add(function()
			if not stillWorn(character) or bodyColors.Parent == nil then
				return
			end
			for field, color in original do
				colors[field] = color
			end
		end, true)
	end

	for _, child in character:GetChildren() do
		if not child:IsA("BasePart") then
			continue
		end
		local group = bodyGroup(child.Name)
		local color = group and (skin :: any)[group]
		if not color then
			continue
		end
		local part = child :: BasePart
		local originalColor, originalMaterial = part.Color, part.Material
		part.Color = color
		if skin.material then
			part.Material = skin.material
		end
		janitor:Add(function()
			if stillWorn(character) and part.Parent then
				part.Color = originalColor
				part.Material = originalMaterial
			end
		end, true)
	end

	if skin.hideClothing then
		for _, child in character:GetChildren() do
			if child:IsA("Clothing") or child:IsA("ShirtGraphic") then
				stash(janitor, character, child)
			end
		end
	end
end

local function applyHat(janitor: any, character: Model, humanoid: Humanoid, cosmeticId: string)
	local asset = findAsset(cosmeticId)
	if not asset or not asset:IsA("Accessory") then
		return
	end
	local replaced: { [Enum.AccessoryType]: boolean } = {}
	for _, accessoryType in CosmeticsConfig.HatReplacesTypes do
		replaced[accessoryType] = true
	end
	for _, child in character:GetChildren() do
		if child:IsA("Accessory") and replaced[child.AccessoryType] then
			stash(janitor, character, child)
		end
	end
	local hat = asset:Clone()
	hat:SetAttribute("Cosmetic", cosmeticId)
	humanoid:AddAccessory(hat)
	janitor:Add(hat, "Destroy")
end

local function applyTrail(janitor: any, character: Model, cosmeticId: string)
	local root = character:FindFirstChild("HumanoidRootPart")
	local asset = findAsset(cosmeticId)
	if not root or not root:IsA("BasePart") or not asset or not asset:IsA("Trail") then
		return
	end
	local top = janitor:Add(Instance.new("Attachment"), "Destroy")
	top.Name = TRAIL_TOP
	top.Position = CosmeticsConfig.TrailTop
	top.Parent = root
	local bottom = janitor:Add(Instance.new("Attachment"), "Destroy")
	bottom.Name = TRAIL_BOTTOM
	bottom.Position = CosmeticsConfig.TrailBottom
	bottom.Parent = root
	local trail = janitor:Add(asset:Clone(), "Destroy") :: Trail
	trail.Attachment0 = top
	trail.Attachment1 = bottom
	trail.Enabled = true
	trail.Parent = root
end

local function waitForAppearance(player: Player, character: Model)
	if player:HasAppearanceLoaded() then
		return
	end
	local deadline = os.clock() + CosmeticsConfig.AppearanceWaitSeconds
	while not player:HasAppearanceLoaded() and character.Parent and os.clock() < deadline do
		task.wait(0.1)
	end
end

function CosmeticService:GetEquipped(player: Player, slot: string): string?
	local data = PlayerProfile.Get(player)
	local equipped = data and data[EQUIPPED_KEY]
	local cosmeticId = type(equipped) == "table" and equipped[slot] or nil
	if type(cosmeticId) ~= "string" then
		return nil
	end
	local entry = Loader.ShopService:FindEntry(cosmeticId)
	if not entry or entry.slot ~= slot or not Loader.ShopService:Owns(player, entry) then
		return nil
	end
	return cosmeticId
end

function CosmeticService:Clear(player: Player)
	local current = worn[player]
	if current then
		worn[player] = nil
		current.janitor:Destroy()
	end
end

function CosmeticService:Apply(player: Player)
	local stamp = (generation[player] or 0) + 1
	generation[player] = stamp
	local character = player.Character
	if not character or not PlayerProfile.IsLoaded(player) then
		return
	end
	waitForAppearance(player, character)
	if generation[player] ~= stamp or player.Character ~= character or not character.Parent then
		return
	end
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	if not humanoid then
		return
	end

	self:Clear(player)
	local janitor = Janitor.new()
	worn[player] = { character = character, janitor = janitor }

	local skinId = self:GetEquipped(player, "Skin")
	local skin = skinId and CosmeticsConfig.Skins[skinId]
	if skin then
		applySkin(janitor, character, skin)
	elseif skinId then
		log:Warn("skin '%s' has no CosmeticsConfig.Skins row", skinId)
	end
	local hatId = self:GetEquipped(player, "Hat")
	if hatId then
		applyHat(janitor, character, humanoid, hatId)
	end
	local trailId = self:GetEquipped(player, "Trail")
	if trailId then
		applyTrail(janitor, character, trailId)
	end
end

function CosmeticService:PlayDeathEffect(player: Player)
	local effectId = self:GetEquipped(player, "DeathEffect")
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if not effectId or not root or not root:IsA("BasePart") then
		return
	end
	local asset = findAsset(effectId)
	if not asset or not (asset:IsA("Model") or asset:IsA("BasePart")) then
		return
	end
	local effect = asset:Clone() :: any
	effect:PivotTo(root.CFrame)
	effect.Parent = Workspace
	for _, descendant in effect:GetDescendants() do
		if descendant:IsA("ParticleEmitter") then
			descendant:Emit(tonumber(descendant:GetAttribute("EmitCount")) or CosmeticsConfig.DefaultEmitCount)
		elseif descendant:IsA("Sound") then
			descendant:Play()
		end
	end
	Debris:AddItem(effect, CosmeticsConfig.DeathEffectSeconds)
end

function CosmeticService:Init() end

function CosmeticService:Start()
	local function refresh(player: Player)
		task.spawn(self.Apply, self, player)
	end

	local function bind(player: Player)
		player.CharacterAdded:Connect(function()
			self:Clear(player)
			refresh(player)
		end)
		player.CharacterRemoving:Connect(function()
			self:Clear(player)
		end)
	end
	for _, player in Players:GetPlayers() do
		bind(player)
	end
	Players.PlayerAdded:Connect(bind)

	PlayerProfile.OnLoaded(refresh)

	Loader.DataManager.Changed:Connect(function(player: Player, path: string)
		if string.sub(path, 1, #EQUIPPED_KEY) == EQUIPPED_KEY then
			refresh(player)
		end
	end)

	GameEvents.PlayerCaught:Connect(function(player)
		self:PlayDeathEffect(player)
	end)

	Players.PlayerRemoving:Connect(function(player)
		self:Clear(player)
		generation[player] = nil
	end)
end

return CosmeticService
