--!strict
-- Dirty dishes left at seats, and timed washing batches at placed sinks and dishwashers.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
local Signal = require(ReplicatedStorage.Packages.Signal)
local Stations = require(ServerScriptService.Modules.Stations)
local TimerKit = require(ReplicatedStorage.Shared.Util.TimerKit)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local Economy = require(ReplicatedStorage.Shared.Util.Economy)

local WASH_KINDS: { [string]: boolean } = { Sink = true, Dishwasher = true }

export type WashBatch = {
	sinkUid: string,
	count: number,
	startedAt: number,
	duration: number,
	byStaff: boolean,
}

local DishService = {}
-- Fires (player) whenever dirty dishes or washing batches change.
DishService.Changed = Signal.new()

local dirty: { [Player]: { [string]: number } } = {}
local washing: { [Player]: { [string]: WashBatch } } = {}

local function washSpeedEffect(player: Player): number
	local ok, value = pcall(function()
		return Loader.SkillService:GetEffect(player, "Cleaning", "washSpeed")
	end)
	return if ok and type(value) == "number" then value else 0
end

function DishService:AddDirtyDishes(player: Player, spotUid: string, count: number)
	if count < 1 then
		return
	end
	local spots = dirty[player] or {}
	dirty[player] = spots
	spots[spotUid] = (spots[spotUid] or 0) + math.floor(count)
	self.Changed:Fire(player)
end

function DishService:HasDirtyDishes(player: Player, spotUid: string): boolean
	local spots = dirty[player]
	return spots ~= nil and (spots[spotUid] or 0) > 0
end

function DishService:GetDirtySpots(player: Player): { [string]: number }
	return dirty[player] or {}
end

function DishService:GetDirtyCount(player: Player): number
	local total = 0
	for _, count in pairs(dirty[player] or {}) do
		total += count
	end
	return total
end

-- Picks up to maxCount dishes from a spot. Returns how many were taken.
function DishService:CollectDishes(player: Player, spotUid: string, maxCount: number): number
	local spots = dirty[player]
	local have = if spots then spots[spotUid] or 0 else 0
	local taken = math.min(have, math.max(0, math.floor(maxCount)))
	if not spots or taken <= 0 then
		return 0
	end
	local left = have - taken
	local counts: any = spots
	counts[spotUid] = if left > 0 then left else nil
	self.Changed:Fire(player)
	return taken
end

function DishService:ClearSpot(player: Player, spotUid: string)
	local spots = dirty[player]
	if spots and spots[spotUid] then
		local counts: any = spots
		counts[spotUid] = nil
		self.Changed:Fire(player)
	end
end

function DishService:GetWashing(player: Player): { [string]: WashBatch }
	return washing[player] or {}
end

function DishService:IsWashing(player: Player, sinkUid: string): boolean
	local batches = washing[player]
	return batches ~= nil and batches[sinkUid] ~= nil
end

-- Returns a free sink or dishwasher and how many dishes it takes per batch.
function DishService:GetFreeSink(player: Player): (string?, number)
	for _, station in ipairs(Stations.List(player)) do
		if WASH_KINDS[station.item.kind] and not self:IsWashing(player, station.uid) then
			return station.uid, math.max(1, station.item.stats.dishCapacity or 1)
		end
	end
	return nil, 0
end

-- Starts washing up to the sink's capacity. Returns how many dishes it accepted.
function DishService:WashDishes(player: Player, sinkUid: string, count: number, byStaff: boolean?): (number, string?)
	local station = Stations.Get(player, sinkUid)
	if not station or not WASH_KINDS[station.item.kind] then
		return 0, "NotASink"
	end
	if self:IsWashing(player, sinkUid) then
		return 0, "SinkBusy"
	end
	local accepted = math.min(math.floor(count), math.max(1, station.item.stats.dishCapacity or 1))
	if accepted < 1 then
		return 0, "NoDishes"
	end
	local batches = washing[player] or {}
	washing[player] = batches
	batches[sinkUid] = {
		sinkUid = sinkUid,
		count = accepted,
		startedAt = TimerKit.Now(),
		duration = Economy.ScaledDuration(
			GameConfig.Restaurant.WashSecondsPerDish * accepted,
			washSpeedEffect(player),
			station.item.stats.washSpeed
		),
		byStaff = byStaff == true,
	}
	self.Changed:Fire(player)
	return accepted
end

function DishService:_finishBatches()
	local now = TimerKit.Now()
	for player, batches in pairs(washing) do
		for sinkUid, batch in pairs(batches) do
			if TimerKit.IsDone(batch, now) then
				batches[sinkUid] = nil
				GameEvents.DishCleaned:Fire(player, batch.count, batch.byStaff)
				self.Changed:Fire(player)
			end
		end
	end
end

function DishService:Init() end

function DishService:Start()
	GameEvents.ItemRemoved:Connect(function(player)
		task.defer(function()
			for sinkUid in pairs(washing[player] or {}) do
				if not Stations.Get(player, sinkUid) then
					washing[player][sinkUid] = nil
					self.Changed:Fire(player)
				end
			end
		end)
	end)
	Players.PlayerRemoving:Connect(function(player)
		dirty[player] = nil
		washing[player] = nil
	end)

	while true do
		task.wait(GameConfig.Restaurant.TickSeconds)
		self:_finishBatches()
	end
end

return DishService
