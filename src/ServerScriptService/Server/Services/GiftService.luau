--!strict
--[[
	GiftService (server) — ported onto the ModuleLoader framework (NOT Knit).
	Lets a player gift a Robux dev product to another player in the server.

	Flow:
	  1. Client fires GiftPrepare { productId, targetUserId }.
	  2. We validate: payload shape, target exists & is online, not self.
	  3. We remember the intent (pending[buyerUserId]) so MonetizationService's
	     ProcessReceipt can redirect the grant to the recipient.
	  4. We prompt the GIFTER to actually buy the product via
	     MarketplaceService:PromptProductPurchase.

	Mock-safe: a productId of 0 (placeholder ids in PremiumShopConfig) never
	prompts — we Notify "Coming soon!" instead.

	MonetizationService should call GiftService:ConsumePending(buyerUserId, productId)
	inside its receipt handler; if it returns a Player, grant to THAT player.

	Packets used (pre-registered in Shared.PacketSync — none added here):
	  GiftPrepare  client -> server  { productId, targetUserId }
	  Notify       server -> client  { text, kind }
--]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local MarketplaceService = game:GetService("MarketplaceService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)

local GiftPrepare = Packet("GiftPrepare")
local Notify = Packet("Notify")

local EXPIRY_SECONDS = 300 -- pending intent lifetime

local GiftService = {}

-- [buyerUserId] = { productId, targetUserId, expiresAt }
local pending: { [number]: { productId: number, targetUserId: number, expiresAt: number } } = {}

local function notify(player: Player, text: string, kind: string?)
	pcall(function()
		Notify:FireClient(player, { text = text, kind = kind or "info" })
	end)
end

-- Called by MonetizationService.ProcessReceipt. Returns the recipient Player if
-- there is a valid pending gift for this buyer/product, else nil. Consumes it.
function GiftService:ConsumePending(buyerUserId: number, productId: number): Player?
	local entry = pending[buyerUserId]
	if not entry then return nil end
	if entry.productId ~= productId then return nil end
	if entry.expiresAt <= os.time() then
		pending[buyerUserId] = nil
		return nil
	end
	pending[buyerUserId] = nil
	return Players:GetPlayerByUserId(entry.targetUserId)
end

function GiftService:_handlePrepare(player: Player, payload: any)
	if typeof(payload) ~= "table" then return end

	local productId = tonumber(payload.productId)
	local targetUserId = tonumber(payload.targetUserId)
	if not productId or not targetUserId then return end
	if targetUserId == player.UserId then
		notify(player, "You can't gift yourself!", "error")
		return
	end

	local target = Players:GetPlayerByUserId(targetUserId)
	if not target then
		notify(player, "That player has left the game.", "error")
		return
	end

	-- Mock-safe: placeholder product id -> no real prompt.
	if productId == 0 then
		notify(player, "Coming soon!", "info")
		return
	end

	-- Remember intent so the receipt handler can redirect the grant.
	pending[player.UserId] = {
		productId = productId,
		targetUserId = targetUserId,
		expiresAt = os.time() + EXPIRY_SECONDS,
	}

	-- Prompt the GIFTER to buy.
	local ok = pcall(function()
		MarketplaceService:PromptProductPurchase(player, productId)
	end)
	if not ok then
		pending[player.UserId] = nil
		notify(player, "Purchase failed!", "error")
	end
end

function GiftService:Init()
end

function GiftService:Start()
	GiftPrepare.OnServerEvent:Connect(function(player, payload)
		self:_handlePrepare(player, payload)
	end)

	Players.PlayerRemoving:Connect(function(player)
		pending[player.UserId] = nil
	end)

	-- Periodic sweep of expired entries.
	task.spawn(function()
		while true do
			task.wait(30)
			local now = os.time()
			for userId, entry in pairs(pending) do
				if entry.expiresAt <= now then
					pending[userId] = nil
				end
			end
		end
	end)
end

return GiftService
