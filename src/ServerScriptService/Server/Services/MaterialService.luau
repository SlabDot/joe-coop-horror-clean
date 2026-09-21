--!strict
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local PacketGuard = require(ServerScriptService.Modules.PacketGuard)
local CraftingConfig = require(ReplicatedStorage.Shared.Config.CraftingConfig)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local JoeConfig = require(ReplicatedStorage.Shared.Config.JoeConfig)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local Maps = require(ReplicatedStorage.Shared.Util.Maps)
local RoomGraph = require(ReplicatedStorage.Shared.Config.RoomGraph)

local MaterialSnapshot = Packet("MaterialSnapshot")
local RequestMaterials = Packet("RequestMaterials")
local CollectMaterial = Packet("CollectMaterial")

local SPAWN_TAG = "JoeMaterialSpawn"
local ASSET_FOLDER = "Materials"
-- Slack on the configured reach, so a player at the very edge is not rejected over one frame
-- of movement between their click and the server reading their position.
local REACH_SLACK = 4

type Node = {
	uid: string,
	materialId: string,
	part: BasePart,
	concealed: boolean,
	model: Model?,
}

local MaterialService = {}

local log = Log.new("MaterialService")
local nodes: { [string]: Node } = {}
local warnedModel: { [string]: boolean } = {}

local function materialsOfRarity(rarity: string): { string }
	local ids = {}
	for id, material in CraftingConfig.Materials do
		if material.rarity == rarity then
			table.insert(ids, id)
		end
	end
	table.sort(ids)
	return ids
end

-- A node is "deep" when its room is more than one hop from the entry hall; Rare and Secret
-- materials are forced into those rooms so the good loot is never in the first room.
local function isDeepRoom(roomId: string?): boolean
	if not roomId then
		return false
	end
	local hops = RoomGraph.Hops("Entryway", roomId, true)
	return hops ~= nil and hops > 1
end

local function roomIdOf(part: BasePart): string?
	local current: Instance? = part
	while current and current ~= workspace do
		if current:IsA("Model") then
			local id = current:GetAttribute("RoomId")
			if type(id) == "string" then
				return id
			end
		end
		current = current.Parent
	end
	return nil
end

local function assetFor(materialId: string): Model?
	local material = CraftingConfig.Materials[materialId]
	if not material then
		return nil
	end

	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local folder = assets and assets:FindFirstChild(ASSET_FOLDER)
	local template = folder and folder:FindFirstChild(material.model)
	if template and template:IsA("Model") then
		return template
	end

	if not warnedModel[material.model] then
		warnedModel[material.model] = true
		log:Warn("no model '%s' in ReplicatedStorage.Assets.%s; '%s' spawns without a visual",
			material.model, ASSET_FOLDER, materialId)
	end
	return nil
end

local function snapshot(): { [string]: any }
	local list = {}
	for uid, node in nodes do
		table.insert(list, {
			uid = uid,
			materialId = node.materialId,
			concealed = node.concealed,
			pos = node.part.Position,
		})
	end
	return { nodes = list }
end

local function broadcast()
	MaterialSnapshot:Fire(snapshot())
end

local function clearNodes()
	for _, node in nodes do
		if node.model then
			node.model:Destroy()
		end
	end
	table.clear(nodes)
end

local function placeNode(part: BasePart, materialId: string)
	local uid = part:GetAttribute("SpawnId")
	if type(uid) ~= "string" then
		log:Warn("%s is missing required attribute SpawnId", part:GetFullName())
		return
	end
	if nodes[uid] then
		log:Warn("duplicate MaterialSpawn SpawnId '%s' at %s", uid, part:GetFullName())
		return
	end

	local concealed = part:GetAttribute("Concealed") == true
	local node: Node = { uid = uid, materialId = materialId, part = part, concealed = concealed, model = nil }

	local template = assetFor(materialId)
	if template then
		local model = template:Clone()
		model:PivotTo(part.CFrame)
		model.Parent = Maps.Materials()
		node.model = model
	end

	nodes[uid] = node
end

-- Nodes grouped by their authored Rarity, each group shuffled by SpawnWeight so a heavier
-- node is more likely to be among the ones that actually get filled.
local function weightedNodesByRarity(): { [string]: { BasePart } }
	local byRarity: { [string]: { BasePart } } = {}

	for _, part in Maps.TaggedParts(SPAWN_TAG) do
		local rarity = part:GetAttribute("Rarity")
		if type(rarity) ~= "string" or not CraftingConfig.Spawning.RarityWeights[rarity] then
			log:Warn("%s has Rarity='%s', expected one of Common, Uncommon, Rare, Secret",
				part:GetFullName(), tostring(rarity))
			continue
		end

		local group = byRarity[rarity]
		if not group then
			group = {}
			byRarity[rarity] = group
		end
		table.insert(group, part)
	end

	for rarity, group in byRarity do
		local deepOnly = table.find(CraftingConfig.Spawning.DeepRoomOnly, rarity) ~= nil
		table.sort(group, function(a, b)
			local aw = a:GetAttribute("SpawnWeight")
			local bw = b:GetAttribute("SpawnWeight")
			local aScore = (if type(aw) == "number" then aw else 1) * math.random()
			local bScore = (if type(bw) == "number" then bw else 1) * math.random()
			if deepOnly then
				aScore += if isDeepRoom(roomIdOf(a)) then 100 else 0
				bScore += if isDeepRoom(roomIdOf(b)) then 100 else 0
			end
			return aScore > bScore
		end)
	end

	return byRarity
end

function MaterialService:Populate()
	clearNodes()

	local byRarity = weightedNodesByRarity()
	local budget = CraftingConfig.Spawning.TotalNodes
	local filled = 0

	for rarity, guaranteed in CraftingConfig.Spawning.Guaranteed do
		local group = byRarity[rarity]
		local ids = materialsOfRarity(rarity)
		if not group or #ids == 0 then
			log:Warn("no %s spawn points in the house", rarity)
			continue
		end

		local want = math.min(guaranteed, #group, budget - filled)
		for index = 1, want do
			placeNode(group[index], ids[math.random(#ids)])
			filled += 1
		end
		if want < guaranteed then
			log:Warn("wanted %d %s nodes but the house only offers %d", guaranteed, rarity, #group)
		end
	end

	broadcast()
	log:Info("populated %d material nodes", filled)
end

function MaterialService:GetNode(uid: string): Node?
	return nodes[uid]
end

function MaterialService:Init() end

function MaterialService:Start()
	PacketGuard.connect(RequestMaterials, "RequestMaterials", 1, function(player)
		MaterialSnapshot:FireClient(player, snapshot())
	end)

	-- An action endpoint, so it validates rather than leaning on the rate limiter: a dropped
	-- pickup would silently lose the player's input.
	CollectMaterial.OnServerEvent:Connect(function(player: Player, data: any)
		if type(data) ~= "table" or type(data.uid) ~= "string" then
			return
		end

		local RoundService = Loader.RoundService
		if not RoundService or not RoundService:IsInRound(player) then
			return
		end

		local node = nodes[data.uid]
		if not node then
			return
		end

		local character = player.Character
		local root = character and character:FindFirstChild("HumanoidRootPart")
		if not root or not root:IsA("BasePart") then
			return
		end
		if (root.Position - node.part.Position).Magnitude > GameConfig.Interaction.Reach + REACH_SLACK then
			log:Debug("%s reached for '%s' from out of range", player.Name, node.uid)
			return
		end

		local InventoryService = Loader.InventoryService
		if InventoryService:AddMaterial(player, node.materialId, 1) <= 0 then
			return
		end

		nodes[node.uid] = nil
		if node.model then
			node.model:Destroy()
		end
		broadcast()

		local material = CraftingConfig.Materials[node.materialId]
		local profile = JoeConfig.Hearing[material.noise]
		if profile then
			GameEvents.NoiseEmitted:Fire(player, material.noise :: any, node.part.Position, profile.loudness)
		end
		GameEvents.MaterialCollected:Fire(player, node.materialId, material.rarity :: any)
	end)

	GameEvents.RoundStarted:Connect(function()
		self:Populate()
	end)

	GameEvents.RoundEnded:Connect(function()
		clearNodes()
		broadcast()
	end)

	Players.PlayerAdded:Connect(function(player)
		MaterialSnapshot:FireClient(player, snapshot())
	end)
end

return MaterialService
