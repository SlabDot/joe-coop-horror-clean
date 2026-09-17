--!strict
--[[
	CashController (client) — HUD currency display ported onto ModuleLoader.

	Currencys.Bananas.Quantity <- player.PlayerData.Cash (NumberValue). The HUD frame
	keeps its kit instance name; the value behind it is Cash.

	The label is a kit two-layer pair (shadow + front face), so every write goes
	through UIKit.SetText — setting .Text directly leaves the old value stacked
	behind the new one.

	Defensive throughout: every lookup is nil-guarded (warn + continue) and we
	fall back to a recursive FindFirstChild for the labels.
--]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
local Abbreviate = require(ReplicatedStorage.Shared.Abbreviate)
local ClientReady = require(ReplicatedStorage.Shared.Util.ClientReady)
local UIKit = require(ReplicatedStorage.Shared.Util.UIKit)

local player = Players.LocalPlayer

local CashController = {}

-- ── Counter juice ───────────────────────────────────────────────────────────
-- TEXT-only feedback (no size pop — the grow/shrink read badly): cash going UP
-- flashes the label green, going DOWN flashes it red, then it fades back to its
-- normal colour. Throttled so a burst of rapid changes (collecting a big till)
-- reads as one flash, not jitter.
local POP_THROTTLE = 0.25
local GAIN_COLOR = Color3.fromRGB(120, 255, 120)
local SPEND_COLOR = Color3.fromRGB(255, 120, 110)

local juiceLabel: TextLabel? = nil
local baseTextColor: Color3? = nil
local lastPopAt = 0

-- The cash icon next to the label. UITweenController drives its idle bob, so the
-- punch on a balance change goes through :PopIcon rather than a tween of our own --
-- one owner for that icon's motion.
local juiceIcon: GuiObject? = nil

-- Bind the juice to the FRONT face of the kit's two-layer label pair — tinting
-- the outer shadow layer instead just muddies the outline and reads as nothing.
local function setupJuice(label: TextLabel)
	local front = UIKit.FrontLabel(label)
	juiceLabel = front
	baseTextColor = front and front.TextColor3 or nil
end

-- ── Cash milestones ─────────────────────────────────────────────────────────
-- First time this SESSION the balance crosses a round number going up: confetti
-- + toast + jingle. Thresholds at or below the join balance are marked done at
-- bind so returning players aren't congratulated for money they already had;
-- only the HIGHEST newly-crossed milestone celebrates when several land at once
-- (offline earnings, big till collect).
local MILESTONES = { 10e3, 100e3, 1e6, 10e6, 100e6, 1e9, 10e9, 100e9 }
local milestoneDone: { [number]: boolean } = {}

local function seedMilestones(balance: number)
	for _, m in ipairs(MILESTONES) do
		if balance >= m then milestoneDone[m] = true end
	end
end

local function checkMilestones(balance: number)
	local best: number? = nil
	for _, m in ipairs(MILESTONES) do
		if balance >= m and not milestoneDone[m] then
			milestoneDone[m] = true
			best = m
		end
	end
	if not best then return end

	local Confetti = Loader.ConfettiController
	if Confetti and typeof(Confetti.Play) == "function" then
		pcall(function() Confetti:Play(60) end)
	end
	local SFXController = Loader.SFXController
	if SFXController and typeof(SFXController.Play) == "function" then
		pcall(function() SFXController:Play("Success") end)
	end
	local Notif = Loader.NotificationController
	if Notif and typeof(Notif.Show) == "function" then
		pcall(function() Notif:Show("New record! " .. Abbreviate.Format(best :: number) .. " cash", "success") end)
	end
end

local function juice(gained: boolean)
	local now = os.clock()
	if now - lastPopAt < POP_THROTTLE then return end
	lastPopAt = now

	local UITween = Loader.UITweenController
	if juiceIcon and UITween and typeof(UITween.PopIcon) == "function" then
		UITween:PopIcon(juiceIcon)
	end

	if juiceLabel and baseTextColor then
		juiceLabel.TextColor3 = gained and GAIN_COLOR or SPEND_COLOR
		TweenService:Create(juiceLabel, TweenInfo.new(0.45, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			TextColor3 = baseTextColor,
		}):Play()
	end
end

-- ── Impact (money physically LANDING on the counter) ────────────────────────
-- CashFly throws coins from whatever paid you into this counter; each one that
-- arrives calls :Impact so the bar reacts to being HIT, not merely to a number
-- having changed. It deliberately bypasses the juice throttle above (a stream of
-- landings is the effect) and instead squashes the pill itself on its own short
-- cooldown, so overlapping landings read as one continuous drum roll.
--
-- The pill's UIScale is ours alone: UITweenController owns the ICON's size and
-- rotation (hence PopIcon rather than a tween of our own here) and only ever
-- touches UIScale on BUTTONS, which this pill is not.
local PILL_PUNCH_COOLDOWN = 0.07
local PILL_PUNCH_SCALE = 1.085
local lastPillPunch = 0
local pillScale: UIScale? = nil

local function punchPill()
	local scale = pillScale
	if not (scale and scale.Parent) then return end
	local now = os.clock()
	if now - lastPillPunch < PILL_PUNCH_COOLDOWN then return end
	lastPillPunch = now

	scale.Scale = PILL_PUNCH_SCALE
	TweenService:Create(scale, TweenInfo.new(0.18, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
		Scale = 1,
	}):Play()
end

--[[
	One unit of money just hit the counter. Safe to call every frame — the pop and
	the squash each carry their own cooldown.
]]
function CashController:Impact()
	local UITween = Loader.UITweenController
	if juiceIcon and UITween and typeof(UITween.PopIcon) == "function" then
		UITween:PopIcon(juiceIcon)
	end
	punchPill()

	if juiceLabel and baseTextColor then
		juiceLabel.TextColor3 = GAIN_COLOR
		TweenService:Create(juiceLabel, TweenInfo.new(0.5, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			TextColor3 = baseTextColor,
		}):Play()
	end
end

-- ── Lifecycle ───────────────────────────────────────────────────────────────

function CashController:Init()
end

function CashController:Start()
	local playerGui = player:WaitForChild("PlayerGui", 30) :: Instance?
	if not playerGui then
		warn("[CashController] PlayerGui not found")
		return
	end

	local hud = playerGui:WaitForChild("HUD", 30) :: Instance?
	if not hud then
		warn("[CashController] HUD not found in PlayerGui")
		return
	end

	local bananasLabel = UIKit.ResolveLabel(hud, { "Currencys", "Bananas", "Quantity" })
	if not bananasLabel then
		warn("[CashController] Currencys.Bananas.Quantity label not found")
	end

	--[[
		CASH ICON — the kit authors it at a fixed 90x90 OFFSET while everything else
		in Currencys (including the People icon right below it) is scale-sized under the
		block's UIAspectRatioConstraint. So the icon kept its 90 pixels while the pill
		around it shrank with the viewport: on a phone it burst out of its own pill and
		swallowed the number, on a large screen it sat undersized next to a matching
		People icon.

		Re-size it in scale, off the row's HEIGHT with an aspect constraint so it stays
		square at any resolution, and match the People icon's on-screen height (People's
		is 1.169 of a 0.385-tall row; this row is 0.466 tall, hence 0.967).
	]]
	local bananasIcon = UIKit.Resolve(hud, { "Currencys", "Bananas", "Icon" })
	if bananasIcon and bananasIcon:IsA("ImageLabel") then
		bananasIcon.AnchorPoint = Vector2.new(0.5, 0.5)
		bananasIcon.Position = UDim2.fromScale(0.144, 0.5)
		bananasIcon.Size = UDim2.fromScale(1, 0.967)
		bananasIcon.ScaleType = Enum.ScaleType.Fit
		local ratio = bananasIcon:FindFirstChildOfClass("UIAspectRatioConstraint")
			or Instance.new("UIAspectRatioConstraint")
		ratio.AspectRatio = 1
		ratio.DominantAxis = Enum.DominantAxis.Height
		ratio.Parent = bananasIcon
		juiceIcon = bananasIcon
	end

	-- The pill CashFly's landings squash. Reuse an existing UIScale if the kit
	-- authored one rather than stacking a second owner on the same frame.
	local bananasPill = UIKit.Resolve(hud, { "Currencys", "Bananas" })
	if bananasPill and bananasPill:IsA("GuiObject") then
		local existing = bananasPill:FindFirstChildOfClass("UIScale")
		if not existing then
			existing = Instance.new("UIScale")
			existing.Parent = bananasPill
		end
		pillScale = existing
	end

	-- Event-driven and never gives up: a slow profile load binds late instead of
	-- leaving the cash HUD blank all session (the old 30s WaitForChild cliff).
	local playerData = ClientReady.GetPlayerData() :: Instance?
	if not playerData then
		-- Load FAILED — DataManager is kicking this player; nothing to render.
		return
	end

	-- ── Cash binding ──
	local cashValue = playerData:WaitForChild("Cash", 10)
	if cashValue and cashValue:IsA("NumberValue") then
		if bananasLabel then setupJuice(bananasLabel) end
		local lastCash = cashValue.Value
		seedMilestones(lastCash)

		--[[
			ROLL-UP. A gain COUNTS UP to its new value over ROLL_TIME instead of
			snapping, so the number is still climbing while CashFly's coins are
			in the air — the money arrives and the bar fills, in that order. Tuned
			to finish just as the last coin lands (scatter 0.26 + seek ~0.55).

			Spending still snaps: a price must read as paid the instant you press
			the button, and watching your balance drain slowly after a purchase is
			the wrong feeling entirely.
		]]
		local ROLL_TIME = 0.75
		local displayed = lastCash
		local rollFrom, rollTo, rollStart = lastCash, lastCash, 0
		local rollConn: RBXScriptConnection? = nil

		local function draw(v: number)
			UIKit.SetText(bananasLabel, Abbreviate.Format(math.floor(v + 0.5)))
		end

		local function stopRoll()
			if rollConn then rollConn:Disconnect(); rollConn = nil end
		end

		local function rollStep()
			local t = (os.clock() - rollStart) / ROLL_TIME
			if t >= 1 then
				displayed = rollTo
				draw(displayed)
				stopRoll()
				return
			end
			local eased = TweenService:GetValue(t, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
			displayed = rollFrom + (rollTo - rollFrom) * eased
			draw(displayed)
		end

		local function updateCash()
			local v = cashValue.Value
			if v ~= lastCash then
				local gained = v > lastCash
				juice(gained)
				if gained then checkMilestones(v) end
				lastCash = v

				if gained then
					-- Re-aim an in-flight roll at the new total rather than
					-- restarting from zero: two payouts landing together should
					-- keep climbing, not stutter.
					rollFrom = displayed
					rollTo = v
					rollStart = os.clock()
					if not rollConn then
						rollConn = RunService.RenderStepped:Connect(rollStep)
					end
					return
				end
			end

			-- Spend, or a no-op refresh: snap.
			stopRoll()
			displayed = v
			draw(v)
		end
		updateCash()
		cashValue.Changed:Connect(updateCash)
	else
		warn("[CashController] PlayerData.Cash NumberValue not found")
	end
end

return CashController
