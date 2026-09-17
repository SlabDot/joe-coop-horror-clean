--!strict
-- Saved player schema. Frozen per docs/ROADMAP.md "Save schema": add keys only through the schema owner.

return {
	Cash = 500,
	-- AdjustValue auto-tracks Total<Key> for top-level keys, so these must exist as numbers.
	TotalCash = 0,
	Diamonds = 0,
	TotalDiamonds = 0,

	-- { [itemId] = count } bought but not placed.
	Inventory = { Items = {} },
	-- Array of { id, cf = {12 numbers}, uid }, relative to the lot pivot.
	Placed = {},
	-- { [ingredientId] = count }
	Fridge = {},

	Skills = { Cooking = 0, Service = 0, Cleaning = 0, Farming = 0, Ranching = 0 },
	-- Cached only; RankService recomputes it from Placed on load.
	RankPoints = 0,
	-- { [role] = { count, level } }
	Staff = {},
	-- { [uid] = { cropId, plantedAt, stage } }
	Crops = {},
	-- { [uid] = { animalId, lastProducedAt, fed } }
	Animals = {},
	-- { [uid] = { buildingId, queue } }
	Buildings = {},
	-- { [1..5] = true }
	LandPlots = {},
	Unlocks = { Farm = false, Animals = false },
	-- QuestKit chain: Index is the active quest; Progress and Claimed are keyed by tostring(questId).
	-- Pending holds quest rewards whose system couldn't grant them yet; QuestService retries them.
	Quests = { Index = 1, Progress = {}, Claimed = {}, Pending = {} },
	Stats = {
		Served = 0,
		Cooked = 0,
		CookedByTier = {},
		CookedById = {},
		Cleaned = 0,
		HarvestedById = {},
		ProducedById = {},
		Placed = 0,
		Bought = 0,
		ServedByCustomerType = {},
	},
	-- { [recipeId] = true }
	RecipesDiscovered = {},
	-- bought = { [itemId] = n } since the last restock.
	ShopStock = { Seed = 0, RestockAt = 0, Bought = {} },
	Day = 1,

	-- { [passName] = bool }
	GamePasses = {},
	RobuxSpent = 0,
	-- { [boostId] = expiresEpoch }
	ActiveBoosts = {},
	CashBoost = 1,
	PeopleBoost = 1,
	TipJarTier = 0,

	PendingCash = 0,
	LastTimeJoined = 0,
	LastTimeLeaved = 0,
	Playtime = 0,
	Visits = 0,

	DailyRewards = { Streak = 0, LastClaimed = 0 },
	PlaytimeRewards = { CurrentRewardIndex = 1, TimePlayedThisSession = 0 },
	StarterPack = { Available = true, Started = false, OfferTime = 0, Remaining = 900, Purchased = false },
	GroupRewardClaimed = false,

	-- Read by the current DecorService/InventoryService until PlacementService replaces them with Placed/Inventory.
	PlacedDecor = {},
	DecorCredits = {},

	-- { [tostring(userId)] = true }
	PlotLikedBy = {},

	Settings = { Music = true, SFX = true },
	TutorialCompleted = false,
	TutorialStep = 0,
	TutorialPlaceRewardGranted = false,
	-- Highest Shared.Config.OnboardingFunnel step reached; persisted so each step logs once per lifetime.
	FunnelStep = 0,
}
