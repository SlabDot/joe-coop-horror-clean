--!strict
--[[
	Owns popup panel open/close — the SINGLE owner of panel visibility, so
	no two controllers can fight over the same frame.

	A popup is either its own ScreenGui with the kit shell (<Panel>.Frame.Header.ButtonExit +
	<Panel>.Frame.Content) or a Frame under the in-match Main ScreenGui. UIKit.Panel resolves
	both, so this file does not care which a place authored.

	* Opening one panel closes every other.
	* Every panel's Header.ButtonExit closes it, so a panel its own controller opened
	  can always be left.
	* Other controllers open panels through HUDController:OpenPanel(name) / ClosePanel /
	  TogglePanel / CloseAllPanels / IsPanelOpen. Don't set .Visible directly.

	Does NOT touch HUD.Enabled or Loading.Enabled — LoadingHandler (ReplicatedFirst) owns
	that handoff exclusively.
--]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local UIKit = require(ReplicatedStorage.Shared.Util.UIKit)
-- Panel open/close motion + the blur/dim backdrop. HUDController still owns WHICH
-- panel is visible; UIAnim owns HOW it gets there. See UIAnim's header.
local UIAnim = require(script.Parent:WaitForChild("UIAnim"))

local Sfx = require(ReplicatedStorage.Shared.Util.Sfx)

local player = Players.LocalPlayer

local HUDController = {}

local locked = false

local function rfind(root: Instance?, name: string): Instance?
	if not root then return nil end
	return root:FindFirstChild(name, true)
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
-- dying panel open, so a re-open would skip a beat.
local function isVisible(frame: Instance?): boolean
	return frame ~= nil and frame:IsA("GuiObject") and UIAnim.IsOpen(frame :: GuiObject)
end

local function connectButton(inst: Instance?, fn: () -> ())
	-- The in-match kit wraps its X in a Frame and keeps the GuiButton inside it.
	if inst and not inst:IsA("GuiButton") then
		inst = inst:FindFirstChildWhichIsA("GuiButton") or inst
	end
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

	playerGui:WaitForChild("HUD", 30)

	-- We WAIT for each one: they replicate with StarterGui and can land after this Start on a
	-- slow join. A one-shot FindFirstChild then resolved to nil and no ButtonExit got wired,
	-- so a panel opened by anything else couldn't be closed.
	-- Registering a panel here is what makes it exclusive: opening any of them closes the rest.
	-- HUD chrome does not belong here — the hotbar, the hunger bar and the spectate strip are
	-- worn for a whole round, not opened, so their own controllers own them.
	local PANEL_NAMES = {
		"Settings",
		"Inventory",
		"Crafting",
	}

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

	-- Public: the ONE way any other controller opens/closes a panel. Panel
	-- visibility lives here so two controllers can never fight over it — a
	-- controller that wants its panel shown asks by name and gets the exclusive
	-- open (and the sfx/pop) for free.
	HUDController.OpenPanel = function(_, name: string)
		if locked then
			return false
		end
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

	HUDController.TogglePanel = function(_, name: string): boolean
		if isVisible(panels[name]) then
			return HUDController:ClosePanel(name)
		end
		return HUDController:OpenPanel(name)
	end

	HUDController.IsPanelOpen = function(_, name: string): boolean
		return isVisible(panels[name])
	end

	-- Held by whatever is modal — the end-of-round screen — so a button press behind it
	-- cannot open a panel underneath the thing covering the screen.
	HUDController.SetPanelsLocked = function(_, isLocked: boolean)
		locked = isLocked
		if isLocked then
			openOnly(nil)
		end
	end

	-- The in-match kit opens panels from its own button strip: a wrapper in Main.Left named
	-- after the panel. A panel added to PANEL_NAMES gets its button wired here.
	local main = playerGui:FindFirstChild("Main")
	local left = main and main:FindFirstChild("Left")

	local function wireOpener(opener: Instance)
		if not panels[opener.Name] or opener:GetAttribute("OpenerWired") then
			return
		end
		opener:SetAttribute("OpenerWired", true)
		local name = opener.Name
		connectButton(opener, function()
			HUDController:TogglePanel(name)
		end)
	end

	if left then
		for _, child in ipairs(left:GetChildren()) do
			wireOpener(child)
		end
		-- A wrapper can arrive after this Start — CraftingController clones one when the strip
		-- is missing it — and an opener that binds late beats one that never binds.
		left.ChildAdded:Connect(wireOpener)
	end

	-- Every panel's Header.ButtonExit closes it: the panels are opened by their own
	-- controllers, and an unwired X there means a panel the player is stuck inside.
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
