--!strict
-- Declares every packet on server and client. Append new packets at the very end only.
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Packet = require(ReplicatedStorage.Packages.Packet)

-- Framework and systems kept from M0.A
Packet("Notify", Packet.Any) -- server -> client { text, kind }
Packet("AdminCommand", Packet.Any) -- client -> server { text }
Packet("JoinTelemetry", Packet.Any) -- client -> server { revealSeconds }
Packet("PlayEffect", Packet.Any) -- server -> client { id, pos }
Packet("ToggleSetting", Packet.Any) -- client -> server { setting, value }
Packet("Tutorial", Packet.Any) -- both ways { step }
Packet("GoToPlot", Packet.Any) -- client -> server {}
Packet("GoToPlotAt", Packet.Any) -- server -> client { x, y, z }
Packet("GoToShop", Packet.Any) -- client -> server { shopName }
Packet("GoToShopAt", Packet.Any) -- server -> client { x, y, z, shop?, lookX?, lookZ?, pad? }
Packet("PlaceDecor", Packet.Any) -- client -> server { decorId, cf = {12} }
Packet("RemoveDecor", Packet.Any) -- client -> server { index }
Packet("BuyDecor", Packet.Any) -- client -> server { decorId }
Packet("DismantleDecor", Packet.Any) -- client -> server { decor }
Packet("PlotAreaUnlockVfx", Packet.Any) -- server -> client { position }
Packet("UpgradeUpdate", Packet.Any) -- server -> client { Level, NextCost, MaxLevel }
Packet("RequestUpgradeInfo", Packet.Any) -- client -> server {}
Packet("BuyBoost", Packet.Any) -- client -> server { itemId }
Packet("BoostsChanged", Packet.Any) -- server -> client { active = { [boostId] = expiresEpoch } }
Packet("OfflineData", Packet.Any) -- server -> client { amount }
Packet("ClaimOffline", Packet.Any) -- client -> server {}
Packet("RequestOfflineData", Packet.Any) -- client -> server {}
Packet("PromptProduct", Packet.Any) -- client -> server { key }
Packet("PromptGamepass", Packet.Any) -- client -> server { key }
Packet("OpenCashStore", Packet.Any) -- server -> client {}
Packet("GiftPrepare", Packet.Any) -- client -> server { productId, targetUserId }
Packet("DailyRewardUpdate", Packet.Any) -- server -> client { streak and claim state, see DailyRewardService }
Packet("ClaimDailyReward", Packet.Any) -- client -> server {}
Packet("RequestDailyRewardData", Packet.Any) -- client -> server {}
Packet("PlaytimeRewardUpdate", Packet.Any) -- server -> client { reward index and timers, see PlaytimeRewardService }
Packet("ClaimPlaytimeReward", Packet.Any) -- client -> server {}
Packet("RequestPlaytimeData", Packet.Any) -- client -> server {}
Packet("GroupRewardCheck", Packet.Any) -- client -> server {}
Packet("GroupRewardResult", Packet.Any) -- server -> client { Status, ok, reward }
Packet("FriendBoostUpdate", Packet.Any) -- server -> client { FriendCount }
Packet("RequestFriendBoostData", Packet.Any) -- client -> server {}
Packet("QuestUpdate", Packet.Any) -- server -> client { quests = { ... } } (legacy list, replaced by QuestSnapshot)
Packet("ClaimQuest", Packet.Any) -- client -> server { id }
Packet("RequestQuestData", Packet.Any) -- client -> server {}
Packet("ShopStockUpdate", Packet.Any) -- server -> client { stock, restockIn } (legacy, replaced by ShopSnapshot)
Packet("RequestShopStock", Packet.Any) -- client -> server {}
Packet("RequestShopRestock", Packet.Any) -- client -> server {}

-- M1 Core loop
Packet("CurrencyUpdate", Packet.Any) -- server -> client { cash, diamonds }
Packet("PlaceItem", Packet.Any) -- client -> server { itemId, cf = {12} } lot-relative
Packet("MoveItem", Packet.Any) -- client -> server { uid, cf = {12} }
Packet("RemoveItem", Packet.Any) -- client -> server { uid } returns it to inventory
Packet("PlacementResult", Packet.Any) -- server -> client { action, ok, uid?, reason? }
Packet("InventorySnapshot", Packet.Any) -- server -> client { items = { [itemId] = count } }
Packet("RequestInventoryData", Packet.Any) -- client -> server {}
Packet("FridgeSnapshot", Packet.Any) -- server -> client { ingredients = { [ingredientId] = count } }
Packet("RequestRestaurantData", Packet.Any) -- client -> server {}
Packet("RestaurantSnapshot", Packet.Any) -- server -> client { stations, seats, tables, register, customers, carrying }
Packet("RestaurantDelta", Packet.Any) -- server -> client { changes = { { kind, uid, state } } }
Packet("CustomerSpawned", Packet.Any) -- server -> client { uid, customerType, seatUid, recipeId? }
Packet("CustomerStateChanged", Packet.Any) -- server -> client { uid, state, recipeId?, patience? }
Packet("CustomerDespawned", Packet.Any) -- server -> client { uid, reason }
Packet("TakeOrder", Packet.Any) -- client -> server { customerUid }
Packet("CookRecipe", Packet.Any) -- client -> server { stationUid, recipeId }
Packet("PickUpPlate", Packet.Any) -- client -> server { stationUid }
Packet("ServeSeat", Packet.Any) -- client -> server { seatUid }
Packet("CollectDishes", Packet.Any) -- client -> server { tableUid }
Packet("WashDishes", Packet.Any) -- client -> server { stationUid }
Packet("CollectRegister", Packet.Any) -- client -> server { registerUid }
Packet("CollectTipJar", Packet.Any) -- client -> server { tipJarUid }
Packet("CarryUpdate", Packet.Any) -- server -> client { holding = { kind, recipeId?, count? }? }
Packet("ActionResult", Packet.Any) -- server -> client { action, ok, reason?, amount? }
Packet("EarnPopup", Packet.Any) -- server -> client { amount, currency, pos = {x,y,z}, source }

-- M2 Early game
Packet("RequestShopData", Packet.Any) -- client -> server {}
Packet("ShopSnapshot", Packet.Any) -- server -> client { stock = { [itemId] = { left, max } }, restockAt }
Packet("BuyItem", Packet.Any) -- client -> server { itemId, qty? }
Packet("QuestSnapshot", Packet.Any) -- server -> client { board, complete, quests = { { id, name, text, progress, target, claimable, rewards, index, total, track? } } }
Packet("SkillsSnapshot", Packet.Any) -- server -> client { skills = { [skill] = { xp, level, nextXp } } }
Packet("SkillLeveledUp", Packet.Any) -- server -> client { skill, level }
Packet("RankSnapshot", Packet.Any) -- server -> client { rank, points, nextPoints }
Packet("RequestProgressionData", Packet.Any) -- client -> server {} replies SkillsSnapshot, RankSnapshot, DaySnapshot
Packet("DaySnapshot", Packet.Any) -- server -> client { day, dayProgress }
Packet("RecipeDiscovered", Packet.Any) -- server -> client { recipeId }
Packet("RequestStaffData", Packet.Any) -- client -> server {}
Packet("StaffSnapshot", Packet.Any) -- server -> client { staff = { [role] = { count, level } } }
Packet("HireStaff", Packet.Any) -- client -> server { role }
Packet("UpgradeStaff", Packet.Any) -- client -> server { role }
Packet("StaffAction", Packet.Any) -- server -> client { uid, role, action, targetUid? }
Packet("RequestFarmData", Packet.Any) -- client -> server {}
Packet("FarmSnapshot", Packet.Any) -- server -> client { crops = { [uid] = { cropId, plantedAt, stage } } }
Packet("PlantCrop", Packet.Any) -- client -> server { uid }
Packet("HarvestCrop", Packet.Any) -- client -> server { uid }
Packet("RequestLandData", Packet.Any) -- client -> server {}
Packet("LandSnapshot", Packet.Any) -- server -> client { unlocks = { [unlockId] = bool }, landPlots = { [n] = true } }
Packet("UnlockLand", Packet.Any) -- client -> server { unlockId }
Packet("OfflineSummary", Packet.Any) -- server -> client { seconds, cash, served, harvested }
Packet("RequestStatsData", Packet.Any) -- client -> server {}
Packet("StatsSnapshot", Packet.Any) -- server -> client { stats }

-- M3 Ranch and late game
Packet("RequestRanchData", Packet.Any) -- client -> server {}
Packet("RanchSnapshot", Packet.Any) -- server -> client { animals = { [uid] = { animalId, lastProducedAt, fed } } }
Packet("FeedAnimal", Packet.Any) -- client -> server { uid }
Packet("CollectAnimal", Packet.Any) -- client -> server { uid }
Packet("RequestProcessingData", Packet.Any) -- client -> server {}
Packet("ProcessingSnapshot", Packet.Any) -- server -> client { buildings = { [uid] = { buildingId, queue } } }
Packet("StartProcessing", Packet.Any) -- client -> server { uid, outputId }
Packet("CollectProcessed", Packet.Any) -- client -> server { uid }

-- M4 Economy, premium and retention
Packet("SkipTimer", Packet.Any) -- client -> server { kind = "Crop" | "Animal" | "Processing", uid }
Packet("StarterPackUpdate", Packet.Any) -- server -> client { available, remaining, purchased }
Packet("RequestStarterPackData", Packet.Any) -- client -> server {}
Packet("RequestEventData", Packet.Any) -- client -> server {}
Packet("EventSnapshot", Packet.Any) -- server -> client { eventId?, endsAt? }

return {}
