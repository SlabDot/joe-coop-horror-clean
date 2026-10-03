--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)

local PlayIntro = Packet("PlayIntro")

local IntroService = {}

function IntroService:Init() end

function IntroService:Start()
	GameEvents.PlayerJoinedRound:Connect(function(player: Player)
		if player.Parent then
			PlayIntro:FireClient(player, {})
		end
	end)
end

return IntroService
