--!strict
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local HudKit = require(ReplicatedStorage.Shared.Util.HudKit)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local RoundView = require(ReplicatedStorage.Shared.Util.RoundView)
local UIAnim = require(script.Parent:WaitForChild("UIAnim"))

local RoundState = Packet("RoundState")
local LeaveMatch = Packet("LeaveMatch")

local LeaveController = {}

local log = Log.new("LeaveController")
local player = Players.LocalPlayer

local inMatch = false
local refreshChrome: () -> () = function() end

function LeaveController:Leave()
	if not inMatch then
		return
	end
	LeaveMatch:Fire({})
end

function LeaveController:Init() end

function LeaveController:Start()
	local leave = HudKit.Panel("Leave")
	if not leave then
		log:Warn("Main.Leave not found; controller idle")
		return
	end
	leave.Visible = false
	refreshChrome = UIAnim.Chrome(leave, function()
		return inMatch
	end)

	HudKit.Button(leave, function()
		self:Leave()
	end)

	-- The server drops a leaver from the match list, so the button retires itself off the same
	-- broadcast everything else in the round reads.
	RoundState.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" then
			return
		end
		local playing = data.phase == "Countdown" or data.phase == "Active"
		inMatch = playing and RoundView.InMatch(data, player.UserId)
		refreshChrome()
	end)
end

return LeaveController
