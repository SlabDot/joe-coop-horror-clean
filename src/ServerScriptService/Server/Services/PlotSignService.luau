--!strict
--[[
	PlotSignService (server) — drives the plot signs that aren't the LikeSign:

		• Nameplace : clones ReplicatedStorage.Assets.GUI.PlayerNameGUI onto the
		              Nameplace.PlayerName part and stamps the owner's name, plus a
		              headshot BillboardGui on the PlayerName.PlayerAvatar attachment.
		• Entrance  : the owner's headshot and name floating over the plot's
		              Entrance arch.

	The LikeSign is owned by LikeService — this service deliberately leaves it alone.
	Signs can sit nested inside the plot, so everything is resolved RECURSIVELY.

	PlotService:AssignPlot calls :SetupPlot(plotModel, owner); _cleanPlot calls
	:ClearPlot(plotModel).

	PUBLIC API (Loader.PlotSignService):
		:SetupPlot(plotModel, owner)
		:ClearPlot(plotModel)
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

-- The house style for text built in the world (see the entrance badge below).
local WorldLabel = require(ReplicatedStorage.Shared.Util.WorldLabel)

-- Text shown on the nameplate and entrance badge ("<DisplayName>'s Truck").
local NAME_SUFFIX = "'s Truck"

local BADGE_NAME = "PlotOwnerBadge"
local BADGE_GAP = 2.5     -- studs between the top of the arch and the bottom of the badge
local BADGE_WIDTH = 9     -- studs
local BADGE_HEIGHT = 11   -- studs (headshot square + the name under it)

local PlotSignService = {}

local function getNameGuiTemplate(): Instance?
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local guiFolder = assets and assets:FindFirstChild("GUI")
	local template = guiFolder and guiFolder:FindFirstChild("PlayerNameGUI")
	return template
end

local function applyNameplate(plotModel: Instance, owner: Player)
	local nameplace = plotModel:FindFirstChild("Nameplace", true)
	-- No Nameplace at all = this plot simply doesn't have a nameplate authored, which
	-- is not an error and must not warn once per plot assignment. A Nameplace that
	-- exists but has no PlayerName part IS broken authoring, so that still warns.
	if not nameplace then return end
	local namePart = nameplace:FindFirstChild("PlayerName")
	if not (namePart and namePart:IsA("BasePart")) then
		warn("[PlotSignService] Nameplace.PlayerName not found on " .. plotModel.Name)
		return
	end

	-- Name text via the authored SurfaceGui template.
	local existing = namePart:FindFirstChild("PlayerNameGUI")
	if existing then existing:Destroy() end

	local template = getNameGuiTemplate()
	if template then
		local guiClone = template:Clone()
		local label = guiClone:FindFirstChild("PlayersName", true)
		if label and label:IsA("TextLabel") then
			label.Text = owner.DisplayName .. NAME_SUFFIX
		else
			warn("[PlotSignService] PlayersName TextLabel not found inside PlayerNameGUI")
		end
		guiClone.Parent = namePart
	else
		warn("[PlotSignService] PlayerNameGUI template missing under Assets.GUI")
	end

	-- Headshot on the PlayerAvatar attachment (rebuilt each owner).
	local attachment = namePart:FindFirstChild("PlayerAvatar")
	if attachment and attachment:IsA("Attachment") then
		local oldBillboard = attachment:FindFirstChild("AvatarBillboard")
		if oldBillboard then oldBillboard:Destroy() end

		local thumb = string.format(
			"rbxthumb://type=AvatarHeadShot&id=%d&w=150&h=150",
			owner.UserId
		)

		local billboard = Instance.new("BillboardGui")
		billboard.Name = "AvatarBillboard"
		billboard.Size = UDim2.fromScale(2.5, 2.5)
		billboard.StudsOffsetWorldSpace = Vector3.new(0, 0, 0)
		billboard.MaxDistance = 200
		billboard.LightInfluence = 0
		billboard.AlwaysOnTop = false

		local image = Instance.new("ImageLabel")
		image.BackgroundTransparency = 1
		image.Size = UDim2.fromScale(1, 1)
		image.Image = thumb
		image.Parent = billboard

		billboard.Parent = attachment
	end
end

-- Lighter / darker takes on a colour, for the two ends of a gradient.
local function lighten(c: Color3, amt: number): Color3
	return Color3.new(c.R + (1 - c.R) * amt, c.G + (1 - c.G) * amt, c.B + (1 - c.B) * amt)
end
local function darken(c: Color3, amt: number): Color3
	return Color3.new(c.R * (1 - amt), c.G * (1 - amt), c.B * (1 - amt))
end

-- The owner name's fill: the kit's gold, pale at the top and deeper at the foot.
-- Three stops, not two — a two-stop gradient reads as a flat wash at this size.
local BADGE_GRADIENT = ColorSequence.new({
	ColorSequenceKeypoint.new(0, lighten(WorldLabel.Accent, 0.7)),
	ColorSequenceKeypoint.new(0.55, WorldLabel.Accent),
	ColorSequenceKeypoint.new(1, darken(WorldLabel.Accent, 0.28)),
})

local function entranceModel(plotModel: Instance): Instance?
	return plotModel:FindFirstChild("Entrance", true)
end

--[[
	The world-axis-aligned top centre of a model, and the part to hang the billboard on.

	NOT Model:GetBoundingBox. That returns the box in the model's PIVOT orientation, and
	an arch whose pivot is rotated a quarter turn would put the box's own top beside the
	gate rather than over it. Projecting all eight corners of every part into world
	space and taking the extremes is orientation-proof, which is the whole point.

	The anchor is the BIGGEST part rather than the first one found: the largest piece of
	an arch is a structural one, which is the least likely thing to be restyled away.
]]
local ARCH_CORNERS = {
	Vector3.new(1, 1, 1), Vector3.new(-1, 1, 1), Vector3.new(1, -1, 1), Vector3.new(1, 1, -1),
	Vector3.new(-1, -1, 1), Vector3.new(-1, 1, -1), Vector3.new(1, -1, -1), Vector3.new(-1, -1, -1),
}

local function archTop(model: Instance): (Vector3?, BasePart?)
	local minV: Vector3? = nil
	local maxV: Vector3? = nil
	local anchor: BasePart? = nil
	local biggest = -1
	for _, d in ipairs(model:GetDescendants()) do
		if d:IsA("BasePart") then
			local part = d :: BasePart
			local vol = part.Size.X * part.Size.Y * part.Size.Z
			if vol > biggest then
				biggest = vol
				anchor = part
			end
			for _, sign in ipairs(ARCH_CORNERS) do
				local c = part.CFrame:PointToWorldSpace(part.Size * 0.5 * sign)
				minV = minV and Vector3.new(math.min(minV.X, c.X), math.min(minV.Y, c.Y), math.min(minV.Z, c.Z)) or c
				maxV = maxV and Vector3.new(math.max(maxV.X, c.X), math.max(maxV.Y, c.Y), math.max(maxV.Z, c.Z)) or c
			end
		end
	end
	if not (minV and maxV and anchor) then return nil, nil end
	local lo = minV :: Vector3
	local hi = maxV :: Vector3
	return Vector3.new((lo.X + hi.X) * 0.5, hi.Y, (lo.Z + hi.Z) * 0.5), anchor
end

local function clearEntranceBadge(plotModel: Instance)
	local entrance = entranceModel(plotModel)
	if not entrance then return end
	for _, d in ipairs(entrance:GetDescendants()) do
		if d.Name == BADGE_NAME and d:IsA("BillboardGui") then d:Destroy() end
	end
end

local function applyEntranceBadge(plotModel: Instance, owner: Player)
	clearEntranceBadge(plotModel)

	local entrance = entranceModel(plotModel)
	if not entrance then return end
	local top, anchor = archTop(entrance)
	if not (top and anchor) then return end
	local archPart = anchor :: BasePart

	local gui = Instance.new("BillboardGui")
	gui.Name = BADGE_NAME
	gui.Adornee = archPart
	gui.Size = UDim2.fromScale(BADGE_WIDTH, BADGE_HEIGHT)
	-- WORLD space, measured from whichever arch part we picked: that part can sit
	-- anywhere in the model, so the offset is "from you to the top centre of the whole
	-- gate". StudsOffset (the local-space one) would rotate with the part.
	gui.StudsOffsetWorldSpace = ((top :: Vector3) - archPart.Position)
		+ Vector3.new(0, BADGE_GAP + BADGE_HEIGHT * 0.5, 0)
	gui.MaxDistance = 300
	gui.LightInfluence = 0
	-- Not AlwaysOnTop: this is a sign on a structure. One that drew through the plot
	-- behind it would hang in the air over other people's plots.
	gui.AlwaysOnTop = false
	-- Global, so the headshot's ink silhouette renders BEHIND the face rather than
	-- over it. Under the default Sibling behaviour ZIndex only orders siblings.
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Global

	-- No plate behind the headshot: a second copy tinted to the house ink and nudged
	-- down gives the face depth against a bright sky, the same trick WorldLabel.Text
	-- uses for letters. AvatarHeadShot thumbs have transparent backgrounds, so the
	-- shadow reads as the head's own silhouette rather than as a square.
	local avatar = Instance.new("Frame")
	avatar.Name = "Avatar"
	avatar.AnchorPoint = Vector2.new(0.5, 0)
	avatar.Position = UDim2.fromScale(0.5, 0)
	avatar.Size = UDim2.fromScale(1, 0.7)
	avatar.BackgroundTransparency = 1
	avatar.BorderSizePixel = 0
	avatar.ZIndex = 2
	-- Square, whatever the billboard's own aspect is, so the head is not stretched.
	local square = Instance.new("UIAspectRatioConstraint")
	square.AspectRatio = 1
	square.DominantAxis = Enum.DominantAxis.Height
	square.Parent = avatar

	-- rbxthumb, not the web thumbnail API: the engine fetches and caches it, with no
	-- HTTP round trip of our own per player.
	local thumb = string.format("rbxthumb://type=AvatarHeadShot&id=%d&w=150&h=150", owner.UserId)

	local silhouette = Instance.new("ImageLabel")
	silhouette.Name = "Shadow"
	silhouette.AnchorPoint = Vector2.new(0.5, 0.5)
	-- The same drop the house text uses, so the badge and the name agree.
	silhouette.Position = UDim2.fromScale(0.5, 0.5 + 0.055)
	silhouette.Size = UDim2.fromScale(1, 1)
	silhouette.BackgroundTransparency = 1
	silhouette.Image = thumb
	silhouette.ImageColor3 = WorldLabel.Ink
	silhouette.ImageTransparency = 0.35
	silhouette.ZIndex = 2
	silhouette.Parent = avatar

	local face = Instance.new("ImageLabel")
	face.Name = "Headshot"
	face.AnchorPoint = Vector2.new(0.5, 0.5)
	face.Position = UDim2.fromScale(0.5, 0.5)
	face.Size = UDim2.fromScale(1, 1)
	face.BackgroundTransparency = 1
	face.Image = thumb
	face.ZIndex = 3
	face.Parent = avatar
	avatar.Parent = gui

	local holder = Instance.new("Frame")
	holder.Name = "NameHolder"
	holder.AnchorPoint = Vector2.new(0.5, 1)
	holder.Position = UDim2.fromScale(0.5, 1)
	holder.Size = UDim2.fromScale(1, 0.26)
	holder.BackgroundTransparency = 1
	holder.ZIndex = 2
	holder.Parent = gui

	WorldLabel.Text(holder, {
		text = owner.DisplayName .. NAME_SUFFIX,
		name = "OwnerName",
		weight = 1,
		gradient = BADGE_GRADIENT,
	})

	gui.Parent = entrance
end

function PlotSignService:SetupPlot(plotModel: Instance, owner: Player)
	applyNameplate(plotModel, owner)
	applyEntranceBadge(plotModel, owner)
end

function PlotSignService:ClearPlot(plotModel: Instance)
	clearEntranceBadge(plotModel)

	-- Reset the nameplate so a vacated plot doesn't keep the old owner's name/face.
	local nameplace = plotModel:FindFirstChild("Nameplace", true)
	local namePart = nameplace and nameplace:FindFirstChild("PlayerName")
	if namePart then
		local gui = namePart:FindFirstChild("PlayerNameGUI")
		if gui then gui:Destroy() end
		local attachment = namePart:FindFirstChild("PlayerAvatar")
		local billboard = attachment and attachment:FindFirstChild("AvatarBillboard")
		if billboard then billboard:Destroy() end
	end
end

function PlotSignService:Init() end

function PlotSignService:Start() end

return PlotSignService
