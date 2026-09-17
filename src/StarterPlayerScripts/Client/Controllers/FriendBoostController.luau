--!strict
--[[
	FriendBoostController (client) — ModuleLoader framework (NOT Knit).
	-------------------------------------------------------------------------
	Wires the "invite friends" button to SocialService:PromptGameInvite and
	displays the current friends-in-server boost.

	THE HUD SHIPS ONE WIDGET FOR BOTH: HUD.FriendBoost.FriendBoost is an ImageButton
	whose only child is the "Boost" label. So the invite prompt and the boost readout
	are the SAME instance — press it to invite, read it to see what your friends are
	worth.

	The label is a two-layer pair like everything else in this kit — written through
	UIKit.SetText, never `.Text` (which leaves the old string stacked behind).
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SocialService     = game:GetService("SocialService")
local Players           = game:GetService("Players")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local UIKit = require(ReplicatedStorage.Shared.Util.UIKit)

local FriendBoostController = {}

local player = Players.LocalPlayer
-- Mirrors FriendBoostService.BOOST_PER_FRIEND (0.05). The server owns the actual
-- multiplier; this is display only, so keep the two in step by hand.
local BOOST_PER_FRIEND = 5 -- percent

local boostLabel: Instance? = nil

local function updateDisplay(friendCount: number)
	if not boostLabel then return end
	UIKit.SetText(boostLabel, ("Friend Boost: +%d%%"):format(friendCount * BOOST_PER_FRIEND))
end

function FriendBoostController:Init() end

function FriendBoostController:Start()
	local playerGui = player:WaitForChild("PlayerGui", 30)
	if not playerGui then return end
	local hud = playerGui:WaitForChild("HUD", 15)
	if not hud then return end

	-- HUD.FriendBoost.FriendBoost — one ImageButton that is both the invite prompt
	-- and the boost readout. ButtonInvite is accepted as a fallback for any layout
	-- that still authors a separate invite button.
	local frame = hud:FindFirstChild("FriendBoost")
	local inviteButton = (frame and frame:FindFirstChildWhichIsA("GuiButton"))
		or hud:FindFirstChild("ButtonInvite", true)
	if inviteButton and inviteButton:IsA("GuiButton") then
		inviteButton.Activated:Connect(function()
			-- PromptGameInvite throws on platforms where invites are unavailable.
			pcall(function()
				if SocialService:CanSendGameInviteAsync(player) then
					SocialService:PromptGameInvite(player)
				end
			end)
		end)
	else
		warn("[FriendBoostController] no invite button under HUD.FriendBoost; invite prompt unbound")
	end

	-- The boost readout: the "Boost" label on that same widget.
	local labelRoot = frame or inviteButton
	boostLabel = labelRoot and (labelRoot:FindFirstChild("Boost", true)
		or labelRoot:FindFirstChildWhichIsA("TextLabel", true))
	updateDisplay(0)

	-- Guarded packet wiring (not registered — degrade gracefully).
	local ok, updatePacket = pcall(function() return Packet("FriendBoostUpdate") end)
	if ok and updatePacket then
		updatePacket.OnClientEvent:Connect(function(data)
			if type(data) == "table" and data.FriendCount then
				updateDisplay(data.FriendCount)
			end
		end)
		task.defer(function()
			pcall(function()
				local req = Packet("RequestFriendBoostData")
				req:Fire({})
			end)
		end)
	else
		warn("[FriendBoostController] FriendBoostUpdate packet unavailable; boost display idle")
	end
end

return FriendBoostController
