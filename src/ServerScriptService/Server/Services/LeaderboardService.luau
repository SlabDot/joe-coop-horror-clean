--!strict
--[[
	LeaderboardService (server) — global OrderedDataStore leaderboards + physical
	display, on the ModuleLoader framework.
	Periodically writes each player's stat to ordered datastores AND renders the
	top players onto the physical boards at:
		Workspace.Leaderboards.<BoardName>.Surface.Leaderboard.PlayerList
	using the templates inside that PlayerList (FirstPlayerTemplate / Second /
	Third for ranks 1-3, PlayerTemplate for the rest). Each row template has
	PlayerIcon (Frame), PlayerName (TextLabel), Value (TextLabel).

	Boards (board model name -> profile stat):
		Cash      -> TotalCash   (money)
		Playtime  -> Playtime    (seconds -> Xh Ym)

	Studio-safe: every DataStore/thumbnail/name call is pcall-wrapped.
--]]

local DataStoreService = game:GetService("DataStoreService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
local Format = require(ReplicatedStorage.Shared.Util.Format)

local SAVE_INTERVAL = 60
local RENDER_INTERVAL = 30
local MAX_DISPLAYED = 25
local BOARDS_FOLDER = "Leaderboards"

-- Donate prompt reach, in studs. Playtest report: "donate ui pops up even if u r far
-- away" — the prompt was authored at 25-50 studs. Roblox's default is 10; this is
-- deliberately just above it so the prompt is findable without following you around.
-- Enforced at runtime so a re-authored board can't silently undo it.
local DONATE_PROMPT_DISTANCE = 12

-- board model name -> stat config
local BOARDS = {
	Cash = { ProfilePath = "TotalCash", StoreScope = "TotalCash_v1", Format = "money" },
	Playtime = { ProfilePath = "Playtime", StoreScope = "Playtime_v1", Format = "time" },
}

local LeaderboardService = {}

local DataManager
local dataStores: { [string]: any } = {}
-- per board: captured template frames + the PlayerList container
local boardCache: { [string]: { list: Instance, templates: { [number]: Instance }, default: Instance } } = {}
-- per board: signature of the standings last rendered, so an unchanged tick can skip
-- the (expensive) destroy+clone of every row. Leaderboards change slowly, so most
-- 30s render ticks become no-ops instead of re-cloning ~25 rows x every board copy
-- (which also re-replicates all those GUI frames to every client).
local lastRenderSig: { [string]: string } = {}

local function dataReady(player: Player): boolean
	return player ~= nil and player.Parent ~= nil and player:GetAttribute("DataLoaded") == true
end

local function formatValue(kind: string, value: number): string
	if kind == "money" then
		return Format.Money(value)
	elseif kind == "time" then
		local h = math.floor(value / 3600)
		local m = math.floor(value / 60) % 60
		if h > 0 then return ("%dh %dm"):format(h, m) end
		return ("%dm"):format(m)
	end
	return Format.Short(value)
end

function LeaderboardService:_getStore(boardName: string)
	local existing = dataStores[boardName]
	if existing then return existing end
	local cfg = BOARDS[boardName]
	if not cfg then return nil end
	local ok, store = pcall(function()
		return DataStoreService:GetOrderedDataStore("Leaderboard", cfg.StoreScope)
	end)
	if ok and store then
		dataStores[boardName] = store
		return store
	end
	return nil
end

function LeaderboardService:_savePlayerStat(player: Player, boardName: string)
	if player.UserId <= 0 or not dataReady(player) then return end
	DataManager = DataManager or Loader.DataManager
	if not DataManager then return end
	local cfg = BOARDS[boardName]
	local value = DataManager:GetValue(player, cfg.ProfilePath)
	if type(value) ~= "number" or value <= 0 then return end
	local store = self:_getStore(boardName)
	if not store then return end
	pcall(function() store:SetAsync(player.UserId, math.floor(value)) end)
end

function LeaderboardService:_saveAll()
	for _, player in ipairs(Players:GetPlayers()) do
		for boardName in pairs(BOARDS) do
			task.spawn(function() self:_savePlayerStat(player, boardName) end)
		end
	end
end

-- Standings for the players currently in THIS server, read straight from their live
-- profiles. Used to fill in for the ordered store, which is empty or unreachable in
-- three ordinary situations:
--   * Studio without API access ("StudioAccessToApisNotAllowed") — the boards would
--     otherwise be permanently blank while developing,
--   * a brand-new game whose store has never been written,
--   * the gap between joining and the first SAVE_INTERVAL tick, during which a player
--     would not see themselves on a board they should already be topping.
-- Live values are also FRESHER than the store (which lags up to SAVE_INTERVAL), so
-- they win on conflict in the merge below.
function LeaderboardService:_liveStandings(boardName: string)
	local cfg = BOARDS[boardName]
	if not cfg then return {} end
	DataManager = DataManager or Loader.DataManager
	if not DataManager then return {} end

	local out = {}
	for _, player in ipairs(Players:GetPlayers()) do
		if player.UserId > 0 and dataReady(player) then
			local ok, value = pcall(function() return DataManager:GetValue(player, cfg.ProfilePath) end)
			if ok and type(value) == "number" and value > 0 then
				table.insert(out, { UserId = player.UserId, Value = math.floor(value) })
			end
		end
	end
	return out
end

function LeaderboardService:GetTop(boardName: string, n: number?)
	local cfg = BOARDS[boardName]
	if not cfg then return {} end
	local count = math.clamp(n or MAX_DISPLAYED, 1, MAX_DISPLAYED)

	-- Ordered-store standings (global, all servers). Any failure degrades to an empty
	-- list rather than an error, so the live merge below still produces a usable board.
	local results = {}
	local store = self:_getStore(boardName)
	if store then
		local ok, pages = pcall(function() return store:GetSortedAsync(false, count) end)
		if ok and pages then
			local okPage, page = pcall(function() return pages:GetCurrentPage() end)
			if okPage and page then
				for _, entry in ipairs(page) do
					local userId = tonumber(entry.key)
					if userId and userId > 0 and type(entry.value) == "number" and entry.value > 0 then
						table.insert(results, { UserId = userId, Value = entry.value })
					end
				end
			end
		end
	end

	-- Merge in this server's players, overwriting the stored (staler) value.
	local index = {}
	for i, e in ipairs(results) do index[e.UserId] = i end
	for _, live in ipairs(self:_liveStandings(boardName)) do
		local at = index[live.UserId]
		if at then
			results[at].Value = math.max(results[at].Value, live.Value)
		else
			table.insert(results, live)
			index[live.UserId] = #results
		end
	end

	table.sort(results, function(a, b)
		if a.Value == b.Value then return a.UserId < b.UserId end -- stable ordering
		return a.Value > b.Value
	end)
	while #results > count do
		table.remove(results)
	end
	return results
end

local nameCache: { [number]: string } = {}
local function getUserName(userId: number): string
	if nameCache[userId] then return nameCache[userId] end
	local ok, name = pcall(function() return Players:GetNameFromUserIdAsync(userId) end)
	local result = (ok and name) or ("Player " .. userId)
	nameCache[userId] = result
	return result
end

-- Cache thumbnails per user so the render loop never re-fetches the same icon.
-- Without this, GetUserThumbnailAsync was called for every row on every render,
-- which yields on the network and hits the thumbnail rate limit as more users appear.
local iconCache: { [number]: string } = {}
local function setIcon(iconFrame: Instance?, userId: number)
	if not iconFrame then return end
	local img = iconFrame:FindFirstChildWhichIsA("ImageLabel")
	if not img then return end
	local cached = iconCache[userId]
	if cached then
		img.Image = cached
		return
	end
	local ok, content, isReady = pcall(function()
		return Players:GetUserThumbnailAsync(userId, Enum.ThumbnailType.HeadShot, Enum.ThumbnailSize.Size150x150)
	end)
	if ok and content then
		img.Image = content
		-- Only cache once Roblox reports the thumbnail is ready; otherwise retry next render.
		if isReady ~= false then iconCache[userId] = content end
	end
end

-- Build a render-cache for one physical board UI (pulls + stashes its row templates).
local function buildBoardCache(board: Instance)
	local gui = board:FindFirstChild("Leaderboard", true)
	local list = gui and gui:FindFirstChild("PlayerList")
	if not list then return nil end

	local templates = {}
	local default
	for _, child in ipairs(list:GetChildren()) do
		if child:IsA("Frame") then
			if child.Name == "FirstPlayerTemplate" then templates[1] = child
			elseif child.Name == "SecondPlayerTemplate" then templates[2] = child
			elseif child.Name == "ThirdPlayerTemplate" then templates[3] = child
			elseif child.Name == "PlayerTemplate" and not default then default = child end
		end
	end
	if not default then return nil end

	-- Pull templates out of the list (keep refs) and clear sample rows.
	for _, tmpl in pairs(templates) do tmpl.Parent = nil end
	default.Parent = nil
	for _, child in ipairs(list:GetChildren()) do
		if child:IsA("Frame") then child:Destroy() end
	end

	return { list = list, templates = templates, default = default }
end

function LeaderboardService:_cacheBoard(boardName: string)
	if boardCache[boardName] then return boardCache[boardName] end

	local folder = workspace:FindFirstChild(BOARDS_FOLDER)
	local board = folder and folder:FindFirstChild(boardName)
	local cache = board and buildBoardCache(board)
	if not cache then return nil end

	local caches = { cache }
	boardCache[boardName] = caches
	return caches
end

function LeaderboardService:_renderBoard(boardName: string)
	local cfg = BOARDS[boardName]
	local caches = self:_cacheBoard(boardName)
	if not caches then return end

	local top = self:GetTop(boardName, MAX_DISPLAYED)

	-- Dirty-check: if the standings are identical to what we last rendered, skip the
	-- whole row rebuild. Signature is the ordered "userId:value" list — any change in
	-- membership, order, or a value busts it. GetTop() itself is cheap (one cached
	-- GetSortedAsync); the costly part we're guarding is the destroy+clone below.
	local parts = table.create(#top)
	for i, e in ipairs(top) do
		parts[i] = e.UserId .. ":" .. e.Value
	end
	local sig = table.concat(parts, "|")
	if lastRenderSig[boardName] == sig then return end

	for _, cache in ipairs(caches) do
		-- clear previous rows
		for _, child in ipairs(cache.list:GetChildren()) do
			if child:IsA("Frame") and child.Name == "Row" then child:Destroy() end
		end

		for rank, entry in ipairs(top) do
			local tmpl = cache.templates[rank] or cache.default
			local row = tmpl:Clone()
			row.Name = "Row"
			row.LayoutOrder = rank
			row.Visible = true

			-- The row art carries a dedicated rank field, so the name stays clean.
			-- Falls back to prefixing the name on older templates that lack it.
			local rankLabel = row:FindFirstChild("PlayerPosition", true)
			local hasRankField = rankLabel ~= nil and rankLabel:IsA("TextLabel")
			if hasRankField then
				(rankLabel :: TextLabel).Text = "#" .. rank
			end
			local nameLabel = row:FindFirstChild("PlayerName", true)
			if nameLabel and nameLabel:IsA("TextLabel") then
				nameLabel.Text = hasRankField and getUserName(entry.UserId)
					or ("#" .. rank .. "  " .. getUserName(entry.UserId))
			end
			local valueLabel = row:FindFirstChild("Value", true)
			if valueLabel and valueLabel:IsA("TextLabel") then
				valueLabel.Text = formatValue(cfg.Format, entry.Value)
			end
			setIcon(row:FindFirstChild("PlayerIcon", true), entry.UserId)

			row.Parent = cache.list
		end
	end

	-- Committed only after a full successful render, so a mid-render error (caught by
	-- the pcall in _renderAll) retries next tick instead of leaving a half-built board.
	lastRenderSig[boardName] = sig
end

function LeaderboardService:_renderAll()
	for boardName in pairs(BOARDS) do
		task.spawn(function()
			local ok, err = pcall(function() self:_renderBoard(boardName) end)
			if not ok then warn("[LeaderboardService] render " .. boardName .. ": " .. tostring(err)) end
		end)
	end
end

-- Clamp every donate ProximityPrompt under the leaderboards folder to
-- DONATE_PROMPT_DISTANCE. Returns how many it touched.
function LeaderboardService:_normalizeDonatePrompts(): number
	local n = 0
	local folder = workspace:FindFirstChild(BOARDS_FOLDER)
	if not folder then return n end
	for _, d in ipairs(folder:GetDescendants()) do
		if d:IsA("ProximityPrompt") and d.MaxActivationDistance > DONATE_PROMPT_DISTANCE then
			d.MaxActivationDistance = DONATE_PROMPT_DISTANCE
			n += 1
		end
	end
	return n
end

function LeaderboardService:Init()
	DataManager = Loader.DataManager
end

function LeaderboardService:Start()
	for boardName in pairs(BOARDS) do
		self:_getStore(boardName)
	end

	-- The world streams in, so run once now and again once it has settled.
	task.spawn(function()
		self:_normalizeDonatePrompts()
		task.wait(10)
		self:_normalizeDonatePrompts()
	end)

	task.spawn(function()
		while true do
			task.wait(SAVE_INTERVAL)
			self:_saveAll()
		end
	end)

	-- render loop
	task.spawn(function()
		task.wait(3) -- let stores warm
		while true do
			self:_renderAll()
			task.wait(RENDER_INTERVAL)
		end
	end)

	Players.PlayerRemoving:Connect(function(player)
		for boardName in pairs(BOARDS) do
			task.spawn(function() self:_savePlayerStat(player, boardName) end)
		end
	end)

	local function onReady(player: Player)
		if not player:GetAttribute("DataLoaded") then
			player:GetAttributeChangedSignal("DataLoaded"):Wait()
		end
		if not player.Parent then return end
		task.wait(5)
		for boardName in pairs(BOARDS) do
			task.spawn(function() self:_savePlayerStat(player, boardName) end)
		end
	end
	Players.PlayerAdded:Connect(function(player) task.spawn(onReady, player) end)
	for _, player in ipairs(Players:GetPlayers()) do task.spawn(onReady, player) end
end

return LeaderboardService
