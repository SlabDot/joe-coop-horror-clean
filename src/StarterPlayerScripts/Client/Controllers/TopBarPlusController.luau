--!strict
--[[
	TopBarPlusController (client) — ModuleLoader framework (NOT Knit).
	-------------------------------------------------------------------------
	Adds TopbarPlus icons (Daily Rewards, Settings, Feedback) to the top bar.
	TopbarPlus IS vendored in our ReplicatedStorage.Packages, so we use it; the
	require is still pcall-guarded so a missing/broken package degrades to a
	clean no-op instead of erroring.

	Each icon toggles a panel BY NAME through HUDController (OpenPanel /
	ClosePanel / IsPanelOpen), which is the single owner of panel visibility. The
	icon's selected state is kept in sync by watching the panel's Visible, so an
	open triggered from anywhere else doesn't desync the toggle. If a panel does
	not exist the icon still appears and warns once instead of dead-clicking.

	** NOTE / FOLLOW-UP **: there is no dedicated "DailyRewards" or "Settings"
	ScreenGui/frame in our StarterGui. The Daily icon falls back to any frame
	named "DailyReward(s)"; Settings falls back to a frame named "Settings"
	(SettingsController populates such a frame if present). Reported.

	Feedback icon prompts SocialService:PromptFeedbackSubmissionAsync (pcall'd).
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SocialService     = game:GetService("SocialService")
local Players           = game:GetService("Players")

-- The panel toggle below goes through HUDController, so this module needs the
-- ModuleLoader handle. It was missing: `Loader` resolved to a nil GLOBAL and
-- every topbar icon press threw "attempt to index nil with 'HUDController'".
local Loader            = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
local UIKit             = require(ReplicatedStorage.Shared.Util.UIKit)

local TopBarPlusController = {}

local Icon: any = nil
local player = Players.LocalPlayer

-- ── Panel toggle ────────────────────────────────────────────────────────────
-- HUDController owns panel visibility (it registers every panel and exposes
-- OpenPanel / ClosePanel / IsPanelOpen). This controller used to resolve frames
-- itself and set .Visible, which meant two owners for one frame — open a panel
-- from the HUD and the topbar icon's selected state desynced, so the next icon
-- press hit the wrong half of the toggle and read as "button does nothing".
-- Ask HUDController instead, and watch the frame only to keep the ICON in sync.
local function hud(): any
	return Loader.HUDController
end

local function setPanel(name: string, open: boolean)
	local H = hud()
	if not H then return end
	if open then
		if typeof(H.OpenPanel) == "function" then pcall(function() H:OpenPanel(name) end) end
	else
		if typeof(H.ClosePanel) == "function" then pcall(function() H:ClosePanel(name) end) end
	end
end

-- The frame itself, used ONLY to mirror external opens/closes onto the icon.
local function resolveFrame(playerGui: Instance, name: string): GuiObject?
	-- Go through UIKit.Panel, which knows BOTH homes: a panel's own ScreenGui and
	-- a plain Frame under HUD.Center. Matching only the ScreenGui form here is why
	-- the Settings and DailyRewards icons reported "no panel" and did nothing once
	-- those two were moved into the centre set.
	local panel = UIKit.Panel(playerGui, name, 0)
	return panel and panel.Frame or nil
end

function TopBarPlusController:Init()
	local ok, mod = pcall(function()
		local packages = ReplicatedStorage:FindFirstChild("Packages")
		local topbar = packages and packages:FindFirstChild("TopbarPlus")
		return topbar and require(topbar)
	end)
	if ok and mod then
		Icon = mod
	else
		warn("[TopBarPlusController] TopbarPlus unavailable; controller is a no-op")
	end
end

function TopBarPlusController:Start()
	if not Icon then return end

	local playerGui = player:WaitForChild("PlayerGui", 30)
	if not playerGui then return end

	-- Panels are addressed BY NAME, resolved inside HUDController at press time —
	-- so a slow load (the HUD cloning into PlayerGui after this Start ran) can no
	-- longer bind an icon to nil forever, which was the "press the daily icon,
	-- nothing happens" bug.
	local DAILY_PANEL = "DailyRewards"
	local SETTINGS_PANEL = "Settings"

	local function makeIcon(name: string, image: any, caption: string, order: number)
		local ok, icon = pcall(function()
			local i = Icon.new()
			if i.setName then i:setName(name) end
			if i.setImage then i:setImage(image) end
			if caption and i.setCaption then i:setCaption(caption) end
			if i.setOrder then i:setOrder(order) end
			if i.setRight then i:setRight() elseif i.setAlignment then i:setAlignment("right") end
			return i
		end)
		return ok and icon or nil
	end

	local dailyIcon = makeIcon("DailyRewardsIcon", "rbxassetid://97651580914952", "Daily Rewards", 1)
	local settingsIcon = makeIcon("SettingsIcon", "rbxassetid://6031280882", "Settings", 2)

	-- Exposed for any tutorial overlay that wants to target this widget.
	TopBarPlusController.DailyIcon = dailyIcon

	-- Icon <-> panel wiring. TopbarPlus already toggles selected/deselected per
	-- press, so "selected" must OPEN and "deselected" must CLOSE — the old code
	-- toggled Visible on "selected", which desynced the moment the panel was
	-- opened or closed by anything else (auto-open on join, the panel's own X,
	-- the universal Close wiring): the next icon press then hit the wrong half of
	-- the toggle and read as "button does nothing".
	local function wire(icon: any, panelName: string)
		if not icon then return end
		pcall(function()
			-- TopbarPlus toggles selected/deselected per press, so "selected" must
			-- OPEN and "deselected" must CLOSE. OpenPanel already closes whatever
			-- else was up, so single-panel behaviour is free.
			icon:bindEvent("selected", function()
				setPanel(panelName, true)
			end)
			icon:bindEvent("deselected", function()
				setPanel(panelName, false)
			end)
		end)

		-- External opens/closes (DailyRewardController's auto-open, the panel's own
		-- X, another controller's OpenPanel) keep the icon's state in sync by
		-- watching the panel itself. Redundant select/deselect calls are harmless:
		-- the property doesn't change again, so there's no signal loop.
		task.spawn(function()
			local pg = player:WaitForChild("PlayerGui", 30)
			if not pg then return end
			local f: GuiObject? = nil
			for _ = 1, 120 do
				f = resolveFrame(pg, panelName)
				if f then break end
				task.wait(0.5)
			end
			if not f then
				-- No such panel in this place (Settings isn't authored yet) — the
				-- icon stays, but say so rather than leaving a silent dead button.
				warn(("[TopBarPlusController] no '%s' panel — its icon will do nothing"):format(panelName))
				return
			end
			f:GetPropertyChangedSignal("Visible"):Connect(function()
				if (f :: GuiObject).Visible then
					pcall(function() icon:select() end)
				else
					pcall(function() icon:deselect() end)
				end
			end)
		end)
	end

	wire(dailyIcon, DAILY_PANEL)
	wire(settingsIcon, SETTINGS_PANEL)

	-- Feedback icon.
	pcall(function()
		local feedback = Icon.new()
		if feedback.setName then feedback:setName("Feedback") end
		if feedback.setImage then feedback:setImage(89866927060973) end
		if feedback.setOrder then feedback:setOrder(3) end
		if feedback.oneClick then feedback:oneClick(true) end
		if feedback.setAlignment then feedback:setAlignment("right") elseif feedback.setRight then feedback:setRight() end
		if feedback.selected then
			feedback.selected:Connect(function()
				pcall(function() SocialService:PromptFeedbackSubmissionAsync() end)
			end)
		end
	end)
end

return TopBarPlusController
