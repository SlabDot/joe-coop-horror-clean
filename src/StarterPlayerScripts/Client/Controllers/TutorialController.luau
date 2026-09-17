--!strict
local Players = game:GetService("Players")

local player = Players.LocalPlayer

local TutorialController = {}

function TutorialController:Init() end

function TutorialController:Start()
	-- The FoodTruck tutorial flow is built in M5. Until it exists, release the HUD that
	-- TutorialVisibilityController keeps hidden for players whose TutorialCompleted is
	-- false, and never report the tutorial as active to the auto-popups that wait on it.
	player:SetAttribute("TutorialActive", false)
	player:SetAttribute("TutorialHudRevealed", true)
end

return TutorialController
