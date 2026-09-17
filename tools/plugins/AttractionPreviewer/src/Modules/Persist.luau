--!nonstrict
--[[
	Persist — the save path.

	This is the only module that writes into ReplicatedStorage.Assets.Attractions, which
	the shipped game reads. The ONLY things written into the source model are the point's
	attributes, the point's own CFrame, and its UseSfx Sound(s). Preview rigs, gizmos and
	markers stay on the stage and are never saved.

	Ported verbatim from the single-file plugin's saveCurrent / writePerformer / syncSfx /
	copyPerformer, including the three delete-syncs and the WorldCFrame-vs-CFrame branch.
	Every one of those exists because something went wrong once; treat this file as
	append-only unless you can name the bug you're fixing.

	Layer 5: may require anything below it, never a panel or Theme/UI.
--]]

local ChangeHistory = game:GetService("ChangeHistoryService")

local Const    = require(script.Parent.Const)
local State    = require(script.Parent.State)
local Bus      = require(script.Parent.Bus)
local Rig      = require(script.Parent.Rig)
local Sfx      = require(script.Parent.Sfx)
local Markers  = require(script.Parent.Markers)
local Stage    = require(script.Parent.Stage)
local Playback = require(script.Parent.Playback)

local ModelTransform = require(script.Parent.ModelTransform)

local Persist = {}

------------------------------------------------------------------------
-- Sounds
------------------------------------------------------------------------
-- Returns 1 when at least one sound was written, -1 when the source had sounds and now
-- has none (a clear), 0 when there was nothing on either side.
local function syncSfx(sPt, dPt)
	-- Mode rides along verbatim (nil clears -> Random default at runtime).
	dPt:SetAttribute("SfxMode", sPt:GetAttribute("SfxMode"))

	-- Every non-empty staged use-sound, keyed by name.
	local want = {}
	for _, s in ipairs(Sfx.listOf(sPt)) do
		if s.SoundId ~= "" then want[s.Name] = s end
	end

	-- Delete-sync: drop source sounds the author removed (or left empty) this session.
	local hadSrc = false
	for _, src in ipairs(Sfx.listOf(dPt)) do
		hadSrc = true
		if not want[src.Name] then src:Destroy() end
	end

	-- Update/create the ones that survive.
	local set = 0
	for name, staged in pairs(want) do
		local src = dPt:FindFirstChild(name)
		if not (src and src:IsA("Sound")) then
			if src then src:Destroy() end
			src = Instance.new("Sound")
			src.Name = name
			src.Parent = dPt
		end
		src.SoundId = staged.SoundId
		src.Volume  = staged.Volume
		src.Looped  = staged.Looped
		src:SetAttribute("SeqDelay", staged:GetAttribute("SeqDelay"))
		set += 1
	end

	if set > 0 then return 1 end
	if hadSrc then return -1 end
	return 0
end

------------------------------------------------------------------------
-- One performer, staged -> source
------------------------------------------------------------------------
local function writePerformer(sPt, dPt)
	dPt:SetAttribute("AnimName", sPt:GetAttribute("AnimName"))
	dPt:SetAttribute("AnimId", sPt:GetAttribute("AnimId"))

	-- Pose/scale come off the staged rig, so a point with no preview rig (rig spawn
	-- failed) keeps whatever was already authored instead of being zeroed.
	local rig = Stage.rigForPoint(sPt)
	if rig and rig.Parent then
		dPt:SetAttribute("RigScale", Rig.scaleOf(rig))
		-- Both sides of ToObjectSpace are in staged space, and the staged model is the
		-- source rigidly moved, so the result is identical to computing it at the source.
		dPt:SetAttribute("StandRel", sPt.WorldCFrame:ToObjectSpace(Rig.facingCF(rig)))
	end

	-- Camera authoring: copy the four attrs verbatim — a nil clears it on the source, so
	-- "Camera: Default" reverts to the config path at runtime.
	for _, a in ipairs({ "CamLook", "CamFollowX", "CamFollowY", "CamFollowZ" }) do
		dPt:SetAttribute(a, sPt:GetAttribute(a))
	end

	-- Finish spot: a marker present -> bake its pose relative to the point; no marker ->
	-- preserve whatever the staged point still carries (so a marker that failed to spawn
	-- can't silently wipe an authored finish — Remove is the only thing that clears it).
	local fm = Markers.finishFor(sPt)
	if fm then
		dPt:SetAttribute("FinishRel", sPt.WorldCFrame:ToObjectSpace(fm:GetPivot()))
	else
		dPt:SetAttribute("FinishRel", sPt:GetAttribute("FinishRel"))
	end

	-- Camera position: same marker-or-preserve rule as the finish spot.
	local cm = Markers.camFor(sPt)
	if cm then
		dPt:SetAttribute("CamPosRel", sPt.WorldCFrame:ToObjectSpace(cm:GetPivot()))
	else
		dPt:SetAttribute("CamPosRel", sPt:GetAttribute("CamPosRel"))
	end

	return syncSfx(sPt, dPt)
end

------------------------------------------------------------------------
-- The model as a whole
------------------------------------------------------------------------
-- Bake the whole-model move + turn the author dialled in on the staged model into the SOURCE
-- model in ReplicatedStorage.Assets.Attractions.
--
-- Worth knowing what each half actually buys, because they are not equivalent:
--   ROTATION changes the game. AttractionService._ensureTemplates builds the template root
--     with CFrame.new(position) — identity rotation — so the model's own yaw survives the
--     bake and sets the facing the placed ride gets.
--   TRANSLATION does not change the game. That same bake re-roots every template at its
--     bounding-box centre in X/Z and its bounding-box bottom in Y before seating it, so a
--     uniform offset is normalised straight back out. (Verified by simulating the bake:
--     three models with different pivots all seat with their lowest geometry at exactly 0.00
--     on the deck.) It is saved anyway, on request, so the source assets stay where the
--     author puts them — it is their asset to arrange.
--
-- Rotating about the source's own bounding-box centre keeps the asset roughly where it sat
-- instead of flinging it out on its pivot arm; the translation is then applied in plain
-- world space on top.
--
-- Both halves no-op below a hair, so an ordinary save of an untouched model writes nothing
-- and does not produce a spurious diff on a shipped asset.
local ROT_EPSILON = math.rad(0.01)
local POS_EPSILON = 0.001

function Persist.saveModelTransform()
	local src = State.sourceModel
	if not src then return false end

	local rot = ModelTransform.rotationDelta()
	local trans = ModelTransform.translationDelta()
	local hasRot = typeof(rot) == "CFrame" and select(2, rot:ToAxisAngle()) and
		math.abs(select(2, rot:ToAxisAngle())) >= ROT_EPSILON
	local hasTrans = typeof(trans) == "Vector3" and trans.Magnitude >= POS_EPSILON
	if not (hasRot or hasTrans) then return false end

	local ok, bb = pcall(function() return src:GetBoundingBox() end)
	-- A BasePart attraction has no GetBoundingBox; its pivot is its centre, same answer.
	local centre = (ok and typeof(bb) == "CFrame") and bb.Position or src:GetPivot().Position

	local about = hasRot and (CFrame.new(centre) * rot * CFrame.new(-centre)) or CFrame.identity
	local shift = hasTrans and CFrame.new(trans) or CFrame.identity

	pcall(function() src:PivotTo(shift * about * src:GetPivot()) end)
	ModelTransform.markSaved()
	return hasRot or hasTrans
end

------------------------------------------------------------------------
-- Save
------------------------------------------------------------------------
-- The whole save is wrapped in ONE ChangeHistory recording: a half-applied save (points
-- moved, prompts not) is worse than no save, and the author needs a single Ctrl+Z.
function Persist.save()
	if not (State.stagedModel and State.sourceModel) then
		Bus.setStatus("Nothing staged to save.", "warn")
		return false
	end
	Playback.stop()
	Sfx.stopPreview()
	local rec = ChangeHistory:TryBeginRecording("AttractionPreview_Save")
	local sp = State.stagedModel:GetPivot()
	local dp = State.sourceModel:GetPivot()
	local anchor = Rig.baseAnchor(State.sourceModel)

	local saved, created, sfxSet, sfxDel, seen = 0, 0, 0, 0, {}
	for i, sPt in ipairs(Rig.startPointsIn(State.stagedModel)) do
		local pid = sPt:GetAttribute(Const.PTID_ATTR)
		local dPt
		if pid then
			for _, d in ipairs(Rig.startPointsIn(State.sourceModel)) do
				if d:GetAttribute(Const.PTID_ATTR) == pid then dPt = d; break end
			end
		end
		if not dPt and anchor then
			dPt = Instance.new("Attachment")
			dPt.Name = Const.START_NAME
			dPt.Parent = anchor
			local nid = pid or (State.sourceModel.Name .. "_pt_" .. tostring(tick()) .. "_" .. i)
			dPt:SetAttribute(Const.PTID_ATTR, nid)
			sPt:SetAttribute(Const.PTID_ATTR, nid)
			local rig = Stage.rigForPoint(sPt)
			if rig then rig:SetAttribute(Const.RIGPAIR_ATTR, nid) end
			pid = nid
			created += 1
		end
		if dPt then
			-- An Attachment only has a real WorldCFrame under a BasePart; some points are
			-- parented straight to the Model, and there WorldCFrame IS CFrame — so the staged
			-- model's offset must not be unwound or the point would walk on every save.
			if dPt.Parent and dPt.Parent:IsA("BasePart") then
				dPt.WorldCFrame = dp * sp:ToObjectSpace(sPt.WorldCFrame)
			else
				dPt.CFrame = sPt.CFrame
			end
			local s = writePerformer(sPt, dPt)
			if s > 0 then sfxSet += 1 elseif s < 0 then sfxDel += 1 end
			-- Clean shipped id the runtime matches a bound prompt against (== the point's PTID).
			if pid then dPt:SetAttribute("PointId", pid) end
			if pid then seen[pid] = true end
			saved += 1
		end
	end

	-- Delete-sync: the staged model is a full clone, so a source point whose id never
	-- showed up staged is one the author deleted this session.
	local deleted = 0
	for _, dPt in ipairs(Rig.startPointsIn(State.sourceModel)) do
		local pid = dPt:GetAttribute(Const.PTID_ATTR)
		if pid and not seen[pid] then dPt:Destroy(); deleted += 1 end
	end

	-- Use-prompt points (per attraction): write each staged "E" marker as a UsePromptPoint
	-- attachment on a base part, matched/created by id, and delete-sync the removed ones.
	local promptAnchor = Rig.baseAnchor(State.sourceModel)
	local promptSeen, prompts = {}, 0
	for _, pm in ipairs(Markers.promptsIn()) do
		local pid = pm:GetAttribute(Const.PROMPTID_ATTR)
		local dPt
		for _, d in ipairs(State.sourceModel:GetDescendants()) do
			if d:IsA("Attachment") and d.Name == "UsePromptPoint" and d:GetAttribute(Const.PROMPTID_ATTR) == pid then dPt = d; break end
		end
		if not dPt and promptAnchor then
			dPt = Instance.new("Attachment")
			dPt.Name = "UsePromptPoint"
			dPt.Parent = promptAnchor
			dPt:SetAttribute(Const.PROMPTID_ATTR, pid)
		end
		if dPt then
			dPt.WorldPosition = (dp * sp:ToObjectSpace(pm:GetPivot())).Position
			-- Bound prompt -> the point PTID it launches (nil clears it back to shared/random).
			dPt:SetAttribute("PointId", pm:GetAttribute(Const.BOUNDPT_ATTR))
			if pid then promptSeen[pid] = true end
			prompts += 1
		end
	end
	for _, d in ipairs(State.sourceModel:GetDescendants()) do
		if d:IsA("Attachment") and d.Name == "UsePromptPoint" then
			local pid = d:GetAttribute(Const.PROMPTID_ATTR)
			if not (pid and promptSeen[pid]) then d:Destroy() end
		end
	end

	-- Model-level rotation, applied LAST and inside the same recording. Order is load-bearing:
	-- the point/prompt loops above map staged->source through `dp * sp:ToObjectSpace(...)`,
	-- which uses the source's CURRENT pivot — so they must run while the source is still
	-- unrotated. Rotating the whole model afterwards carries the freshly-written points and
	-- prompts round with the geometry, which is exactly what a rigid turn should do.
	local moved = Persist.saveModelTransform()

	if rec then ChangeHistory:FinishRecording(rec, Enum.FinishRecordingOperation.Commit) end
	Bus.setStatus(("Saved %s: performers %d (+%d/-%d) | sfx %d set, %d cleared | prompts %d%s"):format(
		State.sourceModel.Name, saved, created, deleted, sfxSet, sfxDel, prompts,
		moved and " | model moved/rotated" or ""), "ok")
	Bus.refreshHeader()
	Bus.refreshInspector()
	return true
end

------------------------------------------------------------------------
-- Duplicate / pull-from
------------------------------------------------------------------------
-- Everything about a performer EXCEPT StandRel: where they stand is a fact about this
-- attraction's geometry, so copying it across would drop the rig through the floor.
function Persist.copyPerformer(fromPt, stagedPt)
	stagedPt:SetAttribute("AnimName", fromPt:GetAttribute("AnimName"))
	stagedPt:SetAttribute("AnimId", fromPt:GetAttribute("AnimId"))
	local sc = fromPt:GetAttribute("RigScale")
	if typeof(sc) == "number" and sc > 0 then stagedPt:SetAttribute("RigScale", sc) end

	-- Camera + finish travel with the performer (position-independent settings), so a
	-- duplicate/pull carries the whole authored behavior, not just the rig.
	for _, a in ipairs({ "CamLook", "CamFollowX", "CamFollowY", "CamFollowZ", "CamPosRel", "FinishRel" }) do
		stagedPt:SetAttribute(a, fromPt:GetAttribute(a))
	end

	-- Every use-sound + the play mode travel with the performer (position-independent).
	for _, old in ipairs(Sfx.listOf(stagedPt)) do old:Destroy() end
	stagedPt:SetAttribute("SfxMode", fromPt:GetAttribute("SfxMode"))
	for _, s in ipairs(Sfx.listOf(fromPt)) do
		s:Clone().Parent = stagedPt -- keeps name + SeqDelay
	end
	Stage.respawnPreviewRig(stagedPt)
	Markers.syncFinish(stagedPt)
	Markers.syncCam(stagedPt)
end

------------------------------------------------------------------------
-- Session clipboard
--
-- Cross-attraction performer clipboard: rig/anim/scale/sfx grabbed by Copy, pasted as a
-- NEW performer onto any attraction. Deliberately survives attraction switches AND
-- Stage.clear() — that is the entire point of it (copy on one ride, paste on another,
-- even across places within one Studio session), so nothing but an explicit Copy ever
-- writes State.clipboard. Pose (StandRel) is never copied, for the same reason
-- copyPerformer skips it.
------------------------------------------------------------------------
function Persist.hasClipboard()
	return State.clipboard ~= nil
end

function Persist.clipboardCopy(pt)
	if not pt then return false end
	local cb = {
		animName = pt:GetAttribute("AnimName"),
		animId   = pt:GetAttribute("AnimId"),
		rigScale = pt:GetAttribute("RigScale"),
	}
	cb.sfxMode = pt:GetAttribute("SfxMode")
	local list = {}
	for _, s in ipairs(Sfx.listOf(pt)) do
		table.insert(list, { name = s.Name, soundId = s.SoundId, volume = s.Volume, looped = s.Looped, seqDelay = s:GetAttribute("SeqDelay") })
	end
	if #list > 0 then cb.sfx = list end
	-- Camera + finish are position-independent, so they ride the clipboard too. FinishRel
	-- is a relative pose, valid on the destination point as-is.
	cb.cam = {
		look = pt:GetAttribute("CamLook"), fx = pt:GetAttribute("CamFollowX"),
		fy = pt:GetAttribute("CamFollowY"), fz = pt:GetAttribute("CamFollowZ"),
	}
	cb.finishRel = pt:GetAttribute("FinishRel")
	cb.camPosRel = pt:GetAttribute("CamPosRel")
	State.clipboard = cb
	Bus.setStatus(("Copied %s%s — load any attraction and Paste."):format(
		tostring(cb.animName or "(no rig)"), cb.sfx and " + sfx" or ""), "ok")
	return true
end

-- Drops the clipboard as a NEW performer on the loaded attraction. Pose starts at the
-- centre drop — the author repositions and Saves. Returns the staged point, or nil.
function Persist.clipboardPaste()
	if not State.stagedModel then Bus.setStatus("Load an attraction first.", "warn"); return nil end
	local cb = State.clipboard
	if not cb then Bus.setStatus("Clipboard empty — select a performer and Copy first.", "warn"); return nil end
	local pt = Stage.newStagedPoint(Stage.centreDropCF())
	if not pt then Bus.setStatus("Staged model has no BasePart to anchor a point to.", "error"); return nil end
	pt:SetAttribute("AnimName", cb.animName)
	pt:SetAttribute("AnimId", cb.animId)
	if typeof(cb.rigScale) == "number" and cb.rigScale > 0 then pt:SetAttribute("RigScale", cb.rigScale) end
	if cb.sfxMode ~= nil then pt:SetAttribute("SfxMode", cb.sfxMode) end
	if cb.sfx then
		for _, e in ipairs(cb.sfx) do
			local s = Instance.new("Sound")
			s.Name = e.name
			s.SoundId = e.soundId; s.Volume = e.volume; s.Looped = e.looped
			if e.seqDelay ~= nil then s:SetAttribute("SeqDelay", e.seqDelay) end
			s.Parent = pt
		end
	end
	if cb.cam then
		pt:SetAttribute("CamLook", cb.cam.look)
		pt:SetAttribute("CamFollowX", cb.cam.fx)
		pt:SetAttribute("CamFollowY", cb.cam.fy)
		pt:SetAttribute("CamFollowZ", cb.cam.fz)
	end
	if cb.finishRel ~= nil then pt:SetAttribute("FinishRel", cb.finishRel) end
	if cb.camPosRel ~= nil then pt:SetAttribute("CamPosRel", cb.camPosRel) end
	Stage.spawnPreviewRig(pt)
	Markers.syncFinish(pt)
	Markers.syncCam(pt)
	Bus.setStatus("Pasted performer — drag it into place, then Save.", "ok")
	Bus.refreshInspector()
	return pt
end

return Persist
