--!strict
--[[
	ShopCard — one card renderer for every list-shaped panel in the UI kit.

	WHY THIS EXISTS
	---------------
	ItemShop, Decorations and Sell all author the SAME card, and before this module
	each controller carried its own near-identical copy of "clone the template, fill
	the labels, build the preview". Three copies meant three places to fix when the
	kit's field names moved — and they had already drifted apart.

	The shared anatomy (differences noted):

		Template<Rarity>            Frame          one per rarity, cloned per row
		  ├─ GearName               TextLabel      item display name
		  ├─ Rarity                 TextLabel      "COMMON" / "MYTHIC" / …
		  ├─ Bananas                TextLabel      price / value  (absent on Decorations)
		  ├─ Item                   Frame
		  │    ├─ ItemImage         ImageLabel     flat icon, when the config has one
		  │    ├─ ItemRender        ViewportFrame  live 3D model preview otherwise
		  │    ├─ Stock             TextLabel      "x3" owned/stock badge
		  │    └─ SunBurst          ImageLabel     decorative
		  └─ buttons                               ItemShop:    ButtonBananas, ButtonRobux, ButtonGift
		                                           Decorations: ButtonsBananas (sic), ButtonRobux
		                                           Sell:        ButtonSell

	⚠️ THE BUTTON TYPO IS REAL. The Decorations template names its cash button
	`ButtonsBananas` (plural "Buttons"), ItemShop names it `ButtonBananas`. Both
	spellings are accepted by Buttons() below — do NOT "fix" one in the place file
	without checking the other, and do not assume either spelling in a controller.

	Every label written here goes through UIKit.SetText, because the kit stacks a
	dark shadow label behind a light front label and both carry the same string.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local UIKit = require(ReplicatedStorage.Shared.Util.UIKit)
local Abbreviate = require(ReplicatedStorage.Shared.Abbreviate)
local Images = require(ReplicatedStorage.Shared.Config.ImagesConfig)

local ShopCard = {}

--[[
	CURRENCY BADGE
	--------------
	The kit's buy buttons carry NO currency icon: `Color.Studs` is a tiled 75%-
	transparent background texture, not a glyph, so a Robux button and a cash
	button are visually identical apart from the number on them. A card offering
	"20" for cash and "20" for Robux read the same, which is a real misclick.

	So we add the glyph ourselves, once per button (idempotent — Fill runs again on
	every rebuild), and slide the Price label right to make room for it. Cash gets
	the cash icon (Images.Ui.Cash, the same mark the HUD counter uses); Robux gets the
	client's own built-in texture, the same mark the purchase prompt shows.

	Pass `nil` to take the icon back off: a cash button's Price doubles as a state
	readout in ItemShop ("PLACE", "RESTOCK SOON"), and a cash icon in front of those
	words reads as a price. Removing it restores the label to where the kit
	authored it, which is why the original geometry is stashed on first shift.
]]
local ICON_NAME = "CurrencyIcon"

-- The label a button's currency icon sits next to. Most kit buttons name it
-- `Price`; the Sell card's ButtonSell has no Price at all, just the two-layer
-- `TextLabel` that reads "Sell" — so fall back to the button's own front label
-- rather than dropping an icon on top of the word.
local function priceLabelOf(button: GuiButton): GuiObject?
	local price = button:FindFirstChild("Price")
	if price and price:IsA("GuiObject") then return price end
	for _, child in ipairs(button:GetChildren()) do
		if child:IsA("TextLabel") then return child end
	end
	return nil
end

local function setPriceIcon(button: GuiButton, iconId: string?)
	local priceObj: GuiObject? = priceLabelOf(button)
	local existing = button:FindFirstChild(ICON_NAME)
	local icon: ImageLabel? = (existing and existing:IsA("ImageLabel")) and existing or nil

	if not iconId or iconId == "" then
		if icon then icon.Visible = false end
		if priceObj and priceObj:GetAttribute("PriceShifted") then
			local x = tonumber(priceObj:GetAttribute("PriceOrigX")) or 0.5
			local w = tonumber(priceObj:GetAttribute("PriceOrigW")) or 1
			priceObj.Position = UDim2.fromScale(x, priceObj.Position.Y.Scale)
			priceObj.Size = UDim2.fromScale(w, priceObj.Size.Y.Scale)
			priceObj:SetAttribute("PriceShifted", false)
		end
		return
	end

	local img: ImageLabel
	if icon then
		img = icon
	else
		img = Instance.new("ImageLabel")
		img.Name = ICON_NAME
		img.BackgroundTransparency = 1
		img.AnchorPoint = Vector2.new(0.5, 0.5)
		img.Position = UDim2.fromScale(0.18, 0.5)
		-- Square off the button's HEIGHT, so it stays round on any card width.
		img.Size = UDim2.fromScale(0.62, 0.62)
		img.SizeConstraint = Enum.SizeConstraint.RelativeYY
		img.ScaleType = Enum.ScaleType.Fit
		img.ZIndex = (priceObj and priceObj.ZIndex or 1) + 1
		img.Parent = button
	end
	img.Image = iconId
	img.Visible = true

	-- Re-centre the price in the space LEFT of the icon. Both layers of the
	-- two-layer label move together because the back layer is a child of the front.
	if priceObj and not priceObj:GetAttribute("PriceShifted") then
		if priceObj:GetAttribute("PriceOrigX") == nil then
			priceObj:SetAttribute("PriceOrigX", priceObj.Position.X.Scale)
			priceObj:SetAttribute("PriceOrigW", priceObj.Size.X.Scale)
		end
		priceObj:SetAttribute("PriceShifted", true)
		priceObj.Position = UDim2.fromScale(0.60, priceObj.Position.Y.Scale)
		priceObj.Size = UDim2.fromScale(0.62, priceObj.Size.Y.Scale)
	end
end

--[[
	Public form of the above, for controllers that repaint a button's Price after
	Fill has run (ItemShop's owned/sold-out states). `iconId` nil removes the icon.
]]
function ShopCard.SetPriceIcon(button: GuiButton?, iconId: string?)
	if not button then return end
	setPriceIcon(button, iconId)
end

--[[
	The same cash icon, but for a STANDALONE label rather than a button — the card's
	`Bananas` line and the Sell panel's ButtonSellAll `Value`. A bare number on
	those reads as "10" with no unit; every other price in the kit carries the mark.

	The icon parents to the label's PARENT and takes the space the label's left edge
	used to occupy, and the label slides right to make room (idempotent, and the
	original geometry is stashed so `nil` puts it back). It has to sit OUTSIDE the
	label: these labels are TextScaled and left-aligned, so an icon inside would be
	overrun the moment the number got long.
]]
local ICON_GAP = 0.085 -- of the parent's width; roughly one glyph of breathing room

function ShopCard.SetLabelIcon(label: Instance?, iconId: string?)
	if not (label and label:IsA("GuiObject") and label.Parent) then return end
	local host = label.Parent
	local existing = host:FindFirstChild(label.Name .. ICON_NAME)
	local icon: ImageLabel? = (existing and existing:IsA("ImageLabel")) and existing or nil

	if not iconId or iconId == "" then
		if icon then icon.Visible = false end
		if label:GetAttribute("IconShifted") then
			label.Position = UDim2.fromScale(
				tonumber(label:GetAttribute("IconOrigX")) or label.Position.X.Scale,
				label.Position.Y.Scale)
			label.Size = UDim2.fromScale(
				tonumber(label:GetAttribute("IconOrigW")) or label.Size.X.Scale,
				label.Size.Y.Scale)
			label:SetAttribute("IconShifted", false)
		end
		return
	end

	if label:GetAttribute("IconOrigX") == nil then
		label:SetAttribute("IconOrigX", label.Position.X.Scale)
		label:SetAttribute("IconOrigW", label.Size.X.Scale)
	end
	local origX = tonumber(label:GetAttribute("IconOrigX")) or label.Position.X.Scale
	local origW = tonumber(label:GetAttribute("IconOrigW")) or label.Size.X.Scale
	-- AnchorPoint is (0.5, 0.5) on every label in the kit, so the left edge is
	-- centre minus half the width.
	local left = origX - origW * 0.5

	local img: ImageLabel
	if icon then
		img = icon
	else
		img = Instance.new("ImageLabel")
		-- Named off the label so one card can carry several (Bananas + a button).
		img.Name = label.Name .. ICON_NAME
		img.BackgroundTransparency = 1
		img.AnchorPoint = Vector2.new(0, 0.5)
		img.ScaleType = Enum.ScaleType.Fit
		local ratio = Instance.new("UIAspectRatioConstraint")
		ratio.AspectRatio = 1
		-- HEIGHT, not the default Width: the icon is sized `(0, h)` and the width is
		-- what the constraint derives. Left on Width it would solve 0 -> 0 and the
		-- icon would simply never appear.
		ratio.DominantAxis = Enum.DominantAxis.Height
		ratio.Parent = img
		img.Parent = host
	end
	img.Position = UDim2.fromScale(left, label.Position.Y.Scale)
	-- Square on the LABEL's height, so it lines up with the text it belongs to
	-- whatever shape the card is.
	img.Size = UDim2.fromScale(0, label.Size.Y.Scale)
	img.ZIndex = label.ZIndex + 1
	img.Image = iconId
	img.Visible = true

	if not label:GetAttribute("IconShifted") then
		label:SetAttribute("IconShifted", true)
		-- Slide right and narrow by the same amount, so the label's RIGHT edge — the
		-- side the card's layout was authored against — does not move.
		label.Position = UDim2.fromScale(origX + ICON_GAP * 0.5, label.Position.Y.Scale)
		label.Size = UDim2.fromScale(math.max(origW - ICON_GAP, 0.05), label.Size.Y.Scale)
	end
end

-- The cash icon. Every cash button in the kit shows this, so it lives in one place.
function ShopCard.CashIcon(): string
	return Images.Icon("Cash")
end

--[[
	CAN THEY ACTUALLY BUY IT?
	-------------------------
	Nothing in the kit ever said no. Every card in every shop painted its price the
	same whether the player had the money or not, so the only way to find out was to
	press it and read the "Not enough cash!" toast — a shop that answers a
	question the card could have answered.

	Unaffordable prices go red and the cash icon dims. The button stays LIVE on
	purpose: the server's refusal names the shortfall, and a dead button in a
	free-to-play shop reads as broken content rather than as "keep earning".

	Idempotent, and cheap enough to call on every Cash change: the state is cached
	on the button, so a repaint that changes nothing touches no properties. The
	authored colour is stashed the first time so it can be put back exactly.
]]
local UNAFFORDABLE = Color3.fromRGB(255, 118, 118)

function ShopCard.SetAffordable(button: GuiButton?, affordable: boolean)
	if not button then return end
	if button:GetAttribute("Affordable") == affordable then return end
	button:SetAttribute("Affordable", affordable)

	local front = UIKit.FrontLabel(button:FindFirstChild("Price"))
	if front then
		if front:GetAttribute("AffordColor") == nil then
			front:SetAttribute("AffordColor", front.TextColor3)
		end
		local authored = front:GetAttribute("AffordColor")
		front.TextColor3 = affordable and (typeof(authored) == "Color3" and authored or front.TextColor3)
			or UNAFFORDABLE
	end

	local icon = button:FindFirstChild(ICON_NAME)
	if icon and icon:IsA("ImageLabel") then
		icon.ImageTransparency = affordable and 0 or 0.45
	end
end

--[[
	The press. A quick squash on the CARD (not the button — UITweenController owns
	button feel, and a second UIScale on the same instance multiplies with it), so a
	buy or a sell lands instantly even when the server takes a moment to answer.

	A UIScale never changes what a UIListLayout measures, so the row cannot shove
	the rest of the list around while it plays.
]]
function ShopCard.Pop(card: GuiObject?)
	if not card then return end
	local existing = card:FindFirstChild("CardPop")
	local scale: UIScale
	if existing and existing:IsA("UIScale") then
		scale = existing
	else
		scale = Instance.new("UIScale")
		scale.Name = "CardPop"
		scale.Parent = card
	end
	scale.Scale = 0.94
	TweenService:Create(scale, TweenInfo.new(0.22, Enum.EasingStyle.Back, Enum.EasingDirection.Out), {
		Scale = 1,
	}):Play()
end

-- Rarity -> template name. The kit ships TemplateDefault only in some panels, so
-- resolution always falls back through Default -> Common -> the first Frame present.
local RARITIES = { "Default", "Common", "Rare", "Epic", "Legendary", "Mythic", "Secret" }

--[[
	Collect the rarity templates out of a ScrollingFrame and REMOVE them from the
	layout (reparented to nil-safe storage by making them invisible and flagged),
	returning a table you clone from.

	The templates are authored as real children so a designer can see them, which
	means they'd otherwise render as phantom rows. We keep the instances (never
	Destroy — a rebuild needs them again) and just take them out of the flow.
]]
function ShopCard.CollectTemplates(scroller: Instance?): { [string]: Frame }
	local templates: { [string]: Frame } = {}
	if not scroller then return templates end

	for _, child in ipairs(scroller:GetChildren()) do
		if child:IsA("Frame") and child.Name:sub(1, 8) == "Template" then
			local rarity = child.Name:sub(9)
			if rarity == "" then rarity = "Default" end
			templates[rarity] = child
			child.Visible = false
		end
	end
	return templates
end

--[[
	Pick the template for a rarity, degrading gracefully: exact match, then Default,
	then Common, then whatever the panel has. Returns nil only for an empty panel.
]]
function ShopCard.TemplateFor(templates: { [string]: Frame }, rarity: string?): Frame?
	if rarity and templates[rarity] then return templates[rarity] end
	if templates["Default"] then return templates["Default"] end
	if templates["Common"] then return templates["Common"] end
	for _, name in ipairs(RARITIES) do
		if templates[name] then return templates[name] end
	end
	-- Single-template panels (Sell) register under "" -> "Default"; if a panel used
	-- some other name entirely, take the first thing we collected.
	for _, t in pairs(templates) do return t end
	return nil
end

--[[
	Resolve a card's buttons, tolerating the kit's inconsistent naming.
	Any of these may be nil — a card only has the buttons its panel authored.
]]
export type CardButtons = {
	Cash: GuiButton?,   -- ButtonBananas / ButtonsBananas
	Robux: GuiButton?,  -- ButtonRobux
	Gift: GuiButton?,   -- ButtonGift
	Sell: GuiButton?,   -- ButtonSell
}

function ShopCard.Buttons(card: Instance): CardButtons
	local function btn(name: string): GuiButton?
		local found = card:FindFirstChild(name)
		return (found and found:IsA("GuiButton")) and found or nil
	end
	return {
		-- Decorations spells this "ButtonsBananas". See the header warning.
		Cash = btn("ButtonBananas") or btn("ButtonsBananas"),
		Robux = btn("ButtonRobux"),
		Gift = btn("ButtonGift"),
		Sell = btn("ButtonSell"),
	}
end

--[[
	Render a model into a card's ItemRender ViewportFrame: clone, frame it with a
	camera pulled back off the bounding sphere, and drop it in. Safe to call with a
	nil model (the viewport is simply left empty and the flat icon shows instead).

	The clone is stripped of scripts and made non-collidable — a ViewportFrame does
	not simulate, but a stray Script inside a cloned template WOULD still run if the
	model were ever reparented, and these previews get reused.
]]
function ShopCard.RenderModel(viewport: ViewportFrame?, model: Model?)
	if not viewport then return end

	viewport:ClearAllChildren()
	if not model then return end

	local ok, clone = pcall(function()
		return model:Clone()
	end)
	if not ok or not clone then return end

	for _, d in ipairs(clone:GetDescendants()) do
		if d:IsA("BaseScript") then
			d:Destroy()
		elseif d:IsA("BasePart") then
			d.CanCollide = false
			d.Anchored = true
		end
	end

	local okBox, cf, size = pcall(function()
		return clone:GetBoundingBox()
	end)
	if not okBox then
		clone:Destroy()
		return
	end

	clone.Parent = viewport

	--[[
		LIGHT THE VIEWPORT. A ViewportFrame does NOT inherit the place's Lighting — it
		has its own Ambient / LightColor / LightDirection, and nothing here ever set
		them, so every 3D preview in every shop rendered at the stock dim defaults.
		On a dark-textured model that is the difference between a readable preview
		and a black blob.

		Bright ambient with a soft key from the camera's own three-quarter angle: the
		card wants the item legible, not dramatically lit.
	]]
	viewport.Ambient = Color3.fromRGB(190, 190, 195)
	viewport.LightColor = Color3.fromRGB(255, 252, 245)
	viewport.LightDirection = Vector3.new(-1, -0.7, -1).Unit

	--[[
		⚠️ AND MAKE IT SOLID. A ViewportFrame's ImageTransparency fades the RENDERED
		   MODEL, not a background image — and the kit authors ItemRender at 0.60, so
		   every 3D item preview drew at 40% opacity and read as a ghost of itself.

		Set here rather than fixed in the place because this function already owns the
		viewport's whole render setup (camera, ambient, key light), so a re-imported or
		re-authored kit cannot quietly bring the fade back.

		Note this is the FRAME's transparency, not the decoration around it: `Pattern`,
		`Studs` and `SunBurst` are meant to be translucent and are left alone.
	]]
	viewport.ImageTransparency = 0

	local camera = Instance.new("Camera")
	camera.Parent = viewport
	viewport.CurrentCamera = camera

	-- Pull back far enough that the whole bounding sphere fits, from a raised
	-- three-quarter angle so the model reads as 3D rather than a flat elevation.
	local radius = size.Magnitude * 0.5
	local distance = math.max(radius * 2.2, 4)
	local offset = Vector3.new(1, 0.6, 1).Unit * distance
	camera.CFrame = CFrame.lookAt(cf.Position + offset, cf.Position)
end

--[[
	Fill one card's common fields. `entry` is a catalog row; only the fields that
	exist are written, so the same call serves priced items (cost/earningsPerNpc) and
	decor (cash/robux).

	`opts`:
		priceText  — overrides the Bananas label entirely (Sell passes the refund)
		stockText  — the "x3" badge; nil hides it
		model      — a Model to preview in ItemRender
		iconId     — rbxassetid for the flat ItemImage; wins over `model` when set
]]
export type FillOpts = {
	priceText: string?,
	stockText: string?,
	model: Model?,
	iconId: string?,
}

function ShopCard.Fill(card: Instance, entry: any, opts: FillOpts?)
	local o = opts or {}

	UIKit.SetText(card:FindFirstChild("GearName"), tostring(entry.displayName or entry.id or "?"))

	local rarity = entry.rarity
	if rarity then
		UIKit.SetText(card:FindFirstChild("Rarity"), tostring(rarity):upper())
	end

	-- Price: an explicit override wins, else the catalog's cash field under either
	-- of its two names (items use `cost`, decor uses `cash`).
	local priceText = o.priceText
	if not priceText then
		local cash = tonumber(entry.cost) or tonumber(entry.cash)
		if cash then priceText = Abbreviate.Format(cash) end
	end

	--[[
		The `Bananas` label means DIFFERENT things on different panels, so it can't
		just be handed the price:

		  * ItemShop card — authored "10/NPC". It is the EARNINGS line, the number
		    that actually sells an item. It was being overwritten with the cost, so
		    every item card showed its price twice and its income never.
		  * Sell card — same label, but that card has no cash button, so this is the
		    ONLY place the refund can appear. Sell passes `priceText` explicitly.

		Hence: an explicit `priceText` override still wins (Sell keeps working); with
		no override we write the entry's earnings if it has any (ItemShop); and a card
		with neither (Decorations) is left alone.
	]]
	if o.priceText then
		UIKit.SetText(card:FindFirstChild("Bananas"), o.priceText)
	else
		local earnings = tonumber(entry.earningsPerNpc)
		if earnings then
			UIKit.SetText(card:FindFirstChild("Bananas"), "$" .. Abbreviate.Format(earnings) .. "/NPC")
		end
	end

	local buttons = ShopCard.Buttons(card)
	if buttons.Cash and priceText then
		UIKit.SetText(buttons.Cash:FindFirstChild("Price"), priceText)
		-- The cash icon, so a cash price never reads as a Robux one.
		setPriceIcon(buttons.Cash, ShopCard.CashIcon())
	end
	if buttons.Robux then
		local robux = tonumber(entry.robuxBuy) or tonumber(entry.robuxSkip) or tonumber(entry.robux)
		if robux and robux > 0 then
			UIKit.SetText(buttons.Robux:FindFirstChild("Price"), tostring(robux))
			setPriceIcon(buttons.Robux, Images.Icon("Robux"))
		else
			-- No Robux price configured — hide the button rather than showing "0".
			-- NOT the `;(expr).field = v` idiom here: this is the FIRST statement of
			-- the block, so the leading `;` has no statement to separate from and
			-- Luau rejects it ("Expected identifier when parsing expression, got ';'").
			-- That parse error took ShopCard down and, with it, every controller that
			-- requires it. A local sidesteps the ambiguity entirely.
			local robuxButton = buttons.Robux :: any
			robuxButton.Visible = false
		end
	end

	local item = card:FindFirstChild("Item")
	if item then
		local stock = item:FindFirstChild("Stock")
		if stock and stock:IsA("GuiObject") then
			if o.stockText then
				UIKit.SetText(stock, o.stockText)
				stock.Visible = true
			else
				stock.Visible = false
			end
		end

		local image = item:FindFirstChild("ItemImage")
		local render = item:FindFirstChild("ItemRender")

		if o.iconId and o.iconId ~= "" then
			-- UIKit.SetIcon, not a raw Image write: the templates are authored
			-- ScaleType.Crop, which zooms a non-square icon until the frame is full
			-- and clips the rest.
			UIKit.SetIcon(image, o.iconId)
			if render and render:IsA("GuiObject") then render.Visible = false end
		else
			-- No icon configured, so the
			-- 3D preview IS the icon.
			if image and image:IsA("ImageLabel") then image.Visible = false end
			if render and render:IsA("ViewportFrame") then
				render.Visible = true
				ShopCard.RenderModel(render, o.model)
			end
		end
	end
end

return ShopCard
