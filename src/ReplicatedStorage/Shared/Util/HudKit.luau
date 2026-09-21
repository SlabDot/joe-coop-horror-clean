--!strict
-- Shared resolution and list-building for StarterGui.Main. Every in-match controller goes
-- through here so the place file's quirks are handled in one file instead of each of them.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local UIKit = require(ReplicatedStorage.Shared.Util.UIKit)

local MAIN_NAME = "Main"
local RESOLVE_TIMEOUT = 30

local HudKit = {}

local cachedMain: Instance? = nil

function HudKit.PlayerGui(): Instance?
	local player = Players.LocalPlayer
	if not player then
		return nil
	end
	return player:WaitForChild("PlayerGui", RESOLVE_TIMEOUT)
end

function HudKit.Main(): Instance?
	if cachedMain and cachedMain.Parent then
		return cachedMain
	end
	local playerGui = HudKit.PlayerGui()
	cachedMain = playerGui and playerGui:WaitForChild(MAIN_NAME, RESOLVE_TIMEOUT)
	return cachedMain
end

function HudKit.Panel(name: string): Frame?
	local main = HudKit.Main()
	local frame = main and main:FindFirstChild(name)
	return if frame and frame:IsA("Frame") then frame else nil
end

function HudKit.SetOpen(panel: Frame?, open: boolean)
	if panel then
		panel.Visible = open
	end
end

function HudKit.IsOpen(panel: Frame?): boolean
	return panel ~= nil and panel.Visible
end

-- The authored wrappers hold their GuiButton as a child rather than being one.
function HudKit.Button(frame: Instance?, onClick: () -> ()): RBXScriptConnection?
	local button = frame and frame:FindFirstChildWhichIsA("GuiButton")
	if not button then
		return nil
	end
	return button.Activated:Connect(onClick)
end

function HudKit.ClearNamed(parent: Instance?, name: string)
	if not parent then
		return
	end
	for _, child in parent:GetChildren() do
		if child.Name == name and child:IsA("GuiObject") then
			child:Destroy()
		end
	end
end

-- Clones the authored sample and removes every copy of it. The samples are the only record of
-- the design, so the clone has to be taken before the list is emptied.
function HudKit.TakeTemplate(parent: Instance?, name: string): Frame?
	local found = parent and parent:FindFirstChild(name)
	if not found or not found:IsA("Frame") then
		return nil
	end
	local template = found:Clone()
	HudKit.ClearNamed(parent, name)
	return template
end

-- Several authored frames hold same-named siblings, so text goes in by position there.
function HudKit.LabelAt(parent: Instance?, index: number, text: string)
	if not parent then
		return
	end
	local labels = {}
	for _, child in parent:GetChildren() do
		if child:IsA("TextLabel") then
			table.insert(labels, child)
		end
	end
	local label = labels[index]
	if label then
		UIKit.SetText(label, text)
	end
end

function HudKit.SetLabel(parent: Instance?, childName: string, text: string)
	local label = parent and parent:FindFirstChild(childName)
	if label and label:IsA("TextLabel") then
		UIKit.SetText(label, text)
	end
end

function HudKit.SetIcon(parent: Instance?, childName: string, assetId: string)
	local icon = parent and parent:FindFirstChild(childName)
	if icon and icon:IsA("ImageLabel") then
		UIKit.SetIcon(icon, assetId)
	end
end

function HudKit.SetFill(filler: Instance?, fraction: number)
	if filler and filler:IsA("GuiObject") then
		filler.Size = UDim2.fromScale(math.clamp(fraction, 0, 1), 1)
	end
end

export type Row = { icon: string, text: string }

-- Rebuilds a list strip from `rows`, keeping the authored spacers that share the parent.
function HudKit.FillRows(strip: Instance?, template: Frame?, rowName: string, rows: { Row })
	if not strip or not template then
		return
	end
	HudKit.ClearNamed(strip, rowName)

	for order, row in rows do
		local entry = template:Clone()
		entry.Name = rowName
		entry.LayoutOrder = order
		HudKit.SetIcon(entry, "MatIcon", row.icon)
		HudKit.SetLabel(entry, "TextLabel", row.text)
		entry.Parent = strip
	end
end

-- Sorted so a pickup never reshuffles a list under the player's cursor.
function HudKit.SortedKeys(map: { [string]: number }): { string }
	local keys = {}
	for key in map do
		table.insert(keys, key)
	end
	table.sort(keys)
	return keys
end

local PREVIEW_NAME = "Preview"
local NAME_LABEL = "ItemName"
local SELECTED_STROKE = "SelectedStroke"
local SELECTED_COLOR = Color3.fromRGB(255, 214, 92)
local SELECTED_THICKNESS = 3

function HudKit.ClearViewport(host: Instance?)
	local existing = host and host:FindFirstChild(PREVIEW_NAME)
	if existing then
		existing:Destroy()
	end
end

-- A 3D stand-in for an item with no icon art. Returns false when there is nothing to show, so
-- the caller can fall back again.
function HudKit.ShowViewport(host: GuiObject?, source: Instance?): boolean
	if not host then
		return false
	end
	HudKit.ClearViewport(host)
	if not source then
		return false
	end

	local ok, model = pcall(function()
		return source:Clone()
	end)
	if not ok or not model then
		return false
	end

	local holder = Instance.new("Model")
	if model:IsA("Model") then
		for _, child in model:GetChildren() do
			child.Parent = holder
		end
		model:Destroy()
	else
		model.Parent = holder
	end
	if not holder:FindFirstChildWhichIsA("BasePart", true) then
		holder:Destroy()
		return false
	end

	local viewport = Instance.new("ViewportFrame")
	viewport.Name = PREVIEW_NAME
	viewport.Size = UDim2.fromScale(1, 1)
	viewport.BackgroundTransparency = 1
	viewport.ZIndex = host.ZIndex
	viewport.Ambient = Color3.fromRGB(200, 200, 200)
	viewport.LightColor = Color3.fromRGB(255, 255, 255)

	local camera = Instance.new("Camera")
	camera.Parent = viewport
	viewport.CurrentCamera = camera

	holder.Parent = viewport

	local pivot = holder:GetPivot()
	local size = holder:GetExtentsSize()
	local extent = math.max(size.X, size.Y, size.Z, 1)
	local distance = extent * 1.9
	camera.CFrame = CFrame.lookAt(pivot.Position + Vector3.new(distance * 0.55, distance * 0.45, distance), pivot.Position)

	viewport.Parent = host
	return true
end

-- Cloned from a label the slot already has, so the name inherits the kit's font, colour and
-- stroke instead of inventing a second text style.
function HudKit.SetName(slot: GuiObject?, text: string, styleFrom: TextLabel?)
	if not slot then
		return
	end

	local existing = slot:FindFirstChild(NAME_LABEL)
	if text == "" then
		if existing then
			existing:Destroy()
		end
		return
	end

	if existing and existing:IsA("TextLabel") then
		existing.Text = text
		return
	end

	local source = styleFrom or slot:FindFirstChildWhichIsA("TextLabel")
	if not source then
		return
	end

	local label = source:Clone()
	label.Name = NAME_LABEL
	label.Text = text
	label.Visible = true
	label.TextScaled = true
	label.AnchorPoint = Vector2.new(0.5, 1)
	label.Position = UDim2.fromScale(0.5, 1)
	label.Size = UDim2.fromScale(1, 0.26)
	label.ZIndex = slot.ZIndex + 5
	label.Parent = slot
end

function HudKit.SetSelected(frame: GuiObject?, selected: boolean)
	if not frame then
		return
	end
	local stroke = frame:FindFirstChild(SELECTED_STROKE)
	if not selected then
		if stroke then
			stroke:Destroy()
		end
		return
	end
	if stroke then
		return
	end

	local created = Instance.new("UIStroke")
	created.Name = SELECTED_STROKE
	created.Color = SELECTED_COLOR
	created.Thickness = SELECTED_THICKNESS
	created.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	created.Parent = frame
end

return HudKit
