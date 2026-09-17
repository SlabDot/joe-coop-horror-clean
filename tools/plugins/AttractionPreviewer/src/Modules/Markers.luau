--!nonstrict
--[[
	Markers — the draggable finish / camera / use-prompt pads.

	All three are preview-only scaffolding parented to the staged model: save READS their
	pose (FinishRel / CamPosRel / UsePromptPoint attachments) and never writes the pads
	themselves. Layer 2: Const + State + Rig.
--]]

local Selection = game:GetService("Selection")

local Const = require(script.Parent.Const)
local State = require(script.Parent.State)
local Rig   = require(script.Parent.Rig)

local Markers = {}

------------------------------------------------------------------------
-- Finish marker: a draggable green "END" pad showing where the performer ends up after
-- the animation (saved as FinishRel on the point; absent = ends at the start). Preview-
-- only scaffolding like the rigs — save reads its pose, never the pad itself.
------------------------------------------------------------------------
function Markers.finishFor(pt)
	if not State.stagedModel then return nil end
	local pid = pt:GetAttribute(Const.PTID_ATTR)
	if not pid then return nil end
	for _, m in ipairs(State.stagedModel:GetChildren()) do
		if m:IsA("Model") and m:GetAttribute(Const.FINID_ATTR) == pid then return m end
	end
	return nil
end

function Markers.pointForFinId(pid)
	if not (State.stagedModel and pid) then return nil end
	for _, pt in ipairs(Rig.startPointsIn(State.stagedModel)) do
		if pt:GetAttribute(Const.PTID_ATTR) == pid then return pt end
	end
	return nil
end

function Markers.spawnFinish(pt, worldCF)
	if not State.stagedModel then return nil end
	local m = Instance.new("Model")
	m.Name = "FinishMarker"
	m:SetAttribute(Const.FINID_ATTR, pt:GetAttribute(Const.PTID_ATTR))
	local pad = Instance.new("Part")
	pad.Size = Vector3.new(3.5, 0.3, 3.5)
	pad.Anchored = true; pad.CanCollide = false; pad.Locked = false; pad.Massless = true; pad.CastShadow = false
	pad.Material = Enum.Material.Neon; pad.Color = Color3.fromRGB(70, 200, 90); pad.Transparency = 0.45
	pad.Parent = m
	m.PrimaryPart = pad
	-- Front arrow so the author can see (and set) which way the performer faces at the end.
	local arrow = Instance.new("Part")
	arrow.Size = Vector3.new(0.5, 0.3, 1.8)
	arrow.Anchored = true; arrow.CanCollide = false; arrow.Locked = false; arrow.Massless = true; arrow.CastShadow = false
	arrow.Material = Enum.Material.Neon; arrow.Color = Color3.fromRGB(40, 255, 120); arrow.Transparency = 0.15
	arrow.Parent = m
	local bb = Instance.new("BillboardGui")
	bb.Size = UDim2.fromOffset(46, 16); bb.AlwaysOnTop = true; bb.StudsOffset = Vector3.new(0, 1.6, 0); bb.Parent = pad
	local tl = Instance.new("TextLabel")
	tl.Size = UDim2.fromScale(1, 1); tl.BackgroundTransparency = 1; tl.TextColor3 = Color3.fromRGB(120, 255, 150)
	tl.Font = Enum.Font.GothamBold; tl.TextSize = 12; tl.Text = "END"; tl.Parent = bb
	m.Parent = State.stagedModel
	m:PivotTo(worldCF)
	arrow.CFrame = pad.CFrame * CFrame.new(0, 0, -1.9) -- pad front = -Z
	return m
end

-- Bring the staged finish marker in line with the point's FinishRel attribute: present ->
-- (re)spawn at that pose, absent -> remove. Used on load / copy / paste.
function Markers.syncFinish(pt)
	local existing = Markers.finishFor(pt)
	if existing then existing:Destroy() end
	local rel = pt:GetAttribute("FinishRel")
	if typeof(rel) == "CFrame" then
		Markers.spawnFinish(pt, pt.WorldCFrame * rel)
	end
end

------------------------------------------------------------------------
-- Camera-position marker (per performer): a draggable orange "CAM" ball marking where the
-- player-use camera sits (saved as CamPosRel on the point; absent = the default offset).
------------------------------------------------------------------------
function Markers.camFor(pt)
	if not State.stagedModel then return nil end
	local pid = pt:GetAttribute(Const.PTID_ATTR)
	if not pid then return nil end
	for _, m in ipairs(State.stagedModel:GetChildren()) do
		if m:IsA("Model") and m:GetAttribute(Const.CAMID_ATTR) == pid then return m end
	end
	return nil
end

function Markers.spawnCam(pt, worldCF)
	if not State.stagedModel then return nil end
	local m = Instance.new("Model")
	m.Name = "CamMarker"
	m:SetAttribute(Const.CAMID_ATTR, pt:GetAttribute(Const.PTID_ATTR))
	local ball = Instance.new("Part")
	ball.Shape = Enum.PartType.Ball
	ball.Size = Vector3.new(1.4, 1.4, 1.4)
	ball.Anchored = true; ball.CanCollide = false; ball.Locked = false; ball.Massless = true; ball.CastShadow = false
	ball.Material = Enum.Material.Neon; ball.Color = Color3.fromRGB(255, 150, 40); ball.Transparency = 0.2
	ball.Parent = m
	m.PrimaryPart = ball
	local bb = Instance.new("BillboardGui")
	bb.Size = UDim2.fromOffset(40, 16); bb.AlwaysOnTop = true; bb.StudsOffset = Vector3.new(0, 1.3, 0); bb.Parent = ball
	local tl = Instance.new("TextLabel")
	tl.Size = UDim2.fromScale(1, 1); tl.BackgroundTransparency = 1; tl.TextColor3 = Color3.fromRGB(255, 200, 130)
	tl.Font = Enum.Font.GothamBold; tl.TextSize = 12; tl.Text = "CAM"; tl.Parent = ball
	m.Parent = State.stagedModel
	m:PivotTo(worldCF)
	return m
end

function Markers.syncCam(pt)
	local existing = Markers.camFor(pt)
	if existing then existing:Destroy() end
	local rel = pt:GetAttribute("CamPosRel")
	if typeof(rel) == "CFrame" then
		Markers.spawnCam(pt, pt.WorldCFrame * rel)
	end
end

------------------------------------------------------------------------
-- Use-prompt markers (per ATTRACTION, not per performer): draggable blue "E" pads marking
-- where the "press E to use" prompt appears (saved as UsePromptPoint attachments; none =
-- runtime falls back to the start point).
------------------------------------------------------------------------
function Markers.promptsIn()
	if not State.stagedModel then return {} end
	local out = {}
	for _, m in ipairs(State.stagedModel:GetChildren()) do
		if m:IsA("Model") and m:GetAttribute(Const.PROMPTMARK) then table.insert(out, m) end
	end
	return out
end

-- `boundPtId` (optional) = the PTID of the StartingAnimationPoint this prompt LAUNCHES. A bound
-- prompt (green "E→") runs THAT performer when pressed; an unbound one (blue "E") runs a random
-- point, the shared behavior. Placing one at the performer is how "press E right where the rig
-- stands, and it plays that rig" is authored.
function Markers.spawnPrompt(worldCF, id, boundPtId)
	if not State.stagedModel then return nil end
	local m = Instance.new("Model")
	m.Name = "UsePromptMarker"
	m:SetAttribute(Const.PROMPTMARK, true)
	m:SetAttribute(Const.PROMPTID_ATTR, id or ("pp_" .. tostring(tick())))
	if boundPtId then m:SetAttribute(Const.BOUNDPT_ATTR, boundPtId) end
	local bound = boundPtId ~= nil
	local pad = Instance.new("Part")
	pad.Size = Vector3.new(1.6, 2.4, 1.6)
	pad.Anchored = true; pad.CanCollide = false; pad.Locked = false; pad.Massless = true; pad.CastShadow = false
	pad.Material = Enum.Material.Neon
	pad.Color = bound and Color3.fromRGB(70, 200, 110) or Color3.fromRGB(60, 130, 235)
	pad.Transparency = 0.35
	pad.Parent = m
	m.PrimaryPart = pad
	local bb = Instance.new("BillboardGui")
	bb.Size = UDim2.fromOffset(30, 26); bb.AlwaysOnTop = true; bb.StudsOffset = Vector3.new(0, 2, 0); bb.Parent = pad
	local tl = Instance.new("TextLabel")
	tl.Size = UDim2.fromScale(1, 1); tl.BackgroundTransparency = 1
	tl.TextColor3 = bound and Color3.fromRGB(210, 255, 220) or Color3.fromRGB(200, 225, 255)
	tl.Font = Enum.Font.GothamBold; tl.TextSize = 18; tl.Text = bound and "E→" or "E"; tl.Parent = pad
	m.Parent = State.stagedModel
	m:PivotTo(worldCF)
	return m
end

-- The bound prompt marker for a point PTID, if any (so the inspector can toggle add/remove).
function Markers.promptForPoint(ptid)
	if not ptid then return nil end
	for _, pm in ipairs(Markers.promptsIn()) do
		if pm:GetAttribute(Const.BOUNDPT_ATTR) == ptid then return pm end
	end
	return nil
end

function Markers.selectedPrompt()
	if not State.stagedModel then return nil end
	for _, s in ipairs(Selection:Get()) do
		local p = s
		while p and p ~= game do
			if p:IsA("Model") and p:GetAttribute(Const.PROMPTMARK) then return p end
			p = p.Parent
		end
	end
	return nil
end

return Markers
