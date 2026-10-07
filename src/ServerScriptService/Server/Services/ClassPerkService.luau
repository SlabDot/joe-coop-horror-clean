--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local ClassesConfig = require(ReplicatedStorage.Shared.Config.ClassesConfig)
local CraftingConfig = require(ReplicatedStorage.Shared.Config.CraftingConfig)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local TargetModifiers = require(ServerStorage.Modules.JoeAI.Perception.TargetModifiers)

local Notify = Packet("Notify")

-- Rare and Secret pickups gate progress, so a perk may never duplicate them.
local BONUS_RARITIES: { [string]: boolean } = { Common = true, Uncommon = true }

local ClassPerkService = {}

local function perk(player: Player, name: string): number
	return Loader.ClassService:Perk(player, name)
end

local function bonusUnits(player: Player): number
	local yield = math.max(perk(player, "MaterialYieldAdd"), 0)
	local whole = math.floor(yield)
	return whole + (if math.random() < yield - whole then 1 else 0)
end

local function onMaterialCollected(player: Player, materialId: string, rarity: string)
	if not BONUS_RARITIES[rarity] then
		return
	end
	local extra = bonusUnits(player)
	if extra <= 0 then
		return
	end
	local added = Loader.InventoryService:AddMaterial(player, materialId, extra)
	if added <= 0 then
		return
	end
	local material = CraftingConfig.GetMaterial(materialId)
	local name = if material then material.Name else materialId
	Notify:FireClient(player, { text = `Found an extra {name} (+{added})`, kind = "success" })
end

local function rollItem(level: number, rare: boolean): string?
	local total = 0
	for _, entry in ClassesConfig.RollTable do
		if level >= entry.level and (rare or not entry.rare) then
			total += entry.weight
		end
	end
	local pick = math.random() * total
	for _, entry in ClassesConfig.RollTable do
		if level >= entry.level and (rare or not entry.rare) then
			pick -= entry.weight
			if pick <= 0 then
				return entry.item
			end
		end
	end
	return nil
end

local function startingItems(player: Player): { string }
	local items = Loader.ClassService:KitFor(player)
	local rolls = math.floor(perk(player, "RandomItemsAdd"))
	if rolls > 0 and math.random() < perk(player, "JackpotChanceAdd") then
		rolls += 1
	end
	local level = Loader.ClassService:Level(player)
	local rare = perk(player, "RareRollsAdd") > 0
	for _ = 1, rolls do
		local item = rollItem(level, rare)
		if item then
			table.insert(items, item)
		end
	end
	return items
end

local function giveStartingItems(player: Player)
	local names = {}
	for _, itemId in startingItems(player) do
		local recipe = CraftingConfig.GetRecipe(itemId)
		if not recipe then
			warn(`[ClassPerkService] kit item '{itemId}' has no recipe`)
			continue
		end
		if not Loader.InventoryService:AddItem(player, itemId, recipe.Charges) then
			break
		end
		table.insert(names, recipe.Name)
	end
	if #names > 0 then
		Notify:FireClient(player, { text = `Class kit: {table.concat(names, ", ")}`, kind = "success" })
	end
end

function ClassPerkService:Init() end

function ClassPerkService:Start()
	TargetModifiers.SetRangeScale(function(player: Player): number
		return perk(player, "JoeSightRangeMul")
	end)
	TargetModifiers.SetSignalScale(function(player: Player): number
		local HidingService = Loader.HidingService
		if HidingService and HidingService:SpotOf(player) ~= nil then
			return perk(player, "HidingLeakMul")
		end
		return 1
	end)

	GameEvents.MaterialCollected:Connect(onMaterialCollected)
	-- Deferred so InventoryService empties every bag for the new round before the kits go in.
	GameEvents.RoundStarted:Connect(function(_matchId: number, players: { Player })
		task.defer(function()
			for _, player in players do
				if player.Parent and Loader.RoundService:IsInRound(player) then
					giveStartingItems(player)
				end
			end
		end)
	end)
end

return ClassPerkService
