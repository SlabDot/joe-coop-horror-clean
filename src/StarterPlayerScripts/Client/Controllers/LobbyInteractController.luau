--!strict
local ProximityPromptService = game:GetService("ProximityPromptService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
local Maps = require(ReplicatedStorage.Shared.Util.Maps)

local LobbyInteractController = {}

function LobbyInteractController:Init() end

function LobbyInteractController:Start()
	ProximityPromptService.PromptTriggered:Connect(function(prompt: ProximityPrompt)
		local panel = prompt:GetAttribute("Panel")
		local stands = Maps.LobbyInteractible()
		if type(panel) ~= "string" or not stands or not prompt:IsDescendantOf(stands) then
			return
		end
		Loader.HUDController:OpenPanel(panel)
	end)
end

return LobbyInteractController
