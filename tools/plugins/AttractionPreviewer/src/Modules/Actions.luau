--!nonstrict
-- Actions — every verb the plugin can perform, with no UI attached.
--
-- These used to be closures inside one 12-button bar pinned above everything else, which is
-- why the widget opened with a wall of controls that were mostly dead: you cannot duplicate,
-- delete or copy a performer until one is selected, yet all of those buttons sat there
-- competing with the thing you actually came to do.
--
-- Splitting the verbs out lets each panel render only the ones that make sense where it is
-- (performer verbs in the Perform tab, preview verbs in Stage, Save pinned to the footer)
-- without any of them duplicating this logic.

local Selection = game:GetService("Selection")

local Bus      = require(script.Parent.Bus)
local State    = require(script.Parent.State)
local Const    = require(script.Parent.Const)
local Rig      = require(script.Parent.Rig)
local Stage    = require(script.Parent.Stage)
local Markers  = require(script.Parent.Markers)
local Gizmos   = require(script.Parent.Gizmos)
local Sfx      = require(script.Parent.Sfx)
local Persist  = require(script.Parent.Persist)
local Playback = require(script.Parent.Playback)

local Actions = {}

-- After creating a performer we want it animating immediately (so you can judge it), but only
-- if playback is already running — StepAnimations is driven by the play loop.
local function refreshPlaybackIfLive()
	if Playback.isPlaying() then Playback.play() end
end

local function requireStage()
	if State.stagedModel then return true end
	Bus.setStatus("Load an attraction first.", "warn")
	return false
end

------------------------------------------------------------------------
-- Performer verbs
------------------------------------------------------------------------

function Actions.addPerformer()
	if not requireStage() then return end
	local pt = Stage.newStagedPoint(Stage.centreDropCF())
	if not pt then Bus.setStatus("Staged model has no BasePart to anchor a point to.", "error"); return end
	local rig = Stage.spawnPreviewRig(pt)
	Selection:Set({ rig or pt })
	Gizmos.refresh()
	Bus.setStatus("Added performer. Set its rig + animation, place it, then Save.", "ok")
	Bus.refreshInspector()
end

-- Clone the selected performer (rig/anim/scale/sfx, NOT pose) a few studs to its side,
-- selected and ready to place. The one-click "copy this rig and put it here".
function Actions.duplicate()
	if not requireStage() then return end
	local _, srcPt = Stage.selectedStaged()
	if not srcPt then Bus.setStatus("Select a performer to duplicate first.", "warn"); return end
	local pt = Stage.newStagedPoint(srcPt.WorldCFrame * CFrame.new(4, 0, 0))
	if not pt then Bus.setStatus("Staged model has no BasePart to anchor a point to.", "error"); return end
	Persist.copyPerformer(srcPt, pt)
	Selection:Set({ Stage.rigForPoint(pt) or pt })
	refreshPlaybackIfLive(); Gizmos.refresh(); Bus.refreshInspector()
	Bus.setStatus("Duplicated performer — place it, then Save.", "ok")
end

function Actions.deleteSelected()
	-- A selected use-prompt marker deletes on its own (it isn't a performer).
	local pm = Markers.selectedPrompt()
	if pm then
		pm:Destroy()
		Bus.setStatus("Use-prompt deleted. Save to apply.", "ok")
		Bus.refreshInspector()
		return
	end
	local kind, pt = Stage.selectedStaged()
	if not kind then Bus.setStatus("Select a performer (or prompt point) to delete.", "warn"); return end
	local rig = Stage.rigForPoint(pt)
	if State.sfxSound and State.sfxSound:IsDescendantOf(pt) then Sfx.stopPreview() end
	if rig then rig:Destroy() end
	pt:Destroy()
	Bus.setStatus("Deleted performer. Save to apply.", "ok")
	Gizmos.refresh(); Bus.refreshInspector()
end

function Actions.addPrompt()
	if not requireStage() then return end
	local m = Markers.spawnPrompt(Stage.centreDropCF() * CFrame.new(0, 1, 0))
	if m then Selection:Set({ m }) end
	Bus.setStatus("Use-prompt added — drag the blue 🅴 to where players press E, then Save.", "ok")
	Bus.refreshInspector()
end

------------------------------------------------------------------------
-- Cross-attraction clipboard
------------------------------------------------------------------------

function Actions.copy()
	local _, pt = Stage.selectedStaged()
	if not pt then Bus.setStatus("Select a performer to copy first.", "warn"); return end
	Persist.clipboardCopy(pt)
	Bus.refreshInspector()
end

function Actions.paste()
	if not requireStage() then return end
	if not Persist.hasClipboard() then
		Bus.setStatus("Clipboard empty — select a performer and Copy first.", "warn"); return
	end
	local pt = Persist.clipboardPaste()
	if not pt then return end
	Selection:Set({ Stage.rigForPoint(pt) or pt })
	refreshPlaybackIfLive(); Gizmos.refresh(); Bus.refreshInspector()
end

Actions.hasClipboard = Persist.hasClipboard

------------------------------------------------------------------------
-- Preview / diagnostics
------------------------------------------------------------------------

function Actions.toggleGizmos()
	State.gizmos = not State.gizmos
	Gizmos.setEnabled(State.gizmos)
	Bus.refreshInspector()
	return State.gizmos
end

-- Scan every point on the loaded ride and report which performers clip the floor / float, so a
-- multi-point attraction (all 4 castle spots) can be fixed in one pass. Full list -> Output.
function Actions.scanHeights()
	if not requireStage() then return end
	local pts = Rig.startPointsIn(State.stagedModel)
	if #pts == 0 then Bus.setStatus("No performer points on this attraction.", "warn"); return end
	local bad = 0
	Bus.log("── standing heights ──")
	for i, pt in ipairs(pts) do
		local rig = Stage.rigForPoint(pt)
		local c = rig and Rig.footClearance(rig, pt) or nil
		local verdict = Rig.clearanceVerdict(c)
		if c and (c < -Const.FLOOR_TOL or c > Const.HIGH_TOL) then bad += 1 end
		Bus.log(("  point %d (%s): %s"):format(i, Rig.ptAnimName(pt) or "no rig", verdict))
	end
	Bus.setStatus(("Heights: %d of %d off-deck — see Output for the list."):format(bad, #pts),
		bad > 0 and "warn" or "ok")
end

------------------------------------------------------------------------
-- Write / discard
------------------------------------------------------------------------

function Actions.save()
	Persist.save()
	Bus.refreshList()
end

function Actions.clear()
	Stage.clear()
	Bus.setStatus("Stage cleared.", "info")
	Bus.refreshInspector()
end

return Actions
