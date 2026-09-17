--!strict
--[[
	JoinTelemetryController (client) — the join funnel's client-side leg.
	--------------------------------------------------------------------
	Waits for the loading screen to fully hand off, then reports how long the
	join FELT (LoadingRevealSeconds, stamped by LoadingHandler at reveal) to the
	server once. AnalyticsService turns it into join-funnel step 5 ("Revealed")
	plus the JoinRevealSeconds scalar — the one number the server can't measure
	itself. Steps 1-4 are logged server-side along the join path.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local ClientReady = require(ReplicatedStorage.Shared.Util.ClientReady)

local JoinTelemetryPacket = Packet("JoinTelemetry")

local player = Players.LocalPlayer

local JoinTelemetryController = {}

function JoinTelemetryController:Init() end

function JoinTelemetryController:Start()
	task.spawn(function()
		-- Generous cap: past it the reveal never happened (failed load → kick, or
		-- something is deeply wrong) — no telemetry to send either way.
		if not ClientReady.WaitForLoadingDone(150) then return end
		local secs = tonumber(player:GetAttribute("LoadingRevealSeconds")) or time()
		pcall(function()
			JoinTelemetryPacket:Fire({ revealSeconds = secs })
		end)
	end)
end

return JoinTelemetryController
