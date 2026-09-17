--!nonstrict
--[[
	Inspector — the Perform tab. ORCHESTRATOR ONLY.

	It resolves what the author has selected in the viewport, draws the performer action
	row, the identity block and the three "what is this performer" pickers (rig /
	animation / pull-from), then hands off to Sections/* in a fixed order. Anything that
	edits transform, markers or sfx belongs in a section, not here.

	The action row is here rather than in a global toolbar because every verb on it acts
	on the viewport selection — the same thing this panel is already about. Verbs
	themselves live in Modules/Actions; this file only decides which of them are
	*reachable* right now and says so visually.

	The whole panel is rebuilt on every Bus.refreshInspector: the selection can change
	from the viewport at any time, and diffing a form against an arbitrary new target is
	far more code than throwing it away. Sections are written to the same rule and hold no
	state between builds.

	Layer 6. `refresh` is wired to Bus.onInspector by init.server.
--]]

local Theme   = require(script.Parent.Parent.Theme)
local UI      = require(script.Parent.Parent.UI)
local Const   = require(script.Parent.Parent.Const)
local State   = require(script.Parent.Parent.State)
local Assets  = require(script.Parent.Parent.Assets)
local Rig     = require(script.Parent.Parent.Rig)
local Sfx     = require(script.Parent.Parent.Sfx)
local Stage   = require(script.Parent.Parent.Stage)
local Persist = require(script.Parent.Parent.Persist)
local Actions = require(script.Parent.Parent.Actions)
local Bus     = require(script.Parent.Parent.Bus)

local TransformSection = require(script.Parent.Sections.TransformSection)
local MarkersSection   = require(script.Parent.Sections.MarkersSection)
local SfxSection       = require(script.Parent.Sections.SfxSection)

local COL, PAD = Theme.COL, Theme.PAD

-- Point ids are long and unique-by-tick; only the tail carries any information for a human.
local function shortId(s)
	s = tostring(s)
	return #s > 14 and ("…" .. string.sub(s, -12)) or s
end

local Panel = {}

function Panel.mount(parent, order)
	local root = UI.make("Frame", {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		LayoutOrder = order or 1,
	}, parent)
	UI.list(root, { padding = PAD.sm })

	--------------------------------------------------------------------
	-- Empty states
	--------------------------------------------------------------------
	-- Takes an order so it can sit *below* the action rows when an attraction is staged but
	-- nothing is selected — there the hint explains the greyed-out buttons above it.
	local function guidance(ord, text)
		UI.label(root, { order = ord, bold = true, text = "Inspector" })
		UI.label(root, { order = ord + 1, mono = true, color = COL.dim, text = text })
	end

	--------------------------------------------------------------------
	-- Performer actions
	--------------------------------------------------------------------
	-- A button whose verb can't apply right now still gets drawn, because a row that
	-- changes shape between selections is harder to aim at than one that greys out. It
	-- reads dead (dim ink, no saturated fill) and, when clicked, says WHY it did nothing
	-- — silence there was the single most confusing thing about the old toolbar.
	local function actionBtn(row, opts)
		local live = opts.enabled ~= false
		UI.flex(UI.button(row, {
			order = opts.order,
			text = opts.text,
			-- A disabled Delete falls all the way back to the default tone: it keeps none of
			-- the danger ink or border, so it reads dead rather than shouting for attention it
			-- hasn't earned. (The danger tone is semantic ink + border on a neutral fill, so
			-- dropping it is a genuine de-emphasis, not just a fill swap.)
			tone = live and opts.tone or nil,
			textColor = (not live) and COL.dim or nil,
			textSize = Theme.TEXT.small,
			onClick = live and opts.onClick or function()
				Bus.setStatus(opts.hint or "Select a performer in the viewport first.", "warn")
			end,
		}), opts.of)
	end

	-- `hasPerformer` is resolved once by the caller: Stage.selectedStaged walks the staged
	-- model, and every button on the row asks the same question.
	local function buildActionRows(ord, hasPerformer)
		local canPaste = Actions.hasClipboard()

		-- Split by what the verb needs, not by icon: row 1 always works on a staged
		-- attraction, row 2 needs a live selection (bar Paste, which needs the clipboard).
		local mk = UI.row(root, { order = ord, height = 24 })
		actionBtn(mk, { order = 1, of = 3, text = "＋ Performer", onClick = Actions.addPerformer })
		actionBtn(mk, { order = 2, of = 3, text = "⧉ Duplicate", enabled = hasPerformer,
			onClick = Actions.duplicate, hint = "Select a performer to duplicate first." })
		-- Prompt is an attraction-level verb, not a performer one, so it sits at the end of
		-- the always-live row rather than among the selection verbs below.
		actionBtn(mk, { order = 3, of = 3, text = "🅴 Prompt", onClick = Actions.addPrompt })

		local sel = UI.row(root, { order = ord + 1, height = 24 })
		actionBtn(sel, { order = 1, of = 3, text = "📋 Copy", enabled = hasPerformer,
			onClick = Actions.copy, hint = "Select a performer to copy first." })
		-- The ✓ is the only signal that the cross-attraction clipboard is loaded; without it
		-- Paste looks identical whether or not it can do anything.
		actionBtn(sel, { order = 2, of = 3, text = canPaste and "📋 Paste ✓" or "📋 Paste",
			enabled = canPaste, onClick = Actions.paste,
			hint = "Clipboard empty — select a performer and Copy first." })
		actionBtn(sel, { order = 3, of = 3, text = "Delete", enabled = hasPerformer,
			tone = "danger", onClick = Actions.deleteSelected,
			hint = "Select a performer (or prompt point) to delete." })

		return ord + 2
	end

	--------------------------------------------------------------------
	-- Animation assignment (shared by the picker rows and the paste box)
	--------------------------------------------------------------------
	local function applyAnim(pt, animId, clipName)
		local num = tonumber(tostring(animId):match("%d+"))
		if not num then
			Bus.setStatus("Bad animation id: " .. tostring(animId), "error")
			return
		end
		pt:SetAttribute("AnimId", num)
		-- A picked clip implies its rig, but only via the suffix rule (see
		-- Assets.rigNameForClip) — the clip's own name is never a rig name. Alternate clips
		-- resolve to nil, which is a real answer: keep whatever rig is already set and do
		-- NOT clear AnimName. Use the rig picker for those.
		local rigName = Assets.rigNameForClip(clipName)
		if rigName then
			pt:SetAttribute("AnimName", rigName)
			Stage.respawnPreviewRig(pt)
		end
		Bus.setStatus(("Anim -> %s (%s)"):format(tostring(animId), rigName or tostring(clipName or "id only")))
		Bus.refreshInspector()
	end

	--------------------------------------------------------------------
	-- Pickers
	--------------------------------------------------------------------
	local function buildRigPicker(ord, pt)
		local sec = UI.section(root, {
			order = ord, title = "Rig (AnimName)", icon = "🧍", collapsed = true,
		})
		sec.setBadge(Rig.ptAnimName(pt) or "none", Rig.ptAnimName(pt) and COL.dim or COL.warn)

		local names = Assets.rigNames()
		local rows = {}
		local current = Rig.ptAnimName(pt)
		for _, n in ipairs(names) do
			table.insert(rows, { id = n, text = n, tint = (n == current) and COL.rig or nil })
		end
		UI.pickList(sec.body, {
			order = 1,
			rows = rows,
			placeholder = "filter rigs…",
			empty = "Assets.AttractionRigs missing",
			onPick = function(row)
				pt:SetAttribute("AnimName", row.id)
				Stage.respawnPreviewRig(pt)
				Bus.setStatus("Rig -> " .. row.id)
				Bus.refreshInspector()
			end,
		})
		return ord + 1
	end

	local function buildAnimPicker(ord, pt)
		local sec = UI.section(root, {
			order = ord, title = "Animation (AnimId)", icon = "🎬", collapsed = true,
		})
		local curId = Rig.ptAnimId(pt)
		sec.setBadge(curId and tostring(curId) or "none", curId and COL.dim or COL.warn)

		-- Paste an id straight in. Deliberately passes no clip name, so AnimName is left
		-- alone: a raw id says nothing about which rig should perform it.
		local pasteRow = UI.row(sec.body, { order = 1, height = 24 })
		local tb = UI.textbox(pasteRow, { order = 1, width = 0.72, placeholder = "paste rbxassetid://…" })
		-- Accent as an EDGE, not a fill: only Save and Play earn a filled primary button, and
		-- this one sits inside a collapsed picker rather than at the top of the hierarchy.
		UI.button(pasteRow, {
			order = 2, width = 0.26, text = "Apply", edge = COL.accent,
			onClick = function()
				if tb.Text ~= "" then applyAnim(pt, tb.Text, nil) end
			end,
		})

		-- One flat, searchable list instead of the old "▾ show all clips" expander: this
		-- attraction's own clips sort to the top and are marked ●, everything else follows.
		local rows, seen = {}, {}
		local entry = State.list[State.index]
		local own = entry and Assets.clipsIn(Assets.findAnimFolder(State.cfg, entry.id)) or {}
		for _, c in ipairs(own) do
			seen[c.id] = true
			table.insert(rows, {
				id = c.id, name = c.name, text = "● " .. c.name, tint = COL.accent,
			})
		end
		for _, c in ipairs(Assets.allClips()) do
			-- Skip anything already listed above: picking either row does the same thing,
			-- and the duplicate only makes the author wonder which one is "right".
			if not seen[c.id] then
				table.insert(rows, { id = c.id, name = c.name, text = c.label })
			end
		end

		UI.pickList(sec.body, {
			order = 2,
			height = 160,
			rows = rows,
			placeholder = "filter clips…",
			empty = "no animations found",
			onPick = function(row) applyAnim(pt, row.id, row.name) end,
		})
		return ord + 1
	end

	local function buildPullPicker(ord, pt)
		-- "Pull from…" overwrites THIS performer with another's setup (pose kept). Distinct
		-- from the toolbar Copy/Paste, which clones to a NEW performer.
		local sec = UI.section(root, {
			order = ord, title = "Pull from…", icon = "⤵", collapsed = true,
		})
		local performers = Assets.authoredPerformers(pt:GetAttribute(Const.PTID_ATTR))
		sec.setBadge(tostring(#performers))

		local rows = {}
		for _, r in ipairs(performers) do
			local hasSfx = #Sfx.listOf(r.pt) > 0
			table.insert(rows, {
				id = r.label,
				pt = r.pt,
				text = (hasSfx and "♪ " or "") .. r.label,
				tint = hasSfx and COL.sfx or nil,
			})
		end
		UI.pickList(sec.body, {
			order = 1,
			rows = rows,
			placeholder = "filter performers…",
			empty = "No other authored performers",
			onPick = function(row)
				Sfx.stopPreview() -- pulling replaces the sounds under a live preview
				Persist.copyPerformer(row.pt, pt)
				Bus.setStatus("Pulled from " .. row.id .. " (pose kept)")
				Bus.refreshInspector()
			end,
		})
		return ord + 1
	end

	--------------------------------------------------------------------
	-- Refresh
	--------------------------------------------------------------------
	local function refresh()
		UI.clear(root)

		-- Nothing staged means every verb on the row is dead, and a row of six dead buttons
		-- is noise: drop it entirely and leave only the one instruction that matters.
		if not State.stagedModel then
			guidance(1, "Load an attraction from the Browse tab to begin.")
			return
		end

		local kind, pt = Stage.selectedStaged()

		local order = buildActionRows(1, kind ~= nil)

		if not kind then
			guidance(order, "Select a preview rig (or its StartingAnimationPoint) in the viewport to edit that performer. Or use ＋ Performer above.")
			return
		end

		local rig = Stage.rigForPoint(pt)
		local animId = Rig.ptAnimId(pt)
		local scale = (rig and Rig.scaleOf(rig))
			or (typeof(pt:GetAttribute("RigScale")) == "number" and pt:GetAttribute("RigScale"))
			or 1

		UI.label(root, {
			order = order, bold = true,
			text = "🧍 Performer  ·  " .. (Rig.ptAnimName(pt) or "(no rig)"),
		})
		UI.label(root, {
			order = order + 1, mono = true, color = COL.dim,
			text = ("Rig:   %s\nAnim:  %s\nScale: %.3f%s\nPoint: %s\n\nDrag the RIG to set where they stand — pose is saved off the rig's root, relative to the point.")
				:format(
					Rig.ptAnimName(pt) or "(none)",
					animId and ("rbxassetid://" .. animId) or "(none)",
					scale,
					rig and "" or "  (no preview rig)",
					shortId(pt:GetAttribute(Const.PTID_ATTR) or "?")),
		})

		order += 2
		order = buildRigPicker(order, pt)
		order = buildAnimPicker(order, pt)
		order = buildPullPicker(order, pt)

		-- Fixed order: what it is → where it is → what it triggers → what it sounds like.
		order = TransformSection.build(root, order, pt)
		order = MarkersSection.build(root, order, pt)
		order = SfxSection.build(root, order, pt)
	end

	refresh()

	return { frame = root, refresh = refresh }
end

return Panel
