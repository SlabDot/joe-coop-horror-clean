--!nonstrict
--[[
	Rig — pure geometry / rig helpers.

	Everything in here is a function of the instances handed to it: no State, no stage
	folder, no selection. That's what lets Gizmos, Markers, Stage, Playback and Transform
	all lean on it without a cycle. Layer 1: requires Const only.

	The rigs this module clones are the reference models in Assets.AttractionRigs. They
	are never saved — see prepPreviewRig — they exist so the author can SEE the pose that
	StandRel encodes.
--]]

local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Const = require(script.Parent.Const)

local Rig = {}

-- Assets.rigsRoot() is the module that owns asset resolution, but Assets and Rig are
-- both layer 1, so Rig can't require it. This is the one lookup duplicated across the
-- two — keep them in step.
local function rigsRoot()
	local a = ReplicatedStorage:FindFirstChild("Assets")
	return a and a:FindFirstChild("AttractionRigs")
end

------------------------------------------------------------------------
-- Instance lookups
------------------------------------------------------------------------
function Rig.hrpOf(rig)
	if not (rig and rig:IsA("Model")) then return nil end
	local hrp = rig:FindFirstChild("HumanoidRootPart", true)
	return (hrp and hrp:IsA("BasePart")) and hrp or nil
end

function Rig.baseAnchor(inst)
	if inst:IsA("Model") then return inst.PrimaryPart or inst:FindFirstChildWhichIsA("BasePart", true) end
	if inst:IsA("BasePart") then return inst end
	return inst:FindFirstChildWhichIsA("BasePart", true)
end

function Rig.attachmentsNamed(model, name)
	local out = {}
	if not model then return out end
	for _, d in ipairs(model:GetDescendants()) do
		if d:IsA("Attachment") and d.Name == name then table.insert(out, d) end
	end
	return out
end

-- Skips anything inside a preview rig: a stray attachment carried in on a cloned rig
-- would otherwise get saved back as a real performer point.
function Rig.startPointsIn(model)
	local out = {}
	for _, d in ipairs(Rig.attachmentsNamed(model, Const.START_NAME)) do
		local inPreview = false
		local p = d.Parent
		while p and p ~= model do
			if p:GetAttribute(Const.PREVIEW_TAG) then inPreview = true; break end
			p = p.Parent
		end
		if not inPreview then table.insert(out, d) end
	end
	return out
end

function Rig.ptAnimId(pt)
	local n = pt:GetAttribute("AnimId")
	return (typeof(n) == "number" and n > 0) and n or nil
end

function Rig.ptAnimName(pt)
	local n = pt:GetAttribute("AnimName")
	return (typeof(n) == "string" and n ~= "") and n or nil
end

------------------------------------------------------------------------
-- Pose
------------------------------------------------------------------------
-- The true pose CFrame: a rig's HumanoidRootPart (else pivot). GetPivot on a rig
-- with no PrimaryPart is axis-aligned, so it would report the wrong facing — and
-- StandRel is exactly a facing, so this is load-bearing, not cosmetic.
function Rig.facingCF(target)
	if target:IsA("Model") then
		local hrp = Rig.hrpOf(target)
		if hrp then return hrp.CFrame end
		return target:GetPivot()
	elseif target:IsA("BasePart") then
		return target.CFrame
	end
	return target:GetPivot()
end

-- Move `rig` so its HumanoidRootPart lands exactly on `wantCF`. Going through the
-- pivot (rather than setting hrp.CFrame) keeps the Motor6D'd body with it.
function Rig.poseRigAt(rig, wantCF)
	local hrp = Rig.hrpOf(rig)
	if hrp then
		local rel = rig:GetPivot():ToObjectSpace(hrp.CFrame)
		pcall(function() rig:PivotTo(wantCF * rel:Inverse()) end)
	else
		pcall(function() rig:PivotTo(wantCF) end)
	end
end

function Rig.scaleOf(inst)
	local ok, s = pcall(function() return inst:GetScale() end)
	return (ok and type(s) == "number" and s > 0) and s or 1
end

------------------------------------------------------------------------
-- Preview rig construction
------------------------------------------------------------------------
function Rig.makeDummy()
	local ok, rig = pcall(function()
		return Players:CreateHumanoidModelFromDescription(Instance.new("HumanoidDescription"), Enum.HumanoidRigType.R15)
	end)
	if ok and rig then rig.Name = "PreviewDummy"; return rig end
	return nil
end

-- A preview copy of the authored rig. Falls back to any rig, then a plain dummy, so
-- a blank/unmatched AnimName still gives the author something to position.
function Rig.cloneRig(animName)
	local store = rigsRoot()
	if store and animName then
		local m = store:FindFirstChild(tostring(animName))
		if m and m:IsA("Model") then return m:Clone(), true end
	end
	if store then
		for _, c in ipairs(store:GetChildren()) do
			if c:IsA("Model") then return c:Clone(), false end
		end
	end
	return Rig.makeDummy(), false
end

-- Only the root is anchored: anchoring every part would freeze the Motor6Ds and the
-- animation would play as a statue. Edit mode doesn't simulate, so the rest won't fall.
function Rig.prepPreviewRig(rig)
	local hrp = Rig.hrpOf(rig)
	for _, p in ipairs(rig:GetDescendants()) do
		if p:IsA("BasePart") then
			p.CanCollide = false; p.Massless = true; p.Anchored = false; p.Locked = false
			-- Reveal the body. The AttractionRigs ship FULLY transparent (every part at
			-- Transparency 1) — they're never rendered at runtime, only read as prop joint
			-- maps — so a straight clone is invisible and you can't see the pose or the
			-- animation. This is preview-only scaffolding; save writes back attributes +
			-- the UseSfx Sound, never a rig, so revealing it here changes nothing shipped.
			-- HRP stays hidden: it's a bounding block that would obscure the performer.
			p.Transparency = (p == hrp) and 1 or 0
		end
	end
	if hrp then hrp.Anchored = true end
end

------------------------------------------------------------------------
-- Standing-height check: how far a performer's FEET sit above (+) or below (-) their
-- point. The runtime, with no StandRel, stands feet EXACTLY on the point — so this is
-- the deck clearance: ~0 = feet on the spot, negative = sunk into the floor, big
-- positive = floating. Lets you scan a multi-point ride (all 4 castle spots) and fix
-- clip-through / hover.
------------------------------------------------------------------------
function Rig.footClearance(rig, pt)
	if not (rig and pt) then return nil end
	local ok, bbCF, bbSize = pcall(function() return rig:GetBoundingBox() end)
	if not (ok and typeof(bbCF) == "CFrame" and typeof(bbSize) == "Vector3") then return nil end
	local feetY = bbCF.Position.Y - bbSize.Y / 2
	return feetY - pt.WorldPosition.Y
end

-- Verdict string + severity TOKEN for a clearance value (nil = no preview rig at that point).
-- Returns a token, never a Color3: Rig sits below Theme in the DAG and must not require it,
-- so it used to hand back four hardcoded colours — which meant this readout stayed dark-theme
-- coloured no matter what Studio was set to. The token is the durable part (the scale is
-- unknown / in-floor / floating / good); the two panels that render it own the mapping.
function Rig.clearanceVerdict(c): (string, string)
	if not c then return "no rig", "unknown" end
	if c < -Const.FLOOR_TOL then return ("in floor %.2f"):format(c), "danger" end
	if c > Const.HIGH_TOL then return ("too high +%.2f"):format(c), "warn" end
	return ("on deck %+.2f"):format(c), "ok"
end

return Rig
