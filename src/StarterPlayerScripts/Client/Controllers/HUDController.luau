--!strict
--[[
	Owns popup panel open/close + nav buttons — the SINGLE owner of panel visibility, so
	no two controllers can fight over the same frame.

	Each popup is its own ScreenGui with a uniform shell (see UIKit.Panel):
	    <Panel>.Frame.Header.ButtonExit + <Panel>.Frame.Content

	* Nav buttons toggle their panel; opening one closes every other.
	* Every panel's Header.ButtonExit closes it, INCLUDING the ones with no nav button —
	  those are opened by their own controllers, and an unwired X there would trap the
	  player inside.
	* Other controllers open panels through HUDController:OpenPanel(name) / ClosePanel /
	  CloseAllPanels / IsPanelOpen. Don't set .Visible directly.

	Does NOT touch HUD.Enabled or Loading.Enabled — LoadingHandler (ReplicatedFirst) owns
	that handoff exclusively.
--]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local UIKit = require(ReplicatedStorage.Shared.Util.UIKit)
-- Panel open/close motion + the blur/dim backdrop. HUDController still owns WHICH
-- panel is visible; UIAnim owns HOW it gets there. See UIAnim's header.
local UIAnim = require(script.Parent:WaitForChild("UIAnim"))

-- Quint/Out for the jump-to-section scroll: it covers most of the distance up front
-- and lands soft, which is what makes a long travel read as fast rather than slow.
local SCROLL_EASE = TweenInfo.new(0.45, Enum.EasingStyle.Quint, Enum.EasingDirection.Out)
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Sfx = require(ReplicatedStorage.Shared.Util.Sfx)

local OpenCashStorePacket = Packet("OpenCashStore")

local player = Players.LocalPlayer

local HUDController = {}

local function rfind(root: Instance?, name: string): Instance?
	if not root then return nil end
	return root:FindFirstChild(name, true)
end

local function shallow(root: Instance?, name: string): Instance?
	if not root then return nil end
	return root:FindFirstChild(name)
end

-- Panels are shown/hidden through UIAnim so they get the rise+pop and the
-- backdrop. `hidePanel` is the animated counterpart to UIAnim.Open — never set
-- .Visible = false on a panel directly, or it snaps away mid-tween and leaves the
-- blur up behind nothing.
local function hidePanel(frame: Instance?)
	if frame and frame:IsA("GuiObject") then
		UIAnim.Close(frame)
	end
end

-- "Open" means visible AND not already playing its close animation. The frame stays
-- Visible for CLOSE_TIME while it drops away, so a plain .Visible read would call a
-- dying panel open and make the nav button's toggle skip a beat.
local function isVisible(frame: Instance?): boolean
	return frame ~= nil and frame:IsA("GuiObject") and UIAnim.IsOpen(frame :: GuiObject)
end

local function connectButton(inst: Instance?, fn: () -> ())
	if inst and inst:IsA("GuiButton") then
		inst.Activated:Connect(fn)
	elseif inst then
		warn(("[HUDController] '%s' is not a GuiButton; cannot connect"):format(inst.Name))
	end
end

function HUDController:Init() end

function HUDController:Start()
	local playerGui = player:WaitForChild("PlayerGui", 30) :: Instance?
	if not playerGui then
		warn("[HUDController] PlayerGui not found")
		return
	end

	local hud = playerGui:WaitForChild("HUD", 30)

	-- Every popup in this kit is its OWN ScreenGui with a uniform shell:
	--     <Panel>.Frame.Header.ButtonExit  +  <Panel>.Frame.Content
	-- Panels live in EITHER home: their own ScreenGui, or a Frame under
	-- HUD.Center (the "Swift" centre set). UIKit.Panel resolves both — see there.
	--
	-- We WAIT for each one: they replicate with StarterGui and can land after
	-- this Start on a slow join. A one-shot FindFirstChild then resolved to nil
	-- and the nav buttons silently did nothing — and, worse, no ButtonExit got
	-- wired, so a panel opened by anything else couldn't be closed.
	local PANEL_NAMES = {
		"Store", "DailyRewards", "Settings", "Donations",
	}

	-- Panels whose own controller already animates their content in — see the
	-- UIAnim.NoStagger call below.
	local OWN_ENTRANCE = { Store = true }

	local panels: { [string]: GuiObject } = {}
	local managed: { GuiObject } = {}

	for _, name in ipairs(PANEL_NAMES) do
		local panel = UIKit.Panel(playerGui, name, 10)
		if panel then
			-- Only force-enable a panel's OWN ScreenGui. Panels that live under
			-- HUD.Center report the HUD as their Gui, and HUD.Enabled belongs to
			-- LoadingHandler — flipping it here would punch the HUD through the
			-- loading screen. Visibility for those is Frame.Visible, below.
			if panel.Gui and panel.Gui.Name == name then
				(panel.Gui :: any).Enabled = true
			end
			panel.Frame.Visible = false
			-- Register while the panel is still untouched: UIAnim captures its resting
			-- Position here and returns it there after every open/close. Registering
			-- lazily on first Open would capture whatever the frame happened to be at.
			UIAnim.Register(panel.Frame)
			-- The Store ships a hand-authored content entrance that is better than the
			-- generic cascade AND drives the same per-card UIScale, so it would animate
			-- twice (StoreController.playEntrance). Opt it out here rather than in that
			-- controller, so "which panel animates how" is answered in the one place
			-- that owns panel visibility.
			if OWN_ENTRANCE[name] then
				UIAnim.NoStagger(panel.Frame)
			end
			panels[name] = panel.Frame
			table.insert(managed, panel.Frame)
		else
			warn(("[HUDController] panel '%s' not found in PlayerGui — its button will do nothing"):format(name))
		end
	end

	-- NOTE: hud.Enabled is owned by LoadingHandler (ReplicatedFirst) — it hides
	-- every other ScreenGui until the loading screen is actually ready to hand
	-- off, then reveals them all together. Don't force it here.

	local function openOnly(target: Instance?)
		local anyClosed = false
		local opened = false

		-- Open the incoming panel BEFORE closing the outgoing one. UIAnim drops the
		-- blur/dim the moment nothing is open, so closing first would fade the
		-- backdrop out and straight back in on every panel-to-panel switch.
		if target and target:IsA("GuiObject") and not isVisible(target) then
			UIAnim.Open(target)
			opened = true
		end

		for _, f in ipairs(managed) do
			if f ~= target and isVisible(f) then
				UIAnim.Close(f)
				anyClosed = true
			end
		end

		if opened then
			Sfx.Play("ShopOpenSfx")
		elseif anyClosed then
			Sfx.Play("CloseSfx")
		end
	end

	local function toggle(target: Instance?)
		if not target then return end
		if isVisible(target) then
			hidePanel(target)
			Sfx.Play("CloseSfx")
		else
			openOnly(target)
		end
	end

	-- Public: the ONE way any other controller opens/closes a panel. Panel
	-- visibility lives here so two controllers can never fight over it — a
	-- controller that wants its panel shown asks by name and gets the exclusive
	-- open (and the sfx/pop) for free.
	HUDController.OpenPanel = function(_, name: string)
		local frame = panels[name]
		if not frame then
			warn(("[HUDController] OpenPanel('%s') — no such panel"):format(name))
			return false
		end
		openOnly(frame)
		return true
	end

	HUDController.ClosePanel = function(_, name: string)
		local frame = panels[name]
		if not frame then return false end
		if isVisible(frame) then
			hidePanel(frame)
			Sfx.Play("CloseSfx")
		end
		return true
	end

	HUDController.CloseAllPanels = function(_)
		openOnly(nil)
	end

	HUDController.IsPanelOpen = function(_, name: string): boolean
		return isVisible(panels[name])
	end

	-- Open the Store and scroll to a named section ("GroupRewards",
	-- "Gamepasses", …). The Store's body is a stack of ScrollingFrames under
	-- Frame.Content, so the section could be in any of them — find it, then
	-- scroll ITS scroller. Re-applied a few frames to win against the open
	-- tween/layout settling.
	local function openStoreScrolledTo(sectionName: string)
		local sf = panels["Store"]
		if not sf then return end
		if not isVisible(sf) then
			openOnly(sf)
		end
		task.spawn(function()
			local content = sf:FindFirstChild("Content")
			local section = content and content:FindFirstChild(sectionName, true)
			if not (section and section:IsA("GuiObject")) then
				warn(("[HUDController] Store section '%s' not found"):format(sectionName))
				return
			end
			-- The scroller is whichever ScrollingFrame ancestor actually holds it.
			local scroller: ScrollingFrame? = nil
			local node: Instance? = section.Parent
			while node and node ~= sf do
				if node:IsA("ScrollingFrame") then
					scroller = node
					break
				end
				node = node.Parent
			end
			if not scroller then return end

			-- Let the panel's open tween and the layout settle FIRST, holding the
			-- scroller at the top, then travel to the section as one smooth ride.
			--
			-- This used to snap CanvasPosition every frame for eight frames, which is a
			-- correct way to win the race with the layout and a terrible thing to watch:
			-- the store appeared already scrolled into its middle, so a player sent here
			-- from a world prompt had no idea the list continued above them. Measuring on
			-- every settle frame and only MOVING at the end keeps the accuracy and buys
			-- the context back.
			local targetY = 0
			for _ = 1, 8 do
				task.wait()
				targetY = math.max(0, (section.AbsolutePosition.Y - scroller.AbsolutePosition.Y) + scroller.CanvasPosition.Y)
			end
			if targetY <= 1 then return end
			TweenService:Create(scroller, SCROLL_EASE, { CanvasPosition = Vector2.new(0, targetY) }):Play()
		end)
	end
	-- Public: let other controllers open the Store jumped to a section.
	HUDController.OpenStoreSection = function(_, name: string)
		openStoreScrolledTo(name)
	end

	-- Monetization funnel: the server fires OpenCashStore when a buy fails for lack of
	-- currency — pop the Robux store straight away so the player can top up.
	OpenCashStorePacket.OnClientEvent:Connect(function()
		-- "Bananas" is the currency-pack section's instance name in the Store kit.
		openStoreScrolledTo("Bananas")
	end)

	local leftButtons = shallow(hud, "LeftButtons")

	local function navButton(parent: Instance?, name: string, fn: () -> ())
		local btn = rfind(parent, name) or rfind(hud, name)
		if not btn then
			warn(("[HUDController] nav button '%s' not found in the HUD"):format(name))
			return
		end
		connectButton(btn, fn)
	end

	navButton(leftButtons, "ButtonStore", function()
		toggle(panels["Store"])
	end)

	-- Every panel's Header.ButtonExit closes it. Wired for ALL panels, including the
	-- ones with no nav button — those are opened by their own controllers, and an
	-- unwired X there means a panel the player is stuck inside.
	for name, frame in pairs(panels) do
		-- The two kits name the X differently: "ButtonExit" in the shop kit,
		-- "Close" in the HUD.Center set. Accept either, or a centre panel opens
		-- with no way out.
		local exit = rfind(frame, "ButtonExit") or rfind(frame, "Close")
		if not exit then
			-- Loud, not silent: an unwired exit means an un-closable panel.
			warn(("[HUDController] ButtonExit not found for panel '%s' — it cannot be closed from its X"):format(name))
		else
			connectButton(exit, function()
				-- Guarded: a second X press while the close tween is still playing
				-- would otherwise re-trigger the sound over itself.
				if not isVisible(frame) then return end
				hidePanel(frame)
				Sfx.Play("CloseSfx")
			end)
		end
	end
end

return HUDController
