--!strict
--[[
	DonationsController (client) — ModuleLoader framework (NOT Knit).
	-------------------------------------------------------------------------
	The "Support the Game" panel: PlayerGui.Donations, opened from the "Donate"
	ProximityPrompt on each map's Leaderboards.Upgrade board.

		Donations.Frame
		  Header.ButtonExit       -- wired by HUDController, not here
		  Content.ScrollingFrame
		    Template              -- hidden authoring template
		    DonationCard_<amount> -- Attr ProductId (number), Attr Amount (number)
		      Content.DONATE      -- GuiButton -> PromptProductPurchase(ProductId)

	** This controller used to only HIDE the panel and wire the card buttons — nothing
	was ever connected to the prompt, so pressing E did nothing and the panel was
	unreachable in every world. That is the "donate ui ... nu da popout" report. **

	Card gating: a card whose ProductId is missing or <= 0 has no real developer
	product behind it, and prompting 0 throws. Those cards are HIDDEN rather than
	shown-but-dead, so a new tier appears the moment its id is filled in and never
	renders as a button that does nothing.

	Live tiers: 100 / 500 / 10,000 R$. The card LABEL must match the product's real
	PriceInRobux — verify against MarketplaceService, and note that GetProductInfo
	caches hard, so a price changed on the dashboard can read stale for a while.
	(A card was briefly mislabelled off exactly that stale read.)
--]]

local Players            = game:GetService("Players")
local MarketplaceService = game:GetService("MarketplaceService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

-- ⚠️ This require was MISSING. :Open/:Close both read `Loader.HUDController`, so with
-- `Loader` a nil global they threw "attempt to index nil" on the first line and never
-- reached their own `frame.Visible` fallback — the donate board's open path was dead
-- either way, which is why :Toggle had grown its own raw .Visible flip.
local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
local UIKit = require(ReplicatedStorage.Shared.Util.UIKit)

local DonationsController = {}

local player = Players.LocalPlayer
local frame: GuiObject? = nil

-- A card is live only when it carries a positive ProductId.
local function productIdOf(card: Instance): number?
	local id = tonumber(card:GetAttribute("ProductId"))
	if id and id > 0 then return id end
	return nil
end

local function wireCards(holder: Instance)
	local template = holder:FindFirstChild("Template")
	if template and template:IsA("GuiObject") then template.Visible = false end

	for _, card in ipairs(holder:GetChildren()) do
		if card.Name:match("^DonationCard_") and card:IsA("GuiObject") then
			local productId = productIdOf(card)
			-- No product behind this tier yet -> hide it entirely (see header).
			card.Visible = productId ~= nil
			-- The button sits inside the card's Content frame, so search recursively.
			local btn = card:FindFirstChild("DONATE", true) or card:FindFirstChild("GIFT", true)
			if btn and btn:IsA("GuiButton") and productId then
				btn.Activated:Connect(function()
					pcall(function()
						MarketplaceService:PromptProductPurchase(player, productId)
					end)
				end)
			end
		end
	end
end

-- Panel visibility has ONE owner (HUDController), so ask it rather than poking
-- .Visible — that way opening the donate board also closes whatever else was up.
-- Falls back to a direct toggle if the HUD hasn't ignited yet.
function DonationsController:Open()
	local HUD = Loader.HUDController
	if HUD and typeof(HUD.OpenPanel) == "function" then
		local ok, res = pcall(function() return HUD:OpenPanel("Donations") end)
		if ok and res == true then return end
	end
	if frame then frame.Visible = true end
end

function DonationsController:Close()
	local HUD = Loader.HUDController
	if HUD and typeof(HUD.ClosePanel) == "function" then
		pcall(function() HUD:ClosePanel("Donations") end)
		return
	end
	if frame then frame.Visible = false end
end

-- Through Open/Close, not a raw `.Visible = not .Visible`. The bare flip skipped the
-- open/close tween and the blur entirely, and — because it never told HUDController
-- anything — left the panel showing on top of whatever else was already open.
function DonationsController:Toggle()
	local HUD = Loader.HUDController
	if HUD and typeof(HUD.IsPanelOpen) == "function" then
		local ok, open = pcall(function() return HUD:IsPanelOpen("Donations") end)
		if ok then
			if open then self:Close() else self:Open() end
			return
		end
	end
	if frame and frame.Visible then self:Close() else self:Open() end
end

-- Connect every map's Donate prompt. Each world is its own PLACE, but the prompt is
-- authored identically in all of them, so matching on the prompt itself resolves
-- everywhere without knowing the map layout.
--
-- ⚠️ Watches WORKSPACE, not the Leaderboards folder. StreamingEnabled is ON, so the
-- board may not exist client-side when Start runs — scoping the search to
-- Maps.AllSubFolders("Leaderboards") found 0 folders on a streamed join and then bound
-- nothing for the whole session. A workspace-wide sweep plus a DescendantAdded watch
-- catches it whenever it streams in.
function DonationsController:_bindPrompts(): number
	local seen: { [Instance]: boolean } = {}
	local bound = 0

	local function isDonatePrompt(inst: Instance): boolean
		if not inst:IsA("ProximityPrompt") then return false end
		if inst.ActionText == "Donate" then return true end
		local parent = inst.Parent
		return parent ~= nil and parent.Name == "Donate"
	end

	local function bind(inst: Instance)
		if seen[inst] or not isDonatePrompt(inst) then return end
		seen[inst] = true
		bound += 1
		local prompt = inst :: ProximityPrompt
		prompt.Triggered:Connect(function(who)
			if who == player then self:Open() end
		end)
	end

	for _, d in ipairs(workspace:GetDescendants()) do bind(d) end
	workspace.DescendantAdded:Connect(bind)
	return bound
end

function DonationsController:Init() end

function DonationsController:Start()
	local playerGui = player:WaitForChild("PlayerGui", 30)
	if not playerGui then return end

	local panel = UIKit.Panel(playerGui, "Donations", 30)
	if not panel then
		warn("[DonationsController] no Donations panel in PlayerGui; controller idle")
		return
	end

	frame = panel.Frame
	local holder = UIKit.Resolve(panel.Content, { "ScrollingFrame" })
	if not holder then
		warn("[DonationsController] Donations.Frame.Content.ScrollingFrame not found; controller idle")
		return
	end
	wireCards(holder)

	-- NOTE: no Close wiring here — HUDController owns Header.ButtonExit for every
	-- panel, and a second handler would just fight it.

	local bound = self:_bindPrompts()
	if bound == 0 then
		warn("[DonationsController] no Donate prompt in workspace yet — will bind when one streams in")
	end
end

return DonationsController
