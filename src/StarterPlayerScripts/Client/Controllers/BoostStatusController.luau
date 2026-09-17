--!strict
--[[
	BoostStatusController (client) — ModuleLoader framework (NOT Knit).
	-------------------------------------------------------------------------
	Shows the countdown for each ACTIVE timed boost in HUD.Boosts. The boosts
	themselves are the Store's "Boosts" section (PremiumShopConfig.ItemProducts →
	Shared.Config.Items: CashBoost2x / 3x / 5x), granted by the server ItemService.

	Driven by the EXISTING "BoostsChanged" packet. Child frames are discovered by
	NAME from whatever HUD.Boosts contains, so adding a fourth boost is an Items.luau
	entry plus a frame named after its id — no code change.

	⚠️ BoostsChanged CARRIES SECONDS REMAINING, NOT AN EXPIRY. ItemService.snapshot()
	sends `expires - os.time()`. This controller compares against
	Workspace:GetServerTimeNow(), so treating that number as an absolute timestamp
	made every boost read as long expired and never show. applyBoosts converts.

	A child frame carrying a GamePassId attribute is shown/hidden by ownership
	instead of by timer. The two PERMANENT multiplier boosts (CashBoost/PeopleBoost
	attributes) are supported here too, but this HUD surfaces them on
	ButtonDoubles instead — see DoublesBoostController — so no frame is authored.

	Expects: HUD.Boosts (frame); the BoostsChanged packet.
--]]

local Players            = game:GetService("Players")
local ReplicatedStorage  = game:GetService("ReplicatedStorage")
local RunService         = game:GetService("RunService")
local MarketplaceService = game:GetService("MarketplaceService")
local Workspace          = game:GetService("Workspace")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)

local LocalPlayer = Players.LocalPlayer

local BoostStatusController = {}

local TIMER_LABEL_NAME = "Timer"

-- Permanent multiplier boosts (the progressive Cash/People purchases): HUD.Boosts
-- frame name -> the player attribute holding the current multiplier (synced by
-- the server BoostService). Shown whenever the multiplier is > 1.
local PERMANENT_BOOSTS = { Money = "CashBoost", People = "PeopleBoost" }

local UIAnim = require(script.Parent:WaitForChild("UIAnim"))

local boostFrame: Instance? = nil
local frames: { [string]: GuiObject } = {}      -- boostName -> child frame
local timerLabels: { [string]: TextLabel } = {}
local expiries: { [string]: number } = {}        -- boostName -> expiry (unix)
local gamepassOwned: { [string]: boolean } = {}

local function formatTime(seconds: number): string
	seconds = math.max(0, math.floor(seconds + 0.5))
	local h = math.floor(seconds / 3600)
	local m = math.floor((seconds % 3600) / 60)
	local s = seconds % 60
	if h > 0 then return string.format("%d:%02d:%02d", h, m, s) end
	return string.format("%d:%02d", m, s)
end

--[[
	Show or hide one boost badge.

	Animated rather than a bare `.Visible` flip: these badges are the game telling the
	player a multiplier just STARTED or just RAN OUT, and both events used to happen on
	a single frame in the corner of the screen — the one place a player is least likely
	to catch an instant change. Scale and fade, never Position: the badges are stacked
	by the rail's layout, which owns their Position outright.
]]
local function setVisible(name: string, visible: boolean)
	local f = frames[name]
	if not f or f.Visible == visible then return end
	if visible then
		UIAnim.Show(f)
	else
		UIAnim.Hide(f)
	end
end

-- Discover boost child frames once HUD.Boosts is known.
local function resolveFrames()
	if not boostFrame then return end
	for _, child in ipairs(boostFrame:GetChildren()) do
		if child:IsA("GuiObject") then
			frames[child.Name] = child
			child.Visible = false
			local label = child:FindFirstChild(TIMER_LABEL_NAME, true)
			if label and label:IsA("TextLabel") then
				timerLabels[child.Name] = label
			end
			-- Gamepass-style boost (static, owned-or-not).
			local gpId = child:GetAttribute("GamePassId")
			if gpId and tonumber(gpId) and tonumber(gpId) > 0 then
				task.spawn(function()
					local ok, owns = pcall(function()
						return MarketplaceService:UserOwnsGamePassAsync(LocalPlayer.UserId, tonumber(gpId))
					end)
					gamepassOwned[child.Name] = ok and owns == true
				end)
			end
		end
	end
end

local function refresh()
	local now = Workspace:GetServerTimeNow()
	for name, f in pairs(frames) do
		local boostAttr = PERMANENT_BOOSTS[name]
		local gpId = (f :: Instance):GetAttribute("GamePassId")
		if boostAttr then
			-- Permanent multiplier boost: show when > 1, label the multiplier.
			local mult = tonumber(LocalPlayer:GetAttribute(boostAttr)) or 1
			local active = mult > 1
			setVisible(name, active)
			if active then
				local pct = f:FindFirstChild("Percentage")
				if pct and pct:IsA("TextLabel") then pct.Text = "x" .. tostring(mult) end
			end
		elseif gpId then
			setVisible(name, gamepassOwned[name] == true)
		else
			local expiry = expiries[name]
			if expiry and expiry > now then
				setVisible(name, true)
				local label = timerLabels[name]
				if label then label.Text = formatTime(expiry - now) end
			else
				expiries[name] = nil
				setVisible(name, false)
			end
		end
	end
end

-- BoostsChanged payload: { active = { [boostName] = expiryUnix } } OR a list.
local function applyBoosts(data: any)
	if type(data) ~= "table" then return end
	local active = data.active or data.Active or data
	if type(active) ~= "table" then return end

	-- Clear timed expiries, then re-apply. The payload is SECONDS REMAINING (see the
	-- header): turn it into the absolute server time this controller compares
	-- against. A value already large enough to be an epoch timestamp is taken as-is,
	-- so a future sender that switches to absolute expiries keeps working.
	local now = Workspace:GetServerTimeNow()
	for name in pairs(expiries) do expiries[name] = nil end
	for name, value in pairs(active) do
		if type(name) == "string" and type(value) == "number" and value > 0 then
			expiries[name] = (value > 1e9) and value or (now + value)
		end
	end
	refresh()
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

	-- This controller is display only. Buying the timed boosts used to live in the
	-- Store's "Boosts" section; the 2026-08-27 Store kit has no such section, so
	-- nothing sells them at the moment (see PremiumShopConfig.ItemDisplay).

	-- Permanent Cash/People multiplier boosts update instantly when their attribute
	-- changes (server BoostService raises it on purchase).
	for _, attr in pairs(PERMANENT_BOOSTS) do
		LocalPlayer:GetAttributeChangedSignal(attr):Connect(refresh)
	end

	-- Drive from the EXISTING BoostsChanged packet.
	local BoostsChanged = Packet("BoostsChanged")
	BoostsChanged.OnClientEvent:Connect(applyBoosts)

	-- 1Hz timer tick.
	local acc = 0
	RunService.Heartbeat:Connect(function(dt)
		acc += dt
		if acc >= 1 then acc -= 1; refresh() end
	end)
end

return BoostStatusController
