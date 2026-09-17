--!strict
--[[
	PlotService (server) — per-player plots.
	GameConfig.Plots.ContainerPath holds the plot pool: pre-placed plot Models used
	where they sit, or spawn-anchor Parts named "1".."N" that the plot template is
	cloned onto, or (with neither) a grid laid out from the template's own pivot.
	Players are assigned an empty plot, stamped with an "Owner" attribute =
	player.UserId.

	Public API:
		:GetPlot(player)             -> plot Model (or nil)
		:GetPlotForPlayer(player)    -> internal plot record
		:AssignPlot(player)          -> plot record
		:AssignPlotWithRetry(player) -> plot record
		:ReleasePlot(player)
		:GetBuildRoot(player)        -> the instance placements are relative to
		:GetBuildReference(player)   -> the CFrame placements are stored in
		:ClassifyPlacement(player, worldPos, height, sizeX?, sizeZ?, yaw?) -> ok, reason?
		:IsOnSurface(player, worldPos) -> boolean
		:ApplyLayers(player)         -> re-stamps UnlockedLevel on the build root
		:GetPlotSpawn(player) / :GetSpawnCFrame(player)
		:SpawnPlayer(player) / :TeleportToOwnPlot(player)
--]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TeleportService = game:GetService("TeleportService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local BuildZones = require(ReplicatedStorage.Shared.Util.BuildZones)

local GoToPlotPacket = Packet("GoToPlot")
local GoToPlotAtPacket = Packet("GoToPlotAt")

-- Disable auto-spawn at MODULE LOAD (require/discovery phase) so the character
-- never auto-loads at the world origin before the plot + spawn exist.
-- Doing this in :Start() is too late — the player has already spawned in the void.
Players.CharacterAutoLoads = false

local PLOT_CFG = GameConfig.Plots or {}
local PLOT_ORIGIN_NAME = PLOT_CFG.PlotOriginName or "PlotOrigin"
local PLACED_DECOR_FOLDER = "PlacedDecor"
local PLACED_ITEMS_FOLDER = "Placed"
local RESPAWN_DELAY = 3
-- Plots are capped at one per player and MaxPlayers is set to the plot count, so
-- "no free plot" should be impossible — EXCEPT for one race: a leaving player's
-- ReleasePlot hasn't run yet when their replacement joins. That window is short, so
-- retry briefly before treating it as real.
local ASSIGN_RETRIES = 5
local ASSIGN_RETRY_WAIT = 1

local PlotService = {}

PlotService.Plots = {} :: { { model: Model, occupant: Player? } }
PlotService.PlayerToPlot = {} :: { [Player]: number }

local DecorService: any
local PlotUpgradeService: any

-- Increments per join, per server. Used only to correlate this join's [JoinTiming]
-- lines with each other — deliberately not a UserId or a name.
local joinCounter = 0

local function resolvePath(parts: { string }): Instance?
	local node: Instance? = game
	for _, name in ipairs(parts) do
		if name == "Workspace" then
			node = workspace
		elseif node then
			node = node:FindFirstChild(name)
		end
		if not node then return nil end
	end
	return node
end

local function getPlotsContainer(): Instance?
	return resolvePath(PLOT_CFG.ContainerPath or { "Workspace", "Plots" })
end

local function getPlotTemplate(): Instance?
	-- Primary path first, then the fallback — the blueprint is RELOCATED to
	-- ServerStorage after the first build (see stashTemplate), so on any later lookup
	-- only the fallback path resolves.
	return resolvePath(PLOT_CFG.PlotTemplatePath or { "ReplicatedStorage", "Assets", "PlotTemplate" })
		or resolvePath(PLOT_CFG.PlotTemplateFallbackPath or { "ServerStorage", "Assets", "PlotTemplate" })
end

-- Move the blueprint out of the Workspace once we've cloned from it.
--
-- Two reasons, both real: (1) the grid fallback seats plot 1 on the template's own
-- pivot, so leaving it there means a full duplicate plot z-fighting with a real one;
-- (2) every client downloads Workspace content on join for nothing. This only moves
-- the RUNTIME instance — the saved place file is untouched.
local function stashTemplate(template: Instance)
	if not template:IsDescendantOf(workspace) then return end
	local path = PLOT_CFG.PlotTemplateFallbackPath or { "ServerStorage", "Assets", "PlotTemplate" }
	local parent: Instance = game:GetService(path[1] :: any)
	for i = 2, #path - 1 do
		local nextParent = parent:FindFirstChild(path[i])
		if not nextParent then
			nextParent = Instance.new("Folder")
			nextParent.Name = path[i]
			nextParent.Parent = parent
		end
		parent = nextParent
	end
	template.Name = path[#path]
	template.Parent = parent
	print("[PlotService] plot blueprint moved out of Workspace to " .. template:GetFullName()
		.. " (runtime only — the place file still holds it in Workspace)")
end

--[[
	Freeze a model's pivot so it can never become a moving target.

	`GetBuildReference` is `GetBuildRoot(player):GetPivot()`, and every persisted
	placement is 12 numbers in that frame. The build root is the plot Model, and placed
	content is parented inside it, so if that pivot were ever DERIVED (a Model with no
	PrimaryPart whose WorldPivot was never assigned reports its live bounding-box
	centre) then building on the plot would drag the reference frame and the whole
	layout would come back scattered.

	`PivotTo` is NOT sufficient — it moves a model onto a pivot, it does not stop the
	pivot being derived. Assigning WorldPivot once does. Models WITH a PrimaryPart
	already report that part's CFrame, so they are left alone.
]]
local function pinPivot(model: Model)
	if model.PrimaryPart then return end
	if model:GetAttribute("PivotPinned") then return end
	pcall(function()
		model.WorldPivot = model:GetPivot()
		model:SetAttribute("PivotPinned", true)
	end)
end

-- Build a full plot on every slot inside the container, appending a record
-- { model, occupant } per plot.
function PlotService:_buildContainer(container: Instance, template: Model)
	-- Finalize a plot model into an assignable plot: hide the PlotOrigin marker,
	-- disable all its SpawnLocations (the owner's "Spawner" is re-enabled per player on
	-- assignment), and register it in the pool.
	local function register(plot: Model)
		pinPivot(plot)
		local origin = plot:FindFirstChild(PLOT_ORIGIN_NAME, true)
		if origin and origin:IsA("BasePart") then
			origin.Transparency = 1
			origin.CanCollide = false
			origin.CanQuery = false
		end
		for _, sl in ipairs(plot:GetDescendants()) do
			if sl:IsA("SpawnLocation") then
				sl.Enabled = false
			end
		end
		table.insert(self.Plots, { model = plot, occupant = nil })
	end

	-- If an author dropped full plot models straight into this folder (positioned by
	-- hand in Studio), use them WHERE THEY SIT instead of cloning onto anchor Parts.
	-- A plot model is any child Model carrying a PlotOrigin.
	local preplaced = {}
	for _, child in ipairs(container:GetChildren()) do
		if child:IsA("Model") and child:FindFirstChild(PLOT_ORIGIN_NAME, true) then
			table.insert(preplaced, child)
		end
	end
	if #preplaced > 0 then
		table.sort(preplaced, function(a, b)
			return (tonumber(a.Name:match("%d+")) or 0) < (tonumber(b.Name:match("%d+")) or 0)
		end)
		for _, plot in ipairs(preplaced) do
			register(plot)
		end
		-- Tidy any stray marker Parts left in the folder.
		for _, child in ipairs(container:GetChildren()) do
			if child:IsA("BasePart") then
				child.Transparency = 1
				child.CanCollide = false
				child.CanQuery = false
			end
		end
		return
	end

	-- Collect spawn-anchor Parts, ordered by numeric name so plot indices are stable,
	-- then clone the template onto each (seating PlotOrigin exactly on the anchor).
	local anchors = {}
	for _, child in ipairs(container:GetChildren()) do
		if child:IsA("BasePart") then
			table.insert(anchors, child)
		end
	end
	table.sort(anchors, function(a, b)
		local na, nb = tonumber(a.Name), tonumber(b.Name)
		if na and nb then return na < nb end
		return a.Name < b.Name
	end)

	-- Nothing authored in the container at all (no plot Models, no anchor Parts). Lay
	-- the pool out on a grid so the game boots with zero authoring. Without this the
	-- pool stays EMPTY and every joiner hits "No free plot available" → bounced → the
	-- player never becomes playable. An authored anchor always wins over the grid.
	--
	-- The grid is anchored on the TEMPLATE'S OWN PIVOT when GridOrigin is left at
	-- (0,0,0), so plot 1 lands exactly where the blueprint was authored instead of at
	-- the world origin.
	local slots: { { name: string, cf: CFrame, anchor: BasePart? } } = {}
	for _, anchor in ipairs(anchors) do
		table.insert(slots, { name = anchor.Name, cf = anchor.CFrame, anchor = anchor })
	end

	if #slots == 0 then
		local count = PLOT_CFG.MaxPlots or 6
		local spacing = PLOT_CFG.GridSpacing or Vector3.new(620, 0, 520)
		local columns = math.max(1, PLOT_CFG.GridColumns or 3)
		local origin = PLOT_CFG.GridOrigin
		if not origin or origin.Magnitude == 0 then
			origin = template:GetPivot().Position
		end

		for i = 1, count do
			local col = (i - 1) % columns
			local row = math.floor((i - 1) / columns)
			table.insert(slots, {
				name = tostring(i),
				cf = CFrame.new(origin + Vector3.new(spacing.X * col, spacing.Y * row, spacing.Z * row)),
			})
		end
		print(("[PlotService] no anchors authored in %s — laid out %d plot(s) on a %d-wide grid from %s")
			:format(container:GetFullName(), count, columns, tostring(origin)))
	end

	for _, slot in ipairs(slots) do
		local clone = template:Clone()
		clone.Name = "Plot_" .. slot.name
		clone:SetAttribute("_RuntimeBuilt", true) -- so re-init can clean it up (authored plots are kept)
		clone.Parent = container

		-- Seat the plot by aligning its PlotOrigin marker EXACTLY to this slot
		-- (position + rotation). Rotate an anchor to aim that plot's entrance; move
		-- PlotOrigin in the template to re-seat all plots. Falls back to a plain pivot.
		local origin = clone:FindFirstChild(PLOT_ORIGIN_NAME, true)
		if origin and origin:IsA("BasePart") then
			local originRel = clone:GetPivot():ToObjectSpace(origin.CFrame)
			pcall(function() clone:PivotTo(slot.cf * originRel:Inverse()) end)
		else
			pcall(function() clone:PivotTo(slot.cf) end)
		end

		-- The anchor Part is just a positioning marker; hide it under the plot.
		if slot.anchor then
			slot.anchor.Transparency = 1
			slot.anchor.CanCollide = false
			slot.anchor.CanQuery = false
		end
		register(clone)
	end
end

function PlotService:SetupPlots()
	-- Destroy any plots we CLONED on a previous SetupPlots (idempotent re-init).
	-- Pre-placed/authored plots (no _RuntimeBuilt tag) are left untouched.
	for _, rec in ipairs(self.Plots) do
		if rec.model and rec.model.Parent and rec.model:GetAttribute("_RuntimeBuilt") then
			rec.model:Destroy()
		end
	end
	table.clear(self.Plots)

	local template = getPlotTemplate()
	if not template or not template:IsA("Model") then
		warn("[PlotService] PlotTemplate not found at " .. table.concat(PLOT_CFG.PlotTemplatePath or {}, "."))
		return
	end
	local container = getPlotsContainer()
	if not container then
		warn("[PlotService] plot container not found at " .. table.concat(PLOT_CFG.ContainerPath or {}, "."))
		return
	end

	self:_buildContainer(container, template)
	stashTemplate(template)
end

-- The instance placements are measured against. The stored placement CFrame is
-- relative to its pivot, and the client resolves the same instance, so if the two
-- sides ever disagree every model lands somewhere other than where the ghost showed it.
function PlotService:GetBuildRoot(player: Player): Instance?
	local plot = self:GetPlotForPlayer(player)
	return plot and plot.model or nil
end

-- Stamp the unlocked level on the build root. Every client placement gate reads it
-- from there, so without it the ghost gates against level 0.
function PlotService:ApplyLayers(player: Player)
	PlotUpgradeService = PlotUpgradeService or Loader.PlotUpgradeService
	local level = 0
	if PlotUpgradeService and typeof(PlotUpgradeService.GetLevel) == "function" then
		level = PlotUpgradeService:GetLevel(player) or 0
	end
	local root = self:GetBuildRoot(player)
	if root then
		root:SetAttribute("UnlockedLevel", level)
	end
end

-- Strip a plot back to its clean, unoccupied state (placed content, signs,
-- synthesised pads). Used BOTH when a player leaves AND before a fresh assignment, so
-- a joiner never inherits a previous occupant's stuff.
function PlotService:_cleanPlot(model: Model)
	local placed = model:FindFirstChild(PLACED_DECOR_FOLDER)
	if placed then placed:Destroy() end
	local placedItems = model:FindFirstChild(PLACED_ITEMS_FOLDER)
	if placedItems then placedItems:Destroy() end

	-- Any synthesised legacy spawn pads (PlotSpawn_<userid>) from a prior owner.
	for _, c in ipairs(model:GetChildren()) do
		if string.sub(c.Name, 1, 10) == "PlotSpawn_" then c:Destroy() end
	end

	-- Re-disable the authored Spawner so a vacated plot isn't a live spawn point.
	local spawner = model:FindFirstChild("Spawner", true)
	if spawner and spawner:IsA("SpawnLocation") then
		spawner.Enabled = false
	end

	local LikeService = Loader.LikeService
	if LikeService and typeof(LikeService.ClearPlot) == "function" then
		pcall(function() LikeService:ClearPlot(model) end)
	end
	local PlotSignService = Loader.PlotSignService
	if PlotSignService and typeof(PlotSignService.ClearPlot) == "function" then
		pcall(function() PlotSignService:ClearPlot(model) end)
	end
	-- A plot is handed round many players in a server's life, so any expansion the
	-- previous occupant unlocked must be put back before the next one moves in.
	local PlotUpgrade = Loader.PlotUpgradeService
	if PlotUpgrade and typeof(PlotUpgrade.ResetPlot) == "function" then
		pcall(function() PlotUpgrade:ResetPlot(model) end)
	end
end

function PlotService:GetPlotForPlayer(player: Player)
	local index = self.PlayerToPlot[player]
	return index and self.Plots[index] or nil
end

-- Convenience used by other services: returns the plot Model directly.
function PlotService:GetPlot(player: Player): Model?
	local plot = self:GetPlotForPlayer(player)
	return plot and plot.model or nil
end

function PlotService:AssignPlot(player: Player)
	if self.PlayerToPlot[player] then
		return self.Plots[self.PlayerToPlot[player]]
	end

	local index, plot
	for i, rec in ipairs(self.Plots) do
		if rec.occupant == nil then
			index, plot = i, rec
			break
		end
	end
	if not plot then
		warn("[PlotService] No free plot available for " .. player.Name)
		return nil
	end

	-- JOIN TIMING. Nothing from here to the `return` yields, so PlotIndex does not
	-- actually reach the client until this whole tail finishes — and the loading
	-- screen blocks on PlotIndex. Measure it per phase rather than guessing which
	-- phase is the expensive one.
	local phaseStart = os.clock()
	local marks: { { label: string, at: number } } = {}
	local function mark(label: string)
		table.insert(marks, { label = label, at = (os.clock() - phaseStart) * 1000 })
	end

	plot.occupant = player
	self.PlayerToPlot[player] = index
	player:SetAttribute("PlotIndex", index)
	-- Never-cleared copy for the leave-tracker. ReleasePlot nils PlotIndex in its own
	-- PlayerRemoving handler, and whether that fires before AnalyticsService's is a
	-- per-boot coin flip.
	player:SetAttribute("WasPlayable", true)
	do
		local Analytics = Loader.AnalyticsService
		if Analytics then
			pcall(function() Analytics:LogJoinStep(player, 3) end)
		end
	end
	-- Clean first so a stale plot (crash / improper release) never shows the
	-- previous occupant's stuff to the new owner.
	self:_cleanPlot(plot.model)
	mark("clean")
	-- Stamp the plot so client controllers (placement, prompts) can resolve "this
	-- player's plot" by attribute.
	plot.model:SetAttribute("Owner", player.UserId)

	-- Keep the player's OWN plot loaded even when they walk away from it.
	-- StreamingEnabled would otherwise stream it out by distance. PersistentPerPlayer +
	-- AddPersistentPlayer pins it for THIS owner only (everyone else still streams it
	-- normally). Paired with RemovePersistentPlayer in ReleasePlot.
	pcall(function()
		plot.model.ModelStreamingMode = Enum.ModelStreamingMode.PersistentPerPlayer
		plot.model:AddPersistentPlayer(player)
	end)

	self:ApplyLayers(player)
	mark("layers")

	-- Expansions BEFORE content is rebuilt: placement re-validation reads the unlocked
	-- zones, so restoring content first would reject every saved spot on unlocked ground.
	local PlotUpgrade = Loader.PlotUpgradeService
	if PlotUpgrade and typeof(PlotUpgrade.SetupPlot) == "function" then
		pcall(function() PlotUpgrade:SetupPlot(plot.model, player) end)
	end
	mark("sections")

	DecorService = DecorService or Loader.DecorService
	if DecorService and typeof(DecorService.RestorePlayer) == "function" then
		pcall(function() DecorService:RestorePlayer(player) end)
	end
	mark("decor")

	local PlacementService = Loader.PlacementService
	if PlacementService and typeof(PlacementService.RestorePlaced) == "function" then
		pcall(function() PlacementService:RestorePlaced(player) end)
	end
	mark("items")

	local LikeService = Loader.LikeService
	if LikeService and typeof(LikeService.SetupPlot) == "function" then
		pcall(function() LikeService:SetupPlot(plot.model, player) end)
	end
	local PlotSignService = Loader.PlotSignService
	if PlotSignService and typeof(PlotSignService.SetupPlot) == "function" then
		pcall(function() PlotSignService:SetupPlot(plot.model, player) end)
	end
	mark("signs")

	-- Per-phase deltas, not cumulative — the point is to see WHICH phase is slow.
	local parts, prev = {}, 0
	for _, m in ipairs(marks) do
		table.insert(parts, ("%s=%.0fms"):format(m.label, m.at - prev))
		prev = m.at
	end
	print(("[JoinTiming] #%s plot=%d TOTAL=%.0fms | %s"):format(
		tostring(player:GetAttribute("JoinTag") or "?"), index, prev, table.concat(parts, " ")))

	return plot
end

function PlotService:AssignPlotWithRetry(player: Player)
	local plot = self:AssignPlot(player)
	if plot then return plot end
	for attempt = 1, ASSIGN_RETRIES do
		task.wait(ASSIGN_RETRY_WAIT)
		if not player.Parent then return nil end -- gone while we waited
		plot = self:AssignPlot(player)
		if plot then
			print(("[PlotService] plot freed up for %s on retry %d"):format(player.Name, attempt))
			return plot
		end
	end
	return nil
end

-- "Back to my plot" button handler. The CLIENT resolves its own plot by scanning for
-- a Model with Owner == its userId; with StreamingEnabled that scan sees only what has
-- replicated, so right after a join the plot legitimately isn't there yet. The server
-- always has the plot, so it answers here. The client owns its character and performs
-- the actual teleport.
function PlotService:TeleportToOwnPlot(player: Player): boolean
	if not player or not player.Parent then return false end
	pcall(function() self:_ensureSpawnPad(player) end)
	local cf = self:GetSpawnCFrame(player)
	if not cf then
		warn(("[PlotService] no spawn CFrame for %s (no plot assigned yet?)"):format(player.Name))
		return false
	end
	local pos = cf.Position
	pcall(function()
		GoToPlotAtPacket:FireClient(player, { x = pos.X, y = pos.Y, z = pos.Z })
	end)

	-- Off the reply path: nudge streaming around the plot for anything not pinned.
	if workspace.StreamingEnabled then
		task.spawn(function()
			pcall(function() player:RequestStreamAroundAsync(pos, 2) end)
		end)
	end
	return true
end

-- Reset a plot to its clean, unoccupied state when the owner leaves.
function PlotService:ReleasePlot(player: Player)
	local index = self.PlayerToPlot[player]
	if not index then return end
	local plot = self.Plots[index]
	if plot then
		plot.occupant = nil
		-- Unpin before clearing, so a plot reassigned to someone else isn't still
		-- force-loaded for the old occupant.
		pcall(function() plot.model:RemovePersistentPlayer(player) end)
		plot.model:SetAttribute("Owner", nil)
		self:_cleanPlot(plot.model)
	end
	self.PlayerToPlot[player] = nil
	player:SetAttribute("PlotIndex", nil)
end

-- The largest BasePart may sit well below the walkable floor, so raycast straight
-- down onto the build root to find the real top Y, and use its bounding box for
-- the XZ footprint. Returns (centerCFrame, size, topY).
function PlotService:_rootFrame(player: Player): (CFrame?, Vector3?, number?)
	local root = self:GetBuildRoot(player)
	if not root or not root:IsA("Model") then return nil, nil, nil end
	local cf, size = root:GetBoundingBox()
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Include
	params.FilterDescendantsInstances = { root }
	local from = cf.Position + Vector3.new(0, size.Y / 2 + 10, 0)
	local hit = workspace:Raycast(from, Vector3.new(0, -(size.Y + 40), 0), params)
	local topY = hit and hit.Position.Y or (cf.Position.Y + size.Y / 2)
	return cf, size, topY
end

function PlotService:IsOnSurface(player: Player, position: Vector3): boolean
	local cf, size = self:_rootFrame(player)
	if not cf or not size then return false end
	local lp = cf:PointToObjectSpace(position)
	return math.abs(lp.X) <= size.X / 2 and math.abs(lp.Z) <= size.Z / 2
end

function PlotService:GetBuildReference(player: Player): CFrame?
	local root = self:GetBuildRoot(player)
	if not root then return nil end
	local ok, pivot = pcall(function() return (root :: any):GetPivot() end)
	return ok and pivot or nil
end

-- Authoritative placement check. Honours the plot's build zones when present: open
-- areas take any height, covered areas reject items taller than the headroom. Plots
-- without authored zones fall back to the whole-plot on-surface test.
-- Pass sizeX/sizeZ/yaw to validate the whole footprint (so a model can't hang
-- half off the plot); omit them for the single-point check. Returns (ok, reason?).
function PlotService:ClassifyPlacement(player: Player, worldPos: Vector3, modelHeight: number, sizeX: number?, sizeZ: number?, yaw: number?): (boolean, string?)
	local root = self:GetBuildRoot(player)
	if not root then return false, "no plot" end

	if not BuildZones.HasZones(root) then
		return self:IsOnSurface(player, worldPos), "off surface"
	end

	PlotUpgradeService = PlotUpgradeService or Loader.PlotUpgradeService
	local level = (PlotUpgradeService and PlotUpgradeService:GetLevel(player)) or 0

	local cfg = {
		CoveredClearance = PLOT_CFG.CoveredClearance,
		YBand = PLOT_CFG.ZoneYBand,
		EdgeSlack = PLOT_CFG.ZoneEdgeSlack,
	}
	if sizeX and sizeZ then
		return BuildZones.ClassifyFootprint(root, worldPos, yaw or 0, sizeX, sizeZ, modelHeight, level, cfg)
	end
	return BuildZones.Classify(root, worldPos, modelHeight, level, cfg)
end

function PlotService:GetPlotSpawn(player: Player): SpawnLocation?
	local plot = self:GetPlot(player)
	if not plot then return nil end
	local spawn = plot:FindFirstChild("Spawner", true)
	if spawn and spawn:IsA("SpawnLocation") then
		return spawn
	end
	return nil
end

-- World CFrame just above the spawn pad where the player should stand.
function PlotService:GetSpawnCFrame(player: Player): CFrame?
	local spawn = self:GetPlotSpawn(player)
	if spawn then
		return spawn.CFrame * CFrame.new(0, 4, 0)
	end
	-- Fallback: the top of the plot (plots with no Spawner).
	local cf, _, topY = self:_rootFrame(player)
	if cf and topY then
		local _, yaw = cf.Rotation:ToOrientation()
		return CFrame.new(cf.X, topY + 4, cf.Z) * CFrame.Angles(0, yaw, 0)
	end
	return nil
end

-- Point the player's RespawnLocation at their plot's Spawner. Falls back to a
-- synthesised pad only if the plot has no authored Spawner.
function PlotService:_ensureSpawnPad(player: Player)
	local spawn = self:GetPlotSpawn(player)
	if spawn then
		spawn.Enabled = true
		spawn.Neutral = true
		player.RespawnLocation = spawn
		return spawn
	end

	local plot = self:GetPlot(player)
	if not plot then return nil end
	local cf = self:GetSpawnCFrame(player)
	if not cf then return nil end
	local padName = "PlotSpawn_" .. player.UserId
	local pad = plot:FindFirstChild(padName)
	if not pad then
		pad = Instance.new("SpawnLocation")
		pad.Name = padName
		pad.Neutral = true
		pad.Enabled = true
		pad.Anchored = true
		pad.CanCollide = false
		pad.CanQuery = false
		pad.Transparency = 1
		pad.Size = Vector3.new(6, 1, 6)
		pad.Parent = plot
	end
	-- pad sits a touch below the stand point so the player lands on the floor
	pad.CFrame = cf * CFrame.new(0, -3.5, 0)
	player.RespawnLocation = pad
	return pad
end

function PlotService:SpawnPlayer(player: Player)
	-- LoadCharacter yields on Roblox's avatar fetch, so it dominates the join and is
	-- worth timing separately from the pad work we actually control.
	local t0 = os.clock()
	self:_ensureSpawnPad(player)
	local padMs = (os.clock() - t0) * 1000
	-- Ask the client to stream in the area around the spawn BEFORE the character
	-- exists there (server-side, bounded timeout, best effort). On a respawn the area
	-- is already resident and this returns immediately.
	do
		local cf = self:GetSpawnCFrame(player)
		if cf then
			pcall(function() player:RequestStreamAroundAsync(cf.Position, 5) end)
		end
	end
	local streamMs = (os.clock() - t0) * 1000 - padMs
	local ok = pcall(function() player:LoadCharacter() end)
	print(("[JoinTiming] #%s SpawnPlayer: spawnPad=%.0fms preStream=%.0fms loadCharacter=%.0fms (ok=%s)"):format(
		tostring(player:GetAttribute("JoinTag") or "?"), padMs, streamMs,
		(os.clock() - t0) * 1000 - padMs - streamMs, tostring(ok)))
	if not ok then return end
	do
		local Analytics = Loader.AnalyticsService
		if Analytics then
			pcall(function() Analytics:LogJoinStep(player, 4) end)
		end
	end
	-- Hard-place the character on the pad next frame in case physics nudged it.
	task.defer(function()
		local char = player.Character
		local cf = self:GetSpawnCFrame(player)
		if char and cf then pcall(function() char:PivotTo(cf) end) end
	end)
end

function PlotService:Init()
	self:SetupPlots()
end

function PlotService:Start()
	DecorService = Loader.DecorService
	PlotUpgradeService = Loader.PlotUpgradeService

	GoToPlotPacket.OnServerEvent:Connect(function(player)
		self:TeleportToOwnPlot(player)
	end)

	-- Don't let Roblox spawn the character at the world origin before the plot and
	-- spawn pad exist. We load it ourselves once everything is ready.
	Players.CharacterAutoLoads = false

	-- Respawn on death (since auto-loads is off, we control it).
	local function hookCharacter(player: Player, char: Model)
		local hum = char:FindFirstChildOfClass("Humanoid") or char:WaitForChild("Humanoid", 5)
		if not hum then return end
		hum.Died:Once(function()
			task.delay(RESPAWN_DELAY, function()
				if player.Parent and self:GetPlot(player) then
					self:SpawnPlayer(player)
				end
			end)
		end)
	end

	-- One setup per player: in Studio the local player can be added early enough that
	-- BOTH the PlayerAdded connection and the existing-players loop below fire setup.
	local settingUp: { [Player]: boolean } = {}
	local function setup(player: Player)
		if settingUp[player] then return end
		settingUp[player] = true
		local joinClock = os.clock()
		player:SetAttribute("JoinTime", os.time())
		-- Captured into a local: setup yields on the profile load below, and concurrent
		-- joins bump the shared counter meanwhile.
		joinCounter += 1
		local joinTag = joinCounter
		player:SetAttribute("JoinTag", joinTag)
		player.CharacterAdded:Connect(function(char) hookCharacter(player, char) end)
		if not player:GetAttribute("DataLoaded") then
			player:GetAttributeChangedSignal("DataLoaded"):Wait()
		end
		local profileMs = (os.clock() - joinClock) * 1000
		if not player.Parent then
			-- AnalyticsService can't bucket this one (PlayerRemoving beat us here).
			warn(("[JoinTiming] #%d where=Join:DuringProfileLoad after %.0fms — never playable")
				:format(joinTag, profileMs))
			return
		end
		-- DataLoaded resolves to FALSE on a failed load (DataManager kicks them right
		-- after) — don't build a plot for a player who is on their way out.
		if player:GetAttribute("DataLoaded") ~= true then
			warn(("[JoinTiming] #%d profile FAILED to load after %.0fms — player is being kicked")
				:format(joinTag, profileMs))
			return
		end
		-- No plot = no PlotIndex = a loading screen that blocks until its failsafe and
		-- then reveals a session with no plot. Retry the short ReleasePlot race, and if
		-- there's genuinely no room, send them to another server rather than hanging.
		if not self:AssignPlotWithRetry(player) then
			warn(("[PlotService] no plot for %s after %d retries — bouncing to a fresh server")
				:format(player.Name, ASSIGN_RETRIES))
			player:SetAttribute("ServerFull", true) -- loading screen shows why
			if RunService:IsStudio() then
				warn("[PlotService] (Studio: would have bounced to a fresh server here)")
				return
			end
			local ok, err = pcall(function()
				TeleportService:Teleport(game.PlaceId, player)
			end)
			if not ok then
				warn(("[PlotService] bounce teleport failed for %s: %s — kicking instead")
					:format(player.Name, tostring(err)))
				player:Kick("This server is full — please rejoin and we'll find you a spot.")
			end
			return
		end
		self:SpawnPlayer(player)
		print(("[JoinTiming] #%d PLAYABLE after %.0fms total (profileLoad=%.0fms, plotBuild=%.0fms)")
			:format(joinTag, (os.clock() - joinClock) * 1000, profileMs, (os.clock() - joinClock) * 1000 - profileMs))
	end

	Players.PlayerAdded:Connect(function(player)
		task.spawn(setup, player)
	end)
	for _, player in ipairs(Players:GetPlayers()) do
		task.spawn(setup, player)
	end

	Players.PlayerRemoving:Connect(function(player)
		self:ReleasePlot(player)
		settingUp[player] = nil
	end)
end

return PlotService
