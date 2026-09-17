--!nonstrict
--[[
	Gizmos — facing arrows (front/back direction indicators), live and never saved.

	Each preview rig gets a cyan FRONT arrow + red BACK dot that follow its root every
	frame (so rotating it in Studio updates them). They live in a sibling "__Gizmos"
	folder (NOT inside the staged model), so they never reach a geometry query.

	Layer 2: State + Rig (+ Const for the names). It reads State.stagedModel and owns
	State.gizmos / State.gizmoConn / State.gizmoList; it never touches UI.
--]]

local RunService = game:GetService("RunService")
local Workspace  = game:GetService("Workspace")

local Const = require(script.Parent.Const)
local State = require(script.Parent.State)
local Rig   = require(script.Parent.Rig)

local Gizmos = {}

-- Stage owns the stage folder, but Stage is layer 3 — so the gizmo folder is resolved
-- here by name. Never creates the stage folder unless asked to.
local function stageFolder(create)
	local f = Workspace:FindFirstChild(Const.STAGE_NAME)
	if not f and create then f = Instance.new("Folder"); f.Name = Const.STAGE_NAME; f.Parent = Workspace end
	return f
end

local function previewRigsIn(model)
	local out = {}
	if not model then return out end
	for _, d in ipairs(model:GetDescendants()) do
		if d:IsA("Model") and d:GetAttribute(Const.PREVIEW_TAG) then table.insert(out, d) end
	end
	return out
end

function Gizmos.clear()
	if State.gizmoConn then State.gizmoConn:Disconnect(); State.gizmoConn = nil end
	local f = stageFolder(false)
	local gf = f and f:FindFirstChild(Const.GIZMO_NAME)
	if gf then gf:Destroy() end
	State.gizmoList = {}
end

local function gpart(parent, size, color, localCF, ball)
	local p = Instance.new("Part")
	p.Size = size; p.Anchored = true; p.CanCollide = false; p.Locked = true
	p.Massless = true; p.CastShadow = false
	p.Material = Enum.Material.Neon; p.Color = color; p.Transparency = 0.1
	if ball then p.Shape = Enum.PartType.Ball end
	p.Parent = parent
	return { part = p, cf = localCF }
end

local function gLabel(part, text, color)
	local bb = Instance.new("BillboardGui")
	bb.Size = UDim2.fromOffset(60, 18); bb.AlwaysOnTop = true; bb.StudsOffset = Vector3.new(0, 0.7, 0); bb.Parent = part
	local tl = Instance.new("TextLabel")
	tl.Size = UDim2.fromScale(1, 1); tl.BackgroundTransparency = 1; tl.TextColor3 = color
	tl.Font = Enum.Font.GothamBold; tl.TextSize = 12; tl.Text = text; tl.Parent = bb
end

local function addGizmoFor(target)
	local f = stageFolder(true)
	local gf = f:FindFirstChild(Const.GIZMO_NAME)
	if not gf then gf = Instance.new("Folder"); gf.Name = Const.GIZMO_NAME; gf.Parent = f end
	local holder = Instance.new("Model"); holder.Name = "Gizmo"; holder.Parent = gf

	local sc = math.clamp(Rig.scaleOf(target), 0.2, 1)
	local L, H, r = 4 * sc, 2.2 * sc, 0.35 * sc
	local CYAN, RED = Color3.fromRGB(70, 210, 255), Color3.fromRGB(255, 90, 90)

	local parts = {}
	-- shaft pointing FRONT (LookVector = -Z)
	table.insert(parts, gpart(holder, Vector3.new(0.16 * sc, 0.16 * sc, L), CYAN, CFrame.new(0, H, -L / 2)))
	local tip = gpart(holder, Vector3.new(r, r, r), CYAN, CFrame.new(0, H, -L), true)
	gLabel(tip.part, "FRONT", Color3.fromRGB(150, 230, 255))
	table.insert(parts, tip)
	local back = gpart(holder, Vector3.new(r * 0.8, r * 0.8, r * 0.8), RED, CFrame.new(0, H, r + 0.2 * sc), true)
	gLabel(back.part, "BACK", Color3.fromRGB(255, 150, 150))
	table.insert(parts, back)

	table.insert(State.gizmoList, { target = target, parts = parts })
end

function Gizmos.refresh()
	Gizmos.clear()
	if not (State.gizmos and State.stagedModel) then return end
	for _, rig in ipairs(previewRigsIn(State.stagedModel)) do addGizmoFor(rig) end
	State.gizmoConn = RunService.Heartbeat:Connect(function()
		for _, gz in ipairs(State.gizmoList) do
			if gz.target and gz.target.Parent then
				local base = Rig.facingCF(gz.target)
				for _, pr in ipairs(gz.parts) do
					if pr.part.Parent then pr.part.CFrame = base * pr.cf end
				end
			end
		end
	end)
end

function Gizmos.setEnabled(on)
	State.gizmos = on and true or false
	Gizmos.refresh()
end

return Gizmos
