--!strict
-- Game-agnostic rotating stock: a saved seed decides what is in stock, only purchases are saved, restocks on a timer.
local Players = game:GetService("Players")

local MAX_SEED = 2 ^ 31 - 2

export type Entry = {
	id: string,
	appearChance: number,
	stockMin: number,
	stockMax: number,
	alwaysInStock: boolean?,
}

export type StockEntry = {
	left: number,
	max: number,
}

export type Options = {
	name: string,
	entries: { Entry },
	restockSeconds: number,
	-- The saved { Seed, RestockAt, Bought = { [id] = n } } table (mutated in place), or nil while not loaded.
	getState: (player: Player) -> any,
	now: (() -> number)?,
	-- firstRoll is true when a player's stock is rolled for the first time.
	onRestock: ((player: Player, firstRoll: boolean) -> ())?,
}

type State = { Seed: number, RestockAt: number, Bought: { [string]: number } }

type StockData = {
	name: string,
	_options: Options,
	_entries: { Entry },
	_rolls: { [Player]: { seed: number, max: { [string]: number } } },
}

local StockClass = {}
StockClass.__index = StockClass

export type Stock = typeof(setmetatable({} :: StockData, StockClass))

local StockKit = {}

local seedSource = Random.new()

function StockKit.new(options: Options): Stock
	local entries = table.clone(options.entries)
	table.sort(entries, function(a, b)
		return a.id < b.id
	end)
	local self = setmetatable({
		name = options.name,
		_options = options,
		_entries = entries,
		_rolls = {},
	} :: StockData, StockClass)
	Players.PlayerRemoving:Connect(function(player)
		self._rolls[player] = nil
	end)
	return self
end

function StockClass._now(self: Stock): number
	local now = self._options.now
	return if now then now() else os.time()
end

function StockClass._state(self: Stock, player: Player): State?
	local raw = self._options.getState(player)
	if type(raw) ~= "table" then
		return nil
	end
	if type(raw.Seed) ~= "number" then
		raw.Seed = 0
	end
	if type(raw.RestockAt) ~= "number" then
		raw.RestockAt = 0
	end
	if type(raw.Bought) ~= "table" then
		raw.Bought = {}
	end
	return raw :: State
end

-- The same seed always yields the same stock, so only the seed and purchases need saving.
function StockClass.Roll(self: Stock, seed: number): { [string]: number }
	local rng = Random.new(seed)
	local max: { [string]: number } = {}
	for _, entry in ipairs(self._entries) do
		local low = math.max(0, math.floor(math.min(entry.stockMin, entry.stockMax)))
		local high = math.max(0, math.floor(math.max(entry.stockMin, entry.stockMax)))
		local appearRoll = rng:NextNumber()
		local count = rng:NextInteger(low, high)
		if count > 0 and (entry.alwaysInStock or appearRoll < entry.appearChance) then
			max[entry.id] = count
		end
	end
	return max
end

function StockClass._max(self: Stock, player: Player, state: State): { [string]: number }
	local cached = self._rolls[player]
	if cached and cached.seed == state.Seed then
		return cached.max
	end
	local max = self:Roll(state.Seed)
	self._rolls[player] = { seed = state.Seed, max = max }
	return max
end

function StockClass.Restock(self: Stock, player: Player)
	local state = self:_state(player)
	if not state then
		return
	end
	local firstRoll = state.Seed == 0
	state.Seed = seedSource:NextInteger(1, MAX_SEED)
	state.RestockAt = self:_now() + self._options.restockSeconds
	state.Bought = {}
	local onRestock = self._options.onRestock
	if onRestock then
		task.spawn(onRestock, player, firstRoll)
	end
end

-- Restocks when the timer has passed or the player has never been rolled. Returns true if it restocked.
function StockClass.Refresh(self: Stock, player: Player): boolean
	local state = self:_state(player)
	if not state then
		return false
	end
	if state.Seed ~= 0 and self:_now() < state.RestockAt then
		return false
	end
	self:Restock(player)
	return true
end

function StockClass.GetStock(self: Stock, player: Player): { [string]: StockEntry }
	local state = self:_state(player)
	local out = {}
	if not state or state.Seed == 0 then
		return out
	end
	for id, max in pairs(self:_max(player, state)) do
		local bought = tonumber(state.Bought[id]) or 0
		out[id] = { left = math.max(0, max - bought), max = max }
	end
	return out
end

function StockClass.Take(self: Stock, player: Player, id: string, quantity: number): boolean
	local state = self:_state(player)
	if not state or state.Seed == 0 or quantity < 1 then
		return false
	end
	local max = self:_max(player, state)[id]
	local bought = tonumber(state.Bought[id]) or 0
	if not max or max - bought < quantity then
		return false
	end
	state.Bought[id] = bought + quantity
	return true
end

function StockClass.GetRestockAt(self: Stock, player: Player): number
	local state = self:_state(player)
	return if state then state.RestockAt else 0
end

return StockKit
