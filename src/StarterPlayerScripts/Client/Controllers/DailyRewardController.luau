--!strict
--[[
	DailyRewardController.luau — ModuleLoader framework (NOT Knit).
	-------------------------------------------------------------------------
	Drives PlayerGui.DailyRewards (authored in the place file).

	Panel tree (Day1..Day6 live under the "Day1-6" grid, Day7 is a direct child
	of the Frame):
		Day<n>
		  ├─ Day          TextLabel   — "DAY n"
		  ├─ PrizeImage   ImageLabel  — reward icon
		  ├─ TextLabel    TextLabel   — reward description
		  └─ ButtonClaim  ImageButton — its TextLabel is the claim-state readout
		                                ("CLAIM"/"CLAIMED"/timer/"LOCKED")
		Day7 authors TWO claim buttons, "ButtonClaim(Green)" and
		"ButtonClaim(Grey)", instead of recolouring one — we take the green and
		hide the grey, since refreshPanel already tints by state.

	Header.ButtonExit is wired by HUDController, which owns panel visibility.

	Reward content (icons/amounts/items) comes from the shared
	ReplicatedStorage.Shared.Config.DailyRewardsConfig (server grants from the same file).
	Streak/claim state comes from the server via DailyRewardUpdate.

	Packets (already registered, do NOT add):
		DailyRewardUpdate      server -> client
		ClaimDailyReward       client -> server
		RequestDailyRewardData client -> server
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Format = require(ReplicatedStorage.Shared.Util.Format)
local Abbreviate = require(ReplicatedStorage.Shared.Abbreviate)
local DailyRewardsConfig = require(ReplicatedStorage.Shared.Config.DailyRewardsConfig)
local UIKit = require(ReplicatedStorage.Shared.Util.UIKit)

local DailyRewardUpdatePacket = Packet("DailyRewardUpdate", Packet.Any)
local ClaimDailyRewardPacket = Packet("ClaimDailyReward", Packet.Any)
local RequestDailyRewardDataPacket = Packet("RequestDailyRewardData", Packet.Any)

local player = Players.LocalPlayer
local TOTAL_DAYS = DailyRewardsConfig.TotalDays or 7

local DailyRewardController = {}

-- ── State ─────────────────────────────────────────────────────────────────────

local rewardData: any = nil
local panel: Instance? = nil      -- DailyRewards frame if present
local cards: { [number]: any } = {} -- [day] = { card, claimBtn, claimLabel, ... }
local isClaiming = false
local autoOpened = false
local localTimeRemaining = 0      -- live-ticked mirror of rewardData.TimeRemaining

-- ── Helpers ───────────────────────────────────────────────────────────────────


-- ── Card population (static content, once) ─────────────────────────────────────

-- Card anatomy (DailyRewards.Frame.Day1-6.Day<n>, and Day7 as a direct child):
--     Day          TextLabel   "DAY 3"
--     TextLabel    TextLabel   the reward description ("500K Cash" / item name)
--     PrizeImage   ImageLabel  reward icon
--     ButtonClaim  ImageButton with its own TextLabel = the claim state readout
--                  (Day7 authors TWO: "ButtonClaim(Green)" and "ButtonClaim(Grey)")
--[[
	The panel exists in TWO authored kits and the node names differ in every slot.
	The original shop-kit names are on the left, the "Swift" centre set (which is
	where DailyRewards lives as of 2026-08-24, under HUD.Center) on the right:

	    Day1-6      -> "DAY 1-6 Holder"      Day<n>      -> DAY<n>
	    Day         -> DAY                   ButtonClaim -> CLAIM
	    TextLabel   -> "ADD DESCRIPTION HERE" PrizeImage -> "ADD VECTOR HERE"
	                                          (plus an AMOUNT label, new)

	Rather than rename the artist's nodes (they get re-imported), accept both. A
	panel move like this one silently turned the whole feature headless before.
]]
local function pick(parent: Instance?, names: { string }): Instance?
	if not parent then return nil end
	for _, n in ipairs(names) do
		local hit = parent:FindFirstChild(n)
		if hit then return hit end
	end
	return nil
end

local function populateCard(day: number, entry: any)
	local d = DailyRewardsConfig.Days[day]
	if not d then return end
	local card = entry.card

	UIKit.SetText(pick(card, { "Day", "DAY" }), "DAY " .. day)

	-- Cash days build the label from the resolved value ("500K Cash"); other days keep
	-- their authored name.
	local desc = pick(card, { "TextLabel", "ADD DESCRIPTION HERE" })
	if desc and desc:IsA("TextLabel") then
		local cash = DailyRewardsConfig.CashFor(day)
		UIKit.SetText(desc, (cash > 0) and (Abbreviate.Format(cash) .. " Cash") or (d.Name or ""))
		-- Tint by rarity. The label carries a UIGradient that overrides TextColor3
		-- visually, so set both — on the FRONT layer, which is the one you see.
		local col = DailyRewardsConfig.RarityColors[d.Rarity or ""]
		if col then
			local front = UIKit.FrontLabel(desc)
			if front then
				front.TextColor3 = col
				local grad = front:FindFirstChildWhichIsA("UIGradient")
				if grad then grad.Color = ColorSequence.new(col) end
			end
		end
	end

	local icon = pick(card, { "PrizeImage", "ADD VECTOR HERE" })
	if icon and icon:IsA("ImageLabel") and d.Icon and d.Icon ~= "" then
		icon.Image = d.Icon
	end

	-- The centre kit adds a short AMOUNT line ("+500K" / "x1") next to the icon.
	local amount = card:FindFirstChild("AMOUNT")
	if amount and amount:IsA("TextLabel") then
		local cash = DailyRewardsConfig.CashFor(day)
		UIKit.SetText(amount, (cash > 0) and ("+" .. Abbreviate.Format(cash)) or "x1")
	end
end

-- ── Claim-state refresh (per server update + countdown tick) ────────────────────

local function refreshPanel()
	if not panel or not rewardData then return end
	local streak = rewardData.Streak or 0
	local nextDay = rewardData.NextDay or (streak + 1)
	local canClaim = rewardData.CanClaim == true and rewardData.Completed ~= true

	for day, entry in pairs(cards) do
		local label = entry.claimLabel
		local btn = entry.claimBtn
		local state, active

		if day <= streak then
			state, active = "CLAIMED", false
		elseif day == nextDay and canClaim then
			state, active = "CLAIM", true
		elseif day == nextDay then
			state, active = Format.ClockLong(localTimeRemaining), false
		else
			state, active = "LOCKED", false
		end

		UIKit.SetText(label, state)

		if btn then
			btn.Active = active
			btn.AutoButtonColor = active
			-- Button colors
		
			if day <= streak then
				-- Already claimed
				btn.ImageColor3 = Color3.fromRGB(98, 98, 98) -- Red
				
			elseif day == nextDay  then
				-- Can claim
				btn.ImageColor3 = Color3.fromRGB(255, 255, 255) -- Green


			
			else
				-- Locked / waiting
				btn.ImageColor3 = Color3.fromRGB(132, 130, 130) -- Black
			
			end
		end

		-- Dim already-claimed / locked cards; full-bright for the claimable one.
		if entry.card:IsA("GuiObject") then
			local gui = entry.card
			if gui.ImageTransparency ~= nil then
				gui.ImageTransparency = (day == nextDay) and 0 or (day <= streak and 0.55 or 0.25)
			end
		end
	end
end

local function wirePanel()
	local playerGui = player:FindFirstChild("PlayerGui")
	local resolved = playerGui and UIKit.Panel(playerGui, "DailyRewards", 0)
	if not resolved then
		-- No warn here: the caller retries while PlayerGui is still replicating in
		-- and only warns on final timeout.
		return
	end
	panel = resolved.Frame

	-- The panel is authored Visible=true in the place file (it's meant to be toggled
	-- open, not shown by default) — force it hidden on load so it doesn't sit on
	-- screen the moment PlayerGui loads, on top of whatever else pops up on join
	-- (e.g. Offline Earnings).
	panel.Visible = false

	-- Days 1-6 live under the "Day1-6" grid; Day7 is a direct child of the Frame.
	local grid = pick(panel, { "Day1-6", "DAY 1-6 Holder" })

	for day = 1, TOTAL_DAYS do
		local card = pick(grid, { "Day" .. day, "DAY" .. day })
			or pick(panel, { "Day" .. day, "DAY" .. day })
		if card then
			-- Day7 authors two claim buttons (a green "claimable" and a grey
			-- "locked" variant) instead of recolouring one. Take the green one and
			-- hide the grey — refreshPanel already tints by state.
			local claimBtn = pick(card, { "ButtonClaim", "ButtonClaim(Green)", "CLAIM" })
			local grey = card:FindFirstChild("ButtonClaim(Grey)")
			if grey and grey:IsA("GuiObject") then grey.Visible = false end

			if not (claimBtn and claimBtn:IsA("GuiButton")) then
				claimBtn = card:FindFirstChildWhichIsA("GuiButton", true)
			end
			-- The state readout ("CLAIM" / "CLAIMED" / the countdown). The shop kit
			-- names it "TextLabel"; the centre kit names it "CASH PRICE". Take whatever
			-- TextLabel the button actually has — matching on the name alone left the
			-- button stuck on its authored word forever.
			local claimLabel = claimBtn and (claimBtn:FindFirstChild("TextLabel")
				or claimBtn:FindFirstChildWhichIsA("TextLabel", true))
			local entry = { card = card, claimBtn = claimBtn, claimLabel = claimLabel }
			cards[day] = entry
			populateCard(day, entry)

			if claimBtn and claimBtn:IsA("GuiButton") then
				local thisDay = day
				claimBtn.Activated:Connect(function()
					if isClaiming then return end
					if not rewardData or rewardData.Completed or not rewardData.CanClaim then return end
					if (rewardData.NextDay or (rewardData.Streak + 1)) ~= thisDay then return end
					DailyRewardController:Claim()
				end)
			end
		else
			warn(("[DailyRewardController] Day%d card not found"):format(day))
		end
	end

	-- NOTE: no close-button wiring — HUDController owns Header.ButtonExit.

	refreshPanel()
end

-- ── Public API ────────────────────────────────────────────────────────────────

function DailyRewardController:GetData()
	return rewardData
end

function DailyRewardController:CanClaim(): boolean
	return rewardData ~= nil and rewardData.CanClaim == true and rewardData.Completed ~= true
end

-- Panel visibility has ONE owner (HUDController), which is also what runs the
-- open/close tween and the blur. Setting `.Visible = true` here — which is what this
-- did — put the panel on screen with no motion, no backdrop, and without telling the
-- HUD, so whatever else was open stayed open underneath it and the next ClosePanel
-- animated out of a state UIAnim had never set up. Fall back to the raw flip only if
-- the HUD hasn't ignited yet.
function DailyRewardController:Open()
	local HUD = Loader.HUDController
	if HUD and typeof(HUD.OpenPanel) == "function" then
		local ok, res = pcall(function() return HUD:OpenPanel("DailyRewards") end)
		if ok and res == true then return end
	end
	if panel and panel:IsA("GuiObject") then panel.Visible = true end
end

function DailyRewardController:Close()
	local HUD = Loader.HUDController
	if HUD and typeof(HUD.ClosePanel) == "function" then
		local ok = pcall(function() HUD:ClosePanel("DailyRewards") end)
		if ok then return end
	end
	if panel and panel:IsA("GuiObject") then panel.Visible = false end
end

-- Asks the HUD, so a panel that is mid-CLOSE reports shut rather than open — a raw
-- `.Visible` read says "open" for the whole 0.18s the panel spends dropping away.
function DailyRewardController:IsOpen(): boolean
	local HUD = Loader.HUDController
	if HUD and typeof(HUD.IsPanelOpen) == "function" then
		local ok, res = pcall(function() return HUD:IsPanelOpen("DailyRewards") end)
		if ok then return res == true end
	end
	return panel ~= nil and panel:IsA("GuiObject") and (panel :: GuiObject).Visible
end

function DailyRewardController:Claim()
	if isClaiming then return end
	if not self:CanClaim() then return end
	isClaiming = true
	ClaimDailyRewardPacket:Fire({})

	-- Reward feedback (nil-guarded).
	local SFXController = Loader.SFXController
	if SFXController and typeof(SFXController.Play) == "function" then
		pcall(function() SFXController:Play("Claim") end)
	end
	local ConfettiController = Loader.ConfettiController
	if ConfettiController and typeof(ConfettiController.Play) == "function" then
		pcall(function() ConfettiController:Play(40) end)
	end

	task.delay(2, function()
		isClaiming = false
	end)
end

-- ── Lifecycle ─────────────────────────────────────────────────────────────────

function DailyRewardController:Init() end

-- This is now the FIRST-TIMER path too, not just the returning-player one. The
-- tutorial used to end on a daily-rewards step that opened the panel and waited for a
-- real claim; that step was cut on 2026-09-02 (a rewards popup is retention, not a
-- lesson in how the park works — see TutorialController's header), so a first-timer
-- reaches this with CanClaim() still true and gets the panel here instead, one beat
-- after the tutorial lets go. Two things it must never stack on top of:
--   1. the tutorial (until it's finished — covers pre-start AND mid-flow)
--   2. the Offline Earnings popup (shows first; this waits for it to close)
-- Both are fail-open with a timeout so a stuck flag can never trap this panel.
local function waitUntilClearToAutoOpen()
	-- Gate on BOTH flags — neither alone is enough:
	--   * TutorialActive is false BEFORE the tutorial starts, so a DailyRewardUpdate in
	--     the join window would get through if we only checked TutorialActive.
	--   * TutorialCompleted flips true the instant the client reports the FINAL step
	--     (TutorialService auto-completes at step >= TutorialSteps.Final), which lands
	--     on the daily CLAIM — still a beat before the tutorial tears itself down.
	--     Checking only TutorialCompleted would auto-open the panel over that last beat.
	-- So proceed only when the tutorial is DONE (Completed==true) AND no longer running
	-- (Active~=true). Fail-open after a generous timeout so a stuck flag can't trap this.
	local started = os.clock()
	while player:GetAttribute("TutorialActive") == true
		or player:GetAttribute("TutorialCompleted") ~= true do
		if os.clock() - started > 180 then break end
		task.wait(0.25)
	end
	started = os.clock()
	while player:GetAttribute("OfflinePopupOpen") == true do
		if os.clock() - started > 30 then break end
		task.wait(0.25)
	end
end

function DailyRewardController:Start()
	DailyRewardUpdatePacket.OnClientEvent:Connect(function(data)
		rewardData = data
		isClaiming = false
		localTimeRemaining = (type(data) == "table" and tonumber(data.TimeRemaining)) or 0
		refreshPanel()

		-- Show once per session if there's something waiting — after the tutorial
		-- and after Offline Earnings, never on top of either. Manual taps on the
		-- Daily icon still open it any time.
		if not autoOpened and self:CanClaim() then
			autoOpened = true
			task.spawn(function()
				waitUntilClearToAutoOpen()
				if self:CanClaim() then self:Open() end
			end)
		end
	end)

	-- Wire the panel. PlayerGui contents replicate ASYNCHRONOUSLY — a one-shot find
	-- here raced the ScreenGui arriving and left the controller headless for the
	-- whole session. UIKit.Panel(..., 0) is a non-yielding probe, so retry it.
	task.spawn(function()
		player:WaitForChild("PlayerGui")
		pcall(wirePanel)
		-- Loose fallback: panel renamed or parked elsewhere — brief retry, then warn.
		local deadline = os.clock() + 30
		while not panel and os.clock() < deadline do
			task.wait(0.5)
			pcall(wirePanel)
		end
		if panel then
			refreshPanel() -- data may have arrived while we were waiting
		else
			warn("[DailyRewardController] No DailyRewards panel in PlayerGui — running headless (listen + :Claim()).")
		end
	end)

	-- Live countdown for the next-claimable day's button.
	task.spawn(function()
		while true do
			task.wait(1)
			if rewardData and rewardData.CanClaim ~= true and localTimeRemaining > 0 then
				localTimeRemaining -= 1
				if localTimeRemaining <= 0 then
					-- Timer elapsed → ask the server for fresh (now-claimable) state.
					pcall(function() RequestDailyRewardDataPacket:Fire({}) end)
				else
					refreshPanel()
				end
			end
		end
	end)

	-- Pull so we never miss the initial push on a laggy join.
	task.defer(function()
		pcall(function()
			RequestDailyRewardDataPacket:Fire({})
		end)
	end)
end

return DailyRewardController
