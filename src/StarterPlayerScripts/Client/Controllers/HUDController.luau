--!strict
--[[
	HUDController (client) — ported onto the ModuleLoader framework (NOT Knit).
	-------------------------------------------------------------------------
	Owns popup panel open/close + nav buttons — the SINGLE owner of panel
	visibility, so no two controllers can fight over the same frame.

	Each popup is its own ScreenGui with a uniform shell (see UIKit.Panel):
	    <Panel>.Frame.Header.ButtonExit + <Panel>.Frame.Content
	Registered panels: Store, ItemShop, Decorations, DailyRewards, OfflineEarnings,
	Settings, Donations.

	* Nav buttons toggle their panel; opening one closes every other.
	    LeftButtons: ButtonStore
	    TopButtons:  ButtonShop -> walk to the shop stall, open ItemShop
	    TopButtons:  ButtonDecor -> walk to the decor stall, open Decorations
	    TopButtons:  ButtonPark -> teleport home (no panel)
	* Every panel's Header.ButtonExit closes it, INCLUDING the ones with no nav
	  button — those are opened by their own controllers, and an unwired X there
	  would trap the player inside.
	* Other controllers open panels through HUDController:OpenPanel(name) /
	  ClosePanel / CloseAllPanels / IsPanelOpen. Don't set .Visible directly.

	Does NOT touch HUD.Enabled or Loading.Enabled — LoadingHandler (ReplicatedFirst)
	owns that handoff exclusively so there's a single source of truth for when the
	loading screen goes away and the HUD/panels reveal.
--]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
local Maps = require(ReplicatedStorage.Shared.Util.Maps)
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
local GoToShopPacket = Packet("GoToShop")
local GoToShopAtPacket = Packet("GoToShopAt")
local GoToPlotPacket = Packet("GoToPlot")
local GoToPlotAtPacket = Packet("GoToPlotAt")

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

-- (The client-side shop resolver that used to live here is gone: the server owns
-- destination resolution now — see PlotService:TeleportToShop — and the shared lookup
-- is Maps.ShopEntrancePart / Maps.ShopTeleportPad for anyone who still needs it.)

-- How long after the button press a GoToShopAt reply is still worth acting on.
--
-- WIDENED 1.0 -> 5.0 (2026-08-24), matching PLOT_TELEPORT_GRACE and for the same reason.
-- The server round trip is now only reached when the client could NOT resolve the shop
-- itself (see teleportToShopLocally) — i.e. the zone hasn't replicated yet. On that path
-- the teleport IS the action the player asked for, so throwing it away because the reply
-- took 2s just makes the button dead. Measured Studio replies were 2.0-4.4s and every
-- single one was being discarded by the old 1.0s window.
--
-- This does NOT re-introduce the "yanked long after pressing" problem the 1.0s guarded
-- against: PANEL_FALLBACK_DELAY still shows the panel at ~1s, and the reply handler skips
-- re-opening it when the fallback already ran (`wasHandled`). So a late reply moves the
-- player and nothing else.
local SHOP_TELEPORT_GRACE = 5.0

-- If no usable reply arrives, the panel opens where the player stands after this delay,
-- so a silent or failed server can never leave the button doing nothing. When both
-- fire, the reply handler's `handled` claim stops the panel opening twice.
local PANEL_FALLBACK_DELAY = 1.05

-- The last shop request awaiting a GoToShopAt reply, or nil. Keyed to the SHOP, so a
-- reply for a shop the player has since moved on from is dropped. `handled` is the reply
-- handler's claim on the panel decision, which the fallback timer respects.
type ShopRequest = { shop: string, at: number, handled: boolean }
local pendingShopTeleport: ShopRequest? = nil

-- Same idea for the Park button, but there's no panel: the teleport IS the whole action.
-- The bound only stops a reply that crossed a disconnect from yanking the player later.
local PLOT_TELEPORT_GRACE = 5.0
local pendingPlotTeleport: number? = nil

-- Shop role keys (resolved to stalls by Maps via GameConfig.Shops.Models / the ShopRole
-- attribute) -> the panel each stall opens.
local SHOP_PANELS: { [string]: string } = {
	RideShop = "ItemShop",
	DecorShop = "Decorations",
}

local function openShopPanel(shopName: string): boolean
	local panelName = SHOP_PANELS[shopName]
	local openPanel = (HUDController :: any).OpenPanel
	if not (panelName and typeof(openPanel) == "function") then return false end
	return openPanel(HUDController, panelName) == true
end

--[[
	FAST PATH — resolve the shop on the CLIENT and teleport immediately, no packet.

	The button used to ALWAYS round-trip the server (fire GoToShop, wait for GoToShopAt).
	Measured in Studio that reply came back 2.0-4.4s after the press, past
	SHOP_TELEPORT_GRACE, so the client threw the teleport away and the button just
	opened a panel where you stood:
	    [ShopTP][client] dropping late teleport (4.42s > 1.00s grace) — staying put
	The server was never slow (it logs resolve+reply back-to-back) — the latency is in
	getting the round trip through a busy client: Packet flushes on Heartbeat, so any
	client-side hitch delays BOTH legs, and its rate limiter drops events outright once a
	burst of presses passes ~8KB/s.

	There is no reason to ask. Shop lookup is tag-based now, tags replicate, and the shop
	models are pinned PersistentPerPlayer (PlotService:_setDockPersistence) so they are
	always present on the client — if GetTagged finds the zone, it IS streamed in, which
	is exactly the precondition for teleporting onto it. The client owns its character,
	so this is instant and immune to hitches, batching and rate limits.

	The server path below is kept for the one case this can't cover: the zone genuinely
	not being replicated yet (very early join, before the pin lands).
]]
local function teleportToShopLocally(shopName: string): boolean
	local char = player.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	if not (hrp and hrp:IsA("BasePart")) then return false end

	local ok, part = pcall(function() return Maps.ShopEntrancePart(nil, shopName) end)
	if not (ok and part and part:IsA("BasePart")) then return false end

	-- Same lift the server uses for a zone part: the trigger is tall and centred above
	-- its own floor, so landing on its centre drops the player several studs.
	local at = part.Position + Vector3.new(0, 3 - (part.Size.Y / 2), 0)
	hrp.CFrame = CFrame.new(at)

	-- Belt and braces, OFF the teleport path (RequestStreamAroundAsync yields up to 5s —
	-- awaiting it here would reintroduce exactly the delay we just removed). We already
	-- know the zone is replicated; this is only to pull in loose scenery around it.
	if Workspace.StreamingEnabled then
		task.spawn(function()
			pcall(function() player:RequestStreamAroundAsync(at) end)
		end)
	end

	openShopPanel(shopName)
	return true
end

local function teleportToShop(shopName: string)
	if teleportToShopLocally(shopName) then
		print(("[ShopTP][client] resolved '%s' locally — teleported instantly, no round trip")
			:format(shopName))
		-- Retire any in-flight request so a late reply can't yank us afterwards.
		local prev = pendingShopTeleport
		if prev then prev.handled = true end
		pendingShopTeleport = nil
		return
	end

	-- Ask the server where to send us; it owns the destination (it always has the whole
	-- world loaded) and its reply decides whether the panel opens — see the notes above.
	print(("[ShopTP][client] '%s' not resolvable locally -> falling back to GoToShop")
		:format(shopName))
	-- Retire the previous press: its fallback timer is still armed, and letting it run
	-- would open the shop the player has already moved on FROM (press Shop then Decor and
	-- the item shop pops up a second after you asked for decor).
	local prev = pendingShopTeleport
	if prev then prev.handled = true end
	local req: ShopRequest = { shop = shopName, at = os.clock(), handled = false }
	pendingShopTeleport = req
	pcall(function() GoToShopPacket:Fire({ shopName = shopName }) end)

	task.delay(PANEL_FALLBACK_DELAY, function()
		if req.handled then return end
		req.handled = true
		print("[ShopTP][client] no usable reply — opening the shop panel where we stand")
		openShopPanel(shopName)
	end)
end

-- Send the player back to their own plot — its authored Spawner pad.
-- NOTE: player.RespawnLocation does NOT replicate to the client (always nil
-- here), and the synthesised PlotSpawn_<userid> pad only exists on legacy plots
-- with no authored Spawner — so resolve our own plot via Maps and use its
-- authored "Spawner" pad (recursively: plot children sit under "Main Stuffs"),
-- mirroring the server's PlotService:GetSpawnCFrame chain.
local function teleportToOwnPlot()
	local char = player.Character
	local hrp = char and char:FindFirstChild("HumanoidRootPart")
	if not (hrp and hrp:IsA("BasePart")) then return end
	local target = nil
	local plot = Maps.FindOwnedPlot(player.UserId)
	if plot then
		-- Preferred: the plot's authored Spawner pad.
		local spawn = plot:FindFirstChild("Spawner", true)
		if spawn and spawn:IsA("BasePart") then
			target = spawn.CFrame * CFrame.new(0, 4, 0)
		end
		-- Legacy: the synthesised spawn pad.
		if not target then
			local found = plot:FindFirstChild("PlotSpawn_" .. player.UserId)
			if found and found:IsA("BasePart") then
				target = found.CFrame * CFrame.new(0, 4, 0)
			end
		end
		-- Last resort: above the plot pivot so the button always works. (The `Boat` child
		-- is from an older plot template; the lookup is left in only
		-- because it costs nothing and an old plot would still resolve.)
		if not target then
			local boat = plot:FindFirstChild("Boat")
			local ok, pivot = pcall(function()
				return ((boat or plot) :: any):GetPivot()
			end)
			if ok and pivot then
				target = pivot * CFrame.new(0, 10, 0)
			end
		end
	end
	if not target then
		-- Our plot hasn't replicated to THIS client yet — normal right after a join or a
		-- since StreamingEnabled means FindOwnedPlot can only see what's streamed in.
		-- This used to warn and give up, so the button did nothing exactly when a player is
		-- most likely to press it. Ask the server instead: it always has the plot and
		-- answers with the spawn position (GoToPlotAt below does the move).
		pendingPlotTeleport = os.clock()
		pcall(function() GoToPlotPacket:Fire({}) end)
		return
	end
	-- Teleport FIRST, stream after. RequestStreamAroundAsync YIELDS (up to ~5s), and
	-- awaiting it here made ButtonPark feel as laggy as the shop button did — the move
	-- was blocked on a streaming request for ground we had already resolved locally,
	-- which by definition means it is already replicated to us. The spawned request is
	-- just belt and braces for loose scenery nearby.
	;(hrp :: BasePart).CFrame = target
	if Workspace.StreamingEnabled then
		task.spawn(function()
			pcall(function() player:RequestStreamAroundAsync(target.Position) end)
		end)
	end
	Sfx.Play("CloseSfx")
end

function HUDController:Init() end

function HUDController:Start()
	local playerGui = player:WaitForChild("PlayerGui", 30) :: Instance?
	if not playerGui then
		warn("[HUDController] PlayerGui not found")
		return
	end

	local hud = playerGui:WaitForChild("HUD", 30)

	-- ── Panel registry ──────────────────────────────────────────────────────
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
		"Store", "ItemShop", "Decorations", "DailyRewards", "OfflineEarnings",
		"Settings", "Donations",
	}

	-- Panels whose own controller already animates their content in — see the
	-- UIAnim.NoStagger call below.
	local OWN_ENTRANCE = {
		Store = true,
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
			-- Two panels ship a hand-authored content entrance that is better than the
			-- generic cascade AND drives the same per-card UIScale, so they'd animate
			-- twice: the Store deals its cards in (StoreController.playEntrance) and
			-- the Starter Pack pops its reward slots (playRewardsIntro). Opt them out
			-- here rather than in those controllers, so the whole "which panel animates
			-- how" question is answered in the one place that owns panel visibility.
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
			-- from a plot prompt had no idea the list continued above them. Measuring on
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
	-- Public: let other controllers (e.g. the Group Rewards plot prompt) open the
	-- Store jumped to a section.
	HUDController.OpenStoreSection = function(_, name: string)
		openStoreScrolledTo(name)
	end

	-- Monetization funnel: the server fires OpenCashStore when a buy fails for lack
	-- of cash — pop the Robux store straight away so the player can top up. Resolved
	-- fresh in the handler so it works even if the Store ScreenGui loaded after Start.
	do
		local ok, Packet = pcall(function()
			require(ReplicatedStorage.Shared.PacketSync)
			return require(ReplicatedStorage.Packages.Packet)
		end)
		if ok and Packet then
			local OpenCashStorePacket = Packet("OpenCashStore", Packet.Any)
			OpenCashStorePacket.OnClientEvent:Connect(function()
				-- Came from a failed "can't afford" buy → jump straight to the cash packs.
				-- "Bananas" is the section's instance name in the Store kit.
				openStoreScrolledTo("Bananas")
			end)
		end
	end

	-- Shop walk-to buttons: the server resolves + pre-streams the shop, then replies here
	-- with the position; we do the teleport since we own our character (instant, no
	-- network-ownership fight).
	GoToShopAtPacket.OnClientEvent:Connect(function(data)
		if type(data) ~= "table" or type(data.x) ~= "number" then
			warn("[ShopTP][client] bad GoToShopAt payload")
			return
		end

		-- Drop a stale reply, bounded by SHOP_TELEPORT_GRACE (5s — see the note there).
		-- The server answers immediately these days (it streams AFTER replying), so a
		-- long wait means the round trip itself was slow on a busy client, and this path
		-- only runs when we could not resolve the shop locally — so a late-but-arrived
		-- teleport is still the thing the player asked for. Only truly ancient replies
		-- (a reply that crossed a disconnect) get dropped now.
		local pending = pendingShopTeleport
		if not pending then
			print("[ShopTP][client] ignoring unsolicited GoToShopAt")
			return
		end
		-- A reply for a DIFFERENT shop than the last press = superseded request. Leave
		-- pendingShopTeleport armed for the reply that IS coming for the new shop.
		-- (Old servers don't echo `shop` — treat a missing echo as a match.)
		if type(data.shop) == "string" and data.shop ~= pending.shop then
			print(("[ShopTP][client] dropping superseded teleport to '%s' (now waiting on '%s')")
				:format(data.shop, pending.shop))
			return
		end
		pendingShopTeleport = nil
		local waited = os.clock() - pending.at
		if waited > SHOP_TELEPORT_GRACE then
			-- Too late to move them. The fallback timer has already shown the panel where
			-- they stand (it fires just past this same window), so there's nothing to do.
			print(("[ShopTP][client] dropping late teleport (%.2fs > %.2fs grace) — staying put")
				:format(waited, SHOP_TELEPORT_GRACE))
			return
		end

		-- Claim the decision before doing anything, so the fallback timer stands down.
		local toPad = data.pad == true
		local wasHandled = pending.handled
		pending.handled = true

		local char = player.Character
		local hrp = char and char:FindFirstChild("HumanoidRootPart")
		if hrp and hrp:IsA("BasePart") then
			print(("[ShopTP][client] teleporting to %s (%.1f, %.1f, %.1f) after %.2fs")
				:format(toPad and "arrival pad" or "shop zone", data.x, data.y, data.z, waited))
			local at = Vector3.new(data.x, data.y, data.z)
			local target = CFrame.new(at)
			-- Turn to face the shop when the server told us where it is. Flattened to the
			-- player's own height on purpose: a lookAt at a shop sitting higher or lower
			-- would tip the whole character over. Without this we land on the identity
			-- rotation, which faces back out away from the stalls.
			if type(data.lookX) == "number" and type(data.lookZ) == "number" then
				local look = Vector3.new(data.lookX, at.Y, data.lookZ)
				if (look - at).Magnitude > 0.5 then target = CFrame.lookAt(at, look) end
			end
			hrp.CFrame = target
			-- Movement feedback in place of the panel's open sound (mirrors ButtonPark).
			if toPad then Sfx.Play("CloseSfx") end
		else
			warn("[ShopTP][client] no HumanoidRootPart to teleport")
		end

		if not wasHandled then
			openShopPanel(pending.shop)
		end
	end)

	-- ButtonPark fallback: fired only when we couldn't find our own plot locally. The
	-- server resolves the spawn pad and replies with the position; we do the move.
	GoToPlotAtPacket.OnClientEvent:Connect(function(data)
		if type(data) ~= "table" or type(data.x) ~= "number" then return end
		local pressedAt = pendingPlotTeleport
		if not pressedAt then return end -- unsolicited
		pendingPlotTeleport = nil
		if os.clock() - pressedAt > PLOT_TELEPORT_GRACE then return end

		local char = player.Character
		local hrp = char and char:FindFirstChild("HumanoidRootPart")
		if not (hrp and hrp:IsA("BasePart")) then return end
		local target = CFrame.new(data.x, data.y, data.z)
		-- The plot is by definition somewhere we haven't streamed in (that's why we asked
		-- the server at all), so pull it in before landing on it — otherwise the character
		-- arrives over nothing and falls.
		if Workspace.StreamingEnabled then
			pcall(function() player:RequestStreamAroundAsync(target.Position) end)
		end
		;(hrp :: BasePart).CFrame = target
		Sfx.Play("CloseSfx")
	end)

	local topButtons = shallow(hud, "TopButtons")
	local leftButtons = shallow(hud, "LeftButtons")

	-- ── Nav ─────────────────────────────────────────────────────────────────
	-- The three TopButtons are TRAVEL, not menus: Shop and Decor walk the player to the
	-- physical stall (then open its panel), Park sends them home to their plot. Maps
	-- resolves the stalls by TAG (ShopModel / ShopZone + a ShopRole attribute), so if the
	-- teleport breaks, check those tags first; don't "fix" it by reverting to toggle().
	--
	-- Store (LeftButtons) stays a menu — it has no building.
	local function navButton(parent: Instance?, name: string, fn: () -> ())
		local btn = rfind(parent, name) or rfind(hud, name)
		if not btn then
			warn(("[HUDController] nav button '%s' not found in the HUD"):format(name))
			return
		end
		connectButton(btn, fn)
	end

	-- Role keys, NOT model names: Maps maps RideShop -> RedShop / DecorShop ->
	-- PinkShop via GameConfig.Shops.Models (also via the ShopRole attribute authored
	-- on each stall, which wins). Don't pass "RedShop" here.
	navButton(topButtons, "ButtonShop", function()
		teleportToShop("RideShop")
	end)
	navButton(topButtons, "ButtonDecor", function()
		teleportToShop("DecorShop")
	end)
	-- ButtonPark = "take me back to my park". No panel — it's purely a teleport home.
	navButton(topButtons, "ButtonPark", function()
		teleportToOwnPlot()
	end)
	navButton(leftButtons, "ButtonStore", function()
		toggle(panels["Store"])
	end)
	-- ── Exits ───────────────────────────────────────────────────────────────
	-- Every panel's Header.ButtonExit closes it. Wired for ALL panels, including
	-- the ones with no nav button (DailyRewards, OfflineEarnings, Settings,
	-- Donations) — those are opened by their own controllers, and an unwired X
	-- there means a panel the player is stuck inside.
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
