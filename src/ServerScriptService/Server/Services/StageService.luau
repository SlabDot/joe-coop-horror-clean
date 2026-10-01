--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local PlayerProfile = require(ServerScriptService.Modules.PlayerProfile)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local Maps = require(ReplicatedStorage.Shared.Util.Maps)
local RoundConfig = require(ReplicatedStorage.Shared.Config.RoundConfig)

local Notify = Packet("Notify")

-- Boxes that close part of the house below a stage, for areas no room bounds describe (the
-- basement beyond its first corridor). A point inside one whose OpensAtStage is above the round's
-- stage is sealed.
local ZONE_TAG = "JoeStageZone"
-- Parts that block players in stages before their OpensAtStage (a grate over the basement pit)
-- and vanish from it on. Authored in the PlayerBarrier collision group so Joe walks through.
local SEAL_TAG = "JoeStageSeal"
local BASEMENT_FLOOR = "basement"

local StageService = {}

local log = Log.new("StageService")
local sealLooks: { [BasePart]: { transparency: number, canCollide: boolean } } = {}

local function contains(part: BasePart, position: Vector3): boolean
	local offset = part.CFrame:PointToObjectSpace(position)
	local half = part.Size / 2
	return math.abs(offset.X) <= half.X and math.abs(offset.Y) <= half.Y and math.abs(offset.Z) <= half.Z
end

function StageService:MaxStage(): number
	return #RoundConfig.Stages
end

-- The stage of the round being played; stage 1 between rounds.
function StageService:Current(): RoundConfig.Stage
	local RoundService = Loader.RoundService
	return RoundConfig.GetStage(if RoundService then RoundService:GetStageId() else 1)
end

function StageService:FloorAt(position: Vector3): string
	if position.Y < RoundConfig.Basement.DepthY then
		return BASEMENT_FLOOR
	end
	local roomId = Loader.HouseService:RoomAt(position)
	local room = roomId and Loader.HouseService:GetRoom(roomId)
	if room then
		return room.floor
	end
	for _, level in RoundConfig.FloorLevels do
		if position.Y >= level.fromY then
			return level.floor
		end
	end
	return "ground"
end

-- Whether players and Joe may use this point in the current stage. Spawners skip sealed points
-- and Joe's planner never picks a destination in one.
function StageService:IsOpenAt(position: Vector3, stage: RoundConfig.Stage?): boolean
	local current = stage or self:Current()
	local floor = self:FloorAt(position)
	if floor ~= BASEMENT_FLOOR and not current.floors[floor] then
		return false
	end
	for _, zone in Maps.TaggedParts(ZONE_TAG) do
		local opensAt = zone:GetAttribute("OpensAtStage")
		if type(opensAt) == "number" and opensAt > current.id and contains(zone, position) then
			return false
		end
	end
	return true
end

-- Tagged parts on open ground this stage, for the spawners.
function StageService:OpenParts(tag: string): { BasePart }
	local stage = self:Current()
	local open: { BasePart } = {}
	for _, part in Maps.TaggedParts(tag) do
		if self:IsOpenAt(part.Position, stage) then
			table.insert(open, part)
		end
	end
	return open
end

-- Highest stage this account has escaped. 0 means only stage 1 is open.
function StageService:HighestEscaped(player: Player): number
	local data = PlayerProfile.Get(player)
	local value = data and tonumber(data.HighestStage)
	return if value then math.clamp(math.floor(value), 0, self:MaxStage()) else 0
end

function StageService:HighestUnlocked(player: Player): number
	return math.min(self:HighestEscaped(player) + 1, self:MaxStage())
end

function StageService:IsUnlocked(player: Player, stageId: number): boolean
	return stageId >= 1 and stageId <= self:HighestUnlocked(player)
end

function StageService:_onEscaped(player: Player)
	local stage = self:Current()
	if not PlayerProfile.IsLoaded(player) or self:HighestEscaped(player) >= stage.id then
		return
	end
	Loader.DataManager:SetValue(player, "HighestStage", stage.id)
	GameEvents.StageUnlocked:Fire(player, stage.id)
	log:Info("%s escaped stage %d for the first time", player.Name, stage.id)

	local nextStage = RoundConfig.Stages[stage.id + 1]
	if nextStage then
		Notify:FireClient(player, {
			text = `Stage {nextStage.id} unlocked: {nextStage.name}. New recipes to craft!`,
			kind = "success",
		})
	end
end

function StageService:_applySeals(stageId: number?)
	for _, part in Maps.TaggedParts(SEAL_TAG) do
		local look = sealLooks[part] or { transparency = part.Transparency, canCollide = part.CanCollide }
		sealLooks[part] = look
		local opensAt = part:GetAttribute("OpensAtStage")
		local sealed = stageId == nil or not (type(opensAt) == "number" and stageId >= opensAt)
		part.Transparency = if sealed then look.transparency else 1
		part.CanCollide = sealed and look.canCollide
		part.CanQuery = sealed
	end
end

function StageService:Init() end

function StageService:Start()
	GameEvents.PlayerEscaped:Connect(function(player: Player)
		self:_onEscaped(player)
	end)
	GameEvents.RoundStarted:Connect(function()
		self:_applySeals(self:Current().id)
	end)
	GameEvents.RoundEnded:Connect(function()
		self:_applySeals(nil)
	end)
end

return StageService
