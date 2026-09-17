--!strict
--[[
	LeaderstatsService (server) — the Roblox player-list leaderboard, on the
	ModuleLoader framework (NOT Knit).
	Builds player.leaderstats with three stats, sourced from the profile:

		Time        -> StringValue lifetime playtime, "3h 12m" / "12m"
		Money       -> IntValue    profile.Cash
		Served      -> IntValue    profile.Stats.Served

	Not to be confused with LeaderboardService, which is the physical global
	OrderedDataStore boards in the world. This one is only the Roblox-native
	player list (Tab / the top-right roster).

	Update model — POLLED once per TICK_INTERVAL, not written per change.
	leaderstats lives under the Player, so like the DataManager mirror every
	write replicates to EVERY client in the server (see the MIRROR_KEYS note in
	DataManager). Cash can move many times a second, so a per-change hook would be
	one broadcast per payout; the tick coalesces those into at most one. Writing a
	Value that didn't change is a no-op in Roblox, so an idle player costs nothing
	on the wire.

	Playtime is LIFETIME: profile.Playtime is only committed on release
	(DataManager.onPlayerRemoving), so the live value is that plus the current
	session, measured from LastTimeJoined. No double counting.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))

-- How often every player's stats are recomputed and pushed, in seconds.
local TICK_INTERVAL = 1

local LeaderstatsService = {}

-- player -> { folder, time, money }
local stats: { [Player]: { folder: Folder, time: StringValue, money: IntValue, served: IntValue } } = {}

local function dataReady(player: Player): boolean
	return player ~= nil and player.Parent ~= nil and player:GetAttribute("DataLoaded") == true
end

-- "3h 12m" / "12m". Matches LeaderboardService's "time" format so the player
-- list and the physical Playtime board read the same way.
local function formatTime(seconds: number): string
	seconds = math.max(0, math.floor(seconds))
	local h = math.floor(seconds / 3600)
	local m = math.floor(seconds / 60) % 60
	if h > 0 then
		return ("%dh %dm"):format(h, m)
	end
	return ("%dm"):format(m)
end

function LeaderstatsService:_push(player: Player)
	local entry = stats[player]
	if not entry or not dataReady(player) then return end

	local DataManager = Loader.DataManager
	if not DataManager then return end
	local profile = DataManager:GetProfile(player)
	if not profile or not profile.Data then return end
	local data = profile.Data

	entry.money.Value = math.max(0, math.floor(tonumber(data.Cash) or 0))
	local served = if type(data.Stats) == "table" then tonumber(data.Stats.Served) else nil
	entry.served.Value = math.max(0, math.floor(served or 0))

	-- Lifetime = banked playtime + this session (LastTimeJoined is stamped on load).
	local lifetime = math.max(0, tonumber(data.Playtime) or 0)
	local joined = tonumber(data.LastTimeJoined) or 0
	if joined > 0 then
		lifetime += math.max(0, os.time() - joined)
	end
	entry.time.Value = formatTime(lifetime)
end

-- Get-or-create a child of the right class, so re-running against a player who
-- already has a leaderstats folder (place-file leftovers, a hot reload) reuses the
-- existing instances instead of stacking duplicate stat columns.
local function ensureChild(parent: Instance, name: string, className: string): any
	local existing = parent:FindFirstChild(name)
	if existing and existing.ClassName == className then
		return existing
	end
	if existing then existing:Destroy() end
	local instance = Instance.new(className)
	instance.Name = name
	instance.Parent = parent
	return instance
end

function LeaderstatsService:_build(player: Player)
	if stats[player] then return end

	local folder = ensureChild(player, "leaderstats", "Folder") :: Folder

	-- Order of creation = left-to-right column order in the player list.
	local time = ensureChild(folder, "Time", "StringValue") :: StringValue
	local money = ensureChild(folder, "Money", "IntValue") :: IntValue
	local served = ensureChild(folder, "Served", "IntValue") :: IntValue

	stats[player] = {
		folder = folder,
		time = time,
		money = money,
		served = served,
	}
	self:_push(player)
end

-- Wait for the profile before building, so the stats never flash 0/0m for a beat.
function LeaderstatsService:_onPlayerAdded(player: Player)
	if not dataReady(player) then
		player:GetAttributeChangedSignal("DataLoaded"):Wait()
		if not dataReady(player) then return end
	end
	self:_build(player)
end

-- Force an immediate refresh instead of waiting for the next tick.
function LeaderstatsService:Refresh(player: Player)
	self:_push(player)
end

function LeaderstatsService:Init() end

function LeaderstatsService:Start()
	Players.PlayerAdded:Connect(function(player)
		task.spawn(function()
			self:_onPlayerAdded(player)
		end)
	end)
	for _, player in ipairs(Players:GetPlayers()) do
		task.spawn(function()
			self:_onPlayerAdded(player)
		end)
	end

	Players.PlayerRemoving:Connect(function(player)
		stats[player] = nil
	end)

	task.spawn(function()
		while true do
			task.wait(TICK_INTERVAL)
			for player in pairs(stats) do
				if player.Parent == nil then
					stats[player] = nil
				else
					local ok, err = pcall(function()
						self:_push(player)
					end)
					if not ok then warn("[LeaderstatsService] push failed:", err) end
				end
			end
		end
	end)
end

return LeaderstatsService
