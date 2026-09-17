--!strict
--[[
	CommandController (client) — relays "/" chat to the server CommandService.
	-------------------------------------------------------------------------------
	This game uses TextChatService, where Player.Chatted does NOT fire server-side.
	So we catch the local player's outgoing messages via SendingMessage and forward
	any that start with "/" to the server over the AdminCommand packet. The server
	re-checks admin authorisation, so forwarding is harmless for non-admins.

	Commands themselves (and their auth) live in the server CommandService.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TextChatService = game:GetService("TextChatService")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)

local AdminCommandPacket = Packet("AdminCommand", Packet.Any)

local CommandController = {}

function CommandController:Init() end

function CommandController:Start()
	TextChatService.SendingMessage:Connect(function(message)
		local text = message and message.Text
		if type(text) == "string" and text:sub(1, 1) == "/" then
			pcall(function() AdminCommandPacket:Fire({ text = text }) end)
		end
	end)
end

return CommandController
