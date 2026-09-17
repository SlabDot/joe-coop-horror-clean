--!strict
-- Processing buildings (GDD §8): placed Processing items run a queue of timed conversions, collected into the fridge.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local PacketGuard = require(ServerScriptService.Modules.PacketGuard)
local PlayerProfile = require(ServerScriptService.Modules.PlayerProfile)
local Stations = require(ServerScriptService.Modules.Stations)
local TimerKit = require(ReplicatedStorage.Shared.Util.TimerKit)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local Processing = require(ReplicatedStorage.Shared.Config.Processing)
local Ingredients = require(ReplicatedStorage.Shared.Config.Ingredients)
local Economy = require(ReplicatedStorage.Shared.Util.Economy)

local ProcessingSnapshot = Packet("ProcessingSnapshot", Packet.Any)
local RequestProcessingData = Packet("RequestProcessingData", Packet.Any)
local StartProcessing = Packet("StartProcessing", Packet.Any)
local CollectProcessed = Packet("CollectProcessed", Packet.Any)
local ActionResult = Packet("ActionResult", Packet.Any)

local REQUEST_GAP = 2
local ACTION_GAP = 0.2
local PUSH_DELAY = 0.2
local MAX_ID_LENGTH = 64

export type ProcessingJob = {
	recipeIndex: number,
	startedAt: number,
	duration: number,
}

export type BuildingState = {
	buildingId: string,
	queue: { ProcessingJob },
}

local ProcessingService = {}

local pushScheduled: { [Player]: boolean } = {}
local syncScheduled: { [Player]: boolean } = {}

local function buildingsOf(player: Player): { [string]: BuildingState }?
	local data = PlayerProfile.Get(player)
	if not data then
		return nil
	end
	if type(data.Buildings) ~= "table" then
		data.Buildings = {}
	end
	return data.Buildings
end

local function workSpeed(player: Player): number
	local ok, value = pcall(function()
		return Loader.SkillService:GetEffect(player, "Ranching", "produceSpeed")
	end)
	return if ok and type(value) == "number" then value else 0
end

local function isOpen(player: Player): boolean
	local ok, unlocked = pcall(function()
		return Loader.LandService:IsUnlocked(player, "Animals")
	end)
	return ok and unlocked == true
end

local function storedAmount(outputs: { [string]: number }): number
	local total = 0
	for ingredientId, amount in pairs(outputs) do
		local ingredient = Ingredients[ingredientId]
		if not ingredient or ingredient.source ~= "Base" then
			total += amount
		end
	end
	return total
end

local function jobTimer(job: ProcessingJob): TimerKit.Timer
	return { startedAt = job.startedAt, duration = job.duration }
end

function ProcessingService:SyncBuildings(player: Player)
	local buildings = buildingsOf(player)
	if not buildings then
		return
	end
	local placed: { [string]: boolean } = {}
	for _, station in ipairs(Stations.List(player, "Processing")) do
		if Processing[station.itemId] then
			placed[station.uid] = true
			local state: any = buildings[station.uid]
			if type(state) ~= "table" or state.buildingId ~= station.itemId or type(state.queue) ~= "table" then
				buildings[station.uid] = { buildingId = station.itemId, queue = {} }
			end
		end
	end
	for uid in pairs(buildings) do
		if not placed[uid] then
			buildings[uid] = nil
		end
	end
	self:SendUpdate(player)
end

function ProcessingService:FindRecipe(buildingId: string, outputId: string): (number?, Processing.ProcessingRecipe?)
	local building = Processing[buildingId]
	if not building then
		return nil, nil
	end
	for index, recipe in ipairs(building.recipes) do
		if recipe.output[outputId] then
			return index, recipe
		end
	end
	return nil, nil
end

function ProcessingService:StartProcessing(player: Player, uid: string, outputId: string): (boolean, string?)
	local buildings = buildingsOf(player)
	local state = buildings and buildings[uid]
	if not state then
		return false, "NotABuilding"
	elseif #state.queue >= GameConfig.Ranch.MaxProcessingQueue then
		return false, "QueueFull"
	end
	local index, recipe = self:FindRecipe(state.buildingId, outputId)
	if not index or not recipe then
		return false, "UnknownRecipe"
	end
	if not Loader.KitchenService:ConsumeIngredients(player, recipe.input) then
		return false, "MissingIngredients"
	end
	local now = TimerKit.Now()
	local last = state.queue[#state.queue]
	table.insert(state.queue, {
		recipeIndex = index,
		startedAt = if last then math.max(now, last.startedAt + last.duration) else now,
		duration = Economy.ScaledDuration(recipe.time, workSpeed(player)),
	})
	self:SendUpdate(player)
	return true
end

function ProcessingService:GetFinishedCount(player: Player, uid: string): number
	local buildings = buildingsOf(player)
	local state = buildings and buildings[uid]
	local now = TimerKit.Now()
	local count = 0
	for _, job in ipairs(if state then state.queue else {}) do
		if not TimerKit.IsDone(jobTimer(job), now) then
			break
		end
		count += 1
	end
	return count
end

function ProcessingService:GetReadyBuildings(player: Player): { string }
	local ready = {}
	for uid in pairs(buildingsOf(player) or {}) do
		if self:GetFinishedCount(player, uid) > 0 then
			table.insert(ready, uid)
		end
	end
	return ready
end

-- Collects finished jobs in order while the fridge has room for a whole job's outputs. Returns ingredients stored.
function ProcessingService:CollectProcessed(player: Player, uid: string, _byStaff: boolean?): number
	local buildings = buildingsOf(player)
	local state = buildings and buildings[uid]
	local building = if state then Processing[state.buildingId] else nil
	if not state or not building then
		return 0
	end
	local Kitchen = Loader.KitchenService
	local now = TimerKit.Now()
	local stored = 0
	while state.queue[1] and TimerKit.IsDone(jobTimer(state.queue[1]), now) do
		local recipe = building.recipes[state.queue[1].recipeIndex]
		if recipe then
			local capacity: number = Kitchen:GetFridgeCapacity(player)
			local used: number = Kitchen:GetFridgeUsed(player)
			if capacity - used < storedAmount(recipe.output) then
				break
			end
			for outputId, amount in pairs(recipe.output) do
				local added = Kitchen:AddIngredient(player, outputId, amount)
				if added > 0 then
					stored += added
					GameEvents.Processed:Fire(player, state.buildingId, outputId, added)
				end
			end
		end
		table.remove(state.queue, 1)
	end
	if stored > 0 then
		self:SendUpdate(player)
	end
	return stored
end

function ProcessingService:GetPayload(player: Player): { [string]: any }
	local views = {}
	for uid, state in pairs(buildingsOf(player) or {}) do
		local building = Processing[state.buildingId]
		local queue = {}
		for _, job in ipairs(state.queue) do
			local recipe = if building then building.recipes[job.recipeIndex] else nil
			table.insert(queue, {
				output = if recipe then recipe.output else {},
				startedAt = job.startedAt,
				readyAt = TimerKit.EndsAt(jobTimer(job)),
			})
		end
		views[uid] = {
			buildingId = state.buildingId,
			queue = queue,
			recipes = if building then building.recipes else {},
		}
	end
	return { buildings = views, now = TimerKit.Now(), maxQueue = GameConfig.Ranch.MaxProcessingQueue }
end

function ProcessingService:SendUpdate(player: Player)
	if pushScheduled[player] then
		return
	end
	pushScheduled[player] = true
	task.delay(PUSH_DELAY, function()
		pushScheduled[player] = nil
		if PlayerProfile.IsLoaded(player) then
			ProcessingSnapshot:FireClient(player, self:GetPayload(player))
		end
	end)
end

function ProcessingService:Init() end

function ProcessingService:Start()
	local function syncSoon(player: Player)
		if syncScheduled[player] then
			return
		end
		syncScheduled[player] = true
		task.defer(function()
			syncScheduled[player] = nil
			if player.Parent then
				self:SyncBuildings(player)
			end
		end)
	end
	GameEvents.ItemPlaced:Connect(syncSoon)
	GameEvents.ItemRemoved:Connect(syncSoon)

	PacketGuard.connect(RequestProcessingData, "RequestProcessingData", REQUEST_GAP, function(player)
		self:SendUpdate(player)
	end)
	StartProcessing.OnServerEvent:Connect(function(player: Player, data: any)
		if type(data) ~= "table" or type(data.uid) ~= "string" or type(data.outputId) ~= "string" then
			return
		end
		if #data.uid > MAX_ID_LENGTH or #data.outputId > MAX_ID_LENGTH or not PacketGuard.allow(player, "StartProcessing", ACTION_GAP) then
			return
		end
		local ok: boolean, reason: string? = false, nil
		if not isOpen(player) then
			reason = "Locked"
		elseif not Stations.InRange(player, data.uid, "WorkPoint") then
			reason = "TooFar"
		else
			ok, reason = self:StartProcessing(player, data.uid, data.outputId)
		end
		ActionResult:FireClient(player, { action = "StartProcessing", ok = ok, reason = reason, uid = data.uid })
	end)
	CollectProcessed.OnServerEvent:Connect(function(player: Player, data: any)
		if type(data) ~= "table" or type(data.uid) ~= "string" or #data.uid > MAX_ID_LENGTH then
			return
		end
		if not PacketGuard.allow(player, "CollectProcessed", ACTION_GAP) then
			return
		end
		local amount: number, reason: string? = 0, nil
		if not isOpen(player) then
			reason = "Locked"
		elseif not Stations.InRange(player, data.uid, "WorkPoint") then
			reason = "TooFar"
		elseif self:GetFinishedCount(player, data.uid) == 0 then
			reason = "NotReady"
		else
			amount = self:CollectProcessed(player, data.uid)
			reason = if amount > 0 then nil else "FridgeFull"
		end
		ActionResult:FireClient(player, { action = "CollectProcessed", ok = amount > 0, reason = reason, amount = amount, uid = data.uid })
	end)

	PlayerProfile.OnLoaded(function(player)
		self:SyncBuildings(player)
	end)
	Players.PlayerRemoving:Connect(function(player)
		pushScheduled[player] = nil
		syncScheduled[player] = nil
	end)
end

return ProcessingService
