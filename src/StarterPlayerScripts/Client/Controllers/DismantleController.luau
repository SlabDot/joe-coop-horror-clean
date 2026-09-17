--!strict
--[[
	DismantleController (client) — ModuleLoader framework (NOT Knit).
	-------------------------------------------------------------------------
	When the "Dismantle" tool is equipped, highlights placed items on the player's
	own plot on hover; clicking picks one up — the server takes the copy off the plot
	and puts it straight back in the backpack (DismantleService), so rearranging the
	lot costs nothing. Placed items live in <plot>.PlacedDecor (DecorService).

	"DismantleDecor" is registered in PacketSync and handled by DismantleService; it is
	still resolved in pcall so the highlight UX degrades gracefully if it is missing.

	Expects: a Tool named "Dismantle" (granted by DismantleService).
--]]

local Players           = game:GetService("Players")
local RunService        = game:GetService("RunService")
local UserInputService  = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Maps = require(ReplicatedStorage.Shared.Util.Maps)

local LocalPlayer = Players.LocalPlayer
local camera = workspace.CurrentCamera

local DismantleController = {}

local DECOR_FOLDERS = { "PlacedDecor", "PlacedDecorations", "Decorations" }

-- Hover tint. NOT red: red is "you can't place that here" everywhere else in the
-- build UI, and this tool no longer destroys anything — it lifts an item back into
-- the backpack. Cyan reads as "pick this up" without borrowing the reject colour.
local HOVER_TINT = Color3.fromRGB(90, 210, 255)

local highlight: Highlight? = nil
local hoveredModel: Instance? = nil
local renderConn: RBXScriptConnection? = nil
local myPlot: Instance? = nil

local DismantleDecorPacket: any = nil

local function refreshMyPlot()
	myPlot = Maps.FindOwnedPlot(LocalPlayer.UserId)
end

local function findModelInFolder(part: Instance, folder: Instance?): Instance?
	if not folder then return nil end
	local current: Instance? = part
	while current and current ~= workspace do
		if current.Parent == folder then return current end
		current = current.Parent
	end
	return nil
end

local function findPlacedModel(part: Instance): Instance?
	if not myPlot then refreshMyPlot() end
	if not myPlot then return nil end

	for _, fname in ipairs(DECOR_FOLDERS) do
		local model = findModelInFolder(part, myPlot:FindFirstChild(fname))
		if model then return model end
	end
	return nil
end

local function clearHighlight()
	if highlight then highlight:Destroy(); highlight = nil end
	hoveredModel = nil
end

local function update()
	local mousePos = UserInputService:GetMouseLocation()
	local ray = camera:ViewportPointToRay(mousePos.X, mousePos.Y)

	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	local char = LocalPlayer.Character
	if char then params.FilterDescendantsInstances = { char } end

	local result = workspace:Raycast(ray.Origin, ray.Direction * 5000, params)
	local model = result and findPlacedModel(result.Instance) or nil

	if model ~= hoveredModel then
		clearHighlight()
		hoveredModel = model
		if model then
			local hl = Instance.new("Highlight")
			hl.Name = "DismantleHighlight"
			hl.FillColor = HOVER_TINT
			hl.FillTransparency = 0.5
			hl.OutlineColor = HOVER_TINT
			hl.DepthMode = Enum.HighlightDepthMode.AlwaysOnTop
			hl.Parent = model
			highlight = hl
		end
	end
end

local function onEquipped(tool: Tool)
	if tool.Name ~= "Dismantle" then return end
	refreshMyPlot()
	if renderConn then renderConn:Disconnect() end
	renderConn = RunService.RenderStepped:Connect(update)
end

local function onUnequipped(tool: Tool)
	if tool.Name ~= "Dismantle" then return end
	if renderConn then renderConn:Disconnect(); renderConn = nil end
	clearHighlight()
end

local function onActivated(tool: Tool)
	if tool.Name ~= "Dismantle" or not hoveredModel then return end
	if DismantleDecorPacket then
		local target = hoveredModel
		pcall(function() DismantleDecorPacket:Fire({ decor = target }) end)
	end
	clearHighlight()
end

local function bindTool(tool: Instance)
	if not tool:IsA("Tool") or tool.Name ~= "Dismantle" then return end
	tool.Equipped:Connect(function() onEquipped(tool) end)
	tool.Unequipped:Connect(function() onUnequipped(tool) end)
	tool.Activated:Connect(function() onActivated(tool) end)
end

function DismantleController:Init() end

function DismantleController:Start()
	local ok, packet = pcall(function() return Packet("DismantleDecor") end)
	DismantleDecorPacket = (ok and packet) or nil
	if not DismantleDecorPacket then
		warn("[DismantleController] DismantleDecor packet not registered; clicks won't dismantle")
	end

	local function watch(parent: Instance)
		for _, c in ipairs(parent:GetChildren()) do bindTool(c) end
		parent.ChildAdded:Connect(bindTool)
	end

	local backpack = LocalPlayer:WaitForChild("Backpack")
	watch(backpack)
	if LocalPlayer.Character then watch(LocalPlayer.Character) end
	LocalPlayer.CharacterAdded:Connect(function(char) watch(char) end)

	refreshMyPlot()
end

return DismantleController
