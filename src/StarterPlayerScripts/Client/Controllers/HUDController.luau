--!strict
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local RoundView = require(ReplicatedStorage.Shared.Util.RoundView)
local UIKit = require(ReplicatedStorage.Shared.Util.UIKit)
local UIAnim = require(script.Parent:WaitForChild("UIAnim"))

local Sfx = require(ReplicatedStorage.Shared.Util.Sfx)

local RoundState = Packet("RoundState")

local MATCH_ONLY_PANELS = { "Crafting", "Inventory" }
local LOBBY_ONLY_PANELS = { "Shop", "Classes", "Quests" }

local player = Players.LocalPlayer

local HUDController = {}

local locked = false

local function rfind(root: Instance?, name: string): Instance?
	if not root then return nil end
	return root:FindFirstChild(name, true)
end

-- Never set .Visible = false on a panel directly: it snaps away mid-tween and leaves the blur up behind nothing.
local function hidePanel(frame: Instance?)
	if frame and frame:IsA("GuiObject") then
		UIAnim.Close(frame)
	end
end

-- A closing panel stays Visible while it drops away, so .Visible alone would call it open.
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

	-- Registering a panel here makes it exclusive. Chrome worn for a whole round (hotbar, hunger bar,
	-- spectate strip) is not a panel; its own controller owns it.
	local PANEL_NAMES = {
		"Settings",
		"Inventory",
		"Crafting",
		"Quests",
		"Shop",
		"Classes",
		"GameInfo",
	}

	local panels: { [string]: GuiObject } = {}
	local managed: { GuiObject } = {}

	for _, name in ipairs(PANEL_NAMES) do
		local panel = UIKit.Panel(playerGui, name, 10)
		if panel then
			-- Only a panel's OWN ScreenGui: HUD.Enabled belongs to LoadingHandler, and flipping it
			-- would punch the HUD through the loading screen.
			if panel.Gui and panel.Gui.Name == name then
				(panel.Gui :: any).Enabled = true
			end
			panel.Frame.Visible = false
			-- Register while untouched: UIAnim captures the resting Position here.
			UIAnim.Register(panel.Frame)
			panels[name] = panel.Frame
			table.insert(managed, panel.Frame)
		else
			warn(("[HUDController] panel '%s' not found in PlayerGui — its button will do nothing"):format(name))
		end
	end

	local function openOnly(target: Instance?)
		local anyClosed = false
		local opened = false

		-- Open the incoming panel BEFORE closing the outgoing one. UIAnim drops the
		-- blur/dim the moment nothing is open, so closing first would fade the
		-- backdrop out and straight back in on every panel-to-panel switch.
		if target and target:IsA("GuiObject") and not isVisible(target) then
			UIAnim.Open(target, { backdrop = target:GetAttribute("NoBackdrop") ~= true })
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

	-- The only way other controllers open/close a panel, so no two can fight over one.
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

	HUDController.ArePanelsLocked = function(_): boolean
		return locked
	end

	-- Held by whatever is modal — the end-of-round screen — so a button press behind it
	-- cannot open a panel underneath the thing covering the screen.
	HUDController.SetPanelsLocked = function(_, isLocked: boolean)
		locked = isLocked
		if isLocked then
			openOnly(nil)
		end
	end

	-- Panels open from a button strip: a wrapper in Main.Left (in a match) or Lobby.Buttons named
	-- after the panel. A panel added to PANEL_NAMES gets its button wired here.
	local main = playerGui:FindFirstChild("Main")
	local left = main and main:FindFirstChild("Left")
	local lobbyGui = playerGui:FindFirstChild("Lobby")
	local lobby = lobbyGui and lobbyGui:FindFirstChild("Buttons")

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

	for _, strip: Instance? in { left, lobby } do
		if not strip then
			continue
		end
		for _, child in ipairs(strip:GetChildren()) do
			wireOpener(child)
		end
		-- A wrapper can arrive after this Start.
		strip.ChildAdded:Connect(wireOpener)
	end

	local inMatchNow = false
	local railsHidden = false

	local function showRails()
		if left and left:IsA("GuiObject") then
			left.Visible = inMatchNow and not railsHidden
		end
		if lobby and lobby:IsA("GuiObject") then
			lobby.Visible = not inMatchNow and not railsHidden
		end
	end

	-- For full-screen views (the Classes stage) that want the button strips out of the shot.
	HUDController.SetRailsHidden = function(_, hidden: boolean)
		railsHidden = hidden
		showRails()
	end

	local function setInMatch(inMatch: boolean)
		local changed = inMatch ~= inMatchNow
		inMatchNow = inMatch
		showRails()
		-- Only on a real change: LoadingHandler owns Enabled until the loading screen is gone.
		if changed and lobbyGui and lobbyGui:IsA("ScreenGui") then
			lobbyGui.Enabled = not inMatch
		end
		for _, name in if inMatch then LOBBY_ONLY_PANELS else MATCH_ONLY_PANELS do
			if isVisible(panels[name]) then
				hidePanel(panels[name])
			end
		end
	end
	setInMatch(false)
	local inRound = false
	local function refreshInMatch()
		setInMatch(inRound or player:GetAttribute("TutorialActive") == true)
	end
	player:GetAttributeChangedSignal("TutorialActive"):Connect(refreshInMatch)
	RoundState.OnClientEvent:Connect(function(data: any)
		if type(data) == "table" then
			inRound = RoundView.InMatch(data, player.UserId)
			refreshInMatch()
		end
	end)

	for name, frame in pairs(panels) do
		-- The two kits name the X differently.
		local exit = rfind(frame, "ButtonExit") or rfind(frame, "Close")
		if not exit then
			warn(("[HUDController] ButtonExit not found for panel '%s' — it cannot be closed from its X"):format(name))
		else
			connectButton(exit, function()
				-- A second press during the close tween would replay the sound.
				if not isVisible(frame) then return end
				hidePanel(frame)
				Sfx.Play("CloseSfx")
			end)
		end
	end
end

return HUDController
