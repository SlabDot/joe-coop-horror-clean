--!strict
--[[
	GiftController (client) — ported onto the ModuleLoader framework (NOT Knit).
	---------------------------------------------------------------------------
	Public API:
	    GiftController:Open(productId)   -- pick a friend, then gift `productId`

	Other controllers (e.g. ShopController / DecorController) can call
	Loader.GiftController:Open(productId).

	UI NOTE: our UI has NO dedicated Gift picker panel (unlike the reference,
	which had HUD.Center.Gift with a Template card). To stay functional without
	editing other files / templates, this controller BUILDS a minimal picker
	ScreenGui at runtime listing the other players in the server. Clicking a
	player fires GiftPrepare { productId, targetUserId } and the server
	(GiftService) prompts the gifter to buy + redirects the grant.

	Graceful fallbacks:
	  * productId of 0 / nil  -> Notify "Coming soon!" (mock-safe), no panel.
	  * no other players      -> Notify "No one else is here to gift to!".

	This controller also auto-wires every ButtonGift found under the ItemShop /
	Decor item frames. Since those frames carry no Robux product id in this UI,
	the wired buttons resolve to product id 0 and Notify "Coming soon!" — the
	real ids should be filled into PremiumShopConfig and passed via :Open().

	Packets used (pre-registered in Shared.PacketSync — none added here):
	  GiftPrepare  client -> server  { productId, targetUserId }
	  Notify       server -> client  { text, kind }
--]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)

local GiftPrepare = Packet("GiftPrepare")

local LocalPlayer = Players.LocalPlayer

local GiftController = {}

local gui: ScreenGui?
local listFrame: Frame?
local currentProductId: number? = nil

local function notify(text: string, kind: string?)
	local NotificationController = Loader.NotificationController
	if NotificationController and NotificationController.Show then
		pcall(function() NotificationController:Show(text, kind) end)
	else
		warn("[GiftController] " .. text)
	end
end

-- ===== minimal runtime-built picker =====

local function buildGui(): ScreenGui?
	if gui and gui.Parent then return gui end
	local playerGui = LocalPlayer:WaitForChild("PlayerGui", 30) :: Instance?
	if not playerGui then return nil end

	local screen = Instance.new("ScreenGui")
	screen.Name = "GiftPicker"
	screen.ResetOnSpawn = false
	screen.Enabled = false
	screen.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	screen.DisplayOrder = 60
	screen.Parent = playerGui

	local panel = Instance.new("Frame")
	panel.Name = "Panel"
	panel.AnchorPoint = Vector2.new(0.5, 0.5)
	panel.Position = UDim2.fromScale(0.5, 0.5)
	panel.Size = UDim2.fromScale(0.35, 0.5)
	panel.BackgroundColor3 = Color3.fromRGB(30, 30, 38)
	panel.BorderSizePixel = 0
	panel.Parent = screen
	local pc = Instance.new("UICorner"); pc.CornerRadius = UDim.new(0, 12); pc.Parent = panel

	local title = Instance.new("TextLabel")
	title.Name = "Title"
	title.Size = UDim2.new(1, -16, 0, 40)
	title.Position = UDim2.fromOffset(8, 8)
	title.BackgroundTransparency = 1
	title.Text = "Pick a friend to gift"
	title.Font = Enum.Font.GothamBold
	title.TextSize = 22
	title.TextColor3 = Color3.fromRGB(255, 255, 255)
	title.Parent = panel

	local close = Instance.new("TextButton")
	close.Name = "Close"
	close.AnchorPoint = Vector2.new(1, 0)
	close.Position = UDim2.new(1, -8, 0, 8)
	close.Size = UDim2.fromOffset(40, 40)
	close.BackgroundColor3 = Color3.fromRGB(200, 60, 60)
	close.Text = "X"
	close.Font = Enum.Font.GothamBold
	close.TextSize = 22
	close.TextColor3 = Color3.fromRGB(255, 255, 255)
	close.Parent = panel
	local cc = Instance.new("UICorner"); cc.CornerRadius = UDim.new(0, 8); cc.Parent = close
	close.MouseButton1Click:Connect(function()
		GiftController:Close()
	end)

	local scroll = Instance.new("ScrollingFrame")
	scroll.Name = "List"
	scroll.Position = UDim2.new(0, 8, 0, 56)
	scroll.Size = UDim2.new(1, -16, 1, -64)
	scroll.BackgroundTransparency = 1
	scroll.BorderSizePixel = 0
	scroll.ScrollBarThickness = 6
	scroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
	scroll.CanvasSize = UDim2.new()
	scroll.Parent = panel
	local layout = Instance.new("UIListLayout")
	layout.Padding = UDim.new(0, 6)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = scroll

	gui = screen
	listFrame = scroll
	return screen
end

local function clearList()
	if not listFrame then return end
	for _, child in ipairs(listFrame:GetChildren()) do
		if child:IsA("TextButton") then
			child:Destroy()
		end
	end
end

local function addPlayerRow(other: Player)
	if not listFrame then return end
	local row = Instance.new("TextButton")
	row.Name = "Row_" .. other.UserId
	row.Size = UDim2.new(1, 0, 0, 44)
	row.BackgroundColor3 = Color3.fromRGB(50, 50, 62)
	row.Text = "  Gift to " .. other.DisplayName
	row.TextXAlignment = Enum.TextXAlignment.Left
	row.Font = Enum.Font.GothamMedium
	row.TextSize = 18
	row.TextColor3 = Color3.fromRGB(255, 255, 255)
	row.Parent = listFrame
	local rc = Instance.new("UICorner"); rc.CornerRadius = UDim.new(0, 8); rc.Parent = row

	row.MouseButton1Click:Connect(function()
		local pid = currentProductId
		if not pid or pid == 0 then
			notify("Coming soon!", "info")
			GiftController:Close()
			return
		end
		pcall(function()
			GiftPrepare:Fire({ productId = pid, targetUserId = other.UserId })
		end)
		GiftController:Close()
	end)
end

-- ===== public API =====

function GiftController:Open(productId: number?)
	local pid = tonumber(productId)
	if not pid or pid == 0 then
		-- Mock-safe: nothing real to sell yet.
		notify("Coming soon!", "info")
		return
	end
	currentProductId = pid

	local screen = buildGui()
	if not screen then return end

	clearList()
	local others = {}
	for _, plr in ipairs(Players:GetPlayers()) do
		if plr ~= LocalPlayer then
			table.insert(others, plr)
		end
	end

	if #others == 0 then
		notify("No one else is here to gift to!", "info")
		return
	end

	for _, plr in ipairs(others) do
		addPlayerRow(plr)
	end
	screen.Enabled = true
end

function GiftController:Close()
	currentProductId = nil
	if gui then gui.Enabled = false end
	clearList()
end

-- Gift buttons are bound by the controller that owns each card (StoreController for
-- the Store header), because only it knows the product id to gift.

-- ===== lifecycle =====

function GiftController:Init()
end

function GiftController:Start()
	-- Built lazily on first :Open(); nothing to do up front. Entry points are
	-- bound by whoever owns the button (ShopController / StoreController).
end

return GiftController
