--!strict
-- Crop plots (GDD §7): placed Crop items grow on saved timers, are harvested into the fridge and regrow forever.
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
local Crops = require(ReplicatedStorage.Shared.Config.Crops)
local Economy = require(ReplicatedStorage.Shared.Util.Economy)

local FarmSnapshot = Packet("FarmSnapshot", Packet.Any)
local RequestFarmData = Packet("RequestFarmData", Packet.Any)
local PlantCrop = Packet("PlantCrop", Packet.Any)
local HarvestCrop = Packet("HarvestCrop", Packet.Any)
local ActionResult = Packet("ActionResult", Packet.Any)

local REQUEST_GAP = 2
local ACTION_GAP = 0.2
local PUSH_DELAY = 0.2

-- Placed item kinds that grow on a Crops timer and are harvested into the fridge.
local PRODUCER_KINDS: { [string]: boolean } = { Crop = true, BeeHive = true }

export type CropState = {
	cropId: string,
	plantedAt: number,
	growSeconds: number,
	stage: number,
}

local FarmService = {}

local yieldRandom = Random.new()
local pushScheduled: { [Player]: boolean } = {}
local syncScheduled: { [Player]: boolean } = {}

local function cropsOf(player: Player): { [string]: CropState }?
	local data = PlayerProfile.Get(player)
	if not data then
		return nil
	end
	if type(data.Crops) ~= "table" then
		data.Crops = {}
	end
	return data.Crops
end

local function timerOf(state: CropState): TimerKit.Timer
	return { startedAt = state.plantedAt, duration = state.growSeconds }
end

local function farmingEffect(player: Player, effect: string): number
	local ok, value = pcall(function()
		return Loader.SkillService:GetEffect(player, "Farming", effect)
	end)
	return if ok and type(value) == "number" then value else 0
end

local function hiveBoost(player: Player, uid: string, cropId: string): number
	if cropId == "BeeHive" then
		return 0
	end
	local model = Stations.Model(player, uid)
	if not model then
		return 0
	end
	local position = model:GetPivot().Position
	for _, hive in ipairs(Stations.List(player, "BeeHive")) do
		local hiveModel = Stations.Model(player, hive.uid)
		if hiveModel and (hiveModel:GetPivot().Position - position).Magnitude <= GameConfig.Farm.HiveBoostRadius then
			return GameConfig.Farm.HiveGrowBoost
		end
	end
	return 0
end

local function plant(player: Player, crops: { [string]: CropState }, uid: string, cropId: string): boolean
	local crop = Crops[cropId]
	if not crop then
		return false
	end
	local speed = farmingEffect(player, "growSpeed") + hiveBoost(player, uid, cropId)
	crops[uid] = {
		cropId = cropId,
		plantedAt = TimerKit.Now(),
		growSeconds = Economy.ScaledDuration(crop.growTime, speed),
		stage = 1,
	}
	return true
end

local function isFarmOpen(player: Player): boolean
	local ok, unlocked = pcall(function()
		return Loader.LandService:IsUnlocked(player, "Farm")
	end)
	return ok and unlocked == true
end

function FarmService:RegisterPlot(player: Player, uid: string, itemId: string)
	local crops = cropsOf(player)
	if crops and not crops[uid] and plant(player, crops, uid, itemId) then
		self:SendUpdate(player)
	end
end

function FarmService:UnregisterPlot(player: Player, uid: string)
	local crops = cropsOf(player)
	if crops and crops[uid] then
		crops[uid] = nil
		self:SendUpdate(player)
	end
end

-- Matches saved crops to placed Crop items: new plots start growing, removed plots are dropped.
function FarmService:SyncPlots(player: Player)
	local crops = cropsOf(player)
	if not crops then
		return
	end
	local placed: { [string]: boolean } = {}
	for _, station in ipairs(Stations.List(player)) do
		if not PRODUCER_KINDS[station.item.kind] then
			continue
		end
		placed[station.uid] = true
		local state: any = crops[station.uid]
		local valid = type(state) == "table"
			and state.cropId == station.itemId
			and type(state.plantedAt) == "number"
			and type(state.growSeconds) == "number"
		if not valid then
			plant(player, crops, station.uid, station.itemId)
		end
	end
	for uid in pairs(crops) do
		if not placed[uid] then
			crops[uid] = nil
		end
	end
	self:SendUpdate(player)
end

function FarmService:PlantCrop(player: Player, uid: string): boolean
	local crops = cropsOf(player)
	if not crops or crops[uid] then
		return false
	end
	local station = Stations.Get(player, uid)
	if not station or not PRODUCER_KINDS[station.item.kind] or not plant(player, crops, uid, station.itemId) then
		return false
	end
	self:SendUpdate(player)
	return true
end

function FarmService:IsReady(player: Player, uid: string): boolean
	local crops = cropsOf(player)
	local state = crops and crops[uid]
	return state ~= nil and TimerKit.IsDone(timerOf(state))
end

function FarmService:GetReadyPlots(player: Player): { string }
	local ready = {}
	for uid, state in pairs(cropsOf(player) or {}) do
		if TimerKit.IsDone(timerOf(state)) then
			table.insert(ready, uid)
		end
	end
	return ready
end

-- Harvests a ready plot into the fridge and replants it. Returns the ingredients added (0 if not ready or no room).
function FarmService:HarvestCrop(player: Player, uid: string, _byStaff: boolean?): number
	local crops = cropsOf(player)
	local state = crops and crops[uid]
	if not crops or not state or not TimerKit.IsDone(timerOf(state)) then
		return 0
	end
	local crop = Crops[state.cropId]
	if not crop then
		return 0
	end
	local expected = crop.yield * (1 + farmingEffect(player, "yieldBonus"))
	local amount = math.floor(expected)
	if yieldRandom:NextNumber() < expected - amount then
		amount += 1
	end
	local added = Loader.KitchenService:AddIngredient(player, crop.produces, amount)
	if added <= 0 then
		return 0
	end
	plant(player, crops, uid, state.cropId)
	GameEvents.CropHarvested:Fire(player, state.cropId, added)
	self:SendUpdate(player)
	return added
end

function FarmService:GetCrop(player: Player, uid: string): CropState?
	local crops = cropsOf(player)
	return crops and crops[uid]
end

function FarmService:GetCrops(player: Player): { [string]: CropState }
	return cropsOf(player) or {}
end

function FarmService:GetPayload(player: Player): { [string]: any }
	local now = TimerKit.Now()
	local views = {}
	for uid, state in pairs(cropsOf(player) or {}) do
		local crop = Crops[state.cropId]
		local stages = if crop then crop.stages else 1
		state.stage = TimerKit.Stage(timerOf(state), stages, now)
		views[uid] = {
			cropId = state.cropId,
			plantedAt = state.plantedAt,
			readyAt = TimerKit.EndsAt(timerOf(state)),
			stages = stages,
		}
	end
	return { crops = views, now = now }
end

function FarmService:SendUpdate(player: Player)
	if pushScheduled[player] then
		return
	end
	pushScheduled[player] = true
	task.delay(PUSH_DELAY, function()
		pushScheduled[player] = nil
		if PlayerProfile.IsLoaded(player) then
			FarmSnapshot:FireClient(player, self:GetPayload(player))
		end
	end)
end

function FarmService:Init() end

function FarmService:Start()
	local function syncSoon(player: Player)
		if syncScheduled[player] then
			return
		end
		syncScheduled[player] = true
		task.defer(function()
			syncScheduled[player] = nil
			if player.Parent then
				self:SyncPlots(player)
			end
		end)
	end
	GameEvents.ItemPlaced:Connect(syncSoon)
	GameEvents.ItemRemoved:Connect(syncSoon)

	PacketGuard.connect(RequestFarmData, "RequestFarmData", REQUEST_GAP, function(player)
		self:SendUpdate(player)
	end)
	PlantCrop.OnServerEvent:Connect(function(player: Player, data: any)
		if type(data) ~= "table" or type(data.uid) ~= "string" or not PacketGuard.allow(player, "PlantCrop", ACTION_GAP) then
			return
		end
		local ok: boolean, reason: string? = false, nil
		if not isFarmOpen(player) then
			reason = "Locked"
		elseif not Stations.InRange(player, data.uid, "HarvestPoint") then
			reason = "TooFar"
		else
			ok = self:PlantCrop(player, data.uid)
			reason = if ok then nil else "CantPlant"
		end
		ActionResult:FireClient(player, { action = "PlantCrop", ok = ok, reason = reason, uid = data.uid })
	end)
	HarvestCrop.OnServerEvent:Connect(function(player: Player, data: any)
		if type(data) ~= "table" or type(data.uid) ~= "string" or not PacketGuard.allow(player, "HarvestCrop", ACTION_GAP) then
			return
		end
		local amount: number, reason: string? = 0, nil
		if not isFarmOpen(player) then
			reason = "Locked"
		elseif not Stations.InRange(player, data.uid, "HarvestPoint") then
			reason = "TooFar"
		elseif not self:IsReady(player, data.uid) then
			reason = "NotReady"
		else
			amount = self:HarvestCrop(player, data.uid)
			reason = if amount > 0 then nil else "FridgeFull"
		end
		ActionResult:FireClient(player, { action = "HarvestCrop", ok = amount > 0, reason = reason, amount = amount, uid = data.uid })
	end)

	PlayerProfile.OnLoaded(function(player)
		self:SyncPlots(player)
	end)
	Players.PlayerRemoving:Connect(function(player)
		pushScheduled[player] = nil
		syncScheduled[player] = nil
	end)
end

return FarmService
