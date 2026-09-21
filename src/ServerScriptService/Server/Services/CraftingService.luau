--!strict
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local PacketGuard = require(ServerScriptService.Modules.PacketGuard)
local CraftingConfig = require(ReplicatedStorage.Shared.Config.CraftingConfig)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local JoeConfig = require(ReplicatedStorage.Shared.Config.JoeConfig)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local PlayerProfile = require(ServerScriptService.Modules.PlayerProfile)
local TimerKit = require(ReplicatedStorage.Shared.Util.TimerKit)

local CraftSnapshot = Packet("CraftSnapshot")
local RequestCrafting = Packet("RequestCrafting")
local CraftItem = Packet("CraftItem")
local CraftResult = Packet("CraftResult")
local RecipeDiscovered = Packet("RecipeDiscovered")

local CRAFT_NOISE: any = "Craft"

type ActiveCraft = {
	recipe: CraftingConfig.Recipe,
	timer: TimerKit.Timer,
	position: Vector3,
}

local CraftingService = {}

local log = Log.new("CraftingService")
local recipesById: { [string]: CraftingConfig.Recipe } = {}
local crafting: { [Player]: ActiveCraft } = {}

local function reject(player: Player, recipeId: string, reason: string)
	CraftResult:FireClient(player, { recipeId = recipeId, ok = false, reason = reason })
end

-- A recipe with no `revealedBy` is known from the start; the rest stay hidden until the
-- player has crafted one of the recipes that reveals them. Discovery is per account.
local function isDiscovered(player: Player, recipe: CraftingConfig.Recipe): boolean
	if not recipe.revealedBy or #recipe.revealedBy == 0 then
		return true
	end
	if not PlayerProfile.IsLoaded(player) then
		return false
	end

	local DataManager = Loader.DataManager
	for _, requiredId in recipe.revealedBy do
		if DataManager:GetValue(player, `DiscoveredRecipes.{requiredId}`) == true then
			return true
		end
	end
	return false
end

local function markDiscovered(player: Player, recipeId: string)
	if not PlayerProfile.IsLoaded(player) then
		return
	end

	local DataManager = Loader.DataManager
	if DataManager:GetValue(player, `DiscoveredRecipes.{recipeId}`) == true then
		return
	end
	DataManager:SetValue(player, `DiscoveredRecipes.{recipeId}`, true)

	-- Crafting X is what reveals everything gated behind X, so tell the client about each one
	-- it can now see rather than making it re-derive the graph.
	for _, recipe in CraftingConfig.Recipes do
		if recipe.revealedBy and table.find(recipe.revealedBy, recipeId) then
			RecipeDiscovered:FireClient(player, { recipeId = recipe.id })
		end
	end
end

local function snapshotFor(player: Player): { [string]: any }
	local InventoryService = Loader.InventoryService
	local active = crafting[player]
	local rows = {}

	for _, recipe in CraftingConfig.Recipes do
		if not isDiscovered(player, recipe) then
			continue
		end
		table.insert(rows, {
			id = recipe.id,
			name = recipe.name,
			cost = recipe.cost,
			craftSeconds = recipe.craftSeconds,
			charges = recipe.charges,
			craftable = InventoryService:HasMaterials(player, recipe.cost)
				and InventoryService:HasItemSpace(player),
			missing = InventoryService:MissingFor(player, recipe.cost),
		})
	end

	return {
		recipes = rows,
		active = if active
			then { recipeId = active.recipe.id, startedAt = active.timer.startedAt, duration = active.timer.duration }
			else nil,
	}
end

local function push(player: Player)
	if player.Parent then
		CraftSnapshot:FireClient(player, snapshotFor(player))
	end
end

local function raiseCraftNoise(player: Player, position: Vector3)
	local profile = JoeConfig.Hearing.Craft
	if profile then
		GameEvents.NoiseEmitted:Fire(player, CRAFT_NOISE, position, profile.loudness)
	end
end

-- Materials are consumed when the craft starts, so a cancel has to hand them back. Every exit
-- from a craft that is not completion goes through here.
function CraftingService:Cancel(player: Player, reason: string)
	local active = crafting[player]
	if not active then
		return
	end

	crafting[player] = nil
	Loader.InventoryService:RefundMaterials(player, active.recipe.cost)
	if player.Parent then
		reject(player, active.recipe.id, reason)
		push(player)
	end
end

function CraftingService:IsCrafting(player: Player): boolean
	return crafting[player] ~= nil
end

function CraftingService:_complete(player: Player)
	local active = crafting[player]
	if not active then
		return
	end
	crafting[player] = nil

	local InventoryService = Loader.InventoryService
	if not InventoryService:AddItem(player, active.recipe.id, active.recipe.charges) then
		-- The player filled their item slots while the craft was running; the materials go
		-- back rather than vanishing with the item.
		InventoryService:RefundMaterials(player, active.recipe.cost)
		reject(player, active.recipe.id, "NoItemSpace")
		push(player)
		return
	end

	markDiscovered(player, active.recipe.id)
	CraftResult:FireClient(player, { recipeId = active.recipe.id, ok = true })
	push(player)

	raiseCraftNoise(player, active.position)
	GameEvents.ObjectCrafted:Fire(player, active.recipe.id)
	log:Debug("%s crafted %s", player.Name, active.recipe.id)
end

function CraftingService:Begin(player: Player, recipeId: string): boolean
	local RoundService = Loader.RoundService
	if not RoundService or not RoundService:IsInRound(player) then
		reject(player, recipeId, "NotInRound")
		return false
	end
	if crafting[player] then
		reject(player, recipeId, "AlreadyCrafting")
		return false
	end

	local recipe = recipesById[recipeId]
	if not recipe then
		reject(player, recipeId, "UnknownRecipe")
		return false
	end
	if not isDiscovered(player, recipe) then
		reject(player, recipeId, "NotDiscovered")
		return false
	end

	local InventoryService = Loader.InventoryService
	if not InventoryService:HasItemSpace(player) then
		reject(player, recipeId, "NoItemSpace")
		return false
	end
	if not InventoryService:SpendMaterials(player, recipe.cost) then
		reject(player, recipeId, "MissingMaterials")
		return false
	end

	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	local position = if root and root:IsA("BasePart") then root.Position else Vector3.zero

	crafting[player] = {
		recipe = recipe,
		timer = TimerKit.Start(recipe.craftSeconds),
		position = position,
	}
	push(player)
	raiseCraftNoise(player, position)
	return true
end

function CraftingService:_tick()
	for player, active in crafting do
		if not player.Parent then
			crafting[player] = nil
			continue
		end
		if TimerKit.IsDone(active.timer) then
			self:_complete(player)
		end
	end
end

function CraftingService:Init()
	for _, recipe in CraftingConfig.Recipes do
		if recipesById[recipe.id] then
			log:Warn("duplicate recipe id '%s' in CraftingConfig", recipe.id)
			continue
		end
		recipesById[recipe.id] = recipe
	end
end

function CraftingService:Start()
	for _, recipe in CraftingConfig.Recipes do
		for materialId in recipe.cost do
			if not CraftingConfig.Materials[materialId] then
				log:Warn("recipe '%s' costs unknown material '%s'", recipe.id, materialId)
			end
		end
		if recipe.revealedBy then
			for _, requiredId in recipe.revealedBy do
				if not recipesById[requiredId] then
					log:Warn("recipe '%s' is revealed by unknown recipe '%s'", recipe.id, requiredId)
				end
			end
		end
	end

	PacketGuard.connect(RequestCrafting, "RequestCrafting", 1, function(player)
		push(player)
	end)

	CraftItem.OnServerEvent:Connect(function(player: Player, data: any)
		if type(data) ~= "table" or type(data.recipeId) ~= "string" then
			return
		end
		self:Begin(player, data.recipeId)
	end)

	GameEvents.PlayerCaught:Connect(function(player)
		self:Cancel(player, "Caught")
	end)

	GameEvents.PlayerDowned:Connect(function(player)
		self:Cancel(player, "Downed")
	end)

	GameEvents.RoundEnded:Connect(function()
		for player in crafting do
			self:Cancel(player, "RoundEnded")
		end
	end)

	Players.PlayerRemoving:Connect(function(player)
		crafting[player] = nil
	end)

	task.spawn(function()
		while true do
			task.wait(0.25)
			local ok, err = pcall(function()
				self:_tick()
			end)
			if not ok then
				log:Error("tick failed: %s", tostring(err))
			end
		end
	end)
end

return CraftingService
