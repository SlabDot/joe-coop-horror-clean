--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)

local PlayIntro = Packet("PlayIntro")

local IntroService = {}

-- MatchesPlayed only goes up when a round ends, so it is still 0 while the first round starts.
local function isFirstRound(player: Player): boolean
	return Loader.DataManager:GetValue(player, "Stats.MatchesPlayed") == 0
end

function IntroService:Init() end

function IntroService:Start()
	GameEvents.PlayerJoinedRound:Connect(function(player: Player)
		if player.Parent and isFirstRound(player) then
			PlayIntro:FireClient(player, {})
		end
	end)
end

return IntroService
