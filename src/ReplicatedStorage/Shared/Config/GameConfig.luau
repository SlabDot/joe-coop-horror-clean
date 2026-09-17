--!strict
local GameConfig = {}

GameConfig.Currencies = {
	Cash = { startAmount = 500 },
}

GameConfig.Income = {
	TickSeconds = 1,
	-- Scalar on passive per-tick income. 0 disables passive income.
	IncomePerTick = 0.01,
	EarnMultiplierPerTier = 1.5,
	-- false = income accrues to the tip jar and is collected; true = straight to Cash.
	AutoToCash = false,
}

-- Welcome-back cash = automated rate * min(awaySeconds, MaxHours * 3600) * Rate. The automated rate is what hired
-- staff can run with no player, selling only free-ingredient recipes, so logging out never out-earns playing.
GameConfig.Offline = {
	Enabled = true,
	MaxHours = 8,
	Rate = 0.5,
	MinSecondsToShow = 60,
}

-- One in-game day per LengthSeconds of lifetime playtime; DayService checks every TickSeconds.
GameConfig.Day = {
	LengthSeconds = 1200,
	TickSeconds = 5,
}

-- Roblox badge ids for this universe; id 0 skips the award. stat is a Stats counter, "RecipesDiscovered" or "Day".
GameConfig.Badges = {
	Served100 = { id = 0, stat = "Served", atLeast = 100 },
	UniqueRecipes10 = { id = 0, stat = "RecipesDiscovered", atLeast = 10 },
	Day7 = { id = 0, stat = "Day", atLeast = 7 },
}

-- Sim tunables shared by KitchenService, FarmService, DishService and RestaurantService.
GameConfig.Kitchen = {
	-- Fridge slots before any fridge is placed; each placed fridge adds its stats.storage.
	BaseFridgeCapacity = 20,
	-- Max studs between a player and a station for an intent to count.
	InteractDistance = 14,
	TickSeconds = 0.25,
}

-- Restaurant sim (GDD §3). Placeholder numbers until BALANCE.md sets them.
GameConfig.Restaurant = {
	TickSeconds = 0.5,
	-- Seconds a served customer eats before paying.
	EatSeconds = 8,
	-- Seconds to wash one dish at washSpeed 1 with no Cleaning bonus.
	WashSecondsPerDish = 3,
	-- Dirty dishes a player can carry at once.
	CarryDishes = 5,
	-- A seat joins the nearest TableTop within this many studs (needs placed models).
	SeatGroupRadius = 8,
	-- Item kinds whose Seat attachments (or stats.seats) become customer seats.
	SeatKinds = { "Chair", "Stool", "Booth" },
}

-- Ranch and processing (GDD §8). Placeholder numbers until BALANCE.md sets them.
GameConfig.Ranch = {
	-- Most jobs one processing building can have queued at once.
	MaxProcessingQueue = 5,
}

-- Farm (GDD §7). Placeholder numbers until BALANCE.md sets them.
GameConfig.Farm = {
	-- A crop planted within this many studs of a Bee Hive grows faster by HiveGrowBoost (added to the Farming speed effect).
	HiveBoostRadius = 20,
	HiveGrowBoost = 0.25,
}

-- While false, TutorialService reports every player as completed and writes nothing to
-- the profile, so flipping it back resumes each player's saved progress.
GameConfig.TutorialEnabled = true

GameConfig.Plots = {
	-- Folder of per-player plot anchor Parts. With no anchors, PlotService lays plots out
	-- on the grid below.
	ContainerPath = { "Workspace", "Default", "Plots" },
	-- Both paths must end in the same name: PlotService renames the template to the last
	-- element of the fallback path when it moves it.
	PlotTemplatePath = { "ReplicatedStorage", "Assets", "PlotTemplate" },
	PlotTemplateFallbackPath = { "ServerStorage", "Assets", "PlotTemplate" },
	-- Part inside the template aligned to each anchor; its rotation sets the plot's facing.
	PlotOriginName = "PlotOrigin",
	MaxPlots = 6,
	GridSpacing = Vector3.new(-560, 0, 515),
	GridColumns = 2,
	GridOrigin = Vector3.new(0, 0, 0),

	CoveredClearance = 16,
	ZoneYBand = 8,
	ZoneEdgeSlack = 0.5,
	AttractionCell = 38,
	AttractionMargin = 8,
}

-- PlayerWalkSpeed and PlayerJumpHeight are duplicated in default.project.json
-- (StarterPlayer.CharacterWalkSpeed / CharacterJumpHeight). Change both together.
GameConfig.Movement = {
	GuestWalkSpeed = 18,
	PlayerWalkSpeed = 48,
	PlayerJumpHeight = 7.2,
	-- The stock Animate script scales locomotion playback by WalkSpeed / 16, which looks
	-- fast-forwarded at 48. CharacterAnimsController clamps it to this.
	PlayerAnimMaxSpeed = 1.4,
	GuestJumpHeight = 10,
	GuestHopChance = 0.04,
	GuestHopCooldown = 8.0,
	GuestStepHeight = 4,
	-- Tallest ledge StepAssistController lifts the player onto.
	PlayerStepHeight = 4,
	GuestClimbSpeed = 20,
	GuestClimbMinRise = 6,
	GuestClimbMaxRise = 140,
	GuestElevatedPoint = 6,
	KinematicGuests = "auto",
}

GameConfig.Mobile = {
	-- Fraction of the normal NPC cap on touch-only devices.
	GuestDensityScale = 0.5,
}

GameConfig.Placement = {
	GridSize = 4,
	GridEnabledByDefault = true,
	ToggleKey = Enum.KeyCode.G,
	RotateStepDegrees = 45,
	MaxPlacedItems = 300,
	-- Vertical and edge slack (studs) when matching a footprint sample to a BuildZone part.
	ZoneYBand = 8,
	ZoneEdgeSlack = 0.5,
	-- Studio only: a plot with no BuildZone parts accepts items anywhere inside its bounds, until the map is tagged.
	AllowZonelessPlotsInStudio = true,
}

GameConfig.Social = {
	-- 0 disables the group reward: Player:IsInGroup(0) is always false.
	GroupId = 0,
	GroupReward = {
		ProfileKey = "GroupRewardClaimed",
		Rewards = {
			{ kind = "cash", amount = 25000 },
		},
	},
	Likes = {
		Enabled = true,
	},
}

-- Who can run chat commands (CommandService) and open the admin panel. AllowInStudio lets
-- anyone use them in Studio; live servers allow only these. Prefer UserIds: names can change.
GameConfig.Admins = {
	AllowInStudio = true,
	UserIds = {} :: { number },
	Names = {} :: { string },
}

-- Players who get a permanent Highlight (AdminHighlightService). Separate from Admins on
-- purpose: being an admin does not glow, and glowing grants no commands.
GameConfig.HighlightedUserIds = {} :: { number }

GameConfig.Debug = {
	-- Keep off for players: true shows the zone overlays during placement.
	Placement = false,
	-- Players get effectively unlimited Cash and spends are free. Keep off for live.
	UnlimitedMoney = false,
	Sound = false,
}

GameConfig.Shops = {
	-- Stalls are named by awning colour, so this maps role key -> model name. The HUD,
	-- QuestTracker and TutorialController address shops by role key.
	Models = {
		RideShop = "RedShop",
		DecorShop = "PinkShop",
		SellShop = "GreenShop",
		PremiumShop = "BlueShop",
	},
	Panels = {
		RideShop = "ItemShop",
		DecorShop = "Decorations",
		SellShop = "Sell",
		PremiumShop = "Store",
	},
	RestockSeconds = 300,
	-- The cheapest item is always stocked; the appear chance scales down to this for the
	-- most expensive one.
	StockAppearFloor = 0.25,
}

GameConfig.Monetization = {
	-- A Robux prompt for a product with no id (0) grants it free instead of "Coming soon".
	-- Real ids always prompt. Keep off for live.
	FakePurchases = false,
}

GameConfig.Templates = {
	FolderName = "Templates",
	AttractionsRoot = "ServerStorage",
	AttractionsFolder = "Attractions",
	DecorRoot = "ReplicatedStorage",
	DecorFolder = "Decor",
}

GameConfig.Data = {
	StoreName = "FoodTruck_v1",
	AutosaveSeconds = 120,
	StudioSaveDisabled = false, -- set true to skip DataStore writes while testing in Studio
}

return GameConfig
