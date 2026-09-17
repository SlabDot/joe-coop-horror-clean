--!strict
-- Farm, Animals and Land Plot unlocks: saved in Unlocks, granted by quests, stamped onto the owner's plot zones.
local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")
local ServerStorage = game:GetService("ServerStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local PacketGuard = require(ServerScriptService.Modules.PacketGuard)
local PlayerProfile = require(ServerScriptService.Modules.PlayerProfile)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)

local LandSnapshot = Packet("LandSnapshot", Packet.Any)
local RequestLandData = Packet("RequestLandData", Packet.Any)
local UnlockLand = Packet("UnlockLand", Packet.Any)
local ActionResult = Packet("ActionResult", Packet.Any)
local Notify = Packet("Notify", Packet.Any)

local REQUEST_GAP = 2
local PLOT_WAIT_SECONDS = 30
local PLOT_POLL_SECONDS = 0.5
local ZONE_TAG = "BuildZone"
local LAND_PLOT_COUNT = 5
local STASH_NAME = "LandStash"

export type UnlockId = GameEvents.UnlockId

local LandService = {}

local DISPLAY_NAMES: { [string]: string } = { Farm = "The farm", Animals = "Animals" }
for n = 1, LAND_PLOT_COUNT do
	DISPLAY_NAMES["LandPlot" .. n] = "Land Plot " .. n
end

local appliedPlots: { [Player]: Model } = {}
local stashed: { [Model]: { [string]: Instance? } } = {}

local function unlocksOf(player: Player): { [string]: boolean }?
	local data = PlayerProfile.Get(player)
	if not data then
		return nil
	end
	if type(data.Unlocks) ~= "table" then
		data.Unlocks = {}
	end
	return data.Unlocks
end

local function plotOf(player: Player): Model?
	local ok, plot = pcall(function()
		return Loader.PlotService:GetPlot(player)
	end)
	return if ok and typeof(plot) == "Instance" and plot:IsA("Model") then plot else nil
end

local function stashFolder(): Folder
	local existing = ServerStorage:FindFirstChild(STASH_NAME)
	if existing and existing:IsA("Folder") then
		return existing
	end
	local folder = Instance.new("Folder")
	folder.Name = STASH_NAME
	folder.Parent = ServerStorage
	return folder
end

function LandService:IsUnlocked(player: Player, unlockId: UnlockId): boolean
	local unlocks = unlocksOf(player)
	return unlocks ~= nil and unlocks[unlockId] == true
end

function LandService:GetUnlocks(player: Player): { [UnlockId]: boolean }
	local out = {}
	for id in pairs(DISPLAY_NAMES) do
		out[id] = self:IsUnlocked(player, id :: UnlockId)
	end
	return out :: any
end

function LandService:Grant(player: Player, unlockId: UnlockId): boolean
	if not DISPLAY_NAMES[unlockId] then
		return false
	end
	local data = PlayerProfile.Get(player)
	local unlocks = unlocksOf(player)
	if not data or not unlocks then
		return false
	end
	if unlocks[unlockId] == true then
		return true
	end
	unlocks[unlockId] = true
	local plotNumber = string.match(unlockId, "^LandPlot(%d)$")
	if plotNumber then
		if type(data.LandPlots) ~= "table" then
			data.LandPlots = {}
		end
		-- String keys: a sparse numeric table isn't safe to save.
		data.LandPlots[plotNumber] = true
	end

	GameEvents.UnlockGranted:Fire(player, unlockId)
	Notify:FireClient(player, { text = ("%s unlocked!"):format(DISPLAY_NAMES[unlockId]), kind = "success" })
	local plot = appliedPlots[player] or plotOf(player)
	if plot then
		self:ApplyToPlot(player, plot)
	end
	self:SendUpdate(player)
	return true
end

function LandService:ApplyToPlot(player: Player, plot: Model)
	appliedPlots[player] = plot
	for _, zone in ipairs(CollectionService:GetTagged(ZONE_TAG)) do
		local unlockId = zone:GetAttribute("Unlock")
		if type(unlockId) == "string" and zone:IsDescendantOf(plot) then
			zone:SetAttribute("Unlocked", self:IsUnlocked(player, unlockId :: UnlockId))
		end
	end
	local plotStash = stashed[plot] or {}
	stashed[plot] = plotStash
	for n = 1, LAND_PLOT_COUNT do
		local name = "LandPlot" .. n
		local landPlot: Instance? = plot:FindFirstChild(name)
		if not landPlot then
			continue
		end
		if self:IsUnlocked(player, name :: UnlockId) then
			local locked = landPlot:FindFirstChild("Locked")
			if locked then
				plotStash[name] = locked
				locked.Parent = stashFolder()
			end
		else
			local stashedLocked: Instance? = plotStash[name]
			if stashedLocked then
				stashedLocked.Parent = landPlot
				plotStash[name] = nil
			end
		end
	end
end

-- Returns a plot to its locked template state so the next owner starts locked.
function LandService:ResetPlot(plot: Model)
	for _, zone in ipairs(CollectionService:GetTagged(ZONE_TAG)) do
		if zone:IsDescendantOf(plot) and zone:GetAttribute("Unlock") ~= nil then
			zone:SetAttribute("Unlocked", nil)
		end
	end
	for name, locked in pairs(stashed[plot] or {}) do
		local landPlot = plot:FindFirstChild(name)
		if landPlot and locked then
			locked.Parent = landPlot
		end
	end
	stashed[plot] = nil
end

function LandService:SendUpdate(player: Player)
	local data = PlayerProfile.Get(player)
	if data then
		LandSnapshot:FireClient(player, { unlocks = self:GetUnlocks(player), landPlots = data.LandPlots or {} })
	end
end

function LandService:Init() end

function LandService:Start()
	PacketGuard.connect(RequestLandData, "RequestLandData", REQUEST_GAP, function(player)
		self:SendUpdate(player)
	end)
	PacketGuard.connect(UnlockLand, "UnlockLand", REQUEST_GAP, function(player)
		ActionResult:FireClient(player, { action = "UnlockLand", ok = false, reason = "QuestReward" })
	end)

	PlayerProfile.OnLoaded(function(player)
		self:SendUpdate(player)
		local waited = 0
		local plot = plotOf(player)
		while not plot and player.Parent and waited < PLOT_WAIT_SECONDS do
			task.wait(PLOT_POLL_SECONDS)
			waited += PLOT_POLL_SECONDS
			plot = plotOf(player)
		end
		if plot then
			self:ApplyToPlot(player, plot)
		elseif player.Parent then
			warn(("[LandService] no plot for %s after %ds; unlocks not applied"):format(player.Name, PLOT_WAIT_SECONDS))
		end
	end)
	Players.PlayerRemoving:Connect(function(player)
		local plot = appliedPlots[player]
		appliedPlots[player] = nil
		if plot then
			self:ResetPlot(plot)
		end
	end)
end

return LandService
