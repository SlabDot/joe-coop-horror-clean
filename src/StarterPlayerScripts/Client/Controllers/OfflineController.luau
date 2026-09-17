--!strict
--[[
	OfflineController (client) — owns the OfflineEarnings panel, ported onto ModuleLoader.

	Listens for OfflineData (server -> client { amount }); when an amount arrives it
	fills the quantity labels and shows the panel.

		ButtonReceive  -> ClaimOffline:Fire(), hide
		ButtonClaimx3  -> PromptProduct:Fire({ key = "Offline5x" })
		                  ⚠️ the button is AUTHORED "x3" but the product grants
		                  PremiumShopConfig.Offline5x.Mult (5) — its caption is set
		                  from the config so the art can't lie about the grant.
		Header.ButtonExit is wired by HUDController, not here.

	Every lookup is nil-guarded via UIKit.
--]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Sfx = require(ReplicatedStorage.Shared.Util.Sfx)
local UIKit = require(ReplicatedStorage.Shared.Util.UIKit)
local Abbreviate = require(ReplicatedStorage.Shared.Abbreviate)
local PremiumConfig = require(ReplicatedStorage.Shared.Config.PremiumShopConfig)

local player = Players.LocalPlayer

local OfflineController = {}


-- ── Lifecycle ───────────────────────────────────────────────────────────────

function OfflineController:Init()
end

function OfflineController:Start()
	local playerGui = player:WaitForChild("PlayerGui", 30) :: Instance?
	if not playerGui then
		warn("[OfflineController] PlayerGui not found")
		return
	end

	local OfflineDataPacket = Packet("OfflineData")
	local ClaimOfflinePacket = Packet("ClaimOffline")
	local PromptProductPacket = Packet("PromptProduct")
	local RequestOfflineDataPacket = Packet("RequestOfflineData")

	local panel = UIKit.Panel(playerGui, "OfflineEarnings", 30)
	if not panel then
		warn("[OfflineController] OfflineEarnings panel not found")
		return
	end
	local frame = panel.Frame

	-- ⚠️ Frame has TWO children named "Bananas":
	--     Bananas (TextLabel)   the amount readout ("+100K")  <- what we write
	--     Bananas (CanvasGroup) a decorative scrolling strip with its own
	--                           LocalScript; leave it alone.
	-- FindFirstChild would hand back whichever comes first, so select by class.
	local qtyLabel: TextLabel? = nil
	for _, child in ipairs(frame:GetChildren()) do
		if child.Name == "Bananas" and child:IsA("TextLabel") then
			qtyLabel = child
			break
		end
	end
	if not qtyLabel then
		warn("[OfflineController] OfflineEarnings amount label (Bananas TextLabel) not found")
	end

	local claimBtn = UIKit.ResolveButton(frame, { "ButtonReceive" })
	local claimMultBtn = UIKit.ResolveButton(frame, { "ButtonClaimx3" })

	-- The multiplier comes from the PRODUCT, not the button art. The button is
	-- authored "x3" while PremiumShopConfig.Offline5x is Mult = 5 — rather than
	-- ship a button that lies about what it grants, label it from the config.
	local offlineProduct = (PremiumConfig.Products and PremiumConfig.Products.Offline5x) or {}
	local OFFLINE_MULT = tonumber(offlineProduct.Mult) or 5

	if claimMultBtn then
		UIKit.SetButtonText(claimMultBtn, ("Get x%d More!"):format(OFFLINE_MULT))
	end

	-- Start hidden until the server tells us there's something to claim. The
	-- "OfflinePopupOpen" attribute lets other auto-popups (Daily Rewards) wait for
	-- this one to close instead of stacking on top of it.
	frame.Visible = false
	player:SetAttribute("OfflinePopupOpen", false)

	-- Go through HUDController — the one owner of panel visibility, and the thing
	-- that runs the open/close tween and the blur behind it. This panel is the FIRST
	-- UI a returning player sees, and it was snapping on and off in a single frame
	-- with no backdrop while every other panel in the game animated. The raw flip
	-- stays as the fallback for the case this fires before the HUD has ignited.
	local function setPanel(open: boolean)
		local HUD = Loader.HUDController
		local fn = HUD and (open and HUD.OpenPanel or HUD.ClosePanel)
		if HUD and typeof(fn) == "function" then
			local ok, res = pcall(function() return fn(HUD, "OfflineEarnings") end)
			if ok and res ~= false then
				player:SetAttribute("OfflinePopupOpen", open)
				return
			end
		end
		frame.Visible = open
		player:SetAttribute("OfflinePopupOpen", open)
	end

	local function hide()
		setPanel(false)
	end

	local function show(amount: number)
		UIKit.SetText(qtyLabel, "+" .. Abbreviate.Format(amount))
		-- Don't stack this on top of the tutorial (confusing — two panels fighting for
		-- attention). Defer showing until TutorialActive flips back off; the amount is
		-- still sitting server-side (PendingCash) so nothing is lost by waiting.
		if player:GetAttribute("TutorialActive") then
			local conn: RBXScriptConnection
			conn = player:GetAttributeChangedSignal("TutorialActive"):Connect(function()
				if not player:GetAttribute("TutorialActive") then
					conn:Disconnect()
					setPanel(true)
				end
			end)
			return
		end
		setPanel(true)
	end

	-- Server pushes the offline amount. amount <= 0 is the "claimed/close" signal
	-- (e.g. after the x5 purchase credits + clears PendingCash server-side).
	OfflineDataPacket.OnClientEvent:Connect(function(data)
		local amount = (type(data) == "table" and tonumber(data.amount)) or 0
		if amount > 0 then
			show(amount)
		else
			hide()
		end
	end)

	-- Claim handlers.
	if claimBtn then
		claimBtn.Activated:Connect(function()
			ClaimOfflinePacket:Fire()
			Sfx.Play("Claim")
			hide()
		end)
	else
		warn("[OfflineController] ButtonReceive not found")
	end

	if claimMultBtn then
		claimMultBtn.Activated:Connect(function()
			-- Prompt the Offline5x product. On success the server credits Mult× the
			-- pending offline cash and closes this popup.
			PromptProductPacket:Fire({ key = "Offline5x" })
			Sfx.Play("Claim")
		end)
	end

	-- NOTE: Header.ButtonExit is wired by HUDController, which owns panel
	-- visibility. It hides the frame; the OfflinePopupOpen attribute below is
	-- cleared by the same visibility watcher.
	frame:GetPropertyChangedSignal("Visible"):Connect(function()
		if not frame.Visible then
			player:SetAttribute("OfflinePopupOpen", false)
		end
	end)

	-- Pull in case we missed the single join-time push (listener-connect race).
	task.defer(function()
		pcall(function() RequestOfflineDataPacket:Fire({}) end)
	end)
end

return OfflineController
