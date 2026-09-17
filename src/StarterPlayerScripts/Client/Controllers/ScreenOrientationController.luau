--!strict
--[[
	ScreenOrientationController (client) — ModuleLoader framework (NOT Knit).
	-------------------------------------------------------------------------
	Locks phones/tablets to landscape. The HUD (placement buttons, shop, quests)
	is laid out wide, so a portrait player sees it cramped and overlapping.

	LandscapeSensor (not LandscapeLeft) keeps the auto-rotate: the device still
	flips between the two landscape orientations as the player turns it, it just
	can't fall back to portrait.

	PlayerGui.ScreenOrientation only applies to touch devices — on PC it's inert,
	so there's no need to gate this behind a TouchEnabled check.
--]]

local Players = game:GetService("Players")

local LocalPlayer = Players.LocalPlayer

local ScreenOrientationController = {}

function ScreenOrientationController:Init() end

function ScreenOrientationController:Start()
	local pg = LocalPlayer:WaitForChild("PlayerGui", 30)
	if not pg or not pg:IsA("PlayerGui") then return end
	pg.ScreenOrientation = Enum.ScreenOrientation.LandscapeSensor
end

return ScreenOrientationController
