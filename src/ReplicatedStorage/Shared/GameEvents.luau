--!strict
-- Server-side gameplay signal bus: systems fire, quests/skills/rank/stats/analytics connect.
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Signal = require(ReplicatedStorage.Packages.Signal)

export type Skill = "Cooking" | "Service" | "Cleaning" | "Farming" | "Ranching"
export type StaffRole = "Cleaner" | "Chef" | "Waiter" | "Farmer" | "Rancher" | "Manager"
export type CustomerType = "Normal" | "Regular" | "Foodie" | "Critic" | "Royal"
export type RecipeTier = "Basic" | "Uncommon" | "Rare" | "Premium" | "Gourmet" | "Special"
export type Currency = "Cash" | "Diamonds"
export type UnlockId = "Farm" | "Animals" | "LandPlot1" | "LandPlot2" | "LandPlot3" | "LandPlot4" | "LandPlot5"

export type Connection = Signal.Connection

export type Event<T...> = {
	Fire: (self: Event<T...>, T...) -> (),
	Connect: (self: Event<T...>, fn: (T...) -> ()) -> Connection,
	Once: (self: Event<T...>, fn: (T...) -> ()) -> (),
}

export type GameEvents = {
	CustomerArrived: Event<(Player, CustomerType)>,
	CustomerServed: Event<(Player, CustomerType, string, number)>,
	CustomerLeftUnhappy: Event<(Player, string)>,
	MealCooked: Event<(Player, string, RecipeTier, boolean)>,
	DishCleaned: Event<(Player, number, boolean)>,
	CashEarned: Event<(Player, number, string)>,
	DiamondsEarned: Event<(Player, number, string)>,
	ItemBought: Event<(Player, string, Currency)>,
	ItemPlaced: Event<(Player, string)>,
	ItemRemoved: Event<(Player, string)>,
	CropPlanted: Event<(Player, string, number)>,
	CropHarvested: Event<(Player, string, number)>,
	AnimalOwnedChanged: Event<(Player, string, number)>,
	AnimalProduced: Event<(Player, string, number)>,
	Processed: Event<(Player, string, string, number)>,
	StaffHired: Event<(Player, StaffRole)>,
	SkillXP: Event<(Player, Skill, number)>,
	SkillLevelUp: Event<(Player, Skill, number)>,
	RankChanged: Event<(Player, number, number)>,
	QuestCompleted: Event<(Player, number)>,
	UnlockGranted: Event<(Player, UnlockId)>,
	DayAdvanced: Event<(Player, number)>,
}

local function event(): any
	return Signal.new()
end

local GameEvents: GameEvents = {
	CustomerArrived = event(),
	CustomerServed = event(),
	CustomerLeftUnhappy = event(),
	MealCooked = event(),
	DishCleaned = event(),
	CashEarned = event(),
	DiamondsEarned = event(),
	ItemBought = event(),
	ItemPlaced = event(),
	ItemRemoved = event(),
	CropPlanted = event(),
	CropHarvested = event(),
	AnimalOwnedChanged = event(),
	AnimalProduced = event(),
	Processed = event(),
	StaffHired = event(),
	SkillXP = event(),
	SkillLevelUp = event(),
	RankChanged = event(),
	QuestCompleted = event(),
	UnlockGranted = event(),
	DayAdvanced = event(),
}

return GameEvents
