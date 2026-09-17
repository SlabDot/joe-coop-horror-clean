-- GlobalEventClient
-- Listens for the EventEnd packet from GlobalEventServer and runs the fade
-- transition (matches AdminAbuse style — same cloned GUI). Fires once per
-- session; subsequent packets are ignored.

local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService      = game:GetService("TweenService")

local Config  = require(ReplicatedStorage:WaitForChild("GlobalEvent"):WaitForChild("GlobalEventConfig"))
local Packets = require(ReplicatedStorage:WaitForChild("GlobalEvent"):WaitForChild("GlobalEventPackets"))

local player    = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")
local transitionGui   = playerGui:WaitForChild("GlobalEvent"):WaitForChild("Transition")
transitionGui.Enabled = true
local transitionFrame = transitionGui:WaitForChild("TransitionFrame")
transitionFrame.BackgroundTransparency = 1

local tiFadeIn  = TweenInfo.new(Config.FadeInDuration,  Enum.EasingStyle.Sine, Enum.EasingDirection.InOut)
local tiFadeOut = TweenInfo.new(Config.FadeOutDuration, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut)

local handled = false

local function fadeTo(transparency, info)
	local tw = TweenService:Create(transitionFrame, info, {BackgroundTransparency = transparency})
	tw:Play()
	tw.Completed:Wait()
end

Packets.EventEnd.OnClientEvent:Connect(function(_)
	if handled then return end
	handled = true
	task.spawn(function()
		fadeTo(0, tiFadeIn)         -- fade to opaque
		task.wait(Config.FadeHold)  -- block destroyed server-side during this window
		fadeTo(1, tiFadeOut)        -- fade back to transparent
		-- Note: server fires the gift notification AFTER the fade completes
		-- so the auto-confetti from NotificationController is visible.
	end)
end)
