--!strict
-- FoodTruck's main quest chain: binds QuestKit to GameEvents, the catalog, the profile and the quest packets.
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ServerScriptService = game:GetService("ServerScriptService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local PacketGuard = require(ServerScriptService.Modules.PacketGuard)
local PlayerProfile = require(ServerScriptService.Modules.PlayerProfile)
local QuestKit = require(ServerScriptService.Modules.QuestKit)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local Quests = require(ReplicatedStorage.Shared.Config.Quests)
local Items = require(ReplicatedStorage.Shared.Config.Items)
local Recipes = require(ReplicatedStorage.Shared.Config.Recipes)
local Ingredients = require(ReplicatedStorage.Shared.Config.Ingredients)
local Crops = require(ReplicatedStorage.Shared.Config.Crops)
local Skills = require(ReplicatedStorage.Shared.Config.Skills)
local Format = require(ReplicatedStorage.Shared.Util.Format)

local QuestSnapshot = Packet("QuestSnapshot", Packet.Any)
local ClaimQuest = Packet("ClaimQuest", Packet.Any)
local RequestQuestData = Packet("RequestQuestData", Packet.Any)

local BOARD_NAME = "Main"
local REQUEST_GAP = 2
local CLAIM_GAP = 0.25
local MAX_MISSING_LISTED = 12

local QuestService = {}

local board: QuestKit.Board
local function itemFacts(itemId: any): QuestKit.Facts?
	if type(itemId) ~= "string" then
		return nil
	end
	local item = Items[itemId]
	return {
		itemId = itemId,
		category = item and item.category,
		kind = item and item.kind,
		set = item and item.set,
	}
end

local function produceFacts(ingredientId: any, fallbackSource: string): QuestKit.Facts?
	if type(ingredientId) ~= "string" then
		return nil
	end
	local ingredient = Ingredients[ingredientId]
	return { ingredientId = ingredientId, source = ingredient and ingredient.source or fallbackSource }
end

local function asPlayer(value: any): Player?
	return (typeof(value) == "Instance" and value:IsA("Player")) and value or nil
end

-- Placed items and animals can describe the same object, so both are counted once per uid.
local function countOwned(player: Player, filter: QuestKit.Filter?): number
	local data = PlayerProfile.Get(player)
	if not data then
		return 0
	end
	local seen: { [string]: boolean } = {}
	local count = 0
	local function consider(uid: any, itemId: any)
		if uid ~= nil then
			local key = tostring(uid)
			if seen[key] then
				return
			end
			seen[key] = true
		end
		local facts = itemFacts(itemId)
		if facts and QuestKit.Matches(filter, facts) then
			count += 1
		end
	end
	for _, placed in ipairs(type(data.Placed) == "table" and data.Placed or {}) do
		if type(placed) == "table" then
			consider(placed.uid, placed.id)
		end
	end
	for uid, animal in pairs(type(data.Animals) == "table" and data.Animals or {}) do
		if type(animal) == "table" then
			consider(uid, animal.animalId)
		end
	end
	return count
end

local function countDiscoveredRecipes(player: Player): number
	local data = PlayerProfile.Get(player)
	local discovered = data and data.RecipesDiscovered
	if type(discovered) ~= "table" then
		return 0
	end
	local count = 0
	for recipeId in pairs(discovered) do
		local recipe = Recipes[recipeId]
		if recipe and recipe.tier ~= "Special" then
			count += 1
		end
	end
	return count
end

local function addToCounts(player: Player, key: string, counts: any): boolean
	local data = PlayerProfile.Get(player)
	if not data or type(counts) ~= "table" then
		return false
	end
	local bucket = key == "Inventory" and data.Inventory and data.Inventory.Items or data[key]
	if type(bucket) ~= "table" then
		return false
	end
	for id, amount in pairs(counts) do
		if type(id) == "string" and type(amount) == "number" and amount > 0 then
			bucket[id] = (tonumber(bucket[id]) or 0) + math.floor(amount)
		end
	end
	return true
end

local function displayName(id: string): string
	local item = Items[id]
	local recipe = Recipes[id]
	local ingredient = Ingredients[id]
	local name = (recipe and recipe.name) or (item and item.name) or (ingredient and ingredient.name)
	return name or (id:gsub("(%l)(%u)", "%1 %2"))
end

local function plural(amount: number, word: string): string
	if amount == 1 then
		return word
	end
	if word:match("[sxz]$") or word:match("[cs]h$") then
		return word .. "es"
	end
	return word .. "s"
end

local function describe(quest: Quests.Quest): string
	local n = quest.target
	local filter: Quests.QuestFilter = quest.filter or {}
	local count = Format.Comma(n)
	local kind = quest.kind
	if kind == "Serve" then
		if filter.recipeId then
			return ("Serve %s %s"):format(count, displayName(filter.recipeId))
		elseif filter.customerType then
			return ("Serve %s %s %s"):format(count, filter.customerType, plural(n, "customer"))
		end
		return ("Serve %s %s"):format(count, plural(n, "customer"))
	elseif kind == "Cook" then
		if filter.recipeId then
			return ("Cook %s %s"):format(count, displayName(filter.recipeId))
		elseif filter.tier then
			return ("Cook %s %s %s"):format(count, filter.tier, plural(n, "recipe"))
		end
		return ("Cook %s %s"):format(count, plural(n, "meal"))
	elseif kind == "CookUnique" then
		return ("Cook %s different recipes"):format(count)
	elseif kind == "Clean" then
		return ("Clean %s %s"):format(count, plural(n, "dish"))
	elseif kind == "Buy" or kind == "Place" then
		local noun = if filter.itemId
			then displayName(filter.itemId)
			elseif filter.kind then plural(n, filter.kind:lower())
			elseif filter.category then plural(n, filter.category:lower() .. " item")
			else plural(n, "item")
		return ("%s %s %s"):format(kind, count, noun)
	elseif kind == "Own" then
		return ("Own %s %s"):format(count, plural(n, (filter.kind or "item"):lower()))
	elseif kind == "Harvest" then
		if filter.ingredientId then
			return ("Harvest %s %s"):format(count, displayName(filter.ingredientId))
		end
		return ("Harvest %s %s"):format(count, plural(n, (filter.source or "crop"):lower()))
	elseif kind == "Earn" then
		return "Earn " .. Format.Money(n)
	elseif kind == "Hire" then
		return "Hire a " .. tostring(filter.role or "staff member")
	end
	return quest.name
end

local function trackMode(quest: Quests.Quest): string?
	if quest.kind == "Buy" then
		return "shop"
	elseif quest.kind == "Place" then
		return "inventory"
	end
	return nil
end

local function findMissingCatalogIds(): { string }
	local missing: { [string]: boolean } = {}
	local function need(exists: boolean, label: string)
		if not exists then
			missing[label] = true
		end
	end
	for _, quest in ipairs(Quests) do
		local filter = quest.filter
		if filter then
			if filter.itemId then
				need(Items[filter.itemId] ~= nil, "item " .. filter.itemId)
			end
			if filter.recipeId then
				need(Recipes[filter.recipeId] ~= nil, "recipe " .. filter.recipeId)
			end
			if filter.ingredientId then
				need(Ingredients[filter.ingredientId] ~= nil, "ingredient " .. filter.ingredientId)
			end
		end
		for itemId in pairs(quest.rewards.items or {}) do
			need(Items[itemId] ~= nil, "item " .. itemId)
		end
		for ingredientId in pairs(quest.rewards.ingredients or {}) do
			need(Ingredients[ingredientId] ~= nil, "ingredient " .. ingredientId)
		end
	end
	local list = {}
	for label in pairs(missing) do
		table.insert(list, label)
	end
	table.sort(list)
	return list
end

local function checkQuest(quest: any, report: (string) -> ())
	for skill in pairs(quest.rewards and quest.rewards.xp or {}) do
		if not Skills.Skills[skill] then
			report(("unknown skill '%s' in xp reward"):format(tostring(skill)))
		end
	end
end

function QuestService:GetBoard(): QuestKit.Board
	return board
end

function QuestService:GetPayload(player: Player): { [string]: any }
	local quests = {}
	for _, view in ipairs(board:GetViews(player)) do
		local quest = (view.quest :: any) :: Quests.Quest
		table.insert(quests, {
			id = quest.id,
			name = quest.name,
			text = describe(quest),
			kind = quest.kind,
			progress = view.progress,
			target = quest.target,
			claimable = view.claimable,
			rewards = quest.rewards,
			index = view.position,
			total = board:Count(),
			track = trackMode(quest),
		})
	end
	return { board = BOARD_NAME, quests = quests, complete = board:IsComplete(player) }
end

function QuestService:SendUpdate(player: Player)
	if not player.Parent or player:GetAttribute("DataLoaded") ~= true then
		return
	end
	QuestSnapshot:FireClient(player, self:GetPayload(player))
end

function QuestService:Claim(player: Player, id: number): (boolean, string?)
	return board:Claim(player, id)
end

-- Manual progress for count kinds, for systems or admin tools that don't go through GameEvents.
function QuestService:AddProgress(player: Player, kind: string, amount: number, facts: QuestKit.Facts?)
	board:Record(player, kind, amount, facts)
end

function QuestService:CompleteActive(player: Player): boolean
	return board:Complete(player)
end

function QuestService:SetQuest(player: Player, index: number): boolean
	return board:SetIndex(player, index)
end

function QuestService:ResetForPlayer(player: Player)
	board:Reset(player)
end

function QuestService:Init()
	board = QuestKit.new({
		name = BOARD_NAME,
		mode = "Chain",
		quests = Quests :: any,
		getState = function(player)
			local data = PlayerProfile.Get(player)
			return data and data.Quests
		end,
		onChanged = function(player)
			self:SendUpdate(player)
		end,
		onClaimed = function(player, quest)
			GameEvents.QuestCompleted:Fire(player, quest.id :: number)
		end,
	})

	board:DefineKind("Serve")
	board:DefineKind("Cook")
	board:DefineKind("Clean")
	board:DefineKind("Buy")
	board:DefineKind("Place")
	board:DefineKind("Harvest")
	board:DefineKind("Earn")
	board:DefineKind("Hire")
	board:DefineKind("Own", { read = countOwned })
	board:DefineKind("CookUnique", {
		read = function(player)
			return countDiscoveredRecipes(player)
		end,
	})

	board:DefineReward("cash", function(player, amount)
		local CashService = Loader.CashService
		return CashService:AddCash(player, amount, false, false, "Quest") == true
	end)
	board:DefineReward("xp", function(player, xp)
		local SkillService = Loader.SkillService
		local granted = true
		for skill, amount in pairs(xp) do
			granted = SkillService:AddXP(player, skill, amount) and granted
		end
		return granted
	end)
	board:DefineReward("items", function(player, items)
		local Shop = Loader.ShopService
		for itemId, count in pairs(items) do
			Shop:GiveItem(player, itemId, count)
		end
		return true
	end)
	board:DefineReward("ingredients", function(player, ingredients)
		return addToCounts(player, "Fridge", ingredients)
	end)
	board:DefineReward("unlock", function(player, unlockId)
		return Loader.LandService:Grant(player, unlockId) == true
	end)
end

function QuestService:Start()
	board:Track(GameEvents.CustomerServed, "Serve", function(player, customerType, recipeId)
		local recipe = if type(recipeId) == "string" then Recipes[recipeId] else nil
		return asPlayer(player), 1, { customerType = customerType, recipeId = recipeId, tier = recipe and recipe.tier }
	end)
	board:Track(GameEvents.MealCooked, "Cook", function(player, recipeId, tier)
		return asPlayer(player), 1, { recipeId = recipeId, tier = tier }
	end)
	board:Track(GameEvents.DishCleaned, "Clean", function(player, count)
		return asPlayer(player), count
	end)
	board:Track(GameEvents.ItemBought, "Buy", function(player, itemId)
		return asPlayer(player), 1, itemFacts(itemId)
	end)
	board:Track(GameEvents.ItemPlaced, "Place", function(player, itemId)
		return asPlayer(player), 1, itemFacts(itemId)
	end)
	board:Track(GameEvents.CropHarvested, "Harvest", function(player, cropId, count)
		local crop = if type(cropId) == "string" then Crops[cropId] else nil
		return asPlayer(player), count, produceFacts(crop and crop.produces or cropId, "Crop")
	end)
	board:Track(GameEvents.AnimalProduced, "Harvest", function(player, productId, count)
		return asPlayer(player), count, produceFacts(productId, "Animal")
	end)
	board:Track(GameEvents.CashEarned, "Earn", function(player, amount, source)
		return asPlayer(player), amount, { source = source }
	end)
	board:Track(GameEvents.StaffHired, "Hire", function(player, role)
		return asPlayer(player), 1, { role = role }
	end)
	board:RefreshOn(GameEvents.ItemPlaced, "Own", asPlayer)
	board:RefreshOn(GameEvents.ItemRemoved, "Own", asPlayer)
	board:RefreshOn(GameEvents.AnimalOwnedChanged, "Own", asPlayer)
	board:RefreshOn(GameEvents.MealCooked, "CookUnique", asPlayer)

	for _, problem in ipairs(board:Validate(checkQuest)) do
		warn("[QuestService] " .. problem)
	end
	if RunService:IsStudio() then
		local missing = findMissingCatalogIds()
		if #missing > 0 then
			local shown = table.concat(missing, ", ", 1, math.min(#missing, MAX_MISSING_LISTED))
			local more = #missing > MAX_MISSING_LISTED and (" and %d more"):format(#missing - MAX_MISSING_LISTED) or ""
			warn(("[QuestService] %d quest ids are not in the catalog yet: %s%s"):format(#missing, shown, more))
		end
	end

	PacketGuard.connect(RequestQuestData, "RequestQuestData", REQUEST_GAP, function(player)
		self:SendUpdate(player)
	end)

	ClaimQuest.OnServerEvent:Connect(function(player: Player, data: any)
		if type(data) ~= "table" or type(data.id) ~= "number" then
			return
		end
		if not PacketGuard.allow(player, "ClaimQuest", CLAIM_GAP) then
			return
		end
		local ok = self:Claim(player, data.id)
		if ok then
			board:RetryPending(player)
		else
			self:SendUpdate(player)
		end
	end)

	PlayerProfile.OnLoaded(function(player)
		board:RetryPending(player)
		board:Refresh(player)
		self:SendUpdate(player)
	end)
end

return QuestService
