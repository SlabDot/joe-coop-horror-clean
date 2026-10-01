--!strict
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
local PlayerProfile = require(ServerScriptService.Modules.PlayerProfile)
local Badges = require(ServerScriptService.Modules.Badges)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local QuestsConfig = require(ReplicatedStorage.Shared.Config.QuestsConfig)
local Log = require(ReplicatedStorage.Shared.Util.Log)

local STATS_PREFIX = "Stats."

local BadgeAwardService = {}

local log = Log.new("BadgeAwardService")
local awarded: { [Player]: { [number]: boolean } } = {}

function BadgeAwardService:Award(player: Player, badgeId: number?)
	if type(badgeId) ~= "number" or badgeId <= 0 or not player.Parent then
		return
	end
	local mine = awarded[player]
	if not mine then
		mine = {}
		awarded[player] = mine
	end
	if mine[badgeId] then
		return
	end
	mine[badgeId] = true
	task.spawn(function()
		local ok, err = pcall(Badges.AwardBadge, Badges, player, badgeId)
		if not ok then
			mine[badgeId] = nil
			log:Warn("badge %d for %s failed: %s", badgeId, player.Name, tostring(err))
		end
	end)
end

local function statValue(player: Player, stat: string): number
	local data = PlayerProfile.Get(player)
	local stats = data and data.Stats
	return if type(stats) == "table" then tonumber(stats[stat]) or 0 else 0
end

local function checkStats(player: Player, onlyStat: string?)
	for _, badge in GameConfig.Badges :: { [string]: any } do
		if (onlyStat == nil or badge.stat == onlyStat) and statValue(player, badge.stat) >= badge.atLeast then
			BadgeAwardService:Award(player, badge.id)
		end
	end
end

local function checkStages(player: Player)
	local StageService = Loader.StageService
	local highest = if StageService then StageService:HighestEscaped(player) else 0
	for stageId = 1, highest do
		BadgeAwardService:Award(player, QuestsConfig.Badges.StageEscaped[stageId])
	end
end

function BadgeAwardService:Init() end

function BadgeAwardService:Start()
	GameEvents.StageUnlocked:Connect(function(player: Player, stageId: number)
		self:Award(player, QuestsConfig.Badges.StageEscaped[stageId])
	end)
	GameEvents.SecretDelivered:Connect(function(player: Player)
		self:Award(player, QuestsConfig.Badges.FirstSecretDelivered)
	end)
	Loader.DataManager.Changed:Connect(function(player: Player, path: string)
		if type(path) == "string" and string.sub(path, 1, #STATS_PREFIX) == STATS_PREFIX then
			checkStats(player, string.sub(path, #STATS_PREFIX + 1))
		end
	end)
	PlayerProfile.OnLoaded(function(player)
		checkStats(player)
		checkStages(player)
	end)
	Players.PlayerRemoving:Connect(function(player)
		awarded[player] = nil
	end)
end

return BadgeAwardService
