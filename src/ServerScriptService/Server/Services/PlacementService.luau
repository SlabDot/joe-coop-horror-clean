--!strict
-- Item placement (docs/WORLD.md): checks zones and overlap, spawns models into the plot's Placed folder,
-- and saves Placed as lot-relative CFrames.
local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ServerScriptService = game:GetService("ServerScriptService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local PacketGuard = require(ServerScriptService.Modules.PacketGuard)
local PlayerProfile = require(ServerScriptService.Modules.PlayerProfile)
local PlacementKit = require(ReplicatedStorage.Shared.Util.PlacementKit)
local ItemTemplates = require(ReplicatedStorage.Shared.Util.ItemTemplates)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local Items = require(ReplicatedStorage.Shared.Config.Items)

local PlaceItem = Packet("PlaceItem", Packet.Any)
local MoveItem = Packet("MoveItem", Packet.Any)
local RemoveItem = Packet("RemoveItem", Packet.Any)
local PlacementResult = Packet("PlacementResult", Packet.Any)

local PLACED_FOLDER = "Placed"
local ACTION_GAP = 0.2
local MAX_UID_LENGTH = 64

local ZONE_OPTIONS: PlacementKit.Options = {
	ZoneYBand = GameConfig.Placement.ZoneYBand,
	ZoneEdgeSlack = GameConfig.Placement.ZoneEdgeSlack,
}

export type PlacedItem = {
	id: string,
	cf: { number },
	uid: string,
}

export type PlaceResult = {
	ok: boolean,
	uid: string?,
	reason: string?,
}

local PlacementService = {}

local models: { [Player]: { [string]: Model } } = {}
local warnedZoneless: { [Model]: boolean } = {}

local function fail(reason: string): PlaceResult
	return { ok = false, reason = reason }
end

local function placedList(player: Player): { PlacedItem }?
	local data = PlayerProfile.Get(player)
	if not data then
		return nil
	end
	if type(data.Placed) ~= "table" then
		data.Placed = {}
	end
	return data.Placed
end

local function plotOf(player: Player): Model?
	local ok, plot = pcall(function()
		return Loader.PlotService:GetPlot(player)
	end)
	return if ok and typeof(plot) == "Instance" and plot:IsA("Model") then plot else nil
end

local function referenceOf(player: Player): CFrame?
	local ok, reference = pcall(function()
		return Loader.PlotService:GetBuildReference(player)
	end)
	return if ok and typeof(reference) == "CFrame" then reference else nil
end

local function placedFolder(plot: Model): Folder
	local existing = plot:FindFirstChild(PLACED_FOLDER)
	if existing and existing:IsA("Folder") then
		return existing
	end
	local folder = Instance.new("Folder")
	folder.Name = PLACED_FOLDER
	folder.Parent = plot
	return folder
end

local function isInUse(player: Player, uid: string): boolean
	local ok, inUse = pcall(function()
		return Loader.RestaurantService:IsItemInUse(player, uid)
	end)
	return ok and inUse == true
end

function PlacementService:GetPlaced(player: Player): { PlacedItem }
	return placedList(player) or {}
end

function PlacementService:GetPlacedItem(player: Player, uid: string): (PlacedItem?, number?)
	for index, entry in ipairs(placedList(player) or {}) do
		if type(entry) == "table" and entry.uid == uid then
			return entry, index
		end
	end
	return nil, nil
end

function PlacementService:GetModel(player: Player, uid: string): Model?
	local playerModels = models[player]
	local model = playerModels and playerModels[uid]
	return if model and model.Parent then model else nil
end

function PlacementService:CountPlaced(player: Player, itemId: string?): number
	local count = 0
	for _, entry in ipairs(placedList(player) or {}) do
		if type(entry) == "table" and (itemId == nil or entry.id == itemId) then
			count += 1
		end
	end
	return count
end

function PlacementService:CanPlace(player: Player, itemId: string, relativeCFrame: CFrame, ignoreUid: string?): (boolean, string?)
	local item = Items[itemId]
	if not item then
		return false, "UnknownItem"
	end
	local plot, reference = plotOf(player), referenceOf(player)
	if not plot or not reference then
		return false, "NoPlot"
	end
	local template = ItemTemplates.Resolve(itemId)
	if not template then
		return false, "NoModel"
	end
	local footprint = PlacementKit.FootprintAt(reference * relativeCFrame, template)
	local zones = PlacementKit.CollectZones(plot)
	if #zones == 0 then
		if not (GameConfig.Placement.AllowZonelessPlotsInStudio and RunService:IsStudio()) then
			if not warnedZoneless[plot] then
				warnedZoneless[plot] = true
				warn(("[PlacementService] %s has no BuildZone parts; run tools/commandbar/TagBuildZones"):format(plot:GetFullName()))
			end
			return false, "NoZones"
		end
		if not PlacementKit.InsideBounds(plot, footprint) then
			return false, "OffZone"
		end
	else
		local ok, reason = PlacementKit.CheckZones(zones, footprint, item.zone, ZONE_OPTIONS)
		if not ok then
			return false, reason
		end
	end
	local ignore = if ignoreUid then self:GetModel(player, ignoreUid) else nil
	if PlacementKit.Overlaps(plot:FindFirstChild(PLACED_FOLDER), footprint, ignore) then
		return false, "Blocked"
	end
	return true
end

function PlacementService:_spawn(player: Player, entry: PlacedItem, plot: Model, reference: CFrame): Model?
	local relative = PlacementKit.Decode(entry.cf)
	local template = ItemTemplates.Resolve(entry.id)
	if not relative or not template then
		return nil
	end
	local model = template:Clone()
	model:PivotTo(PlacementKit.ModelPivot(reference * relative, template))
	model:SetAttribute("ItemId", entry.id)
	model:SetAttribute("Uid", entry.uid)
	model:SetAttribute("Owner", player.UserId)
	model.Parent = placedFolder(plot)
	local playerModels = models[player] or {}
	models[player] = playerModels
	playerModels[entry.uid] = model
	return model
end

function PlacementService:PlaceItem(player: Player, itemId: string, relativeCFrame: CFrame): PlaceResult
	local list = placedList(player)
	if not list then
		return fail("NotLoaded")
	elseif #list >= GameConfig.Placement.MaxPlacedItems then
		return fail("LotFull")
	elseif Loader.ShopService:GetItemCount(player, itemId) < 1 then
		return fail("NotOwned")
	end
	local ok, reason = self:CanPlace(player, itemId, relativeCFrame)
	if not ok then
		return fail(reason or "Invalid")
	end
	local plot, reference = plotOf(player), referenceOf(player)
	if not plot or not reference or not Loader.ShopService:TakeItem(player, itemId, 1) then
		return fail("NotOwned")
	end
	local entry: PlacedItem = {
		id = itemId,
		cf = PlacementKit.Encode(relativeCFrame),
		uid = HttpService:GenerateGUID(false),
	}
	table.insert(list, entry)
	self:_spawn(player, entry, plot, reference)
	GameEvents.ItemPlaced:Fire(player, itemId)
	return { ok = true, uid = entry.uid }
end

function PlacementService:MoveItem(player: Player, uid: string, relativeCFrame: CFrame): PlaceResult
	local entry = self:GetPlacedItem(player, uid)
	if not entry then
		return fail("NotFound")
	elseif isInUse(player, uid) then
		return fail("InUse")
	end
	local ok, reason = self:CanPlace(player, entry.id, relativeCFrame, uid)
	if not ok then
		return fail(reason or "Invalid")
	end
	entry.cf = PlacementKit.Encode(relativeCFrame)
	local model, reference, template = self:GetModel(player, uid), referenceOf(player), ItemTemplates.Resolve(entry.id)
	if model and reference and template then
		model:PivotTo(PlacementKit.ModelPivot(reference * relativeCFrame, template))
	end
	pcall(function()
		Loader.RestaurantService:RebuildSeats(player)
	end)
	return { ok = true, uid = uid }
end

-- Picks an item back up into the inventory. Refused while a customer, cook job or wash batch is using it.
function PlacementService:RemoveItem(player: Player, uid: string): PlaceResult
	local list = placedList(player)
	local entry, index = self:GetPlacedItem(player, uid)
	if not list or not entry or not index then
		return fail("NotFound")
	elseif isInUse(player, uid) then
		return fail("InUse")
	end
	table.remove(list, index)
	local model = self:GetModel(player, uid)
	if model then
		model:Destroy()
	end
	if models[player] then
		models[player][uid] = nil
	end
	Loader.ShopService:GiveItem(player, entry.id, 1)
	GameEvents.ItemRemoved:Fire(player, entry.id)
	return { ok = true, uid = uid }
end

function PlacementService:RestorePlaced(player: Player)
	local plot, reference, list = plotOf(player), referenceOf(player), placedList(player)
	if not plot or not reference or not list then
		return
	end
	local existing = plot:FindFirstChild(PLACED_FOLDER)
	if existing then
		existing:Destroy()
	end
	models[player] = {}
	for _, entry in ipairs(list) do
		if type(entry) == "table" and type(entry.id) == "string" and type(entry.uid) == "string" and Items[entry.id] then
			self:_spawn(player, entry, plot, reference)
		end
	end
end

function PlacementService:Init() end

function PlacementService:Start()
	local function bind(packet: any, action: string, run: (Player, any) -> PlaceResult)
		packet.OnServerEvent:Connect(function(player: Player, data: any)
			if type(data) ~= "table" or not PacketGuard.allow(player, action, ACTION_GAP) then
				return
			end
			local result = run(player, data)
			PlacementResult:FireClient(player, {
				action = action,
				ok = result.ok,
				uid = result.uid,
				reason = result.reason,
				itemId = if type(data.itemId) == "string" then data.itemId else nil,
			})
		end)
	end
	local function validUid(uid: any): boolean
		return type(uid) == "string" and #uid <= MAX_UID_LENGTH
	end

	bind(PlaceItem, "Place", function(player, data)
		local relative = PlacementKit.Decode(data.cf)
		if type(data.itemId) ~= "string" or not relative then
			return fail("InvalidRequest")
		end
		return self:PlaceItem(player, data.itemId, relative)
	end)
	bind(MoveItem, "Move", function(player, data)
		local relative = PlacementKit.Decode(data.cf)
		if not validUid(data.uid) or not relative then
			return fail("InvalidRequest")
		end
		return self:MoveItem(player, data.uid, relative)
	end)
	bind(RemoveItem, "Remove", function(player, data)
		if not validUid(data.uid) then
			return fail("InvalidRequest")
		end
		return self:RemoveItem(player, data.uid)
	end)

	-- PlotService restores on assignment; this covers a plot assigned before the profile finished loading.
	PlayerProfile.OnLoaded(function(player)
		if not models[player] and plotOf(player) then
			self:RestorePlaced(player)
		end
	end)
	Players.PlayerRemoving:Connect(function(player)
		models[player] = nil
	end)
end

return PlacementService
