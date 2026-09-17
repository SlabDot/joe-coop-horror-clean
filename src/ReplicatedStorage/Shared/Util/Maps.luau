--!strict
--[[
	Maps: resolves world folders, plots, shop stalls and the build root, so callers never
	hard-code Workspace paths.

	A map is a folder directly under Workspace (Workspace.Default) holding its Plots, Shops,
	Leaderboards and so on. Every lookup is a FindFirstChild that returns nil for an absent
	map, and the All* helpers skip it.

		Maps.FindOwnedPlot(userId)   -> the player's plot Model
		Maps.PlotsFolder(name)       -> that map's Plots folder
		Maps.SubFolder(name, child)  -> that map's <child> folder (Shops/Leaderboards/...)
		Maps.AllSubFolders(child)    -> every present map's <child> folder
--]]

local CollectionService = game:GetService("CollectionService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)

local ORDER: { string } = { "Default" }
local PLOTS_FOLDER = "Plots"
local MAPS_PATH: { string } = { "Workspace" }
local SHOP_MODEL_NAMES: { [string]: string } = GameConfig.Shops.Models :: any

local Maps = {}

local function resolve(path: { string }): Instance?
	local node: Instance? = game
	for _, name in ipairs(path) do
		if name == "Workspace" then
			node = Workspace
		elseif node then
			node = node:FindFirstChild(name)
		end
		if not node then return nil end
	end
	return node
end

function Maps.Order(): { string }
	return ORDER
end

function Maps.DocksFolder(): Instance?
	return resolve(MAPS_PATH)
end

function Maps.MapFolder(name: string): Instance?
	local root = Maps.DocksFolder()
	return root and root:FindFirstChild(name) or nil
end

function Maps.DisplayName(mapName: string): string
	return mapName
end

-- Every player uses the first map; the argument is ignored and kept for existing callers.
function Maps.NameForSails(_level: number?): string
	return ORDER[1]
end

-- One place hosts every map, so none of these ever route a teleport.
function Maps.PlaceIdForMap(_mapName: string): number?
	return nil
end

function Maps.MapForPlaceId(_placeId: number): string?
	return nil
end

function Maps.LocalMapName(): string?
	return nil
end

function Maps.NeedsTeleport(_mapName: string): boolean
	return false
end

function Maps.IsPresent(mapName: string): boolean
	return Maps.MapFolder(mapName) ~= nil
end

-- Order() filtered to the maps present in this place.
function Maps.LocalOrder(): { string }
	local out = {}
	for _, name in ipairs(ORDER) do
		if Maps.MapFolder(name) then table.insert(out, name) end
	end
	return out
end

-- The map players land on when they join: the first present one, else the first in ORDER.
function Maps.JoinMap(): string
	return Maps.LocalOrder()[1] or ORDER[1] or "Default"
end

function Maps.SubFolder(mapName: string, child: string): Instance?
	local m = Maps.MapFolder(mapName)
	return m and m:FindFirstChild(child) or nil
end

function Maps.PlotsFolder(mapName: string): Instance?
	return Maps.SubFolder(mapName, PLOTS_FOLDER)
end

function Maps.AllPlotsFolders(): { Instance }
	local out = {}
	for _, name in ipairs(ORDER) do
		local f = Maps.PlotsFolder(name)
		if f then table.insert(out, f) end
	end
	return out
end

function Maps.AllSubFolders(child: string): { Instance }
	local out = {}
	for _, name in ipairs(ORDER) do
		local f = Maps.SubFolder(name, child)
		if f then table.insert(out, f) end
	end
	return out
end

-- Callers address shops by role ("RideShop"), but stalls may be named by awning colour
-- ("RedShop") through GameConfig.Shops.Models. Both names are tried.
local function shopNameCandidates(shopName: string): { string }
	local names = { shopName }
	local mapped = SHOP_MODEL_NAMES[shopName]
	if mapped and mapped ~= shopName then table.insert(names, mapped) end
	return names
end

--[[
	Shops are found by CollectionService tag, not folder path, so moving stalls around
	Workspace never breaks the lookup:
	  * tag "ShopModel" on each stall Model, with attribute ShopRole
	    ("RideShop" / "DecorShop" / "SellShop" / "PremiumShop")
	  * tag "ShopZone" on the invisible walk-in trigger inside each stall
	The ShopRole attribute beats the model name, so a stall can be renamed with no config
	edit. The path walk further down is a last resort for untagged content and warns once.
]]
local SHOP_MODEL_TAG = "ShopModel"
local SHOP_ZONE_TAG = "ShopZone"

-- The ShopRole on this instance or its nearest ancestor, stopping at Workspace.
local function roleOf(inst: Instance?): string?
	local node = inst
	while node and node ~= Workspace do
		local role = node:GetAttribute("ShopRole")
		if type(role) == "string" then return role end
		node = node.Parent
	end
	return nil
end

Maps.ShopRoleOf = roleOf

-- The tagged stall Model for a role, or nil when nothing is tagged for it.
function Maps.ShopModel(shopName: string): Instance?
	local tagged = CollectionService:GetTagged(SHOP_MODEL_TAG)
	for _, model in ipairs(tagged) do
		if model:GetAttribute("ShopRole") == shopName then return model end
	end
	-- No ShopRole attribute: match the model name, role key first, then the colour mapping.
	for _, name in ipairs(shopNameCandidates(shopName)) do
		for _, model in ipairs(tagged) do
			if model.Name == name then return model end
		end
	end
	return nil
end

-- Recursive because stalls can sit several folders deep (Workspace.Default.Shops.Shops.RedShop).
local function findShopIn(container: Instance?, shopName: string): Instance?
	if not container then return nil end
	for _, d in ipairs(container:GetDescendants()) do
		if d:GetAttribute("ShopRole") == shopName then return d end
	end
	for _, name in ipairs(shopNameCandidates(shopName)) do
		local hit = container:FindFirstChild(name, true)
		if hit then return hit end
	end
	return nil
end

-- Only reached when nothing is tagged.
local function shopContainers(mapName: string?): { Instance }
	local out: { Instance } = {}
	if mapName then
		local own = Maps.SubFolder(mapName, "Shops")
		if own then table.insert(out, own) end
	end
	for _, shops in ipairs(Maps.AllSubFolders("Shops")) do
		table.insert(out, shops)
	end
	for _, child in ipairs(Workspace:GetChildren()) do
		if child:IsA("Folder") or child:IsA("Model") then
			local shops = child:FindFirstChild("Shops")
			if shops then table.insert(out, shops) end
		end
	end
	local flat = Workspace:FindFirstChild("Shops")
	if flat then table.insert(out, flat) end
	return out
end

local untaggedWarned = false

-- The walk-in BasePart for a shop role: the teleport target for the shop buttons and what
-- the tutorial points its beam at. `mapName` is only used by the untagged path fallback.
function Maps.ShopEntrancePart(mapName: string?, shopName: string): BasePart?
	for _, zone in ipairs(CollectionService:GetTagged(SHOP_ZONE_TAG)) do
		if zone:IsA("BasePart") and roleOf(zone) == shopName then
			return zone :: BasePart
		end
	end

	local shop: Instance? = Maps.ShopModel(shopName)

	if not shop then
		for _, container in ipairs(shopContainers(mapName)) do
			shop = findShopIn(container, shopName)
			if shop then break end
		end
		if shop and not untaggedWarned then
			untaggedWarned = true
			warn(("[Maps] shop '%s' resolved by PATH, not tag — add the '%s' tag (+ ShopRole "
				.. "attribute) to %s so it survives the next world reorganisation")
				:format(shopName, SHOP_MODEL_TAG, shop:GetFullName()))
		end
	end
	if not shop then return nil end

	for _, tagged in ipairs(CollectionService:GetTagged(SHOP_ZONE_TAG)) do
		if tagged:IsA("BasePart") and tagged:IsDescendantOf(shop) then
			return tagged :: BasePart
		end
	end
	for _, childName in ipairs({ "Zone", "Prompt" }) do
		local part = shop:FindFirstChild(childName)
		if part and part:IsA("BasePart") then return part :: BasePart end
	end
	return nil
end

-- Optional landing spot for the shop buttons: a part named ShopDecorTeleport directly under
-- a map folder, Workspace, or a world folder. nil means callers teleport onto the shop's own
-- zone part instead.
local SHOP_PAD_NAME = "ShopDecorTeleport"

function Maps.ShopTeleportPad(mapName: string?): BasePart?
	local function padIn(name: string): BasePart?
		local m = Maps.MapFolder(name)
		local pad = m and m:FindFirstChild(SHOP_PAD_NAME)
		return (pad and pad:IsA("BasePart")) and pad :: BasePart or nil
	end
	-- The player's own map first, so the pad resolves before the MapName attribute is stamped.
	if mapName then
		local pad = padIn(mapName)
		if pad then return pad end
	end
	for _, name in ipairs(ORDER) do
		local pad = padIn(name)
		if pad then return pad end
	end
	local flat = Workspace:FindFirstChild(SHOP_PAD_NAME)
	if flat and flat:IsA("BasePart") then return flat :: BasePart end
	for _, child in ipairs(Workspace:GetChildren()) do
		if child:IsA("Folder") or child:IsA("Model") then
			local pad = child:FindFirstChild(SHOP_PAD_NAME)
			if pad and pad:IsA("BasePart") then return pad :: BasePart end
		end
	end
	return nil
end

-- The instance every placement CFrame is stored relative to. The client ghost and the
-- server model only line up while both resolve the same root, so always go through here.
-- A plot with a `Boat` child (older template) uses that; otherwise the plot itself.
function Maps.BuildRoot(plot: Instance?): Instance?
	if not plot then return nil end
	local boat = plot:FindFirstChild("Boat")
	if boat then return boat end
	return plot
end

function Maps.OwnedBuildRoot(userId: number): Instance?
	return Maps.BuildRoot(Maps.FindOwnedPlot(userId))
end

-- The player's plot Model (attribute Owner == userId), searched across every map.
function Maps.FindOwnedPlot(userId: number): Model?
	for _, folder in ipairs(Maps.AllPlotsFolders()) do
		for _, plot in ipairs(folder:GetChildren()) do
			if plot:IsA("Model") and plot:GetAttribute("Owner") == userId then
				return plot :: Model
			end
		end
	end
	return nil
end

return Maps
