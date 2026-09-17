--!strict
-- Pure economy formulas: sale value, tips, rank lookups, skill levels/effects, staff and offline income.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local CustomerTypes = require(ReplicatedStorage.Shared.Config.CustomerTypes)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local Ranks = require(ReplicatedStorage.Shared.Config.Ranks)
local Skills = require(ReplicatedStorage.Shared.Config.Skills)
local Staff = require(ReplicatedStorage.Shared.Config.Staff)

local SECONDS_PER_HOUR = 3600
local SECONDS_PER_MINUTE = 60

-- Recipes are typed structurally so this module does not depend on Recipes' exported type name.
export type RecipeLike = {
	sellPrice: number,
	cookTime: number?,
	tier: string?,
}

local Economy = {}

local function customerType(typeId: string?): CustomerTypes.CustomerType?
	if typeId == nil then
		return nil
	end
	return (CustomerTypes :: any)[typeId]
end

function Economy.RankCount(): number
	return #Ranks
end

function Economy.ClampRankIndex(rankIndex: number): number
	return math.clamp(math.floor(rankIndex), 1, #Ranks)
end

function Economy.GetRank(rankIndex: number): Ranks.Rank
	return Ranks[Economy.ClampRankIndex(rankIndex)]
end

function Economy.RankIndexForPoints(points: number): number
	local index = 1
	for i, rank in Ranks do
		if points < rank.points then
			break
		end
		index = i
	end
	return index
end

function Economy.RankForPoints(points: number): Ranks.Rank
	return Ranks[Economy.RankIndexForPoints(points)]
end

-- Points still needed for the next rank, or nil at the top rank.
function Economy.PointsToNextRank(points: number): number?
	local nextRank = Ranks[Economy.RankIndexForPoints(points) + 1]
	if not nextRank then
		return nil
	end
	return math.max(0, nextRank.points - points)
end

function Economy.RankPoints(itemPoints: number, skillLevels: { [string]: number }): number
	local levels = 0
	for _, level in skillLevels do
		levels += math.max(0, level)
	end
	return itemPoints + levels * Skills.RankPointsPerLevel
end

function Economy.ArrivalsPerSecond(rankIndex: number): number
	return Economy.GetRank(rankIndex).customersPerHour / SECONDS_PER_HOUR
end

function Economy.ArrivalInterval(rankIndex: number): number
	return SECONDS_PER_HOUR / Economy.GetRank(rankIndex).customersPerHour
end

function Economy.MaxCustomers(rankIndex: number): number
	return Economy.GetRank(rankIndex).maxCustomers
end

function Economy.SpecialChance(rankIndex: number): number
	return Economy.GetRank(rankIndex).specialChance
end

-- specialRoll and pickRoll are uniform 0..1 values supplied by the caller, which keeps this pure.
function Economy.PickCustomerType(rankIndex: number, specialRoll: number, pickRoll: number): string
	local fallback = "Normal"
	local specials: { CustomerTypes.CustomerType } = {}
	local totalWeight = 0
	for id, def in CustomerTypes do
		if def.special then
			if def.weight > 0 then
				table.insert(specials, def)
				totalWeight += def.weight
			end
		elseif def.weight > 0 then
			fallback = id
		end
	end
	if totalWeight <= 0 or specialRoll >= Economy.SpecialChance(rankIndex) then
		return fallback
	end
	table.sort(specials, function(a, b)
		return a.id < b.id
	end)
	local cursor = pickRoll * totalWeight
	for _, def in specials do
		cursor -= def.weight
		if cursor < 0 then
			return def.id
		end
	end
	return specials[#specials].id
end

function Economy.OrderWeight(recipe: RecipeLike, customerTypeId: string?): number
	local def = customerType(customerTypeId)
	if not def or recipe.tier == nil then
		return 1
	end
	return def.orderBias[recipe.tier] or 1
end

function Economy.Patience(customerTypeId: string?): number
	local def = customerType(customerTypeId) or customerType("Normal")
	return if def then def.patience else 0
end

function Economy.SaleValue(recipe: RecipeLike, customerTypeId: string?, multiplier: number?): number
	local def = customerType(customerTypeId)
	local payMult = if def then def.payMult else 1
	return math.floor(recipe.sellPrice * payMult * (multiplier or 1))
end

function Economy.Tip(saleValue: number, customerTypeId: string?, serviceLevel: number, tipJarMult: number?): number
	local def = customerType(customerTypeId) or customerType("Normal")
	local tipFraction = if def then def.tipMult else 0
	local skillBonus = 1 + Economy.SkillEffect("Service", "tipBonus", serviceLevel)
	return math.floor(saleValue * tipFraction * skillBonus * (tipJarMult or 1))
end

function Economy.XpForNextLevel(level: number): number
	return math.floor(Skills.XpBase * Skills.XpGrowth ^ (math.max(1, level) - 1))
end

function Economy.TotalXpForLevel(level: number): number
	local total = 0
	for l = 1, math.min(level, Skills.MaxLevel) - 1 do
		total += Economy.XpForNextLevel(l)
	end
	return total
end

function Economy.LevelForXp(xp: number): number
	local level = 1
	local remaining = xp
	while level < Skills.MaxLevel do
		local needed = Economy.XpForNextLevel(level)
		if remaining < needed then
			break
		end
		remaining -= needed
		level += 1
	end
	return level
end

function Economy.SkillEffect(skillId: string, effect: string, level: number): number
	local def = (Skills.Skills :: any)[skillId] :: Skills.SkillDef?
	if not def then
		return 0
	end
	local perLevel = def.effectsPerLevel[effect]
	if not perLevel then
		return 0
	end
	local value = perLevel * (math.clamp(level, 1, Skills.MaxLevel) - 1)
	local cap = def.effectCaps[effect]
	return if cap then math.min(value, cap) else value
end

-- Speed effects shorten a duration: time / (1 + effect). applianceSpeed > 1 is faster.
function Economy.ScaledDuration(baseSeconds: number, speedEffect: number, applianceSpeed: number?): number
	local speed = math.max(applianceSpeed or 1, 0.01)
	return baseSeconds / (speed * (1 + speedEffect))
end

function Economy.CookTime(recipe: RecipeLike, cookingLevel: number, stoveSpeed: number?): number
	local speedEffect = Economy.SkillEffect("Cooking", "cookSpeed", cookingLevel)
	return Economy.ScaledDuration(recipe.cookTime or 0, speedEffect, stoveSpeed)
end

function Economy.StaffLevel(role: string, level: number): Staff.StaffLevel?
	local def = (Staff :: any)[role] :: Staff.StaffDef?
	if not def then
		return nil
	end
	return def.levels[math.clamp(math.floor(level), 1, #def.levels)]
end

function Economy.StaffWorkRate(role: string, level: number): number
	local row = Economy.StaffLevel(role, level)
	return if row then row.workRate else 0
end

-- Cost to reach level + 1, or nil when the role is unknown or already maxed.
function Economy.StaffUpgradeCost(role: string, level: number): number?
	local def = (Staff :: any)[role] :: Staff.StaffDef?
	if not def then
		return nil
	end
	local nextRow = def.levels[math.floor(level) + 1]
	return if nextRow then nextRow.cost else nil
end

function Economy.JobsPerSecond(role: string, level: number, count: number): number
	return Economy.StaffWorkRate(role, level) * math.max(0, count) / SECONDS_PER_MINUTE
end

-- Offline pay for an automated income rate (cash per second), capped by hours and optionally by an amount.
function Economy.OfflineEarnings(ratePerSecond: number, awaySeconds: number, cap: number?): number
	local offline = GameConfig.Offline
	if not offline or not offline.Enabled or ratePerSecond <= 0 or awaySeconds <= 0 then
		return 0
	end
	local counted = math.min(awaySeconds, offline.MaxHours * SECONDS_PER_HOUR)
	local amount = math.floor(ratePerSecond * counted * offline.Rate)
	return if cap then math.min(amount, math.floor(cap)) else amount
end

return Economy
