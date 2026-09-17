--!strict
-- Animals (GDD §8): placed Animal items produce on saved timers, faster with a matching feeder, collected into the fridge.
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
local Animals = require(ReplicatedStorage.Shared.Config.Animals)
local Ingredients = require(ReplicatedStorage.Shared.Config.Ingredients)
local Economy = require(ReplicatedStorage.Shared.Util.Economy)

local RanchSnapshot = Packet("RanchSnapshot", Packet.Any)
local RequestRanchData = Packet("RequestRanchData", Packet.Any)
local FeedAnimal = Packet("FeedAnimal", Packet.Any)
local CollectAnimal = Packet("CollectAnimal", Packet.Any)
local ActionResult = Packet("ActionResult", Packet.Any)

local REQUEST_GAP = 2
local ACTION_GAP = 0.2
local PUSH_DELAY = 0.2
local MAX_UID_LENGTH = 64

export type AnimalState = {
	animalId: string,
	lastProducedAt: number,
	produceSeconds: number,
	fed: boolean,
}

local RanchService = {}

local pushScheduled: { [Player]: boolean } = {}
local syncScheduled: { [Player]: boolean } = {}
local ownedCounts: { [Player]: { [string]: number } } = {}

local function animalsOf(player: Player): { [string]: AnimalState }?
	local data = PlayerProfile.Get(player)
	if not data then
		return nil
	end
	if type(data.Animals) ~= "table" then
		data.Animals = {}
	end
	return data.Animals
end

local function timerOf(state: AnimalState): TimerKit.Timer
	return { startedAt = state.lastProducedAt, duration = state.produceSeconds }
end

local function ranchingSpeed(player: Player): number
	local ok, value = pcall(function()
		return Loader.SkillService:GetEffect(player, "Ranching", "produceSpeed")
	end)
	return if ok and type(value) == "number" then value else 0
end

local function isRanchOpen(player: Player): boolean
	local ok, unlocked = pcall(function()
		return Loader.LandService:IsUnlocked(player, "Animals")
	end)
	return ok and unlocked == true
end

local function hasFeeder(player: Player, feederId: string): boolean
	for _, station in ipairs(Stations.List(player, "Feeder")) do
		if station.itemId == feederId then
			return true
		end
	end
	return false
end

-- A matching feeder anywhere on the lot divides the produce time by the animal's feedBonus.
local function produceSeconds(player: Player, animal: Animals.Animal): number
	local seconds = Economy.ScaledDuration(animal.produceTime, ranchingSpeed(player))
	return if hasFeeder(player, animal.feederId) then seconds / math.max(animal.feedBonus, 1) else seconds
end

local function freeFridgeRoom(player: Player): number
	local Kitchen = Loader.KitchenService
	local capacity: number = Kitchen:GetFridgeCapacity(player)
	local used: number = Kitchen:GetFridgeUsed(player)
	return math.max(0, capacity - used)
end

local function storedAmount(produces: { [string]: number }): number
	local total = 0
	for ingredientId, amount in pairs(produces) do
		local ingredient = Ingredients[ingredientId]
		if not ingredient or ingredient.source ~= "Base" then
			total += amount
		end
	end
	return total
end

function RanchService:SyncAnimals(player: Player)
	local animals = animalsOf(player)
	if not animals then
		return
	end
	local placed: { [string]: boolean } = {}
	local counts: { [string]: number } = {}
	for _, station in ipairs(Stations.List(player, "Animal")) do
		local def = Animals[station.itemId]
		if def then
			placed[station.uid] = true
			counts[station.itemId] = (counts[station.itemId] or 0) + 1
			local state: any = animals[station.uid]
			local valid = type(state) == "table"
				and state.animalId == station.itemId
				and type(state.lastProducedAt) == "number"
				and type(state.produceSeconds) == "number"
			if not valid then
				animals[station.uid] = {
					animalId = station.itemId,
					lastProducedAt = TimerKit.Now(),
					produceSeconds = produceSeconds(player, def),
					fed = false,
				}
			end
		end
	end
	for uid in pairs(animals) do
		if not placed[uid] then
			animals[uid] = nil
		end
	end
	local previous = ownedCounts[player] or {}
	for animalId in pairs(Animals) do
		local total = counts[animalId] or 0
		if (previous[animalId] or 0) ~= total then
			GameEvents.AnimalOwnedChanged:Fire(player, animalId, total)
		end
	end
	ownedCounts[player] = counts
	self:SendUpdate(player)
end

function RanchService:IsReady(player: Player, uid: string): boolean
	local animals = animalsOf(player)
	local state = animals and animals[uid]
	return state ~= nil and TimerKit.IsDone(timerOf(state))
end

function RanchService:GetReadyAnimals(player: Player): { string }
	local ready = {}
	for uid, state in pairs(animalsOf(player) or {}) do
		if TimerKit.IsDone(timerOf(state)) then
			table.insert(ready, uid)
		end
	end
	return ready
end

function RanchService:GetAnimals(player: Player): { [string]: AnimalState }
	return animalsOf(player) or {}
end

-- Stores a ready animal's products and restarts its timer. Returns how many went into the fridge (0 if no room for all).
function RanchService:CollectAnimal(player: Player, uid: string, _byStaff: boolean?): number
	local animals = animalsOf(player)
	local state = animals and animals[uid]
	if not state or not TimerKit.IsDone(timerOf(state)) then
		return 0
	end
	local def = Animals[state.animalId]
	if not def or freeFridgeRoom(player) < storedAmount(def.produces) then
		return 0
	end
	local stored = 0
	for productId, amount in pairs(def.produces) do
		local added = Loader.KitchenService:AddIngredient(player, productId, amount)
		if added > 0 then
			stored += added
			GameEvents.AnimalProduced:Fire(player, productId, added)
		end
	end
	state.lastProducedAt = TimerKit.Now()
	state.produceSeconds = produceSeconds(player, def)
	state.fed = false
	self:SendUpdate(player)
	return stored
end

function RanchService:GetPayload(player: Player): { [string]: any }
	local views = {}
	for uid, state in pairs(animalsOf(player) or {}) do
		views[uid] = {
			animalId = state.animalId,
			lastProducedAt = state.lastProducedAt,
			readyAt = TimerKit.EndsAt(timerOf(state)),
		}
	end
	return { animals = views, now = TimerKit.Now() }
end

function RanchService:SendUpdate(player: Player)
	if pushScheduled[player] then
		return
	end
	pushScheduled[player] = true
	task.delay(PUSH_DELAY, function()
		pushScheduled[player] = nil
		if PlayerProfile.IsLoaded(player) then
			RanchSnapshot:FireClient(player, self:GetPayload(player))
		end
	end)
end

function RanchService:Init() end

function RanchService:Start()
	local function syncSoon(player: Player)
		if syncScheduled[player] then
			return
		end
		syncScheduled[player] = true
		task.defer(function()
			syncScheduled[player] = nil
			if player.Parent then
				self:SyncAnimals(player)
			end
		end)
	end
	GameEvents.ItemPlaced:Connect(syncSoon)
	GameEvents.ItemRemoved:Connect(syncSoon)

	PacketGuard.connect(RequestRanchData, "RequestRanchData", REQUEST_GAP, function(player)
		self:SendUpdate(player)
	end)
	PacketGuard.connect(FeedAnimal, "FeedAnimal", REQUEST_GAP, function(player)
		ActionResult:FireClient(player, { action = "FeedAnimal", ok = false, reason = "FeederAutomatic" })
	end)
	CollectAnimal.OnServerEvent:Connect(function(player: Player, data: any)
		if type(data) ~= "table" or type(data.uid) ~= "string" or #data.uid > MAX_UID_LENGTH then
			return
		end
		if not PacketGuard.allow(player, "CollectAnimal", ACTION_GAP) then
			return
		end
		local amount: number, reason: string? = 0, nil
		if not isRanchOpen(player) then
			reason = "Locked"
		elseif not Stations.InRange(player, data.uid) then
			reason = "TooFar"
		elseif not self:IsReady(player, data.uid) then
			reason = "NotReady"
		else
			amount = self:CollectAnimal(player, data.uid)
			reason = if amount > 0 then nil else "FridgeFull"
		end
		ActionResult:FireClient(player, { action = "CollectAnimal", ok = amount > 0, reason = reason, amount = amount, uid = data.uid })
	end)

	PlayerProfile.OnLoaded(function(player)
		self:SyncAnimals(player)
	end)
	Players.PlayerRemoving:Connect(function(player)
		pushScheduled[player] = nil
		syncScheduled[player] = nil
		ownedCounts[player] = nil
	end)
end

return RanchService
