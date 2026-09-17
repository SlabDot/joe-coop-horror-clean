--!nonstrict
--[[
	Stage — the staged clone and the staged<->source pairing.

	Everything the author drags lives in Workspace.__AttractionPreview: a full clone of
	the source attraction, plus preview rigs, markers, gizmos and (via Placement) the
	ground/backdrop scaffolding. None of it is ever written back — SAVE reads poses off
	this scaffolding and writes only attributes, the point's CFrame and the UseSfx
	Sounds into the source.

	The staged model is the source RIGIDLY MOVED (one PivotTo), which is what lets save
	compute relative CFrames in staged space and have them mean the same thing at the
	source.

	Layer 3: Const, State, Rig, Assets, Markers, Gizmos, Bus. It must not reach a panel,
	so where the old single-file version called refreshHeader()/refreshInspector()/
	setStatus() directly it now fires Bus.
--]]

local Workspace = game:GetService("Workspace")
local Selection = game:GetService("Selection")
local ChangeHistory = game:GetService("ChangeHistoryService")

local Const   = require(script.Parent.Const)
local Bus     = require(script.Parent.Bus)
local State   = require(script.Parent.State)
local Rig     = require(script.Parent.Rig)
local Assets  = require(script.Parent.Assets)
local Markers = require(script.Parent.Markers)
local Gizmos  = require(script.Parent.Gizmos)

local Stage = {}

------------------------------------------------------------------------
-- Teardown hooks
--
-- Placement (L4) creates ground/backdrop/orbit and mutates Lighting, but Stage is L3
-- and must not require it. So Placement registers its teardown here at require time and
-- clear() calls it — the dependency points the legal way and Lighting can never be
-- leaked into the author's place by a clear.
------------------------------------------------------------------------
local clearHooks = {}

function Stage.onClear(fn)
	table.insert(clearHooks, fn)
	return function()
		local i = table.find(clearHooks, fn)
		if i then table.remove(clearHooks, i) end
	end
end

------------------------------------------------------------------------
-- The stage folder
------------------------------------------------------------------------
function Stage.folder(create)
	local f = Workspace:FindFirstChild(Const.STAGE_NAME)
	if not f and create then
		f = Instance.new("Folder")
		f.Name = Const.STAGE_NAME
		f.Parent = Workspace
	end
	return f
end

-- Stop everything the stage owns that lives OUTSIDE the folder (heartbeat connections,
-- the Studio sound preview, loaded AnimationTracks). Playback owns the play loop, but
-- Stage is L3 and can't require it, so it tears the same State fields down directly.
local function stopTracksLocal()
	if State.stepConn then
		State.stepConn:Disconnect()
		State.stepConn = nil
	end
	for _, p in ipairs(State.performers) do
		if p.rig and p.rig.Parent and p.startCF then Rig.poseRigAt(p.rig, p.startCF) end
	end
	State.performers = {}
	for _, t in ipairs(State.tracks) do pcall(function() t:Stop(0) end) end
	State.tracks = {}
	State.scrub = nil
end

-- Never leave a Sound playing: unstage, save and deactivate all route through here.
local function stopSfxLocal()
	if State.sfxSound then
		pcall(function() State.sfxSound:Stop() end)
		State.sfxSound = nil
	end
end

function Stage.clear()
	stopTracksLocal()
	stopSfxLocal()
	Gizmos.clear()
	for _, fn in ipairs(table.clone(clearHooks)) do pcall(fn) end
	local f = Stage.folder(false)
	if f then f:Destroy() end
	State.stagedModel = nil
	State.sourceModel = nil
	State.soloPt = nil
	State.ground = nil
	State.backdrop = nil
end

------------------------------------------------------------------------
-- Staged <-> source pairing
------------------------------------------------------------------------

-- Stable ids so SAVE can pair staged<->source by identity, not by name/index
-- (attachment names all collide, and the descendant order isn't guaranteed). This is
-- the one write LOAD makes to the source, so it gets its own undo step.
function Stage.ensureLinkIds(model)
	local todo = {}
	for _, pt in ipairs(Rig.startPointsIn(model)) do
		if pt:GetAttribute(Const.PTID_ATTR) == nil then table.insert(todo, pt) end
	end
	if #todo == 0 then return end
	local rec = ChangeHistory:TryBeginRecording("AttractionPreview_LinkIds")
	for i, pt in ipairs(todo) do
		pt:SetAttribute(Const.PTID_ATTR, model.Name .. "_pt" .. i .. "_" .. tostring(tick()))
	end
	if rec then ChangeHistory:FinishRecording(rec, Enum.FinishRecordingOperation.Commit) end
end

function Stage.previewRigsIn(model)
	local out = {}
	if not model then return out end
	for _, d in ipairs(model:GetDescendants()) do
		if d:IsA("Model") and d:GetAttribute(Const.PREVIEW_TAG) then table.insert(out, d) end
	end
	return out
end

function Stage.rigForPoint(pt)
	if not State.stagedModel then return nil end
	local pid = pt:GetAttribute(Const.PTID_ATTR)
	if not pid then return nil end
	for _, r in ipairs(Stage.previewRigsIn(State.stagedModel)) do
		if r:GetAttribute(Const.RIGPAIR_ATTR) == pid then return r end
	end
	return nil
end

function Stage.pointForRig(rig)
	if not State.stagedModel then return nil end
	local pid = rig:GetAttribute(Const.RIGPAIR_ATTR)
	if not pid then return nil end
	for _, pt in ipairs(Rig.startPointsIn(State.stagedModel)) do
		if pt:GetAttribute(Const.PTID_ATTR) == pid then return pt end
	end
	return nil
end

------------------------------------------------------------------------
-- Preview rig spawning
------------------------------------------------------------------------
-- `wantCF` (optional) overrides the authored pose — used when re-spawning under the
-- author's cursor so a rig swap doesn't teleport the performer back to StandRel.
function Stage.spawnPreviewRig(pt, wantCF)
	if not State.stagedModel then return nil end
	local animName = Rig.ptAnimName(pt)
	local rig, matched = Rig.cloneRig(animName)
	if not rig then return nil end
	rig.Name = "PreviewRig"
	rig:SetAttribute(Const.PREVIEW_TAG, true)
	rig:SetAttribute(Const.RIGPAIR_ATTR, pt:GetAttribute(Const.PTID_ATTR))
	rig.Parent = State.stagedModel
	Rig.prepPreviewRig(rig)

	local sc = pt:GetAttribute("RigScale")
	if typeof(sc) == "number" and sc > 0 then pcall(function() rig:ScaleTo(sc) end) end

	if wantCF then
		Rig.poseRigAt(rig, wantCF)
	else
		local rel = pt:GetAttribute("StandRel")
		if typeof(rel) == "CFrame" then
			Rig.poseRigAt(rig, pt.WorldCFrame * rel)
		else
			-- Brand-new point with nothing authored: stand the rig's FEET on it, which is
			-- what the runtime falls back to when StandRel is missing.
			Rig.poseRigAt(rig, pt.WorldCFrame)
			local ok, bbCF, bbSize = pcall(function() return rig:GetBoundingBox() end)
			if ok and typeof(bbSize) == "Vector3" then
				local lift = pt.WorldPosition.Y - (bbCF.Position.Y - bbSize.Y / 2)
				Rig.poseRigAt(rig, Rig.facingCF(rig) + Vector3.new(0, lift, 0))
			end
		end
	end
	if animName and not matched then
		Bus.log(("  ! AttractionRigs has no rig named %q — using a stand-in"):format(animName))
	end
	return rig
end

-- Rig swap: keep the pose the author already dialled in, drop the old body, clone the new.
function Stage.respawnPreviewRig(pt)
	local old = Stage.rigForPoint(pt)
	local keep = old and Rig.facingCF(old) or nil
	if old then old:Destroy() end
	local rig = Stage.spawnPreviewRig(pt, keep)
	Gizmos.refresh()
	return rig
end

------------------------------------------------------------------------
-- Creating points
------------------------------------------------------------------------
-- Create a fresh staged StartingAnimationPoint at `worldCF`, with a new unique id so save
-- treats it as a brand-new performer on the source. Returns nil if there's nowhere to
-- anchor it. Shared by Add / Duplicate / Paste so they can't drift apart.
function Stage.newStagedPoint(worldCF)
	if not State.stagedModel then return nil end
	local anchor = Rig.baseAnchor(State.stagedModel)
	if not anchor then return nil end
	local pt = Instance.new("Attachment")
	pt.Name = Const.START_NAME
	pt:SetAttribute(Const.PTID_ATTR, State.stagedModel.Name .. "_pt_new_" .. tostring(tick()))
	pt.Parent = anchor
	pt.WorldCFrame = worldCF
	return pt
end

-- Where a newly-added performer lands when there's no reference point: a few studs off
-- the attraction centre so it isn't buried in the geometry.
function Stage.centreDropCF()
	if not State.stagedModel then return CFrame.new() end
	local ok, cf = pcall(function() return State.stagedModel:GetBoundingBox() end)
	local base = (ok and cf.Position) or State.stagedModel:GetPivot().Position
	return CFrame.new(base + Vector3.new(3, 0, 0))
end

------------------------------------------------------------------------
-- Selection
------------------------------------------------------------------------
-- Resolve a viewport selection to the performer POINT it belongs to — the point is the
-- record; the rig is just what the author grabs.
function Stage.classify(inst)
	local p = inst
	while p and p ~= game do
		if p:IsA("Attachment") and p.Name == Const.START_NAME then return "performer", p end
		if p:IsA("Model") and p:GetAttribute(Const.PREVIEW_TAG) then
			local pt = Stage.pointForRig(p)
			if pt then return "performer", pt end
			return nil
		end
		if p:IsA("Model") and p:GetAttribute(Const.FINID_ATTR) then
			local pt = Markers.pointForFinId(p:GetAttribute(Const.FINID_ATTR))
			if pt then return "performer", pt end
			return nil
		end
		p = p.Parent
	end
	return nil
end

function Stage.selectedStaged()
	if not State.stagedModel then return nil end
	for _, s in ipairs(Selection:Get()) do
		if s:IsDescendantOf(State.stagedModel) or s == State.stagedModel then
			local kind, inst = Stage.classify(s)
			if kind then return kind, inst end
		end
	end
	return nil
end

------------------------------------------------------------------------
-- Camera framing
------------------------------------------------------------------------
-- Frame the first performer if there is one (that's what the author came to look at),
-- otherwise the whole model.
local function performerFocus(model)
	local rigs = Stage.previewRigsIn(model)
	if rigs[1] then
		local hrp = Rig.hrpOf(rigs[1])
		if hrp then return hrp.Position, 9 end
	end
	local ok, cf, size = pcall(function() return model:GetBoundingBox() end)
	if ok then return cf.Position, math.clamp(size.Magnitude * 0.55, 10, 45) end
	return model:GetPivot().Position, 14
end

function Stage.frameCamera(model)
	local cam = Workspace.CurrentCamera
	if not cam or not model then return end
	local focus, dist = performerFocus(model)
	cam.CFrame = CFrame.lookAt(focus + Vector3.new(dist * 0.5, dist * 0.4, dist * 0.5), focus)
end

------------------------------------------------------------------------
-- Counts (header / list)
------------------------------------------------------------------------
-- Counted off Const.SFX_NAME directly rather than through Sfx, so the header can be
-- drawn for a model that was never staged.
function Stage.performerCount(model)
	if not model then return 0, 0 end
	local pts = Rig.startPointsIn(model)
	local sfx = 0
	for _, pt in ipairs(pts) do
		for _, c in ipairs(pt:GetChildren()) do
			if c:IsA("Sound") and string.find(c.Name, Const.SFX_NAME, 1, true) == 1 then
				sfx += 1
				break
			end
		end
	end
	return #pts, sfx
end

------------------------------------------------------------------------
-- Load
------------------------------------------------------------------------
-- `entry` is a {id=, data=} row from Assets.orderedList. Returns true if something got
-- staged. Unlike the old loadCurrent this touches no UI directly — it fires Bus and lets
-- whichever panels are mounted redraw.
function Stage.load(entry)
	if not entry then return false end
	local cfg = State.cfg
	Stage.clear()
	local src = Assets.findModel(cfg, entry.id)
	if not src then
		Bus.setStatus("No clean model found for " .. entry.id, "error")
		return false
	end
	Stage.ensureLinkIds(src)
	State.sourceModel = src

	local folder = Stage.folder(true)
	local raw = src:Clone()
	local clone
	if raw:IsA("Model") then
		clone = raw
	else
		-- A BasePart attraction still has to be a Model here: everything downstream
		-- (pivots, bounding boxes, save's staged<->source offset) is model-shaped.
		clone = Instance.new("Model")
		clone.Name = raw.Name
		raw.Parent = clone
		if raw:IsA("BasePart") then clone.PrimaryPart = raw end
	end
	clone.Parent = folder
	pcall(function() clone:PivotTo(Const.STAGE_ORIGIN) end)
	State.stagedModel = clone

	local pts = Rig.startPointsIn(clone)
	local spawned = 0
	for _, pt in ipairs(pts) do
		if Stage.spawnPreviewRig(pt) then spawned += 1 end
		Markers.syncFinish(pt)
		Markers.syncCam(pt)
	end

	-- Turn authored UsePromptPoint attachments (cloned in with the model) into draggable
	-- "E" markers, then drop the raw attachments — save rebuilds them from the markers.
	local rawPrompts = {}
	for _, d in ipairs(clone:GetDescendants()) do
		if d:IsA("Attachment") and d.Name == "UsePromptPoint" then table.insert(rawPrompts, d) end
	end
	for _, d in ipairs(rawPrompts) do
		Markers.spawnPrompt(d.WorldCFrame, d:GetAttribute(Const.PROMPTID_ATTR), d:GetAttribute("PointId"))
		d:Destroy()
	end

	Gizmos.refresh()
	Stage.frameCamera(clone)
	Selection:Set({ clone })

	if #pts == 0 then
		Bus.setStatus(("Loaded %s | NO StartingAnimationPoints — use + Performer to add one."):format(entry.id), "warn")
	else
		Bus.setStatus(("Loaded %s | performers=%d rigs=%d clips=%d"):format(
			entry.id, #pts, spawned, #Assets.clipsIn(Assets.findAnimFolder(cfg, entry.id))), "ok")
	end
	Bus.refreshHeader()
	Bus.refreshInspector()
	return true
end

return Stage
