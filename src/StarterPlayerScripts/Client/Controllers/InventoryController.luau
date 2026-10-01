--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Janitor = require(ReplicatedStorage.Packages.Janitor)
local CraftingConfig = require(ReplicatedStorage.Shared.Config.CraftingConfig)
local HudKit = require(ReplicatedStorage.Shared.Util.HudKit)
local ItemPreview = require(ReplicatedStorage.Shared.Util.ItemPreview)
local Log = require(ReplicatedStorage.Shared.Util.Log)

local CarrySnapshot = Packet("CarrySnapshot")

local SLOT_NAME = "Slot"
local PANEL_NAME = "Inventory"
local FILL_TWEEN = TweenInfo.new(0.25, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
local ROOMY_COLOR = Color3.fromRGB(110, 210, 120)
local TIGHT_COLOR = Color3.fromRGB(240, 190, 70)
local FULL_COLOR = Color3.fromRGB(230, 80, 70)
local TIGHT_FRACTION = 0.75

type Row = {
	frame: Frame,
	preview: ItemPreview.Preview?,
	materialId: string,
}

type Capacity = {
	label: TextLabel?,
	fill: GuiObject?,
}

local InventoryController = {}

local log = Log.new("InventoryController")
local list: ScrollingFrame? = nil
local slotTemplate: Frame? = nil
local emptyLabel: TextLabel? = nil
local searchBox: TextBox? = nil
local capacity: Capacity? = nil
local rows: { [string]: Row } = {}
local rowJanitor = Janitor.new()
local lastMaterials: { [string]: number } = {}

local function matchesSearch(materialId: string): boolean
	local query = if searchBox then string.lower(searchBox.Text) else ""
	if query == "" then
		return true
	end
	local name = string.lower(ItemPreview.DisplayName("Material", materialId))
	return string.find(name, query, 1, true) ~= nil
end

local function rowFor(materialId: string, scroller: ScrollingFrame, template: Frame): Row
	local existing = rows[materialId]
	if existing then
		return existing
	end
	local frame = template:Clone()
	frame.Name = SLOT_NAME
	frame.Visible = true
	local holder = frame:FindFirstChild("Preview")
	local preview = if holder and holder:IsA("GuiObject") then ItemPreview.new(holder, holder.ZIndex) else nil
	if preview then
		preview:Show("Material", materialId)
	else
		local material = CraftingConfig.GetMaterial(materialId)
		HudKit.SetIcon(frame, "Icon", if material then material.Icon else "")
	end
	HudKit.SetLabel(frame, "ItemName", ItemPreview.DisplayName("Material", materialId))
	frame.Parent = scroller

	local row: Row = { frame = frame, preview = preview, materialId = materialId }
	rows[materialId] = row
	rowJanitor:Add(function()
		if preview then
			preview:Destroy()
		end
		frame:Destroy()
	end, true, materialId)
	return row
end

local function render(materials: { [string]: number })
	local scroller, template = list, slotTemplate
	if not scroller or not template then
		return
	end

	for materialId in rows do
		if not materials[materialId] then
			rows[materialId] = nil
			rowJanitor:Remove(materialId)
		end
	end

	local shown = 0
	for order, materialId in HudKit.SortedKeys(materials) do
		local row = rowFor(materialId, scroller, template)
		row.frame.LayoutOrder = order
		HudKit.SetLabel(row.frame, "Amount", `x{materials[materialId]}`)
		local visible = matchesSearch(materialId)
		row.frame.Visible = visible
		if visible then
			shown += 1
		end
	end

	if emptyLabel then
		emptyLabel.Visible = shown == 0
		emptyLabel.Text = if next(materials) then "Nothing matches that search." else "You aren't carrying anything yet."
	end
end

local function renderCapacity(units: number, cap: number)
	local bar = capacity
	if not bar or cap <= 0 then
		return
	end
	local fraction = math.clamp(units / cap, 0, 1)
	if bar.label then
		bar.label.Text = `Carrying {units}/{cap}`
	end
	local fill = bar.fill
	if fill then
		fill.Visible = units > 0
		TweenService:Create(fill, FILL_TWEEN, {
			Size = UDim2.fromScale(fraction, 1),
			BackgroundColor3 = if units >= cap then FULL_COLOR
				elseif fraction >= TIGHT_FRACTION then TIGHT_COLOR
				else ROOMY_COLOR,
		}):Play()
	end
end

-- HUDController owns panel visibility: it holds the exclusivity rule, the motion and the
-- Close/opener wiring for every panel. This controller only fills the one it is handed.
function InventoryController:IsOpen(): boolean
	return Loader.HUDController:IsPanelOpen(PANEL_NAME)
end

function InventoryController:SetOpen(open: boolean)
	if open then
		Loader.HUDController:OpenPanel(PANEL_NAME)
	else
		Loader.HUDController:ClosePanel(PANEL_NAME)
	end
end

function InventoryController:Toggle()
	Loader.HUDController:TogglePanel(PANEL_NAME)
end

function InventoryController:Init() end

function InventoryController:Start()
	local inventory = HudKit.Panel(PANEL_NAME)
	if not inventory then
		log:Warn("Main.Inventory not found; controller idle")
		return
	end

	local scroller = inventory:FindFirstChild("ScrollingFrame")
	if not scroller or not scroller:IsA("ScrollingFrame") then
		log:Warn("Main.Inventory.ScrollingFrame not found; controller idle")
		return
	end
	list = scroller

	slotTemplate = HudKit.TakeTemplate(scroller, SLOT_NAME)
	if not slotTemplate then
		log:Warn("no '%s' template in Main.Inventory.ScrollingFrame; controller idle", SLOT_NAME)
		return
	end

	local empty = inventory:FindFirstChild("Empty")
	if empty and empty:IsA("TextLabel") then
		empty.Visible = true
		emptyLabel = empty
	end

	local capFrame = inventory:FindFirstChild("Capacity")
	if capFrame then
		local label = capFrame:FindFirstChild("Label")
		local track = capFrame:FindFirstChild("Track")
		local fill = track and track:FindFirstChild("Fill")
		capacity = {
			label = if label and label:IsA("TextLabel") then label else nil,
			fill = if fill and fill:IsA("GuiObject") then fill else nil,
		}
		renderCapacity(0, CraftingConfig.Carry.MaterialCapacity)
	end

	local search = inventory:FindFirstChild("SearchBox")
	local box = search and search:FindFirstChildWhichIsA("TextBox")
	if box then
		searchBox = box
		box.Text = ""
		box:GetPropertyChangedSignal("Text"):Connect(function()
			render(lastMaterials)
		end)
	end

	CarrySnapshot.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" or type(data.materials) ~= "table" then
			return
		end
		local materials: { [string]: number } = {}
		for materialId, count in data.materials do
			if type(materialId) == "string" and type(count) == "number" and count > 0 then
				materials[materialId] = count
			end
		end
		lastMaterials = materials
		render(materials)
		if type(data.materialUnits) == "number" and type(data.materialCapacity) == "number" then
			renderCapacity(data.materialUnits, data.materialCapacity)
		end
	end)
end

return InventoryController
