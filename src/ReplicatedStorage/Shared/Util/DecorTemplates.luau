--!strict
--[[
	DecorTemplates: resolves a decor `assetName` to a placement-ready template Model, for both
	DecorController (shop preview + ghost) and DecorService (placement).

	The source model is pulled from ReplicatedStorage.Assets (SOURCE_FOLDERS), normalized with
	a base-centred "Root" PrimaryPart plus footprint attributes, and cached in
	ReplicatedStorage.Templates.Decor. Client and server run the same normalization on the same
	replicated source, so both compute the same pivot and a root-relative CFrame sent by the
	client lands the server model in the same spot.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local DecorTemplates = {}

local ROOT_NAME = "Root"

-- Collapse a name to lowercase alphanumerics so config assetNames match source
-- model names regardless of case/spacing (e.g. "StonePath" <-> "Stone Path",
-- "Lightpost" <-> "LightPost", "Trashcan" <-> "TrashCan").
local function normKey(name: string): string
	return (name:lower():gsub("[^%a%d]", ""))
end

-- Searched in order, first hit wins. Order matters: both folders can hold a model with the
-- same name (e.g. `Tree`), and `Decorations` is the one to prefer.
local SOURCE_FOLDERS = { "Decorations", "Decoration" }

local function getSourceFolders(): { Instance }
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	if not assets then return {} end
	local out = {}
	for _, name in ipairs(SOURCE_FOLDERS) do
		local folder = assets:FindFirstChild(name)
		if folder then table.insert(out, folder) end
	end
	return out
end

local function getTemplatesFolder(): Folder
	local templates = ReplicatedStorage:FindFirstChild("Templates")
	if not templates then
		templates = Instance.new("Folder")
		templates.Name = "Templates"
		templates.Parent = ReplicatedStorage
	end
	local decor = templates:FindFirstChild("Decor")
	if not decor then
		decor = Instance.new("Folder")
		decor.Name = "Decor"
		decor.Parent = templates
	end
	return decor :: Folder
end

-- Each folder gets an exact-name pass then a case/spacing-insensitive one before the next
-- folder is tried, so a loose match in an earlier folder beats an exact one in a later folder.
local function findSource(assetName: string): Instance?
	local want = normKey(assetName)
	for _, folder in ipairs(getSourceFolders()) do
		local exact = folder:FindFirstChild(assetName)
		if exact then return exact end
		for _, child in ipairs(folder:GetChildren()) do
			if normKey(child.Name) == want then return child end
		end
	end
	return nil
end

-- Give a decor model a base-anchored, invisible "Root" PrimaryPart at the bottom
-- centre of its bounding box + footprint attributes, so runtime placement is just
-- clone + PivotTo(slotCFrame).
local function normalize(model: Model)
	if model.PrimaryPart and model.PrimaryPart.Name == ROOT_NAME then return end
	local cf, size = model:GetBoundingBox()
	local root = Instance.new("Part")
	root.Name = ROOT_NAME
	root.Anchored = true
	root.CanCollide = false
	root.CanQuery = false
	root.CanTouch = false
	root.Transparency = 1
	root.Size = Vector3.new(1, 1, 1)
	root.CFrame = CFrame.new(cf.Position - Vector3.new(0, size.Y / 2, 0))
	root.Parent = model
	model.PrimaryPart = root
	model:SetAttribute("FootprintX", size.X)
	model:SetAttribute("FootprintZ", size.Z)
	model:SetAttribute("Height", size.Y)
end

-- Resolve an assetName to a normalized template Model (cached in Templates.Decor).
-- Returns nil only if no source model exists in SOURCE_FOLDERS.
function DecorTemplates.resolve(assetName: string): Model?
	if type(assetName) ~= "string" or assetName == "" then return nil end
	local cache = getTemplatesFolder()

	local cached = cache:FindFirstChild(assetName)
	if cached and cached:IsA("Model") then
		normalize(cached) -- ensure Root, in case an un-normalized model was dropped in
		return cached
	end

	local source = findSource(assetName)
	if not source then
		return nil
	end

	-- Sources are a mix of Models and bare BaseParts (MeshParts). Wrap a bare part in a
	-- Model so every template is a placement-ready Model.
	local template: Model
	if source:IsA("Model") then
		template = source:Clone()
	elseif source:IsA("BasePart") then
		template = Instance.new("Model")
		source:Clone().Parent = template
	else
		return nil
	end
	template.Name = assetName
	normalize(template)
	template.Parent = cache
	return template
end

return DecorTemplates
