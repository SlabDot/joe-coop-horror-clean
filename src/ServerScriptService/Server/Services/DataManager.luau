--!strict
--[[
	DataManager (server) — ModuleLoader port of the reference DataManager.
	Wraps ProfileService and mirrors the profile into player.PlayerData (Folder /
	Value instances) for the client. Dotted-path API used by every service:

		:GetProfile(player)              -> ProfileService profile (.Data)
		:GetValue(player, "A.B.C")       -> value or nil
		:SetValue(player, "A.B.C", v)    -> sets value + refreshes the mirror
		:AdjustValue(player, "A", n)     -> numeric += n (auto-tracks Total<A>)
		.Changed:Connect(fn)             -> fn(player, path, newValue)

	Guarded everywhere: nothing errors before player:GetAttribute("DataLoaded").
	Studio-safe: DataStore use is pcall'd via ProfileService; if GameConfig.Data
	.StudioSaveDisabled is true (in Studio) we still load a fresh template so
	the game is playable without touching live data.

	The schema is ServerScriptService.Modules.ProfileTemplate.
--]]

local ServerScriptService = game:GetService("ServerScriptService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")

local ProfileService = require(ServerScriptService.Packages.ProfileService)
local ProfileTemplate = require(ServerScriptService.Modules.ProfileTemplate)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)

-- PremiumShopConfig is optional; used to sync gamepass ownership on join.
local PremiumConfig: any = nil
pcall(function()
	PremiumConfig = require(ReplicatedStorage.Shared.Config.PremiumShopConfig)
end)

local STORE_NAME = (GameConfig.Data and GameConfig.Data.StoreName) or "PlayerData_v2"
local STUDIO_DISABLED = RunService:IsStudio() and GameConfig.Data and GameConfig.Data.StudioSaveDisabled == true

local profileStore = ProfileService.GetProfileStore(STORE_NAME, ProfileTemplate)
if STUDIO_DISABLED then
	-- Mock store: never touches DataStores, always fresh template.
	profileStore = profileStore.Mock
end

local DataManager = {}

local profiles: { [Player]: any } = {}

local function createSignal()
	local handlers = {}
	return {
		Connect = function(_, fn)
			handlers[fn] = true
			return { Disconnect = function() handlers[fn] = nil end }
		end,
		Fire = function(_, ...)
			for fn in pairs(handlers) do
				local ok, err = pcall(fn, ...)
				if not ok then warn("[DataManager.Changed]", err) end
			end
		end,
	}
end
DataManager.Changed = createSignal()

-- The mirror is parented to the Player, and Roblox replicates Player and all its
-- descendants to EVERY client — not just the owner. So a mirrored key costs
-- bandwidth on every machine in the server each time it changes, and the whole
-- subtree is downloaded by everyone on join. Mirror only what a client actually
-- reads off another kind of transport; everything else goes over an owner-only
-- Packet (see PacketSync) or stays server-side in the profile.
--
-- Current readers (keep this list in sync if you add one):
--   Cash                 -> CashController
--   Settings.Music/.SFX  -> BGMusicController, SFXController, SettingsController
--   TutorialStep/-Completed -> AnalyticsService, TutorialService (read the mirror
--     during PlayerRemoving because the profile is already released by then)
local MIRROR_KEYS: { [string]: boolean } = {
	Cash = true,
	Settings = true,
	TutorialStep = true,
	TutorialCompleted = true,
}

local function classForValue(value: any): string?
	local t = typeof(value)
	if t == "number" then return "NumberValue"
	elseif t == "string" then return "StringValue"
	elseif t == "boolean" then return "BoolValue"
	elseif t == "table" then return "Folder"
	end
	return nil
end

-- Get-or-create a child of `name` with the right class, replacing it only if the
-- class actually changed. Returns nil for values we can't mirror.
local function ensureChild(parent: Instance, name: string, className: string): Instance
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

-- Diff `tbl` into `folder`: add what's new, update what changed, remove what's
-- gone. The old code did ClearAllChildren + rebuild, which destroyed and
-- recreated the entire subtree on every write — so placing one decor re-sent
-- every placement to every client. Setting a property to its current value is a
-- no-op in Roblox, so an unchanged key costs nothing on the wire.
local function syncFolder(folder: Instance, tbl: { [any]: any })
	local keep: { [string]: boolean } = {}

	for k, v in pairs(tbl) do
		local name = tostring(k)
		keep[name] = true
		local className = classForValue(v)
		if className == "Folder" then
			syncFolder(ensureChild(folder, name, "Folder"), v)
		elseif className then
			local inst = ensureChild(folder, name, className);
			(inst :: any).Value = v
		end
	end

	for _, child in ipairs(folder:GetChildren()) do
		if not keep[child.Name] then child:Destroy() end
	end
end

-- Push one whitelisted top-level profile key into the mirror.
local function syncRoot(playerData: Instance, rootKey: string, value: any)
	if not MIRROR_KEYS[rootKey] then return end
	local className = classForValue(value)
	if className == "Folder" then
		syncFolder(ensureChild(playerData, rootKey, "Folder"), value)
	elseif className then
		local inst = ensureChild(playerData, rootKey, className);
		(inst :: any).Value = value
	else
		local existing = playerData:FindFirstChild(rootKey)
		if existing then existing:Destroy() end
	end
end

local function buildMirror(player: Player, data: { [any]: any })
	local playerData = player:FindFirstChild("PlayerData")
	if not playerData then
		playerData = Instance.new("Folder")
		playerData.Name = "PlayerData"
		playerData.Parent = player
	end
	for rootKey in pairs(MIRROR_KEYS) do
		if data[rootKey] ~= nil then
			syncRoot(playerData :: Instance, rootKey, data[rootKey])
		end
	end
end

function DataManager:GetProfileStore()
	return profileStore
end

function DataManager:GetProfile(player: Player)
	return profiles[player]
end

function DataManager:GetValue(player: Player, path: string): any
	local profile = profiles[player]
	if not profile or not profile.Data then return nil end
	local node: any = profile.Data
	for _, key in ipairs(string.split(path, ".")) do
		if typeof(node) ~= "table" then return nil end
		node = node[key]
		if node == nil then return nil end
	end
	return node
end

function DataManager:SetValue(player: Player, path: string, value: any)
	local profile = profiles[player]
	local playerData = player:FindFirstChild("PlayerData")
	if not profile or not profile.Data or not playerData then return nil end

	local parts = string.split(path, ".")
	local node: any = profile.Data

	for i = 1, #parts - 1 do
		local k = parts[i]
		if node[k] == nil then
			warn("[DataManager] invalid path segment '" .. tostring(k) .. "' in " .. path)
			return nil
		end
		node = node[k]
	end

	local key = parts[#parts]
	node[key] = value

	-- Re-sync the whole top-level subtree from the profile. Non-whitelisted roots
	-- (PlacedDecor, Quests, GamePasses, ...) touch no instances at all.
	syncRoot(playerData, parts[1], profile.Data[parts[1]])

	DataManager.Changed:Fire(player, path, value)
	return profile.Data
end

function DataManager:AdjustValue(player: Player, path: string, amount: number)
	local profile = profiles[player]
	local playerData = player:FindFirstChild("PlayerData")
	if not profile or not profile.Data or not playerData then return nil end
	if typeof(amount) ~= "number" then return nil end

	local parts = string.split(path, ".")
	local node: any = profile.Data

	for i = 1, #parts - 1 do
		local k = parts[i]
		if node[k] == nil then
			warn("[DataManager] invalid path segment '" .. tostring(k) .. "' in " .. path)
			return nil
		end
		node = node[k]
	end

	local key = parts[#parts]
	if typeof(node[key]) ~= "number" then return nil end

	local rounded = math.round(amount)
	node[key] += rounded

	-- No-op for non-whitelisted roots — notably TipJar, which used to push a
	-- NumberValue to every client in the server once per income tick.
	syncRoot(playerData, parts[1], profile.Data[parts[1]])

	-- Auto-track Total<Path> on positive gains (e.g. Cash -> TotalCash).
	if rounded > 0 then
		local totalKey = "Total" .. key
		if profile.Data[totalKey] ~= nil and typeof(profile.Data[totalKey]) == "number" then
			-- only top-level totals (matches reference behavior)
			if #parts == 1 then
				DataManager:AdjustValue(player, totalKey, rounded)
			end
		end
	end

	DataManager.Changed:Fire(player, path, node[key])
	return profile.Data
end

-- Deep copy a (template) table so a reset never shares references with the
-- module's ProfileTemplate (which would corrupt it for every other player).
local function deepCopy(t: any): any
	if typeof(t) ~= "table" then return t end
	local out = {}
	for k, v in pairs(t) do
		out[k] = deepCopy(v)
	end
	return out
end

-- TEST/ADMIN: wipe a player's profile back to the fresh ProfileTemplate defaults,
-- in place so ProfileService still saves it on release. The caller should kick the
-- player afterwards so the join logic re-runs cleanly off the defaults (avoids any
-- stale cached UI/state). Returns true if a profile was reset.
function DataManager:ResetData(player: Player): boolean
	local profile = profiles[player]
	if not profile or not profile.Data then return false end
	local fresh = deepCopy(ProfileTemplate)
	for k in pairs(profile.Data) do
		profile.Data[k] = nil
	end
	for k, v in pairs(fresh) do
		profile.Data[k] = v
	end
	return true
end

-- Guard against double-loading the same player. In Studio the local player
-- joins so early that PlayerAdded AND the existing-players loop in :Start() can
-- both fire onPlayerAdded for one player; the 2nd LoadProfileAsync then returns
-- nil ("already loaded in this session") → a false "Data could not be loaded"
-- kick. This guard makes the load idempotent per player.
local loadingPlayers: { [Player]: boolean } = {}
local function onPlayerAdded(player: Player)
	if profiles[player] or loadingPlayers[player] then return end
	loadingPlayers[player] = true
	local profile = profileStore:LoadProfileAsync("Player_" .. player.UserId)
	loadingPlayers[player] = nil
	if not profile then
		-- Resolve the attribute even on failure: half the codebase parks a thread on
		-- GetAttributeChangedSignal("DataLoaded"):Wait() (PlotService/AnalyticsService
		-- join paths), and never setting it left those threads hung and
		-- the post-wait `player.Parent` guards as the only cleanup. false ~= true, so
		-- every `== true` / truthiness gate still treats them as not loaded.
		player:SetAttribute("DataLoaded", false)
		player:Kick("Data could not be loaded. Please rejoin.")
		return
	end

	profile:AddUserId(player.UserId)
	profile:Reconcile()
	profile:ListenToRelease(function()
		profiles[player] = nil
		player:Kick("Your data was loaded on another server.")
	end)

	if not player:IsDescendantOf(Players) then
		profile:Release()
		-- Attribute writes on a destroyed Player error; guarded resolve for symmetry
		-- with the kick path above (waiters on a left player are already dead anyway).
		pcall(function() player:SetAttribute("DataLoaded", false) end)
		return
	end

	profiles[player] = profile

	local data = profile.Data
	data.Visits = (data.Visits or 0) + 1
	data.LastTimeJoined = os.time()

	buildMirror(player, data)

	-- Sync gamepass ownership (mock-safe; id 0 skipped).
	-- DEV: when FakePurchases is on, gamepasses are granted via the fake-buy path and
	-- stored in the profile. Re-querying Marketplace here would re-grant any pass the
	-- TESTER's account actually owns right after an admin /reset, making the reset look
	-- like it "didn't clear the gamepass". So skip the live sync in dev — a reset then
	-- truly wipes passes until you fake-buy again. In prod (FakePurchases off) this runs
	-- normally so real owners keep their passes (you can't un-own a real gamepass).
	local syncPasses = (GameConfig.Monetization and GameConfig.Monetization.FakePurchases) ~= true
	if syncPasses and PremiumConfig and PremiumConfig.GamePasses then
		for passName, info in pairs(PremiumConfig.GamePasses) do
			if info.Id and info.Id ~= 0 then
				task.spawn(function()
					local ok, owned = pcall(function()
						return MarketplaceService:UserOwnsGamePassAsync(player.UserId, info.Id)
					end)
					if ok then
						local path = "GamePasses." .. passName
						if DataManager:GetValue(player, path) ~= owned then
							DataManager:SetValue(player, path, owned)
						end
					end
				end)
			end
		end
	end

	player:SetAttribute("DataLoaded", true)
end

local function onPlayerRemoving(player: Player)
	local profile = profiles[player]
	if profile then
		local data = profile.Data
		data.LastTimeLeaved = os.time()
		if data.LastTimeJoined and data.LastTimeJoined > 0 then
			data.Playtime = (data.Playtime or 0) + math.max(0, os.time() - data.LastTimeJoined)
		end
		profile:Release()
	end
end

function DataManager:Init()
	-- nothing cross-service needed at Init time
end

function DataManager:Start()
	Players.PlayerAdded:Connect(function(player)
		task.spawn(onPlayerAdded, player)
	end)
	for _, player in ipairs(Players:GetPlayers()) do
		task.spawn(onPlayerAdded, player)
	end
	Players.PlayerRemoving:Connect(onPlayerRemoving)
	game:BindToClose(function()
		for _, player in ipairs(Players:GetPlayers()) do
			onPlayerRemoving(player)
		end
	end)
end

return DataManager
