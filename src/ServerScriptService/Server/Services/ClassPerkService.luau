--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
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
end

return ClassPerkService
