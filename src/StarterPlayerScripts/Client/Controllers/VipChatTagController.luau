--!strict
--[[
	VipChatTagController (client) — ModuleLoader framework (NOT Knit).
	-------------------------------------------------------------------------
	Prefixes chat messages from players carrying the VipPerksActive attribute
	with a gold [★ VIP ★] tag. Attributes replicate from the server, so every
	client sees the same VIP list without extra networking.

	Note: TextChatService.OnIncomingMessage is write-only — we can't read a
	prior callback to chain it, so we unconditionally install ours. Generic;
	carried over unchanged from the reference. The whole callback is wrapped so
	a runtime error never breaks chat.
--]]

local Players         = game:GetService("Players")
local TextChatService = game:GetService("TextChatService")

local VipChatTagController = {}

local VIP_TAG_ATTR = "VipPerksActive"
local TAG_PREFIX   = "<font color='#FFC82D'>[★ VIP ★]</font> "

function VipChatTagController:Init() end

function VipChatTagController:Start()
	TextChatService.OnIncomingMessage = function(message: TextChatMessage)
		local props = Instance.new("TextChatMessageProperties")
		local ok = pcall(function()
			local textSource = message.TextSource
			if not textSource then return end
			local plr = Players:GetPlayerByUserId(textSource.UserId)
			if plr and plr:GetAttribute(VIP_TAG_ATTR) == true then
				props.PrefixText = TAG_PREFIX .. (message.PrefixText or "")
			end
		end)
		if not ok then return nil end
		return props
	end
end

return VipChatTagController
