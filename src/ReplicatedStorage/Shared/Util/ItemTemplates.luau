--!strict
-- Resolves an Items row to a placement-ready template: Assets.Items[item.model] with a Footprint PrimaryPart, or a
-- labelled placeholder carrying the docs/WORLD.md attachments so the sim runs before the art exists.
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Items = require(ReplicatedStorage.Shared.Config.Items)

local ASSET_FOLDER = "Items"
local FOOTPRINT_NAME = "Footprint"
local FOOTPRINT_HEIGHT = 0.2
local LABEL_DISTANCE = 80
local DEFAULT_SIZE = Vector3.new(4, 4, 4)
local DEFAULT_COLOR = Color3.fromRGB(180, 180, 180)

local PLACEHOLDER_SIZES: { [string]: Vector3 } = {
	Stove = Vector3.new(4, 4, 4),
	Fridge = Vector3.new(4, 7, 4),
	Sink = Vector3.new(4, 4, 3),
	Dishwasher = Vector3.new(4, 4, 4),
	OrderStand = Vector3.new(3, 4, 2),
	Register = Vector3.new(3, 3, 2),
	TipJar = Vector3.new(1, 2, 1),
	Chair = Vector3.new(3, 4, 3),
	Stool = Vector3.new(2, 3, 2),
	Booth = Vector3.new(8, 4, 4),
	Table = Vector3.new(6, 3, 6),
	Counter = Vector3.new(8, 4, 3),
	Crop = Vector3.new(4, 2, 4),
	BeeHive = Vector3.new(3, 4, 3),
	Animal = Vector3.new(8, 4, 8),
	Feeder = Vector3.new(4, 3, 4),
	Processing = Vector3.new(16, 12, 16),
	Decor = Vector3.new(3, 4, 3),
	Structure = Vector3.new(8, 8, 8),
}

local CATEGORY_COLORS: { [string]: Color3 } = {
	Appliance = Color3.fromRGB(205, 205, 215),
	Furniture = Color3.fromRGB(170, 120, 80),
	Decor = Color3.fromRGB(120, 190, 120),
	Farming = Color3.fromRGB(150, 110, 60),
	Ranching = Color3.fromRGB(230, 200, 140),
	Structure = Color3.fromRGB(150, 150, 170),
}

type AttachmentSpec = {
	name: string,
	-- Position relative to the Footprint centre. -Z is the item's front (its LookVector).
	offset: (size: Vector3) -> Vector3,
}

local function front(size: Vector3): Vector3
	return Vector3.new(0, 0, -(size.Z / 2 + 1.5))
end

local function top(size: Vector3): Vector3
	return Vector3.new(0, size.Y, 0)
end

local function seat(size: Vector3): Vector3
	return Vector3.new(0, size.Y * 0.5, 0)
end

local ATTACHMENTS: { [string]: { AttachmentSpec } } = {
	Stove = { { name = "CookPoint", offset = front } },
	Fridge = { { name = "StoragePoint", offset = front } },
	Sink = { { name = "WashPoint", offset = front } },
	Dishwasher = { { name = "WashPoint", offset = front } },
	OrderStand = { { name = "OrderPoint", offset = front } },
	Register = { { name = "PayPoint", offset = front } },
	Chair = { { name = "Seat", offset = seat } },
	Stool = { { name = "Seat", offset = seat } },
	Booth = {
		{
			name = "Seat",
			offset = function(size)
				return Vector3.new(-size.X / 4, size.Y * 0.5, 0)
			end,
		},
		{
			name = "Seat",
			offset = function(size)
				return Vector3.new(size.X / 4, size.Y * 0.5, 0)
			end,
		},
	},
	Table = { { name = "TableTop", offset = top } },
	Counter = { { name = "TableTop", offset = top } },
	Crop = { { name = "HarvestPoint", offset = front } },
	BeeHive = { { name = "HarvestPoint", offset = front } },
	Feeder = { { name = "FeedPoint", offset = front } },
	Processing = { { name = "WorkPoint", offset = front } },
}

local ItemTemplates = {}

local cache: { [string]: Model } = {}
local placeholders: { [string]: boolean } = {}

local function markerPart(name: string, size: Vector3, cframe: CFrame): Part
	local part = Instance.new("Part")
	part.Name = name
	part.Size = size
	part.CFrame = cframe
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.Transparency = 1
	return part
end

local function stampFootprint(model: Model, footprint: BasePart)
	model.PrimaryPart = footprint
	model:SetAttribute("FootprintX", footprint.Size.X)
	model:SetAttribute("FootprintZ", footprint.Size.Z)
	local _, size = model:GetBoundingBox()
	model:SetAttribute("Height", size.Y)
end

local function prepare(model: Model): Model
	for _, descendant in ipairs(model:GetDescendants()) do
		if descendant:IsA("BasePart") then
			descendant.Anchored = true
		elseif descendant:IsA("Script") or descendant:IsA("LocalScript") then
			descendant:Destroy()
		end
	end
	local found = model:FindFirstChild(FOOTPRINT_NAME)
	local footprint: BasePart
	if found and found:IsA("BasePart") then
		footprint = found
	else
		local boxCF, size = model:GetBoundingBox()
		local _, yaw = boxCF:ToOrientation()
		local base = boxCF.Position - Vector3.new(0, size.Y / 2 - FOOTPRINT_HEIGHT / 2, 0)
		local generated = markerPart(FOOTPRINT_NAME, Vector3.new(size.X, FOOTPRINT_HEIGHT, size.Z), CFrame.new(base) * CFrame.Angles(0, yaw, 0))
		generated.Parent = model
		footprint = generated
		warn(("[ItemTemplates] %s has no Footprint part; generated one from its bounds"):format(model.Name))
	end
	stampFootprint(model, footprint)
	return model
end

local function placeholder(item: Items.Item): Model
	local size = PLACEHOLDER_SIZES[item.kind] or DEFAULT_SIZE
	local model = Instance.new("Model")
	model.Name = item.model

	local footprint = markerPart(FOOTPRINT_NAME, Vector3.new(size.X, FOOTPRINT_HEIGHT, size.Z), CFrame.new(0, FOOTPRINT_HEIGHT / 2, 0))
	footprint.Parent = model

	local body = Instance.new("Part")
	body.Name = "Body"
	body.Size = size
	body.CFrame = CFrame.new(0, FOOTPRINT_HEIGHT + size.Y / 2, 0)
	body.Anchored = true
	body.TopSurface = Enum.SurfaceType.Smooth
	body.BottomSurface = Enum.SurfaceType.Smooth
	body.Color = CATEGORY_COLORS[item.category] or DEFAULT_COLOR
	body.Parent = model

	local billboard = Instance.new("BillboardGui")
	billboard.Name = "PlaceholderLabel"
	billboard.Size = UDim2.fromOffset(160, 28)
	billboard.StudsOffset = Vector3.new(0, size.Y / 2 + 1, 0)
	billboard.MaxDistance = LABEL_DISTANCE
	billboard.Adornee = body
	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.Size = UDim2.fromScale(1, 1)
	label.TextScaled = true
	label.TextColor3 = Color3.new(1, 1, 1)
	label.TextStrokeTransparency = 0
	label.Text = item.name
	label.Parent = billboard
	billboard.Parent = body

	for _, spec in ipairs(ATTACHMENTS[item.kind] or {}) do
		local attachment = Instance.new("Attachment")
		attachment.Name = spec.name
		attachment.Position = spec.offset(size)
		attachment.Parent = footprint
	end

	stampFootprint(model, footprint)
	return model
end

-- The cached template; callers Clone it and never parent the template itself.
function ItemTemplates.Resolve(itemId: string): Model?
	local cached = cache[itemId]
	if cached then
		return cached
	end
	local item = Items[itemId]
	if not item then
		return nil
	end
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local folder = assets and assets:FindFirstChild(ASSET_FOLDER)
	local source = folder and folder:FindFirstChild(item.model)
	local template: Model
	if source and source:IsA("Model") then
		template = prepare(source:Clone())
	else
		template = placeholder(item)
		placeholders[itemId] = true
	end
	cache[itemId] = template
	return template
end

function ItemTemplates.IsPlaceholder(itemId: string): boolean
	return placeholders[itemId] == true
end

return ItemTemplates
