--!strict
--[[
	StoreController (client) — the Robux store, ModuleLoader framework (NOT Knit).
	-------------------------------------------------------------------------
	Wires PlayerGui.Store. It does NOT toggle the panel (HUDController owns panel
	visibility and Header.ButtonExit).

	The place authors the storefront (Store.Frame.Content.Store, a ScrollingFrame of
	sections); this module only decides WHAT each card sells and keeps its face honest.
	GroupRewards is wired by GroupRewardController.

	⚠️ CARD NAME ≠ PRODUCT KEY. CARD_SPECS is the ONLY place a card's instance path is
	connected to the PremiumShopConfig key it sells. Copy on every card is rewritten
	from config, so a card can never advertise something the config doesn't sell.

	Prices are NEVER stored in config — they come from MarketplaceService at runtime.
	A card whose product id is 0 reads SOON and stops prompting, rather than
	advertising the placeholder number the art was drawn with.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")
local MarketplaceService = game:GetService("MarketplaceService")
local TweenService = game:GetService("TweenService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local PremiumConfig = require(ReplicatedStorage.Shared.Config.PremiumShopConfig)
local UIKit = require(ReplicatedStorage.Shared.Util.UIKit)
local Format = require(ReplicatedStorage.Shared.Util.Format)
local Images = require(ReplicatedStorage.Shared.Config.ImagesConfig)

local player = Players.LocalPlayer

-- The Roblox Robux glyph (U+E002). The kit draws bare numbers on every pill, so a
-- price would otherwise read as a plain "499" with no currency on it at all.
local ROBUX = utf8.char(0xE002)

type Spec = {
	path: string,      -- "/"-separated, from the section list down to the card frame
	kind: string,      -- "pass" | "product"
	id: string,        -- PremiumShopConfig.GamePasses key | PremiumShopConfig.Products key
	buy: string?,      -- button path inside Content (default "ButtonBuy")
	hide: { string }?, -- children of Content to hide: kit parts with nothing behind them
}

-- Paths are instance names authored in the place's Store kit.
local CARD_SPECS: { Spec } = {
	{ path = "Gamepasses1/DoubleBananas", kind = "pass", id = "DoubleBananas" },
	{ path = "Gamepasses1/VIP", kind = "pass", id = "VIP" },
	{ path = "Gamepasses1/DoubleLuck", kind = "pass", id = "AutoCollect" },
	{ path = "Gamepasses2/DoubleSpeed", kind = "pass", id = "DoubleOffline" },
	{ path = "Gamepasses2/DoubleVisitors", kind = "pass", id = "DoubleMonkey" },

	{ path = "Bananas/GiantPack", kind = "product", id = "Cash_Giant" },
	{ path = "Bananas/OtherPacks/LargePack", kind = "product", id = "Cash_Large" },
	{ path = "Bananas/OtherPacks/SmallPack", kind = "product", id = "Cash_Small" },
	{ path = "Bananas/OtherPacks/TinyPack", kind = "product", id = "Cash_Tiny" },
}

-- ── Motion ───────────────────────────────────────────────────────────────────
-- The kit ships the sparkle art but nothing that moves it. UITweenController owns
-- button feel (hover tilt / press pop) and the sunburst spin; the two things it
-- can't know about are here: the per-star twinkle, and the shelf's entrance when
-- the panel opens.
local STAR_MIN, STAR_MAX = 0.9, 1.8

-- Returns the tweens rather than playing them, so the stars only animate while the
-- panel is open.
local function buildTwinkles(root: Instance): { Tween }
	local tweens: { Tween } = {}
	for _, desc in ipairs(root:GetDescendants()) do
		if desc:IsA("ImageLabel") and desc.Name:sub(1, 4) == "Star" and desc.Parent
			and desc.Parent.Name == "Stars" then
			-- Random period AND a random head start, or every star on a card pulses
			-- in lockstep and reads as one flashing block.
			local period = STAR_MIN + math.random() * (STAR_MAX - STAR_MIN)
			local info = TweenInfo.new(period, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut,
				-1, true, math.random() * period)
			table.insert(tweens, TweenService:Create(desc, info, {
				ImageTransparency = math.min(1, desc.ImageTransparency + 0.55),
				Rotation = desc.Rotation + 30,
			}))
		end
	end
	return tweens
end

-- Cards rise and fade in one after another when the panel opens. The CARD frame
-- can't be moved (a UIListLayout owns its position), so this animates the card's
-- own `Content`, which is centred inside it — and a CanvasGroup Content fades as
-- one piece instead of flickering child by child.
local ENTRANCE_STEP = 0.045
local ENTRANCE_TIME = 0.34
local ENTRANCE_RISE = 0.07 -- scale of the card's own height

local function playEntrance(cards: { GuiObject })
	for index, content in ipairs(cards) do
		local home = content:GetAttribute("StoreHome")
		if typeof(home) ~= "UDim2" then
			home = content.Position
			content:SetAttribute("StoreHome", home)
		end
		local from = (home :: UDim2) + UDim2.fromScale(0, ENTRANCE_RISE)
		content.Position = from
		if content:IsA("CanvasGroup") then content.GroupTransparency = 1 end

		task.delay((index - 1) * ENTRANCE_STEP, function()
			if not content.Parent then return end
			TweenService:Create(content,
				TweenInfo.new(ENTRANCE_TIME, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
				{ Position = home }):Play()
			if content:IsA("CanvasGroup") then
				TweenService:Create(content,
					TweenInfo.new(ENTRANCE_TIME, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
					{ GroupTransparency = 0 }):Play()
			end
		end)
	end
end


local StoreController = {}

-- ── Small helpers ────────────────────────────────────────────────────────────

local function resolve(root: Instance?, path: string): Instance?
	local node = root
	for segment in string.gmatch(path, "[^/]+") do
		if not node then return nil end
		node = node:FindFirstChild(segment)
	end
	return node
end

local function onClick(inst: Instance?, fn: () -> ())
	if inst and inst:IsA("GuiButton") then
		inst.Activated:Connect(fn)
	end
end

--[[
	HOW SOLID A STORE CARD READS.

	The kit authors every card shell at 25% opacity over a (104,104,104) grey, with a
	gradient on top — and a gradient MULTIPLIES, so the authored colours came out at
	41% brightness AND a quarter opaque. Between the two the whole shop read grey.

	UIKit.UnmuteGradients puts the multiply back to white and lifts anything washier
	than this to it. Turn it down if the cards start to feel heavy against the panel;
	1 is fully opaque.
]]
local CARD_OPACITY = 0.85

local function setActive(button: GuiButton?, active: boolean)
	if not button then return end
	button.Active = active
	button.AutoButtonColor = active
end

-- Hide a kit part that has nothing behind it. Hidden, never destroyed: deleting
-- place-authored art from a controller is not this module's call.
local function hide(inst: Instance?)
	if inst and inst:IsA("GuiObject") then inst.Visible = false end
end

function StoreController:Init() end

function StoreController:Start()
	local playerGui = player:WaitForChild("PlayerGui", 30) :: Instance?
	if not playerGui then
		warn("[StoreController] PlayerGui not found")
		return
	end

	local panel = UIKit.Panel(playerGui, "Store", 30)
	if not panel then
		warn("[StoreController] Store panel not found")
		return
	end

	local PromptProductPacket = Packet("PromptProduct")
	local PromptGamepassPacket = Packet("PromptGamepass")

	-- ── Pick the real section list ──────────────────────────────────────────
	local sections, leftovers = UIKit.StoreSections(playerGui, 30)
	if not sections then
		warn("[StoreController] no curated Store section list — store not wired")
		return
	end
	sections.Visible = true

	-- Authored gradients multiply down to 41% over the kit's grey fill; fix it once for
	-- the whole list, so every card added later gets it for free.
	local unmuted = UIKit.UnmuteGradients(sections, CARD_OPACITY)
	if unmuted == 0 then
		warn("[StoreController] UnmuteGradients changed nothing — has the Store kit been re-authored?")
	end

	-- Hide (don't destroy) the previous kits: they advertise products that do not exist.
	for _, leftover in ipairs(leftovers) do
		if leftover.Visible then
			leftover.Visible = false
			warn(("[StoreController] hid a leftover Store section list (%d descendants) — "
				.. "delete it from the place file when convenient."):format(#leftover:GetDescendants()))
		end
	end

	-- ── Price ───────────────────────────────────────────────────────────────
	-- `id == 0` means NO PRODUCT EXISTS for this card yet. The kit bakes a
	-- placeholder price into the art, and leaving that up advertises a number the
	-- player cannot pay for something they cannot buy.
	local function setPrice(buy: Instance?, productId: number, infoType: Enum.InfoType)
		if not buy then return end
		local priceLabel = buy:FindFirstChild("Price")
		if not priceLabel then return end

		-- No config carries a "was" price for these cards, so the authored
		-- strike-through is a number nobody ever charged. Off, on every card.
		hide(buy:FindFirstChild("OldCost"))
		hide(buy:FindFirstChild("OldPrice"))

		if productId <= 0 then
			UIKit.SetText(priceLabel, "SOON")
			if buy:IsA("GuiButton") then buy.AutoButtonColor = false end
			return
		end

		-- GetProductInfo yields and caches hard, so this runs off-thread per card
		-- and leaves the authored placeholder if it fails: a stale price is bad, a
		-- wrong one is worse.
		task.spawn(function()
			local ok, info = pcall(function()
				return MarketplaceService:GetProductInfo(productId, infoType)
			end)
			if ok and info and info.PriceInRobux then
				-- Never stomp an OWNED state written while this was in flight.
				local current = priceLabel:IsA("TextLabel") and priceLabel.Text or ""
				if current ~= "OWNED" then
					UIKit.SetText(priceLabel, ROBUX .. tostring(info.PriceInRobux))
				end
			end
		end)
	end

	-- ── Card wiring ─────────────────────────────────────────────────────────
	local entranceCards: { GuiObject } = {}

	for _, spec in ipairs(CARD_SPECS) do
		local card = resolve(sections, spec.path)
		if not (card and card:IsA("GuiObject")) then
			warn(("[StoreController] no card at Store/%s (sells %s '%s')")
				:format(spec.path, spec.kind, spec.id))
			continue
		end
		local content = card:FindFirstChild("Content")
		if not (content and content:IsA("GuiObject")) then
			warn(("[StoreController] card '%s' has no Content frame"):format(spec.path))
			continue
		end
		table.insert(entranceCards, content)

		for _, name in ipairs(spec.hide or {}) do
			hide(content:FindFirstChild(name))
		end

		local buy = resolve(content, spec.buy or "ButtonBuy")
		local buyButton = (buy and buy:IsA("GuiButton")) and buy or nil

		if spec.kind == "pass" then
			local cfg = PremiumConfig.GamePasses[spec.id]
			if not cfg then
				warn(("[StoreController] card '%s' sells unknown pass '%s'"):format(spec.path, spec.id))
				continue
			end
			UIKit.SetText(content:FindFirstChild("Name"), (cfg.Display and cfg.Display.Name) or spec.id)

			-- The place authors ONE pass card and copy-pastes it, so every card ships
			-- wearing the first one's art. Both ImageLabels are the same icon in the kit
			-- (framed tile + soft copy behind it), so both take the pass's icon.
			local icon = Images.GamePass(spec.id)
			local function paintIcon(url: string)
				for _, child in ipairs(content:GetChildren()) do
					if child:IsA("ImageLabel") and child.Name == "ImageLabel" then
						child.Image = url
					end
				end
			end
			if icon ~= "" then
				paintIcon(icon)
			elseif (tonumber(cfg.Id) or 0) > 0 then
				-- No entry in ImagesConfig: fall back to the pass's own dashboard icon.
				task.spawn(function()
					local ok, info = pcall(function()
						return MarketplaceService:GetProductInfo(cfg.Id, Enum.InfoType.GamePass)
					end)
					if ok and info and info.IconImageAssetId and info.IconImageAssetId > 0 then
						paintIcon("rbxassetid://" .. tostring(info.IconImageAssetId))
					end
				end)
			end

			onClick(buyButton, function()
				PromptGamepassPacket:Fire({ key = spec.id })
			end)
			setPrice(buyButton, tonumber(cfg.Id) or 0, Enum.InfoType.GamePass)

			-- Owned passes are mirrored onto the player by DataManager; an owned pass
			-- shows OWNED and stops prompting rather than charging twice.
			local ownedFolder = player:FindFirstChild("PlayerData")
			ownedFolder = ownedFolder and ownedFolder:FindFirstChild("GamePasses")
			local function refreshOwned()
				local owned = ownedFolder and ownedFolder:FindFirstChild(cfg.DataKey or spec.id)
				local has = owned ~= nil and (owned :: any).Value == true
				if not buyButton then return end
				setActive(buyButton, not has)
				if has then UIKit.SetText(buyButton:FindFirstChild("Price"), "OWNED") end
			end
			refreshOwned()
			if ownedFolder then
				ownedFolder.ChildAdded:Connect(refreshOwned)
				ownedFolder.ChildRemoved:Connect(refreshOwned)
			end

		else
			local product = PremiumConfig.Products[spec.id]
			if not product then
				warn(("[StoreController] card '%s' sells unknown product '%s'"):format(spec.path, spec.id))
				continue
			end
			-- Sync the displayed Value to the granted cash, so a card can never show
			-- an amount it doesn't give.
			local grantCash = product.Grant and product.Grant.Cash
			if grantCash then
				UIKit.SetText(content:FindFirstChild("Value"), "$" .. Format.Comma(grantCash))
			end
			onClick(buyButton, function()
				PromptProductPacket:Fire({ key = spec.id })
			end)
			setPrice(buyButton, tonumber(product.Id) or 0, Enum.InfoType.Product)
		end
	end

	-- ── Motion ──────────────────────────────────────────────────────────────
	local twinkles = buildTwinkles(sections)
	local frame = panel.Frame
	if frame and frame:IsA("GuiObject") then
		-- Driven off the frame's own visibility, so the cards deal in however the store
		-- is opened.
		local function onVisible()
			if frame.Visible then
				playEntrance(entranceCards)
				for _, tween in ipairs(twinkles) do tween:Play() end
			else
				-- Pause, not Cancel: resuming keeps each star's own phase.
				for _, tween in ipairs(twinkles) do tween:Pause() end
			end
		end
		onVisible()
		frame:GetPropertyChangedSignal("Visible"):Connect(onVisible)
	end

	-- ── HUD entry points ────────────────────────────────────────────────────
	-- The Store header's gift button opens the friend picker with NO product bound
	-- yet (0) — the player picks who to gift, then picks what from the store.
	local gift = UIKit.ResolveButton(panel.Header, { "ButtonGift" })
	onClick(gift, function()
		local Gift = Loader.GiftController
		if Gift and typeof(Gift.Open) == "function" then
			pcall(function() Gift:Open(0) end)
		end
	end)
end

return StoreController
