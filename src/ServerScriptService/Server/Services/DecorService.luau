--!strict
--[[
	DecorService (server) — ModuleLoader. Authoritative decor placement on the
	plot. Client sends a CFrame RELATIVE to the build reference; server re-derives
	the world CFrame, validates the zone, consumes an inventory copy, spawns,
	persists. profile.Data.PlacedDecor = array of { id, cf = {12 numbers} }.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local DecorTemplates = require(ReplicatedStorage.Shared.Util.DecorTemplates)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)

local PlaceDecorPacket = Packet("PlaceDecor")
local RemoveDecorPacket = Packet("RemoveDecor")
local BuyDecorPacket = Packet("BuyDecor")

local PLACED_FOLDER_NAME = "PlacedDecor"

-- Empty on purpose: the old decor catalog was removed and placeable items come from
-- Shared/Config/Items with the M1 PlacementService, so every id is rejected until then.
local DECOR_BY_ID: { [string]: any } = {}

local DecorService = {}

local DEBUG = (GameConfig.Debug and GameConfig.Debug.Placement) == true
local function dlog(...)
	if DEBUG then print("[DecorService]", ...) end
end

local function dataReady(player: Player): boolean
	return player ~= nil and player:GetAttribute("DataLoaded") == true
end

local function validComponents(cf: any): boolean
	if type(cf) ~= "table" then return false end
	if #cf ~= 12 then return false end
	for i = 1, 12 do
		local n = cf[i]
		if type(n) ~= "number" or n ~= n or n == math.huge or n == -math.huge then return false end
	end
	return true
end

-- Resolve straight from ReplicatedStorage.Assets.Decorations (normalized + cached
-- by the shared util), matching the client's DecorController resolution so the
-- relative placement CFrame lands the model in the same spot.
local function getTemplate(assetName: string): Model?
	return DecorTemplates.resolve(assetName)
end

-- Full height (studs) of a decor template, used to gate placement under covered
-- (low-ceiling) zones.
local function templateHeight(template: Model): number
	local ok, _, size = pcall(function() return template:GetBoundingBox() end)
	if ok and typeof(size) == "Vector3" then return size.Y end
	return 0
end

local function getPlacedFolder(plot: Instance, create: boolean): Folder?
	local existing = plot:FindFirstChild(PLACED_FOLDER_NAME)
	if existing and existing:IsA("Folder") then return existing end
	if not create then return nil end
	local folder = Instance.new("Folder")
	folder.Name = PLACED_FOLDER_NAME
	folder.Parent = plot
	return folder
end

local function spawnDecor(assetName: string, decorId: string, owner: number, worldCF: CFrame, parent: Instance, index: number?): Model?
	local template = getTemplate(assetName)
	if not template then return nil end
	local model = template:Clone()
	model:PivotTo(worldCF)
	model:SetAttribute("DecorId", decorId)
	model:SetAttribute("Owner", owner)
	-- The PlacedDecor array index, so the Dismantle tool can target this exact
	-- entry. RestorePlayer rebuilds (and re-stamps) after any removal, so indices
	-- stay in sync with the array.
	if index then model:SetAttribute("DecorIndex", index) end
	model.Parent = parent
	return model
end

function DecorService:_refs()
	return self.DataManager or Loader.DataManager,
		self.PlotService or Loader.PlotService,
		self.CashService or Loader.CashService
end

function DecorService:RestorePlayer(player: Player)
	local DataManager, PlotService = self:_refs()
	if not DataManager or not PlotService then return end
	local plot = PlotService:GetPlot(player)
	if not plot then return end
	local existing = getPlacedFolder(plot, false)
	if existing then existing:Destroy() end
	local folder = getPlacedFolder(plot, true)
	if not folder then return end
	local surfacePivot = PlotService:GetBuildReference(player)
	if not surfacePivot then return end
	local profile = DataManager:GetProfile(player)
	if not profile or not profile.Data then return end
	local placed = profile.Data.PlacedDecor
	if type(placed) ~= "table" then return end
	for i, entry in ipairs(placed) do
		if type(entry) == "table" and type(entry.id) == "string" and validComponents(entry.cf) then
			local decor = DECOR_BY_ID[entry.id]
			if decor then
				local worldCF = surfacePivot * CFrame.new(table.unpack(entry.cf))
				spawnDecor(decor.assetName, entry.id, player.UserId, worldCF, folder, i)
			end
		end
	end
end

function DecorService:_onPlace(player: Player, payload: any)
	if not dataReady(player) then return end
	if type(payload) ~= "table" then return end
	local decorId = payload.decorId
	local cf = payload.cf
	if type(decorId) ~= "string" then return end
	local decor = DECOR_BY_ID[decorId]
	if not decor then return end
	if not validComponents(cf) then return end
	local DataManager, PlotService, CashService = self:_refs()
	if not DataManager or not PlotService or not CashService then return end
	local plot = PlotService:GetPlot(player)
	if not plot then return end
	local surfacePivot = PlotService:GetBuildReference(player)
	if not surfacePivot then return end
	local worldCF = surfacePivot * CFrame.new(table.unpack(cf))
	local template = getTemplate(decor.assetName)
	if not template then return end
	-- Honour OpenZone/CoveredZone footprints: covered (low-ceiling) areas reject
	-- items too tall to fit; open areas take anything.
	dlog("PlaceDecor request id=", decorId, " worldPos=", tostring(worldCF.Position))
	local okZone, reason = PlotService:ClassifyPlacement(player, worldCF.Position, templateHeight(template))
	if not okZone then
		dlog(("REJECT zone id=%s reason=%s pos=%s"):format(decorId, tostring(reason), tostring(worldCF.Position)))
		warn(("[DecorService] %s rejected: %s"):format(decorId, tostring(reason)))
		return
	end
	local profile = DataManager:GetProfile(player)
	if not profile or not profile.Data then return end
	local data = profile.Data
	if type(data.PlacedDecor) ~= "table" then data.PlacedDecor = {} end
	-- Must own an unplaced copy (a Backpack Tool) to place. Placement is free —
	-- the cash was charged at buy time (BuyDecor / Robux).
	local Inventory = Loader.InventoryService
	local count = Inventory and Inventory:GetCount(player, "decor", decorId) or 0
	if count <= 0 then
		dlog(("REJECT not in inventory id=%s count=%s"):format(decorId, tostring(count)))
		return
	end
	local folder = getPlacedFolder(plot, true)
	if not folder then dlog("REJECT no placed folder"); return end
	-- This new entry's index is the array length AFTER the insert below.
	local newIndex = #data.PlacedDecor + 1
	local model = spawnDecor(decor.assetName, decorId, player.UserId, worldCF, folder, newIndex)
	if not model then dlog("REJECT spawnDecor returned nil for", decorId); return end
	dlog(("BUILT decor id=%s model=%s at %s parent=%s"):format(
		decorId, model:GetFullName(), tostring(model:GetPivot().Position), folder:GetFullName()))
	-- Consume one inventory copy + record the placement.
	Inventory:Consume(player, "decor", decorId)
	table.insert(data.PlacedDecor, { id = decorId, cf = cf })
	DataManager:SetValue(player, "PlacedDecor", data.PlacedDecor)
	pcall(function()
		local EffectService = Loader.EffectService
		if EffectService and EffectService.PlayAt then EffectService:PlayAt("DecorPlace", worldCF.Position) end
	end)
end

-- Buy a decor copy into the inventory (a Backpack Tool). The player equips it to
-- place it (consuming the copy).
function DecorService:_onBuyDecor(player: Player, payload: any)
	if not dataReady(player) then return end
	if type(payload) ~= "table" then return end
	local decorId = payload.decorId
	if type(decorId) ~= "string" then return end
	local decor = DECOR_BY_ID[decorId]
	if not decor then return end
	local DataManager, _, CashService = self:_refs()
	if not DataManager or not CashService then return end

	-- No model, no sale: charging for an item with no art hands over something that
	-- can never be placed. The client also hides unresolvable rows, but the client is
	-- not the authority.
	if not getTemplate(decor.assetName) then
		warn(("[DecorService] refusing buy — decor '%s' has no model for assetName '%s'")
			:format(tostring(decor.id), tostring(decor.assetName)))
		return
	end

	local cost = tonumber(decor.cash) or 0
	if cost > 0 and not CashService:DeductCash(player, cost) then
		if typeof(CashService.PromptStore) == "function" then CashService:PromptStore(player) end
		return
	end
	-- Economy analytics: decor sink. Deliberately ONE bucket, not one sku per decor id —
	-- the decor catalog is large and open-ended, and Roblox caps the experience at 100
	-- unique SKUs.
	if cost > 0 then
		local Analytics = Loader.AnalyticsService
		if Analytics then
			pcall(function() Analytics:LogCashSink(player, cost, "Decor") end)
		end
	end
	local Inventory = Loader.InventoryService
	if Inventory then Inventory:Give(player, "decor", decorId) end
end

function DecorService:_onRemove(player: Player, payload: any)
	if not dataReady(player) then return end
	if type(payload) ~= "table" then return end
	local index = tonumber(payload.index)
	if not index then return end
	index = math.floor(index)
	local DataManager = self:_refs()
	if not DataManager then return end
	local profile = DataManager:GetProfile(player)
	if not profile or not profile.Data then return end
	local placed = profile.Data.PlacedDecor
	if type(placed) ~= "table" then return end
	if index < 1 or index > #placed then return end
	table.remove(placed, index)
	DataManager:SetValue(player, "PlacedDecor", placed)
	self:RestorePlayer(player)
end

function DecorService:Init()
	self.DataManager = Loader.DataManager
	self.PlotService = Loader.PlotService
	self.CashService = Loader.CashService
end

function DecorService:Start()
	PlaceDecorPacket.OnServerEvent:Connect(function(player, payload)
		local ok, err = pcall(function() self:_onPlace(player, payload) end)
		if not ok then warn("[DecorService] PlaceDecor error: " .. tostring(err)) end
	end)
	RemoveDecorPacket.OnServerEvent:Connect(function(player, payload)
		local ok, err = pcall(function() self:_onRemove(player, payload) end)
		if not ok then warn("[DecorService] RemoveDecor error: " .. tostring(err)) end
	end)
	BuyDecorPacket.OnServerEvent:Connect(function(player, payload)
		local ok, err = pcall(function() self:_onBuyDecor(player, payload) end)
		if not ok then warn("[DecorService] BuyDecor error: " .. tostring(err)) end
	end)
end

return DecorService
