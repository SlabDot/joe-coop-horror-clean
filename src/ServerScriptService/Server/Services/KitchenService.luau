--!strict
-- The truck kitchen: fridge stock and capacity, the menu, and timed cook jobs on placed stoves.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Signal = require(ReplicatedStorage.Packages.Signal)
local PlayerProfile = require(ServerScriptService.Modules.PlayerProfile)
local Stations = require(ServerScriptService.Modules.Stations)
local TimerKit = require(ReplicatedStorage.Shared.Util.TimerKit)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local Recipes = require(ReplicatedStorage.Shared.Config.Recipes)
local Ingredients = require(ReplicatedStorage.Shared.Config.Ingredients)
local Economy = require(ReplicatedStorage.Shared.Util.Economy)

local FridgeSnapshot = Packet("FridgeSnapshot", Packet.Any)

local PUSH_DELAY = 0.2

export type CookJob = {
	stoveUid: string,
	recipeId: string,
	startedAt: number,
	duration: number,
	byStaff: boolean,
	ready: boolean,
}

local KitchenService = {}
-- Fires (player, stoveUid, job?) when a cook job starts, finishes, or leaves the stove.
KitchenService.JobChanged = Signal.new()

local jobs: { [Player]: { [string]: CookJob } } = {}
local fridgePushScheduled: { [Player]: boolean } = {}

local function fridgeOf(player: Player): { [string]: number }?
	local data = PlayerProfile.Get(player)
	if not data then
		return nil
	end
	if type(data.Fridge) ~= "table" then
		data.Fridge = {}
	end
	return data.Fridge
end

-- Base ingredients (Rice) are free and never run out, so the menu always has something.
local function isFree(ingredientId: string): boolean
	local ingredient = Ingredients[ingredientId]
	return ingredient ~= nil and ingredient.source == "Base"
end

local function cookingLevel(player: Player): number
	local ok, level = pcall(function()
		return Loader.SkillService:GetLevel(player, "Cooking")
	end)
	return if ok and type(level) == "number" then level else 1
end

function KitchenService:GetFridge(player: Player): { [string]: number }
	return fridgeOf(player) or {}
end

function KitchenService:GetFridgeCapacity(player: Player): number
	local capacity = GameConfig.Kitchen.BaseFridgeCapacity
	for _, station in ipairs(Stations.List(player, "Fridge")) do
		capacity += station.item.stats.storage or 0
	end
	return capacity
end

function KitchenService:GetFridgeUsed(player: Player): number
	local used = 0
	for _, count in pairs(self:GetFridge(player)) do
		used += tonumber(count) or 0
	end
	return used
end

-- Returns how many were stored; the rest didn't fit.
function KitchenService:AddIngredient(player: Player, ingredientId: string, count: number): number
	if not Ingredients[ingredientId] or type(count) ~= "number" or count < 1 then
		return 0
	end
	local whole = math.floor(count)
	if isFree(ingredientId) then
		return whole
	end
	local fridge = fridgeOf(player)
	if not fridge then
		return 0
	end
	local capacity: number = self:GetFridgeCapacity(player)
	local used: number = self:GetFridgeUsed(player)
	local room = math.max(0, capacity - used)
	local added = math.min(whole, room)
	if added > 0 then
		fridge[ingredientId] = (tonumber(fridge[ingredientId]) or 0) + added
		self:SendFridge(player)
	end
	return added
end

function KitchenService:HasIngredients(player: Player, ingredients: { [string]: number }): boolean
	local fridge = fridgeOf(player)
	if not fridge then
		return false
	end
	for id, amount in pairs(ingredients) do
		if not isFree(id) and (tonumber(fridge[id]) or 0) < amount then
			return false
		end
	end
	return true
end

function KitchenService:ConsumeIngredients(player: Player, ingredients: { [string]: number }): boolean
	local fridge = fridgeOf(player)
	if not fridge or not self:HasIngredients(player, ingredients) then
		return false
	end
	for id, amount in pairs(ingredients) do
		if not isFree(id) then
			local left = (tonumber(fridge[id]) or 0) - amount
			local counts: any = fridge
			counts[id] = if left > 0 then left else nil
		end
	end
	self:SendFridge(player)
	return true
end

function KitchenService:CanCook(player: Player, recipeId: string): (boolean, string?)
	local recipe = Recipes[recipeId]
	if not recipe then
		return false, "UnknownRecipe"
	end
	local requires = recipe.requires
	if requires.cookingLevel and cookingLevel(player) < requires.cookingLevel then
		return false, "LevelTooLow"
	end
	if requires.appliance then
		local found = false
		for _, station in ipairs(Stations.List(player)) do
			if station.itemId == requires.appliance then
				found = true
				break
			end
		end
		if not found then
			return false, "MissingAppliance"
		end
	end
	if not self:HasIngredients(player, recipe.ingredients) then
		return false, "MissingIngredients"
	end
	return true
end

function KitchenService:GetMenu(player: Player): { string }
	local menu = {}
	for id in pairs(Recipes) do
		if self:CanCook(player, id) then
			table.insert(menu, id)
		end
	end
	table.sort(menu)
	return menu
end

function KitchenService:GetCookTime(player: Player, stoveUid: string, recipeId: string): number
	local recipe = Recipes[recipeId]
	local stove = Stations.Get(player, stoveUid)
	if not recipe or not stove then
		return 0
	end
	return Economy.CookTime(recipe, cookingLevel(player), stove.item.stats.cookSpeed)
end

function KitchenService:GetJob(player: Player, stoveUid: string): CookJob?
	local playerJobs = jobs[player]
	return playerJobs and playerJobs[stoveUid]
end

function KitchenService:GetJobs(player: Player): { [string]: CookJob }
	return jobs[player] or {}
end

function KitchenService:GetFreeStove(player: Player): string?
	for _, station in ipairs(Stations.List(player, "Stove")) do
		if not self:GetJob(player, station.uid) then
			return station.uid
		end
	end
	return nil
end

function KitchenService:StartCook(player: Player, stoveUid: string, recipeId: string, byStaff: boolean?): (boolean, string?)
	local stove = Stations.Get(player, stoveUid)
	if not stove or stove.item.kind ~= "Stove" then
		return false, "NotAStove"
	end
	if self:GetJob(player, stoveUid) then
		return false, "StoveBusy"
	end
	local canCook, reason = self:CanCook(player, recipeId)
	if not canCook then
		return false, reason
	end
	if not self:ConsumeIngredients(player, Recipes[recipeId].ingredients) then
		return false, "MissingIngredients"
	end
	local playerJobs = jobs[player] or {}
	jobs[player] = playerJobs
	local job: CookJob = {
		stoveUid = stoveUid,
		recipeId = recipeId,
		startedAt = TimerKit.Now(),
		duration = self:GetCookTime(player, stoveUid, recipeId),
		byStaff = byStaff == true,
		ready = false,
	}
	playerJobs[stoveUid] = job
	self.JobChanged:Fire(player, stoveUid, job)
	return true
end

-- Takes a finished plate off the stove. Returns its recipe id, or nil if nothing is ready there.
function KitchenService:PickUpPlate(player: Player, stoveUid: string): string?
	local job = self:GetJob(player, stoveUid)
	if not job or not job.ready then
		return nil
	end
	jobs[player][stoveUid] = nil
	self.JobChanged:Fire(player, stoveUid, nil)
	return job.recipeId
end

function KitchenService:SendFridge(player: Player)
	if fridgePushScheduled[player] then
		return
	end
	fridgePushScheduled[player] = true
	task.delay(PUSH_DELAY, function()
		fridgePushScheduled[player] = nil
		if PlayerProfile.IsLoaded(player) then
			FridgeSnapshot:FireClient(player, {
				ingredients = self:GetFridge(player),
				capacity = self:GetFridgeCapacity(player),
				used = self:GetFridgeUsed(player),
			})
		end
	end)
end

function KitchenService:_finishJobs()
	local now = TimerKit.Now()
	for player, playerJobs in pairs(jobs) do
		for stoveUid, job in pairs(playerJobs) do
			if not job.ready and TimerKit.IsDone(job, now) then
				job.ready = true
				local recipe = Recipes[job.recipeId]
				GameEvents.MealCooked:Fire(player, job.recipeId, if recipe then recipe.tier else "Basic", job.byStaff)
				self.JobChanged:Fire(player, stoveUid, job)
			end
		end
	end
end

-- A stove picked back up loses its job; the ingredients were already spent.
function KitchenService:_dropRemovedStoves(player: Player)
	local playerJobs = jobs[player]
	if not playerJobs then
		return
	end
	for stoveUid in pairs(playerJobs) do
		if not Stations.Get(player, stoveUid) then
			playerJobs[stoveUid] = nil
			self.JobChanged:Fire(player, stoveUid, nil)
		end
	end
end

function KitchenService:Init() end

function KitchenService:Start()
	GameEvents.ItemPlaced:Connect(function(player)
		self:SendFridge(player)
	end)
	GameEvents.ItemRemoved:Connect(function(player)
		task.defer(function()
			self:_dropRemovedStoves(player)
			self:SendFridge(player)
		end)
	end)
	PlayerProfile.OnLoaded(function(player)
		self:SendFridge(player)
	end)
	Players.PlayerRemoving:Connect(function(player)
		jobs[player] = nil
		fridgePushScheduled[player] = nil
	end)

	while true do
		task.wait(GameConfig.Kitchen.TickSeconds)
		self:_finishJobs()
	end
end

return KitchenService
