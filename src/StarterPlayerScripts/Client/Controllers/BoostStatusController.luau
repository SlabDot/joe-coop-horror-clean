--!strict
--[[
	Shows a badge in HUD.Boosts for each boost the local player currently has.

	Two kinds of badge, both driven by data the server already replicates, so this
	controller never asks for anything:
	  - a child frame named after a permanent boost shows while that player attribute
	    reads above 1x, and labels the multiplier;
	  - a child frame carrying a GamePassId attribute shows while the player owns it.

	Expects: HUD.Boosts (frame) with one child frame per badge.
--]]

local MarketplaceService = game:GetService("MarketplaceService")
local Players = game:GetService("Players")

local LocalPlayer = Players.LocalPlayer

local UIAnim = require(script.Parent:WaitForChild("UIAnim"))

local BoostStatusController = {}

-- HUD.Boosts frame name -> the player attribute holding the current multiplier
-- (synced by the server BoostService). Shown whenever the multiplier is above 1.
local PERMANENT_BOOSTS: { [string]: string } = {
	Currency = "CurrencyBoost",
	XP = "XPBoost",
}

local boostFrame: Instance? = nil
local frames: { [string]: GuiObject } = {}
local gamepassOwned: { [string]: boolean } = {}

--[[
	Animated rather than a bare `.Visible` flip: these badges are the game telling the
	player a multiplier just started, in the corner of the screen where an instant
	change is easiest to miss. Scale and fade, never Position: the badges are stacked
	by the rail's layout, which owns their Position outright.
]]
local function setVisible(name: string, visible: boolean)
	local frame = frames[name]
	if not frame or frame.Visible == visible then return end
	if visible then
		UIAnim.Show(frame)
	else
		UIAnim.Hide(frame)
	end
end

local function refresh()
	for name, frame in pairs(frames) do
		local boostAttr = PERMANENT_BOOSTS[name]
		if boostAttr then
			local mult = tonumber(LocalPlayer:GetAttribute(boostAttr)) or 1
			local active = mult > 1
			setVisible(name, active)
			if active then
				local pct = frame:FindFirstChild("Percentage")
				if pct and pct:IsA("TextLabel") then
					pct.Text = "x" .. tostring(mult)
				end
			end
		else
			setVisible(name, gamepassOwned[name] == true)
		end
	end
end

local function resolveFrames()
	local root = boostFrame
	if not root then return end
	for _, child in ipairs(root:GetChildren()) do
		if child:IsA("GuiObject") then
			frames[child.Name] = child
			child.Visible = false
			local gamePassId = tonumber(child:GetAttribute("GamePassId"))
			if gamePassId and gamePassId > 0 then
				task.spawn(function()
					local ok, owns = pcall(function()
						return MarketplaceService:UserOwnsGamePassAsync(LocalPlayer.UserId, gamePassId)
					end)
					gamepassOwned[child.Name] = ok and owns == true
					refresh()
				end)
			end
		end
	end
end

function BoostStatusController:Init() end

function BoostStatusController:Start()
	local playerGui = LocalPlayer:WaitForChild("PlayerGui", 30)
	if not playerGui then return end
	local hud = playerGui:WaitForChild("HUD", 15)
	if not hud then return end

	boostFrame = hud:FindFirstChild("Boosts")
	if not boostFrame then
		warn("[BoostStatusController] HUD.Boosts not found; controller idle")
		return
	end

	resolveFrames()
	refresh()

	for _, attr in pairs(PERMANENT_BOOSTS) do
		LocalPlayer:GetAttributeChangedSignal(attr):Connect(refresh)
	end
end

return BoostStatusController
