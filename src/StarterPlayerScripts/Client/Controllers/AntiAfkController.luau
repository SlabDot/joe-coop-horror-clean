--!strict
--[[
	AntiAfkController (client) — ModuleLoader framework (NOT Knit).
	-------------------------------------------------------------------------
	Teleports the player back into the same server after ~18 minutes of idle,
	dodging Roblox's 20-minute AFK kick. Generic (carried over unchanged from
	the reference, only re-styled onto our framework).

	Defensive: the teleport is pcall'd; a failure just resets the idle timer.
--]]

local Players          = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local TeleportService  = game:GetService("TeleportService")
local RunService       = game:GetService("RunService")

local AntiAfkController = {}

local AFK_TIMEOUT = 18 * 60 -- seconds
local CHECK_INTERVAL = 10

local player = Players.LocalPlayer
local lastInput = os.clock()

local function bump()
	lastInput = os.clock()
end

function AntiAfkController:Init() end

function AntiAfkController:Start()
	-- Studio: never auto-teleport — it yanks the dev through a rejoin (full
	-- loading screen, "teleported to another place") mid-testing. Live servers
	-- keep it: it dodges Roblox's 20-minute AFK kick for idling players.
	if RunService:IsStudio() then return end

	UserInputService.InputBegan:Connect(bump)
	UserInputService.InputChanged:Connect(bump)
	UserInputService.TouchTap:Connect(bump)

	task.spawn(function()
		while true do
			task.wait(CHECK_INTERVAL)
			if os.clock() - lastInput >= AFK_TIMEOUT then
				pcall(function()
					TeleportService:TeleportToPlaceInstance(game.PlaceId, game.JobId, player)
				end)
				bump() -- reset in case the teleport silently fails
			end
		end
	end)
end

return AntiAfkController
