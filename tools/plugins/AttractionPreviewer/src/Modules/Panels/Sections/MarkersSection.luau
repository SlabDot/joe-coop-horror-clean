--!nonstrict
--[[
	MarkersSection — the per-performer scaffolding an author places in the viewport:
	the finish pad, the player-use camera, the standing-height check and the bound
	"press E" prompt.

	The old plugin rendered these as one flat run of ~10 same-sized buttons with no
	grouping, so "which of these belongs to the camera?" was guesswork. Here each
	concern is its own collapsible card, and every card follows the same shape:
	a one-line state caption, then the control that changes that state.

	Everything here writes attributes on the STAGED point (and spawns preview-only
	markers under the staged model). Nothing reaches the source until Save.

	Layer 6: may require anything.
--]]

local Selection = game:GetService("Selection")

local Bus     = require(script.Parent.Parent.Parent.Bus)
local Const   = require(script.Parent.Parent.Parent.Const)
local Markers = require(script.Parent.Parent.Parent.Markers)
local Rig     = require(script.Parent.Parent.Parent.Rig)
local Stage   = require(script.Parent.Parent.Parent.Stage)
local Theme   = require(script.Parent.Parent.Parent.Theme)
local UI      = require(script.Parent.Parent.Parent.UI)

local COL = Theme.COL

-- Rig.clearanceVerdict returns a severity token, not a Color3 — Rig sits below Theme in the
-- DAG. TransformSection carries the same mapping for the copy it renders under the Y row.
local function verdictInk(token)
	if token == "danger" then return COL.dangerInk end
	if token == "warn" then return COL.warnInk end
	if token == "ok" then return COL.okInk end
	return COL.dim -- "unknown": no preview rig at this point
end

local Section = {}

------------------------------------------------------------------------
-- Finish spot
------------------------------------------------------------------------
-- The green END pad marks where the performer stands once the clip is over; absent
-- means they end where they started. Remove is the ONLY thing that clears FinishRel —
-- a marker that failed to spawn must never silently wipe an authored finish, so the
-- attribute is cleared on the remove branch and nowhere else.
local function buildFinish(parent, order, pt)
	local sec = UI.section(parent, { order = order, title = "Finish spot", icon = "🏁" })
	local fm = Markers.finishFor(pt)
	sec.setBadge(fm and "set" or "none", fm and COL.ok or COL.dim)

	UI.label(sec.body, {
		order = 1,
		text = fm and "Authored — drag the green END pad where they should end up, then Save."
			or "None — the performer ends where they started.",
		color = COL.dim,
		size = Theme.TEXT.small,
	})

	UI.toggle(sec.body, {
		order = 2,
		text = "Finish spot",
		on = fm ~= nil,
		onChanged = function()
			local cur = Markers.finishFor(pt)
			if cur then
				cur:Destroy()
				pt:SetAttribute("FinishRel", nil) -- Remove is the only thing that clears the bake
				Bus.setStatus("Finish removed — ends at the start. Save to apply.", "warn")
			else
				local m = Markers.spawnFinish(pt, pt.WorldCFrame * CFrame.new(0, 0, -4))
				if m then Selection:Set({ m }) end
				Bus.setStatus("Finish added — drag the green END pad where they should end, then Save.", "ok")
			end
			Bus.refreshInspector()
		end,
	})

	return order + 1
end

------------------------------------------------------------------------
-- Camera (player use)
------------------------------------------------------------------------
-- PRESENCE of CamLook is what marks the point "authored" at runtime, so switching to
-- custom seeds the fixed-shot equivalent (look on, no follow) and switching back nils
-- all four attributes rather than writing falses.
local function buildCamera(parent, order, pt)
	local authored = pt:GetAttribute("CamLook") ~= nil
	local sec = UI.section(parent, { order = order, title = "Camera (player use)", icon = "🎥" })
	sec.setBadge(authored and "custom" or "default", authored and COL.ok or COL.dim)

	UI.label(sec.body, {
		order = 1,
		text = authored and "Custom — set the follow axes and look below."
			or "Default — the shot comes from AttractionsConfig.",
		color = COL.dim,
		size = Theme.TEXT.small,
	})

	UI.toggle(sec.body, {
		order = 2,
		text = "Custom camera",
		on = authored,
		onChanged = function()
			if pt:GetAttribute("CamLook") ~= nil then
				for _, a in ipairs({ "CamLook", "CamFollowX", "CamFollowY", "CamFollowZ" }) do
					pt:SetAttribute(a, nil)
				end
				Bus.setStatus("Camera -> default (config).")
			else
				pt:SetAttribute("CamLook", true)
				pt:SetAttribute("CamFollowX", false)
				pt:SetAttribute("CamFollowY", false)
				pt:SetAttribute("CamFollowZ", false)
				Bus.setStatus("Camera -> custom. Toggle follow X/Y/Z + look.", "ok")
			end
			Bus.refreshInspector()
		end,
	})

	if not authored then
		return order + 1
	end

	local o = 3
	local function attrToggle(text, attr)
		UI.toggle(sec.body, {
			order = o,
			text = text,
			on = pt:GetAttribute(attr) == true,
			onChanged = function(on)
				pt:SetAttribute(attr, on)
				Bus.refreshInspector()
			end,
		})
		o += 1
	end
	attrToggle("Follow X", "CamFollowX")
	attrToggle("Follow Y", "CamFollowY")
	attrToggle("Follow Z", "CamFollowZ")
	attrToggle("Look at", "CamLook")

	UI.divider(sec.body, o); o += 1

	-- Camera position: place the camera exactly (fixes shots that sit too high and clip).
	-- Absent = the default top-down offset. Look still aims at the character.
	local cm = Markers.camFor(pt)
	UI.label(sec.body, {
		order = o,
		text = cm and "Camera spot placed — drag the orange CAM, then Save."
			or "Default offset — place a spot to override where the camera sits.",
		color = COL.dim,
		size = Theme.TEXT.small,
	}); o += 1

	UI.toggle(sec.body, {
		order = o,
		text = "Camera position marker",
		on = cm ~= nil,
		onChanged = function()
			local cur = Markers.camFor(pt)
			if cur then
				cur:Destroy()
				pt:SetAttribute("CamPosRel", nil)
				Bus.setStatus("Camera position removed — uses the default offset. Save to apply.", "warn")
			else
				local m = Markers.spawnCam(pt, pt.WorldCFrame * CFrame.new(0, 8, -7))
				if m then Selection:Set({ m }) end
				Bus.setStatus("Camera position added — drag the orange CAM where the camera sits, then Save.", "ok")
			end
			Bus.refreshInspector()
		end,
	}); o += 1

	return order + 1
end

------------------------------------------------------------------------
-- Standing height
------------------------------------------------------------------------
-- Readout only. TransformSection owns the snap action (it owns every pose-changing op),
-- so duplicating the button here would give the author two places to click for the same
-- edit — the number is what this section is for.
local function buildHeight(parent, order, pt)
	local rig = Stage.rigForPoint(pt)
	local c = rig and Rig.footClearance(rig, pt) or nil
	local verdict, token = Rig.clearanceVerdict(c)

	local row = UI.row(parent, { order = order, height = Theme.SIZE.label })
	local lbl = UI.label(row, { order = 1, text = "📐 feet:", color = COL.dim, size = Theme.TEXT.small })
	lbl.Size = UDim2.new(0, 46, 1, 0)
	lbl.AutomaticSize = Enum.AutomaticSize.None
	local val = UI.label(row, { order = 2, text = verdict, color = verdictInk(token), mono = true })
	val.Size = UDim2.new(1, -46 - Theme.PAD.sm, 1, 0)
	val.AutomaticSize = Enum.AutomaticSize.None

	return order + 1
end

------------------------------------------------------------------------
-- Prompt at this performer
------------------------------------------------------------------------
-- A bound prompt (green "E→") runs THIS performer; an unbound one (blue "E", added from
-- the stage panel) runs a random point. Authors reliably get this backwards, so the
-- distinction is spelled out rather than implied by the pad colour.
local function buildPrompt(parent, order, pt)
	local ptid = pt:GetAttribute(Const.PTID_ATTR)
	local existing = Markers.promptForPoint(ptid)

	local sec = UI.section(parent, { order = order, title = "Prompt at this performer", icon = "🅴" })
	sec.setBadge(existing and "bound" or "none", existing and COL.ok or COL.dim)

	UI.label(sec.body, {
		order = 1,
		text = existing
			and "Bound — pressing E here runs THIS performer. Drag the green E→ to fine-tune, then Save."
			or "None — add a “press E” right where this rig stands.",
		color = COL.dim,
		size = Theme.TEXT.small,
	})

	UI.label(sec.body, {
		order = 2,
		text = "Green E→ = bound, runs THIS performer.   Blue E = shared, runs a random point.",
		color = COL.dim,
		size = Theme.TEXT.tiny,
	})

	UI.toggle(sec.body, {
		order = 3,
		text = "Prompt here",
		on = existing ~= nil,
		onChanged = function()
			local cur = Markers.promptForPoint(ptid)
			if cur then
				cur:Destroy()
				Bus.setStatus("Prompt removed from this performer. Save to apply.", "warn")
			elseif not ptid then
				-- Binding is by PTID, and a never-saved performer hasn't got one yet.
				Bus.setStatus("Save once first so this performer has an id to bind to.", "warn")
			else
				local m = Markers.spawnPrompt(pt.WorldCFrame * CFrame.new(0, 1, 0), nil, ptid)
				if m then Selection:Set({ m }) end
				Bus.setStatus("Prompt bound to this performer (green E→). Drag it if needed, then Save.", "ok")
			end
			Bus.refreshInspector()
		end,
	})

	return order + 1
end

------------------------------------------------------------------------
function Section.build(parent, order, pt)
	local o = order
	o = buildFinish(parent, o, pt)
	o = buildCamera(parent, o, pt)
	o = buildHeight(parent, o, pt)
	o = buildPrompt(parent, o, pt)
	return o
end

return Section
