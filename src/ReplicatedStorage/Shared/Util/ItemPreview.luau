--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Janitor = require(ReplicatedStorage.Packages.Janitor)
local CraftingConfig = require(ReplicatedStorage.Shared.Config.CraftingConfig)

local FOV = 30
local PITCH = math.rad(-28)
local BASE_YAW = math.rad(35)
local SPIN_SPEED = math.rad(40)
local FRAME_MARGIN = 1.08
local ITEM_FOLDERS = { "Items", "Food" }
local MATERIAL_FOLDER = "Materials"
local FALLBACK_COLOR = Color3.fromRGB(120, 116, 110)
local FALLBACK_TEXT_COLOR = Color3.fromRGB(240, 236, 228)
local STRIPPED_CLASSES = {
	"LuaSourceContainer",
	"Sound",
	"ParticleEmitter",
	"Light",
	"ProximityPrompt",
	"ClickDetector",
	"BillboardGui",
	"SurfaceGui",
	"Attachment",
	"Constraint",
	"JointInstance",
	"WeldConstraint",
}

export type Kind = "Item" | "Material"

export type Preview = {
	Frame: ViewportFrame,
	Show: (self: Preview, kind: Kind, id: string) -> (),
	ShowInstance: (self: Preview, source: Instance, key: string, label: string) -> (),
	Clear: (self: Preview) -> (),
	SetSpinning: (self: Preview, spinning: boolean) -> (),
	Destroy: (self: Preview) -> (),
}

type PreviewState = Preview & {
	_janitor: any,
	_camera: Camera,
	_key: string?,
	_focus: Vector3,
	_distance: number,
	_yaw: number,
}

local ItemPreview = {}

local spinning: { [PreviewState]: boolean } = {}
local spinConnection: RBXScriptConnection? = nil

local function assetFolder(name: string): Instance?
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	return assets and assets:FindFirstChild(name)
end

function ItemPreview.Template(kind: Kind, id: string): Instance?
	if kind == "Material" then
		local material = CraftingConfig.GetMaterial(id)
		local folder = assetFolder(MATERIAL_FOLDER)
		return folder and folder:FindFirstChild(if material then material.Model else id)
	end
	for _, folderName in ITEM_FOLDERS do
		local folder = assetFolder(folderName)
		local found = folder and folder:FindFirstChild(id)
		if found then
			return found
		end
	end
	return nil
end

function ItemPreview.DisplayName(kind: Kind, id: string): string
	if kind == "Material" then
		local material = CraftingConfig.GetMaterial(id)
		return if material then material.Name else id
	end
	local recipe = CraftingConfig.GetRecipe(id)
	return if recipe then recipe.Name else id
end

local function strip(root: Instance)
	for _, descendant in root:GetDescendants() do
		for _, className in STRIPPED_CLASSES do
			if descendant:IsA(className) then
				descendant:Destroy()
				break
			end
		end
	end
end

-- Tools and lone parts are not Models, and only a Model has a bounding box to frame.
local function asModel(source: Instance): Model?
	local copy = source:Clone()
	if not copy then
		return nil
	end
	strip(copy)
	local model: Model
	if copy:IsA("Model") then
		model = copy
	else
		model = Instance.new("Model")
		if copy:IsA("BasePart") then
			copy.Parent = model
		else
			for _, child in copy:GetChildren() do
				child.Parent = model
			end
			copy:Destroy()
		end
	end
	if not model:FindFirstChildWhichIsA("BasePart", true) then
		model:Destroy()
		return nil
	end
	return model
end

local function initials(label: string): string
	local letters = ""
	for word in string.gmatch(label, "%a+") do
		letters ..= string.upper(string.sub(word, 1, 1))
		if #letters >= 2 then
			break
		end
	end
	return if letters == "" then "?" else letters
end

local function fallbackModel(): Model
	local model = Instance.new("Model")
	local box = Instance.new("Part")
	box.Size = Vector3.new(1.2, 1.2, 1.2)
	box.Color = FALLBACK_COLOR
	box.Material = Enum.Material.SmoothPlastic
	box.Anchored = true
	box.Parent = model
	return model
end

local function fallbackLabel(label: string): TextLabel
	local text = Instance.new("TextLabel")
	text.Name = "Fallback"
	text.BackgroundTransparency = 1
	text.AnchorPoint = Vector2.new(0.5, 0.5)
	text.Position = UDim2.fromScale(0.5, 0.5)
	text.Size = UDim2.fromScale(0.5, 0.5)
	text.Text = initials(label)
	text.TextScaled = true
	text.TextColor3 = FALLBACK_TEXT_COLOR
	text.FontFace = Font.new("rbxasset://fonts/families/BuilderSans.json", Enum.FontWeight.Heavy)
	text.ZIndex = 2
	local stroke = Instance.new("UIStroke")
	stroke.Thickness = 1.5
	stroke.Transparency = 0.2
	stroke.Parent = text
	return text
end

local function place(self: PreviewState)
	local look = CFrame.fromEulerAnglesYXZ(PITCH, self._yaw, 0)
	local position = self._focus - look.LookVector * self._distance
	self._camera.CFrame = CFrame.lookAt(position, self._focus)
end

local function stepSpin(dt: number)
	for preview in spinning do
		preview._yaw += SPIN_SPEED * dt
		place(preview)
	end
end

local function mount(self: PreviewState, model: Model, label: string?)
	self._janitor:Cleanup()
	model.Name = "Subject"
	local boxCFrame, size = model:GetBoundingBox()
	local radius = math.max(size.Magnitude / 2, 0.1)
	self._focus = boxCFrame.Position
	self._distance = radius / math.sin(math.rad(FOV / 2)) * FRAME_MARGIN
	place(self)
	self._janitor:Add(model, "Destroy")
	model.Parent = self.Frame
	if label then
		local text = fallbackLabel(label)
		self._janitor:Add(text, "Destroy")
		text.Parent = self.Frame
	end
end

local function show(self: PreviewState, kind: Kind, id: string)
	local key = `{kind}:{id}`
	if self._key == key then
		return
	end
	self._key = key
	local template = ItemPreview.Template(kind, id)
	local model = template and asModel(template)
	if model then
		mount(self, model)
	else
		mount(self, fallbackModel(), ItemPreview.DisplayName(kind, id))
	end
end

local function showInstance(self: PreviewState, source: Instance, key: string, label: string)
	if self._key == key then
		return
	end
	self._key = key
	local model = asModel(source)
	if model then
		mount(self, model)
	else
		mount(self, fallbackModel(), label)
	end
end

local function clear(self: PreviewState)
	self._key = nil
	self._janitor:Cleanup()
end

local function setSpinning(self: PreviewState, on: boolean)
	if on then
		spinning[self] = true
		if not spinConnection then
			spinConnection = RunService.RenderStepped:Connect(stepSpin)
		end
		return
	end
	if not spinning[self] then
		return
	end
	spinning[self] = nil
	self._yaw = BASE_YAW
	place(self)
	if not next(spinning) and spinConnection then
		spinConnection:Disconnect()
		spinConnection = nil
	end
end

local function destroy(self: PreviewState)
	setSpinning(self, false)
	self._janitor:Destroy()
	self.Frame:Destroy()
end

function ItemPreview.new(parent: Instance, zIndex: number?): Preview
	local frame = Instance.new("ViewportFrame")
	frame.Name = "ItemPreview"
	frame.BackgroundTransparency = 1
	frame.Size = UDim2.fromScale(1, 1)
	frame.AnchorPoint = Vector2.new(0.5, 0.5)
	frame.Position = UDim2.fromScale(0.5, 0.5)
	frame.Ambient = Color3.fromRGB(150, 148, 156)
	frame.LightColor = Color3.fromRGB(255, 246, 232)
	frame.LightDirection = Vector3.new(-1, -2, -1)
	frame.ZIndex = zIndex or 1

	local camera = Instance.new("Camera")
	camera.FieldOfView = FOV
	camera.Parent = frame
	frame.CurrentCamera = camera

	local state = {
		Frame = frame,
		Show = show,
		ShowInstance = showInstance,
		Clear = clear,
		SetSpinning = setSpinning,
		Destroy = destroy,
		_janitor = Janitor.new(),
		_camera = camera,
		_key = nil,
		_focus = Vector3.zero,
		_distance = 5,
		_yaw = BASE_YAW,
	}
	frame.Parent = parent
	return (state :: any) :: Preview
end

return ItemPreview
