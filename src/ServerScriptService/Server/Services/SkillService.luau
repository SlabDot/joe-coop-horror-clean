--!strict
-- The five GDD §10 skills: XP from GameEvents and quest rewards, derived levels and per-level effects.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local PacketGuard = require(ServerScriptService.Modules.PacketGuard)
local PlayerProfile = require(ServerScriptService.Modules.PlayerProfile)
local ProgressionKit = require(ServerScriptService.Modules.ProgressionKit)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local Skills = require(ReplicatedStorage.Shared.Config.Skills)
local Recipes = require(ReplicatedStorage.Shared.Config.Recipes)
local Economy = require(ReplicatedStorage.Shared.Util.Economy)

local SkillsSnapshot = Packet("SkillsSnapshot", Packet.Any)
local SkillLeveledUp = Packet("SkillLeveledUp", Packet.Any)
local RequestProgressionData = Packet("RequestProgressionData", Packet.Any)

local REQUEST_GAP = 2

export type Skill = GameEvents.Skill
export type SkillProgress = ProgressionKit.TrackProgress

local SkillService = {}

local tracks: ProgressionKit.Tracks

local function workXp(amount: number, byStaff: boolean?): number
	return if byStaff then amount * Skills.StaffXpMultiplier else amount
end

function SkillService:AddXP(player: Player, skill: Skill, amount: number): boolean
	return tracks:AddXP(player, skill, amount)
end

function SkillService:SetXP(player: Player, skill: Skill, xp: number): boolean
	return tracks:SetXP(player, skill, xp)
end

function SkillService:GetXP(player: Player, skill: Skill): number
	return tracks:GetXP(player, skill)
end

function SkillService:GetLevel(player: Player, skill: Skill): number
	return tracks:GetLevel(player, skill)
end

function SkillService:GetLevels(player: Player): { [Skill]: number }
	return tracks:GetLevels(player) :: any
end

function SkillService:GetProgress(player: Player): { [Skill]: SkillProgress }
	return tracks:GetAll(player) :: any
end

function SkillService:GetEffect(player: Player, skill: Skill, effect: string): number
	return Economy.SkillEffect(skill, effect, self:GetLevel(player, skill))
end

function SkillService:SendUpdate(player: Player)
	if PlayerProfile.IsLoaded(player) then
		SkillsSnapshot:FireClient(player, { skills = tracks:GetAll(player) })
	end
end

function SkillService:Init()
	local skillIds: { string } = {}
	for _, skill in ipairs(Skills.Order) do
		table.insert(skillIds, skill)
	end
	tracks = ProgressionKit.Tracks.new({
		name = "Skills",
		tracks = skillIds,
		maxLevel = Skills.MaxLevel,
		xpForLevel = Economy.XpForNextLevel,
		getState = function(player)
			local data = PlayerProfile.Get(player)
			return data and data.Skills
		end,
		onChanged = function(player)
			self:SendUpdate(player)
		end,
		onXP = function(player, skill, amount)
			GameEvents.SkillXP:Fire(player, skill :: Skill, amount)
		end,
		onLevelUp = function(player, skill, level)
			GameEvents.SkillLevelUp:Fire(player, skill :: Skill, level)
			SkillLeveledUp:FireClient(player, { skill = skill, level = level })
		end,
	})
end

function SkillService:Start()
	GameEvents.MealCooked:Connect(function(player, recipeId, _tier, byStaff)
		local recipe = Recipes[recipeId]
		if not recipe then
			return
		end
		for skill, amount in pairs(recipe.xp) do
			self:AddXP(player, skill :: Skill, workXp(amount, byStaff))
		end
	end)
	GameEvents.CustomerServed:Connect(function(player)
		self:AddXP(player, "Service", Skills.ActionXp.Serve)
	end)
	GameEvents.DishCleaned:Connect(function(player, count, byStaff)
		self:AddXP(player, "Cleaning", workXp(count * Skills.ActionXp.CleanDish, byStaff))
	end)
	GameEvents.CropHarvested:Connect(function(player, _cropId, count)
		self:AddXP(player, "Farming", count * Skills.ActionXp.HarvestUnit)
	end)
	GameEvents.AnimalProduced:Connect(function(player, _productId, count)
		self:AddXP(player, "Ranching", count * Skills.ActionXp.AnimalProduct)
	end)

	PacketGuard.connect(RequestProgressionData, "RequestProgressionData.Skills", REQUEST_GAP, function(player)
		self:SendUpdate(player)
	end)
	PlayerProfile.OnLoaded(function(player)
		self:SendUpdate(player)
	end)
end

return SkillService
