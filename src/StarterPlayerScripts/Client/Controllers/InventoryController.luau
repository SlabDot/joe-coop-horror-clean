--!strict
local ContextActionService = game:GetService("ContextActionService")
local GuiService = game:GetService("GuiService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local CraftingConfig = require(ReplicatedStorage.Shared.Config.CraftingConfig)
local HotbarConfig = require(ReplicatedStorage.Shared.Config.HotbarConfig)
local HudKit = require(ReplicatedStorage.Shared.Util.HudKit)
local InputMode = require(ReplicatedStorage.Shared.Util.InputMode)
local ItemPreview = require(ReplicatedStorage.Shared.Util.ItemPreview)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local UIAnim = require(script.Parent:WaitForChild("UIAnim"))

local CarrySnapshot = Packet("CarrySnapshot")
local CraftSnapshot = Packet("CraftSnapshot")

local PANEL_NAME = "Inventory"
local TOGGLE_KEY = Enum.KeyCode.B
local CLOSE_ACTION = "InventoryClose"
local CLOSE_PRIORITY = Enum.ContextActionPriority.High.Value + 10

local BG = Color3.fromRGB(8, 6, 7)
local CARD = Color3.fromRGB(20, 16, 17)
local CREAM = Color3.fromRGB(226, 216, 196)
local MUTED = Color3.fromRGB(150, 142, 128)
local RED = Color3.fromRGB(205, 35, 35)
local FONT = Enum.Font.SpecialElite

local HEADER_HEIGHT = 46
local PAD = 14
local CELL = Vector2.new(84, 100)
local TOOL_CELL = 68
local TOOL_ROW = TOOL_CELL + 6
local DETAIL_SHARE = 0.38
local PANEL_SIZE = UDim2.fromScale(0.64, 0.74)
local PANEL_MAX = Vector2.new(900, 580)

type Kind = "Material" | "Item"
type Pick = { kind: Kind, id: string }
type Cell = { frame: Frame, button: TextButton, stroke: UIStroke, preview: ItemPreview.Preview?, pick: Pick }
type KnownRecipe = { id: string, name: string, required: { [string]: number }, craftable: boolean }

local InventoryController = {}

local log = Log.new("InventoryController")
local panel: Frame? = nil
local grid: ScrollingFrame? = nil
local toolRow: ScrollingFrame? = nil
local emptyLabel: TextLabel? = nil
local capacityLabel: TextLabel? = nil
local capacityFill: Frame? = nil
local carriedLabel: TextLabel? = nil
local detail: {
	icon: ImageLabel,
	preview: ItemPreview.Preview,
	name: TextLabel,
	kind: TextLabel,
	body: TextLabel,
	usedIn: TextLabel,
}? = nil
local cells: { Cell } = {}
local materials: { [string]: number } = {}
local items: { { itemId: string, charges: number } } = {}
local units = 0
local capacity = CraftingConfig.Carry.MaterialCapacity
local itemCapacity = CraftingConfig.Carry.ItemCapacity
local known: { KnownRecipe }? = nil
local picked: Pick? = nil
local wasOpen = false

local function text(name: string, parent: Instance, size: number, color: Color3?): TextLabel
	local label = Instance.new("TextLabel")
	label.Name = name
	label.BackgroundTransparency = 1
	label.Font = FONT
	label.TextSize = size
	label.TextColor3 = color or CREAM
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.TextYAlignment = Enum.TextYAlignment.Top
	label.TextWrapped = true
	label.Parent = parent
	return label
end

local function frame(name: string, parent: Instance): Frame
	local made = Instance.new("Frame")
	made.Name = name
	made.BackgroundTransparency = 1
	made.BorderSizePixel = 0
	made.Parent = parent
	return made
end

local function outline(parent: GuiObject, transparency: number): UIStroke
	local stroke = Instance.new("UIStroke")
	stroke.Color = CREAM
	stroke.Transparency = transparency
	stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	stroke.Parent = parent
	return stroke
end

local function corner(parent: GuiObject, radius: number)
	local made = Instance.new("UICorner")
	made.CornerRadius = UDim.new(0, radius)
	made.Parent = parent
end

local function iconOf(pick: Pick): string
	if pick.kind == "Material" then
		local material = CraftingConfig.GetMaterial(pick.id)
		return if material then material.Icon else ""
	end
	local recipe = CraftingConfig.GetRecipe(pick.id)
	return if recipe then recipe.Icon else ""
end

local function drawIcon(icon: ImageLabel, preview: ItemPreview.Preview, pick: Pick)
	local image = iconOf(pick)
	icon.Image = image
	if image ~= "" then
		preview:Clear()
	else
		preview:Show(pick.kind, pick.id)
	end
end

local function knownRecipes(): { KnownRecipe }
	if known then
		return known
	end
	local fallback: { KnownRecipe } = {}
	for _, id in CraftingConfig.CraftableIds() do
		local recipe = CraftingConfig.Recipes[id]
		if not recipe.RevealedBy and not recipe.Stage then
			table.insert(fallback, { id = id, name = recipe.Name, required = recipe.Required, craftable = false })
		end
	end
	return fallback
end

local function usedInText(materialId: string): string
	local lines = {}
	for _, recipe in knownRecipes() do
		local need = recipe.required[materialId]
		if need then
			local ready = if recipe.craftable then "  - ready" else ""
			table.insert(lines, `{recipe.name}  x{need}{ready}`)
		end
	end
	if #lines == 0 then
		return "Not in any recipe you know yet."
	end
	return "Used in:\n" .. table.concat(lines, "\n")
end

local function itemHint(itemId: string): string
	local recipe = CraftingConfig.GetRecipe(itemId)
	if not recipe then
		return ""
	end
	local slot = 0
	for index, item in items do
		if item.itemId == itemId then
			slot = index
			break
		end
	end
	local mode = InputMode.Current()
	local holdKey = if mode == "Gamepad" then "L1/R1" elseif mode == "Touch" then "tap its slot" else tostring(slot)
	local useKey = if mode == "Gamepad" then "R2" elseif mode == "Touch" then "the Use button" else "left click"
	if HotbarConfig.Throw.Uses[recipe.Use] then
		return `Hold it with {holdKey}. Hold {useKey} to wind up, let go to throw.`
	end
	return `Hold it with {holdKey}, then {useKey} to use.`
end

local function renderDetail()
	local pane = detail
	if not pane then
		return
	end
	local pick = picked
	if not pick then
		pane.icon.Image = ""
		pane.preview:Clear()
		pane.name.Text = "Your bag"
		pane.kind.Text = ""
		pane.body.Text = "Pick something up to see what it is for."
		pane.usedIn.Text = ""
		return
	end
	drawIcon(pane.icon, pane.preview, pick)
	if pick.kind == "Material" then
		local material = CraftingConfig.GetMaterial(pick.id)
		pane.name.Text = if material then material.Name else pick.id
		pane.kind.Text = if material then `{material.Rarity} material  -  carrying {materials[pick.id] or 0}` else ""
		pane.body.Text = if material then material.Description else ""
		pane.usedIn.Text = usedInText(pick.id)
		return
	end
	local recipe = CraftingConfig.GetRecipe(pick.id)
	local charges = 0
	for _, item in items do
		if item.itemId == pick.id then
			charges = item.charges
			break
		end
	end
	pane.name.Text = if recipe then recipe.Name else pick.id
	pane.kind.Text = if recipe and recipe.Charges > 1 then `Tool  -  {charges}/{recipe.Charges} uses left` else "Tool"
	pane.body.Text = if recipe then recipe.Description else ""
	pane.usedIn.Text = itemHint(pick.id)
end

local function paintPicked()
	for _, cell in cells do
		local on = picked ~= nil and cell.pick.kind == picked.kind and cell.pick.id == picked.id
		cell.stroke.Transparency = if on then 0 else 0.8
		cell.stroke.Thickness = if on then 2 else 1
		cell.frame.BackgroundTransparency = if on then 0.05 else 0.3
	end
end

local function pick(choice: Pick)
	picked = choice
	paintPicked()
	renderDetail()
end

local function makeCell(parent: Instance, choice: Pick, order: number, caption: string?, amount: string): Cell
	local cell = Instance.new("Frame")
	cell.Name = "Cell"
	cell.LayoutOrder = order
	cell.BackgroundColor3 = CARD
	cell.BackgroundTransparency = 0.3
	cell.BorderSizePixel = 0
	corner(cell, 4)
	local stroke = outline(cell, 0.8)

	local icon = Instance.new("ImageLabel")
	icon.Name = "Icon"
	icon.AnchorPoint = Vector2.new(0.5, 0)
	icon.Position = UDim2.new(0.5, 0, 0, 6)
	icon.Size = if caption then UDim2.new(1, -20, 1, -40) else UDim2.new(1, -14, 1, -14)
	icon.BackgroundTransparency = 1
	icon.ScaleType = Enum.ScaleType.Fit
	icon.Parent = cell
	local preview = ItemPreview.new(icon)
	drawIcon(icon, preview, choice)

	if caption then
		local name = text("Name", cell, 13)
		name.AnchorPoint = Vector2.new(0.5, 1)
		name.Position = UDim2.new(0.5, 0, 1, -4)
		name.Size = UDim2.new(1, -8, 0, 28)
		name.TextXAlignment = Enum.TextXAlignment.Center
		name.TextYAlignment = Enum.TextYAlignment.Bottom
		name.Text = caption
	end

	local count = text("Amount", cell, 16)
	count.AnchorPoint = Vector2.new(1, 0)
	count.Position = UDim2.new(1, -5, 0, 3)
	count.Size = UDim2.fromOffset(40, 18)
	count.TextXAlignment = Enum.TextXAlignment.Right
	count.TextStrokeTransparency = 0.4
	count.Text = amount

	local button = Instance.new("TextButton")
	button.Name = "Pick"
	button.Size = UDim2.fromScale(1, 1)
	button.BackgroundTransparency = 1
	button.Text = ""
	button.ZIndex = 3
	button:SetAttribute("NoHover", true)
	button.Parent = cell
	button.Activated:Connect(function()
		pick(choice)
	end)
	button.MouseEnter:Connect(function()
		pick(choice)
	end)
	button.SelectionGained:Connect(function()
		pick(choice)
	end)

	cell.Parent = parent
	return { frame = cell, button = button, stroke = stroke, preview = preview, pick = choice }
end

local function clearCells()
	for _, cell in cells do
		if cell.preview then
			cell.preview:Destroy()
		end
		cell.frame:Destroy()
	end
	table.clear(cells)
end

local function stillCarried(choice: Pick): boolean
	if choice.kind == "Material" then
		return (materials[choice.id] or 0) > 0
	end
	for _, item in items do
		if item.itemId == choice.id then
			return true
		end
	end
	return false
end

local function render()
	local list, row = grid, toolRow
	if not list or not row then
		return
	end
	clearCells()

	local ids = HudKit.SortedKeys(materials)
	for order, materialId in ids do
		local material = CraftingConfig.GetMaterial(materialId)
		local choice: Pick = { kind = "Material", id = materialId }
		local caption = if material then material.Name else materialId
		local ok, cell = pcall(makeCell, list, choice, order, caption, `x{materials[materialId]}`)
		if ok then
			table.insert(cells, cell)
		else
			log:Warn("material cell '%s' failed: %s", materialId, debug.traceback(tostring(cell)))
		end
	end
	for order, item in items do
		local recipe = CraftingConfig.GetRecipe(item.itemId)
		local amount = if recipe and recipe.Charges > 1 then `{item.charges}/{recipe.Charges}` else ""
		local choice: Pick = { kind = "Item", id = item.itemId }
		local ok, cell = pcall(makeCell, row, choice, order, nil, amount)
		if ok then
			cell.frame.Size = UDim2.fromOffset(TOOL_CELL, TOOL_CELL)
			table.insert(cells, cell)
		else
			log:Warn("item cell '%s' failed: %s", item.itemId, debug.traceback(tostring(cell)))
		end
	end

	if emptyLabel then
		emptyLabel.Visible = #ids == 0
	end
	if capacityLabel then
		capacityLabel.Text = `Materials {units}/{capacity}`
		capacityLabel.TextColor3 = if units >= capacity then RED else MUTED
	end
	if capacityFill then
		capacityFill.Size = UDim2.fromScale(math.clamp(units / math.max(capacity, 1), 0, 1), 1)
		capacityFill.BackgroundColor3 = if units >= capacity then RED else CREAM
	end
	if carriedLabel then
		carriedLabel.Text = if #items == 0 then `Tools 0/{itemCapacity}  -  craft or find one`
			else `Tools {#items}/{itemCapacity}`
	end

	if picked and not stillCarried(picked) then
		picked = nil
	end
	if not picked and cells[1] then
		picked = cells[1].pick
	end
	paintPicked()
	renderDetail()
end

local function isOpen(): boolean
	return panel ~= nil and UIAnim.IsOpen(panel)
end

local function selectForGamepad()
	local root = panel
	if InputMode.Current() ~= "Gamepad" or not root or not isOpen() then
		return
	end
	local selected = GuiService.SelectedObject
	if selected and selected:IsDescendantOf(root) then
		return
	end
	local first = cells[1]
	if first then
		GuiService.SelectedObject = first.button
		return
	end
	local close = root:FindFirstChild("Close")
	if close then
		GuiService.SelectedObject = if close:IsA("GuiButton") then close else close:FindFirstChildWhichIsA("GuiButton", true)
	end
end

local function closeFromInput(_: string, state: Enum.UserInputState): Enum.ContextActionResult
	if state == Enum.UserInputState.Begin then
		InventoryController:SetOpen(false)
	end
	return Enum.ContextActionResult.Sink
end

local function onOpenChanged()
	local open = isOpen()
	if open == wasOpen then
		return
	end
	wasOpen = open
	if open then
		render()
		ContextActionService:BindActionAtPriority(
			CLOSE_ACTION,
			closeFromInput,
			false,
			CLOSE_PRIORITY,
			Enum.KeyCode.ButtonB,
			Enum.KeyCode.Escape
		)
		task.defer(selectForGamepad)
		return
	end
	ContextActionService:UnbindAction(CLOSE_ACTION)
	local selected = GuiService.SelectedObject
	if selected and panel and selected:IsDescendantOf(panel) then
		GuiService.SelectedObject = nil
	end
end

local function sectionTitle(parent: Instance, name: string, value: string): TextLabel
	local label = text(name, parent, 16, MUTED)
	label.Size = UDim2.new(1, 0, 0, 20)
	label.TextYAlignment = Enum.TextYAlignment.Center
	label.Text = value
	return label
end

local function restyleClose(close: Instance)
	if not close:IsA("GuiObject") then
		return
	end
	close.AnchorPoint = Vector2.new(1, 0.5)
	close.Position = UDim2.new(1, -PAD, 0, HEADER_HEIGHT / 2)
	close.Size = UDim2.fromOffset(92, 30)
	close.BackgroundColor3 = BG
	close.BackgroundTransparency = 0.1
	close.ZIndex = 5
	for _, child in close:GetDescendants() do
		if child:IsA("UIGradient") then
			child.Enabled = false
		elseif child:IsA("UIStroke") then
			child.Color = CREAM
			child.Transparency = if child.Name == "Inner" then 1 else 0.6
			child.Thickness = 1
		elseif child:IsA("TextLabel") then
			child.Font = FONT
			child.TextColor3 = CREAM
			child.Text = "Close"
			child.ZIndex = 6
		elseif child:IsA("GuiButton") then
			child.ZIndex = 7
		end
	end
end

local function build(root: Frame)
	for _, child in root:GetChildren() do
		if child.Name ~= "Close" and not child:IsA("UIScale") then
			child:Destroy()
		end
	end
	root.Size = PANEL_SIZE
	root.BackgroundColor3 = BG
	root.BackgroundTransparency = 0.04
	root.SelectionGroup = true
	corner(root, 6)
	outline(root, 0.72)
	local limit = Instance.new("UISizeConstraint")
	limit.MaxSize = PANEL_MAX
	limit.Parent = root
	local close = root:FindFirstChild("Close")
	if close then
		restyleClose(close)
	end

	local title = text("Title", root, 30)
	title.Position = UDim2.fromOffset(PAD, 0)
	title.Size = UDim2.new(0, 120, 0, HEADER_HEIGHT)
	title.TextYAlignment = Enum.TextYAlignment.Center
	title.Text = "Bag"

	local count = text("Capacity", root, 18, MUTED)
	count.Position = UDim2.fromOffset(PAD + 84, 0)
	count.Size = UDim2.new(0, 200, 0, HEADER_HEIGHT)
	count.TextYAlignment = Enum.TextYAlignment.Center
	capacityLabel = count

	local rule = frame("Rule", root)
	rule.BackgroundTransparency = 0.2
	rule.BackgroundColor3 = RED
	rule.Position = UDim2.fromOffset(PAD, HEADER_HEIGHT)
	rule.Size = UDim2.new(1, -PAD * 2, 0, 2)

	local body = frame("Body", root)
	body.Position = UDim2.fromOffset(PAD, HEADER_HEIGHT + PAD)
	body.Size = UDim2.new(1, -PAD * 2, 1, -HEADER_HEIGHT - PAD * 2)

	local left = frame("Contents", body)
	left.Size = UDim2.new(1 - DETAIL_SHARE, -PAD, 1, 0)

	local bar = frame("CapacityBar", left)
	bar.Size = UDim2.new(1, 0, 0, 4)
	bar.BackgroundTransparency = 0.6
	bar.BackgroundColor3 = MUTED
	local fill = frame("Fill", bar)
	fill.BackgroundTransparency = 0.1
	fill.Size = UDim2.fromScale(0, 1)
	capacityFill = fill

	local list = Instance.new("ScrollingFrame")
	list.Name = "Materials"
	list.Position = UDim2.fromOffset(0, 12)
	list.Size = UDim2.new(1, 0, 1, -(12 + 28 + TOOL_ROW + 8))
	list.BackgroundTransparency = 1
	list.BorderSizePixel = 0
	list.ScrollBarThickness = 4
	list.ScrollBarImageColor3 = CREAM
	list.ScrollingDirection = Enum.ScrollingDirection.Y
	list.AutomaticCanvasSize = Enum.AutomaticSize.Y
	list.CanvasSize = UDim2.new()
	list.ClipsDescendants = true
	list.Selectable = false
	list.Parent = left
	local layout = Instance.new("UIGridLayout")
	layout.CellSize = UDim2.fromOffset(CELL.X, CELL.Y)
	layout.CellPadding = UDim2.fromOffset(8, 8)
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Parent = list
	local listPad = Instance.new("UIPadding")
	listPad.PaddingTop = UDim.new(0, 2)
	listPad.PaddingLeft = UDim.new(0, 2)
	listPad.Parent = list
	grid = list

	local empty = text("Empty", left, 16, MUTED)
	empty.Position = UDim2.fromOffset(0, 24)
	empty.Size = UDim2.new(1, 0, 0, 60)
	empty.Text = "Nothing in the bag yet. Scrap, wire and tape lie all over the house."
	emptyLabel = empty

	local tools = frame("Tools", left)
	tools.AnchorPoint = Vector2.new(0, 1)
	tools.Position = UDim2.fromScale(0, 1)
	tools.Size = UDim2.new(1, 0, 0, 28 + TOOL_ROW)
	carriedLabel = sectionTitle(tools, "ToolsTitle", "")
	-- Scrolls sideways: five tools do not fit the left column on a phone.
	local row = Instance.new("ScrollingFrame")
	row.Name = "Row"
	row.Position = UDim2.fromOffset(2, 26)
	row.Size = UDim2.new(1, -2, 0, TOOL_ROW)
	row.BackgroundTransparency = 1
	row.BorderSizePixel = 0
	row.ScrollBarThickness = 3
	row.ScrollBarImageColor3 = CREAM
	row.ScrollingDirection = Enum.ScrollingDirection.X
	row.AutomaticCanvasSize = Enum.AutomaticSize.X
	row.CanvasSize = UDim2.new()
	row.Selectable = false
	row.Parent = tools
	local rowLayout = Instance.new("UIListLayout")
	rowLayout.Padding = UDim.new(0, 8)
	rowLayout.SortOrder = Enum.SortOrder.LayoutOrder
	rowLayout.FillDirection = Enum.FillDirection.Horizontal
	rowLayout.Parent = row
	toolRow = row

	local right = Instance.new("ScrollingFrame")
	right.Name = "Details"
	right.BorderSizePixel = 0
	right.ScrollBarThickness = 3
	right.ScrollBarImageColor3 = CREAM
	right.ScrollingDirection = Enum.ScrollingDirection.Y
	right.AutomaticCanvasSize = Enum.AutomaticSize.Y
	right.CanvasSize = UDim2.new()
	right.Selectable = false
	right.Parent = body
	right.AnchorPoint = Vector2.new(1, 0)
	right.Position = UDim2.fromScale(1, 0)
	right.Size = UDim2.new(DETAIL_SHARE, 0, 1, 0)
	right.BackgroundTransparency = 0.4
	right.BackgroundColor3 = CARD
	corner(right, 4)
	outline(right, 0.85)
	local padding = Instance.new("UIPadding")
	padding.PaddingTop = UDim.new(0, 12)
	padding.PaddingBottom = UDim.new(0, 12)
	padding.PaddingLeft = UDim.new(0, 12)
	padding.PaddingRight = UDim.new(0, 12)
	padding.Parent = right
	local stack = Instance.new("UIListLayout")
	stack.SortOrder = Enum.SortOrder.LayoutOrder
	stack.Padding = UDim.new(0, 6)
	stack.Parent = right

	local icon = Instance.new("ImageLabel")
	icon.Name = "Icon"
	icon.LayoutOrder = 1
	icon.Size = UDim2.fromOffset(84, 84)
	icon.BackgroundTransparency = 1
	icon.ScaleType = Enum.ScaleType.Fit
	icon.Parent = right
	local name = text("Name", right, 22)
	name.LayoutOrder = 2
	name.Size = UDim2.new(1, 0, 0, 0)
	name.AutomaticSize = Enum.AutomaticSize.Y
	local kind = text("Kind", right, 14, MUTED)
	kind.LayoutOrder = 3
	kind.Size = UDim2.new(1, 0, 0, 0)
	kind.AutomaticSize = Enum.AutomaticSize.Y
	local description = text("Description", right, 16)
	description.LayoutOrder = 4
	description.Size = UDim2.new(1, 0, 0, 0)
	description.AutomaticSize = Enum.AutomaticSize.Y
	local usedIn = text("UsedIn", right, 15, MUTED)
	usedIn.LayoutOrder = 5
	usedIn.Size = UDim2.new(1, 0, 0, 0)
	usedIn.AutomaticSize = Enum.AutomaticSize.Y

	detail = {
		icon = icon,
		preview = ItemPreview.new(icon),
		name = name,
		kind = kind,
		body = description,
		usedIn = usedIn,
	}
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
	local hiding = Loader.HidingController
	if not self:IsOpen() and hiding and hiding:IsHidden() then
		return
	end
	Loader.HUDController:TogglePanel(PANEL_NAME)
end

local function inMatchRail(): boolean
	local main = HudKit.Main()
	local left = main and main:FindFirstChild("Left")
	return left ~= nil and left:IsA("GuiObject") and left.Visible
end

function InventoryController:Init() end

function InventoryController:Start()
	local inventory = HudKit.Panel(PANEL_NAME)
	if not inventory then
		log:Warn("Main.Inventory not found; controller idle")
		return
	end
	panel = inventory
	local built = xpcall(build, function(err)
		log:Warn("bag build failed: %s", debug.traceback(tostring(err)))
	end, inventory)
	if not built then
		return
	end

	CarrySnapshot.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" or type(data.materials) ~= "table" then
			return
		end
		materials = data.materials
		items = if type(data.items) == "table" then data.items else {}
		units = if type(data.materialUnits) == "number" then data.materialUnits else 0
		capacity = if type(data.materialCapacity) == "number" then data.materialCapacity else capacity
		itemCapacity = if type(data.itemCapacity) == "number" then data.itemCapacity else itemCapacity
		render()
	end)

	CraftSnapshot.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" or type(data.recipes) ~= "table" then
			return
		end
		local rows: { KnownRecipe } = {}
		for _, row in data.recipes do
			if type(row) == "table" and type(row.id) == "string" and type(row.required) == "table" then
				table.insert(rows, {
					id = row.id,
					name = if type(row.name) == "string" then row.name else row.id,
					required = row.required,
					craftable = row.craftable == true,
				})
			end
		end
		known = rows
		renderDetail()
	end)

	UserInputService.InputBegan:Connect(function(input, processed)
		if processed or input.KeyCode ~= TOGGLE_KEY or UserInputService:GetFocusedTextBox() then
			return
		end
		if self:IsOpen() or inMatchRail() then
			self:Toggle()
		end
	end)

	UIAnim.OnPanelsOpenChanged(onOpenChanged)
	inventory:GetPropertyChangedSignal("Visible"):Connect(onOpenChanged)
	InputMode.Changed(function()
		renderDetail()
		selectForGamepad()
	end)

	render()
end

return InventoryController
