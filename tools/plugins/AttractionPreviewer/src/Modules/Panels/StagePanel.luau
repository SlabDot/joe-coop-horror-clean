--!nonstrict
--[[
	StagePanel — the Stage tab: placement context + the playback transport.

	Two jobs, one panel, because they answer the same question from opposite ends: the
	placement half asks "does this ride read right sitting on a deck", the playback half
	asks "does the performer read right at frame 37". Both exist because the old plugin
	showed the attraction floating in a void at (0, 12, -200) with a single Play button.

	Structure notes:
	  * mount() runs ONCE; refresh() re-seeds from State/Playback. This panel never
	    subscribes to Bus itself — init.server.luau owns the wiring, because the old file
	    leaked a connection on every reload by doing it here.
	  * facing arrows and the standing-height scan used to live in the global action bar.
	    They are preview/diagnostic verbs, not authoring ones, so they belong here — but the
	    logic stays in Actions; this panel only renders buttons that call into it.
	  * ground / footprint / scale-ref have no single State flag to read back (Stage.clear
	    destroys the scaffolding without telling anyone), so the toggles are re-seeded from
	    the actual instances under the stage folder. That can't go stale.

	Layer 6. Path is Panels/X -> two parents up to Modules/.
--]]

local Theme     = require(script.Parent.Parent.Theme)
local Bus       = require(script.Parent.Parent.Bus)
local Const     = require(script.Parent.Parent.Const)
local UI        = require(script.Parent.Parent.UI)
local State     = require(script.Parent.Parent.State)
local Rig       = require(script.Parent.Parent.Rig)
local Stage     = require(script.Parent.Parent.Stage)
local Playback  = require(script.Parent.Parent.Playback)
local Placement = require(script.Parent.Parent.Placement)
local Actions   = require(script.Parent.Parent.Actions)

local ModelTransform  = require(script.Parent.Parent.ModelTransform)
local PlacementOffset = require(script.Parent.Parent.PlacementOffset)

local COL, PAD = Theme.COL, Theme.PAD

local StagePanel = {}

local ROW_H = 26

local BACKDROPS = { "None", "Deck", "Grid" }

------------------------------------------------------------------------
-- Scaffolding probes
------------------------------------------------------------------------
-- The truth about what's currently in the world, rather than a panel-local boolean that
-- Stage.clear() would silently invalidate.
local function scaffold(name)
	local f = Stage.folder(false)
	local g = f and f:FindFirstChild(Const.GROUND_NAME)
	return (g and g:FindFirstChild(name)) ~= nil
end

------------------------------------------------------------------------
-- mount
------------------------------------------------------------------------
function StagePanel.mount(parent, order)
	local frame = UI.make("Frame", {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		LayoutOrder = order or 1,
	}, parent)
	UI.list(frame, { padding = PAD.md })

	--------------------------------------------------------------
	-- In-game placement
	--------------------------------------------------------------
	-- Top of the tab, above everything, because this is the only section on this panel that
	-- can answer "the ride sits wrong once it's placed". AttractionsConfig.PlacementOffset is
	-- the single record all three consumers read — server placement, the client ghost and the
	-- press-E prompt height — so nothing else here competes with it.
	--
	-- It is deliberately adjacent to "Whole model" and deliberately worded to contradict it:
	-- that section moves the source asset, which the runtime's bounding-box re-root normalises
	-- away. Authors have twice mistaken one for the other, so the lead line, the signed readout
	-- and the cross-reference below all exist to make the pair impossible to confuse.
	local offSec = UI.section(frame, { order = 0, title = "In-game placement", icon = "⇕" })
	local ob = offSec.body

	UI.label(ob, {
		order = 1,
		text = "Where the ride sits when it's placed in the real game, relative to the placement point. Negative Y sinks it DOWN into the deck; X/Z slide it; Yaw adds facing.",
		color = COL.text,
	})

	local offYBox, offXBox, offZBox, offYawBox, offRead, offSaveBtn
	-- Guards the Save click. UI.button has no disabled state, so "enabled only when dirty" is a
	-- tone swap plus this early-out — a clean click must not write the config file again.
	local offDirty = false

	local paintOffset -- forward-declared: the controls below repaint themselves after each edit

	----------------------------------------------------------
	-- Y — the axis authors actually reach for
	----------------------------------------------------------
	UI.label(ob, { order = 2, text = "Height (Y) — negative sinks", color = COL.dim })

	local offRow = UI.row(ob, { order = 3, height = ROW_H })
	-- Same idiom as the Whole-model Y row on purpose: it's the same gesture, just aimed at the
	-- value that actually reaches the game.
	local offMinus = UI.button(offRow, {
		order = 1, text = "−", height = ROW_H, width = 0.18,
		onClick = function()
			PlacementOffset.nudgeField("Y", -(State.step or 0.25))
			paintOffset()
		end,
	})
	offMinus.Size = UDim2.new(0.18, 0, 0, ROW_H)

	offYBox = UI.numberBox(offRow, {
		order = 2, value = PlacementOffset.staged().y, step = 0.25, width = 0.6, height = ROW_H,
		onCommit = function(n)
			PlacementOffset.setField("Y", n)
			paintOffset()
		end,
	})
	offYBox.Size = UDim2.new(0.6, -PAD.sm, 0, ROW_H)

	local offPlus = UI.button(offRow, {
		order = 3, text = "+", height = ROW_H, width = 0.18,
		onClick = function()
			PlacementOffset.nudgeField("Y", State.step or 0.25)
			paintOffset()
		end,
	})
	offPlus.Size = UDim2.new(0.18, 0, 0, ROW_H)

	----------------------------------------------------------
	-- X / Z — slide relative to the placement point
	----------------------------------------------------------
	UI.label(ob, { order = 4, text = "X / Z (studs, placement-local)", color = COL.dim })

	local offXZRow = UI.row(ob, { order = 5, height = ROW_H })
	offXBox = UI.numberBox(offXZRow, {
		order = 1, value = PlacementOffset.staged().x, step = 0.25, width = 0.5, height = ROW_H,
		onCommit = function(n)
			PlacementOffset.setField("X", n)
			paintOffset()
		end,
	})
	offXBox.Size = UDim2.new(0.5, -PAD.sm / 2, 0, ROW_H)
	offZBox = UI.numberBox(offXZRow, {
		order = 2, value = PlacementOffset.staged().z, step = 0.25, width = 0.5, height = ROW_H,
		onCommit = function(n)
			PlacementOffset.setField("Z", n)
			paintOffset()
		end,
	})
	offZBox.Size = UDim2.new(0.5, -PAD.sm / 2, 0, ROW_H)

	----------------------------------------------------------
	-- Yaw — extra facing on top of the model's own
	----------------------------------------------------------
	UI.label(ob, { order = 6, text = "Yaw (degrees, added to the model's facing)", color = COL.dim })

	local offYawRow = UI.row(ob, { order = 7, height = ROW_H })
	local yawStep = State.rotStep or 15
	local offYawL = UI.button(offYawRow, {
		order = 1, text = "⟲ " .. tostring(yawStep) .. "°", height = ROW_H,
		onClick = function()
			PlacementOffset.nudgeField("Yaw", -yawStep)
			paintOffset()
		end,
	})
	offYawL.Size = UDim2.new(0.18, 0, 0, ROW_H)
	offYawBox = UI.numberBox(offYawRow, {
		order = 2, value = PlacementOffset.staged().yaw, step = 1, width = 0.6, height = ROW_H,
		onCommit = function(n)
			PlacementOffset.setField("Yaw", n)
			paintOffset()
		end,
	})
	offYawBox.Size = UDim2.new(0.6, -PAD.sm, 0, ROW_H)
	local offYawR = UI.button(offYawRow, {
		order = 3, text = "⟳ " .. tostring(yawStep) .. "°", height = ROW_H,
		onClick = function()
			PlacementOffset.nudgeField("Yaw", yawStep)
			paintOffset()
		end,
	})
	offYawR.Size = UDim2.new(0.18, 0, 0, ROW_H)

	-- The Y sign here is a genuine hazard — NEGATIVE means down — so the numbers never stand
	-- on their own; they're always restated in words the author can check against the preview.
	offRead = UI.label(ob, { order = 8, text = "", color = COL.text, mono = true })

	local offActRow = UI.row(ob, { order = 9, height = ROW_H })
	-- success, not primary: the one saturated fill belongs to Save-performers and Play. This is
	-- a second, separate write and must not look like the headline one.
	offSaveBtn = UI.button(offActRow, {
		order = 1, text = "Save to config", tone = "success", height = ROW_H,
		onClick = function()
			if not offDirty then return end
			local ok, msg = PlacementOffset.save()
			Bus.setStatus(msg or (ok and "Saved placement offset." or "Could not save placement offset."),
				ok and "ok" or "error")
			paintOffset()
		end,
	})
	UI.flex(offSaveBtn, 2)
	local offRevertBtn = UI.button(offActRow, {
		order = 2, text = "Revert", height = ROW_H,
		onClick = function()
			PlacementOffset.revert()
			paintOffset()
		end,
	})
	UI.flex(offRevertBtn, 2)

	UI.label(ob, {
		order = 10,
		text = "Writes AttractionsConfig.PlacementOffset — a config file, not the model. Separate from the main Save, which writes performer data into the asset.",
		color = COL.dim,
	})

	function paintOffset()
		-- Idempotent re-apply: scaffolding pieces rebuilt since the last edit (Ground toggled
		-- off/on, a fresh Stage.load) come back at the neutral pose, and this walks them back
		-- to the staged offset. Cheap no-op when nothing moved.
		PlacementOffset.applyToPreview()

		local o = PlacementOffset.staged()
		offDirty = PlacementOffset.isDirty() == true

		UI.setNumber(offYBox, o.y)
		UI.setNumber(offXBox, o.x)
		UI.setNumber(offZBox, o.z)
		UI.setNumber(offYawBox, o.yaw)

		local parts = {}
		if math.abs(o.x) > 1e-4 or math.abs(o.z) > 1e-4 then
			table.insert(parts, ("X %+.4g / Z %+.4g"):format(o.x, o.z))
		end
		if o.y < -1e-4 then
			table.insert(parts, ("sunk %.4g studs"):format(-o.y))
		elseif o.y > 1e-4 then
			table.insert(parts, ("raised %.4g studs"):format(o.y))
		end
		if math.abs(o.yaw) > 1e-4 then
			table.insert(parts, ("turned %+.4g°"):format(o.yaw))
		end
		offRead.Text = (#parts > 0) and table.concat(parts, ", ") or "flush on the placement point"

		-- Dirty state has to survive a collapsed section, which is what the badge is for.
		offSec.setBadge(offDirty and "unsaved" or nil, offDirty and COL.warnInk or nil)
		UI.setButtonTone(offSaveBtn, offDirty and "success" or "default")
	end

	paintOffset()

	--------------------------------------------------------------
	-- Whole model
	--------------------------------------------------------------
	-- Above the preview controls on purpose: this section is about the thing being previewed,
	-- so it reads before the scaffolding you preview it against.
	--
	-- The hard part here is honesty, not layout. The runtime bakes every template with a Root
	-- derived from the bounding box — rootPart.CFrame = centre - (0, size.Y/2, 0) — and seats
	-- it with PivotTo, so wherever the source model sits, the ride lands with its lowest
	-- geometry at 0.00 on the deck. Translation is therefore normalized away and CANNOT change
	-- the game; the captions below say so, because an author can otherwise burn ten minutes
	-- nudging Y after a change that physically cannot happen. Rotation is a different story:
	-- the Root is built with identity rotation, so the model's yaw survives the bake.
	local modelSec = UI.section(frame, { order = 1, title = "Whole model", icon = "✥" })
	local mb = modelSec.body

	local mxBox, myBox, mzBox, myawBox
	local rotHost
	local builtAvailable = nil -- nil = never built, so the first refresh always renders

	local refreshModel -- forward declaration: the controls below re-seed themselves after ops

	-- The source-yaw notice lives in its own container so refresh() can re-render just this
	-- verdict without tearing down (and blurring) the number boxes above it.
	local function paintRotated()
		if not rotHost then return end
		UI.clear(rotHost)
		local rotated, deg = ModelTransform.isRotated()
		if not rotated then return end
		UI.label(rotHost, {
			order = 1,
			text = ("Source model carries a %.1f° pivot yaw."):format(deg or 0),
			color = COL.warn,
			mono = true,
		})
		UI.button(rotHost, {
			order = 2, text = "Reset rotation", height = ROW_H, edge = COL.warn,
			onClick = function()
				ModelTransform.resetRotation()
				refreshModel()
			end,
		})
	end

	local function renderModel()
		UI.clear(mb)
		mxBox, myBox, mzBox, myawBox, rotHost = nil, nil, nil, nil, nil

		if not ModelTransform.available() then
			-- Dead controls invite the author to poke at nothing, so render none at all.
			modelSec.setBadge(nil)
			UI.label(mb, { order = 1, text = "Load an attraction to move it.", color = COL.dim })
			return
		end
		modelSec.setBadge(nil)

		local t = ModelTransform.get() or { x = 0, y = 0, z = 0, yaw = 0 }
		local o = 0
		local function next_()
			o += 1
			return o
		end

		----------------------------------------------------------
		-- Y — the axis the author actually reached for
		----------------------------------------------------------
		UI.label(mb, { order = next_(), text = "Height (Y)", color = COL.dim })

		local yRow = UI.row(mb, { order = next_(), height = ROW_H })
		local mMinus = UI.button(yRow, {
			order = 1, text = "−", height = ROW_H, width = 0.18,
			onClick = function()
				ModelTransform.nudge("Y", -(State.step or 0.25))
				refreshModel()
			end,
		})
		mMinus.Size = UDim2.new(0.18, 0, 0, ROW_H)

		myBox = UI.numberBox(yRow, {
			order = 2, value = t.y, step = 0.001, width = 0.6, height = ROW_H,
			onCommit = function(n) ModelTransform.setAxis("Y", n) end,
		})
		myBox.Size = UDim2.new(0.6, -PAD.sm, 0, ROW_H)

		local mPlus = UI.button(yRow, {
			order = 3, text = "+", height = ROW_H, width = 0.18,
			onClick = function()
				ModelTransform.nudge("Y", State.step or 0.25)
				refreshModel()
			end,
		})
		mPlus.Size = UDim2.new(0.18, 0, 0, ROW_H)

		----------------------------------------------------------
		-- X / Z
		----------------------------------------------------------
		UI.label(mb, { order = next_(), text = "X / Z (studs)", color = COL.dim })

		local xzRow = UI.row(mb, { order = next_(), height = ROW_H })
		mxBox = UI.numberBox(xzRow, {
			order = 1, value = t.x, step = 0.001, width = 0.5, height = ROW_H,
			onCommit = function(n) ModelTransform.setAxis("X", n) end,
		})
		mxBox.Size = UDim2.new(0.5, -PAD.sm / 2, 0, ROW_H)
		mzBox = UI.numberBox(xzRow, {
			order = 2, value = t.z, step = 0.001, width = 0.5, height = ROW_H,
			onCommit = function(n) ModelTransform.setAxis("Z", n) end,
		})
		mzBox.Size = UDim2.new(0.5, -PAD.sm / 2, 0, ROW_H)

		-- Position IS written to the asset on Save. It still won't change how the ride sits
		-- in-game — the bake re-roots every template on its own bounding box — so say both
		-- things rather than letting the author infer a fix that isn't coming.
		UI.label(mb, {
			order = next_(),
			text = "Saved to the model on Save. Note the game re-seats every ride on its bounding box, so this won't change how it sits in-game — it keeps the source asset where you put it. To change where the ride sits in the actual game, use In-game placement height above.",
			color = COL.dim,
		})

		UI.divider(mb, next_())

		----------------------------------------------------------
		-- Yaw — the half that survives the bake
		----------------------------------------------------------
		UI.label(mb, { order = next_(), text = "Facing (yaw, degrees)", color = COL.dim })

		myawBox = UI.numberBox(mb, {
			order = next_(), value = t.yaw, step = 0.1, height = ROW_H,
			onCommit = function(n) ModelTransform.setYaw(n) end,
		})

		local step = State.rotStep or 15
		local rotRow = UI.row(mb, { order = next_(), height = ROW_H })
		local rotSpecs = {
			{ text = "⟲ " .. tostring(step) .. "°", deg = -step },
			{ text = "⟳ " .. tostring(step) .. "°", deg = step },
			{ text = "90°",  deg = 90 },
			{ text = "180°", deg = 180 },
		}
		for i, spec in ipairs(rotSpecs) do
			local b = UI.button(rotRow, {
				order = i, text = spec.text, height = ROW_H,
				onClick = function()
					ModelTransform.rotate(spec.deg)
					refreshModel()
				end,
			})
			UI.flex(b, #rotSpecs)
		end

		-- Tinted, not dim: this caption has to visibly disagree with the preview-only one above
		-- it, because the two blocks have opposite consequences. okInk against that caption's
		-- dim grey is the contrast doing the work, and both roles are theme-resolved — so the
		-- disagreement survives a light Studio, where the old fixed green did not.
		UI.label(mb, {
			order = next_(),
			text = "Saved — yaw survives the bake, so this is the facing the ride gets when placed.",
			color = COL.okInk,
		})

		rotHost = UI.make("Frame", {
			Size = UDim2.new(1, 0, 0, 0),
			AutomaticSize = Enum.AutomaticSize.Y,
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			LayoutOrder = next_(),
		}, mb)
		UI.list(rotHost, { padding = PAD.sm })
		paintRotated()

		UI.divider(mb, next_())

		----------------------------------------------------------
		-- Actions
		----------------------------------------------------------
		local mActRow = UI.row(mb, { order = next_(), height = ROW_H })
		local dropBtn = UI.button(mActRow, {
			order = 1, text = "⤓ Drop to ground", height = ROW_H, edge = COL.rig,
			onClick = function()
				ModelTransform.dropToGround()
				refreshModel()
			end,
		})
		UI.flex(dropBtn, 2)
		local recentreBtn = UI.button(mActRow, {
			order = 2, text = "⟲ Recentre", height = ROW_H,
			onClick = function()
				ModelTransform.recentre()
				refreshModel()
			end,
		})
		UI.flex(recentreBtn, 2)
	end

	-- Rebuild only when availability flips; otherwise re-seed, so a refresh mid-edit doesn't
	-- destroy the box the author is typing into.
	function refreshModel()
		local av = ModelTransform.available() and true or false
		if av ~= builtAvailable then
			builtAvailable = av
			renderModel()
			return
		end
		if not av then return end
		local t = ModelTransform.get()
		if t then
			UI.setNumber(mxBox, t.x)
			UI.setNumber(myBox, t.y)
			UI.setNumber(mzBox, t.z)
			UI.setNumber(myawBox, t.yaw)
		end
		paintRotated()
	end

	refreshModel()

	--------------------------------------------------------------
	-- Placement preview
	--------------------------------------------------------------
	local place = UI.section(frame, { order = 2, title = "Placement preview", icon = "▦" })
	local pb = place.body

	-- Every setter rebuilds its piece at the NEUTRAL pose, so each toggle re-applies the
	-- staged placement offset right after — otherwise a freshly toggled ground sits flush
	-- and quietly lies about a ride that's actually sunk/shifted.
	local groundTgl = UI.toggle(pb, {
		order = 1, text = "Ground plane", height = ROW_H, on = false,
		onChanged = function(on)
			Placement.setGround(on)
			PlacementOffset.applyToPreview()
		end,
	})
	local footTgl = UI.toggle(pb, {
		order = 2, text = "Footprint", height = ROW_H, on = false,
		onChanged = function(on)
			Placement.setFootprint(on)
			PlacementOffset.applyToPreview()
		end,
	})
	local scaleTgl = UI.toggle(pb, {
		order = 3, text = "Scale reference dummy", height = ROW_H, on = false,
		onChanged = function(on)
			Placement.setScaleRef(on)
			PlacementOffset.applyToPreview()
		end,
	})
	-- Facing arrows are just another preview overlay, so they sit with the rest of them
	-- instead of in a global button bar. Actions owns the flag; we only mirror it.
	local facingTgl
	facingTgl = UI.toggle(pb, {
		order = 4, text = "Facing arrows", height = ROW_H, on = State.gizmos == true,
		-- toggleGizmos returns the flag it settled on; snap the pill to that rather than to
		-- the click, so the switch can never disagree with State.
		onChanged = function() UI.setToggle(facingTgl, Actions.toggleGizmos()) end,
	})

	-- Backdrop: a 3-way choice, so it's three buttons with the live one tinted rather than
	-- three toggles that can contradict each other.
	UI.label(pb, { order = 5, text = "Backdrop", color = COL.dim })
	local backRow = UI.row(pb, { order = 6, height = ROW_H })
	local backBtns = {}
	local function paintBackdrop()
		local cur = State.backdrop or "None"
		for name, b in pairs(backBtns) do
			UI.setButtonColor(b, (name == cur) and COL.accent or COL.neutral)
			b.TextColor3 = (name == cur) and COL.textOn or COL.text
		end
	end
	for i, name in ipairs(BACKDROPS) do
		local b = UI.button(backRow, {
			order = i, text = name, height = ROW_H,
			onClick = function()
				Placement.setBackdrop(name)
				PlacementOffset.applyToPreview() -- backdrop rebuilds at the neutral pose too
				paintBackdrop()
			end,
		})
		UI.flex(b, #BACKDROPS)
		backBtns[name] = b
	end
	paintBackdrop()

	UI.divider(pb, 7)

	-- Camera presets, two rows. One line of seven buttons truncates every caption to a
	-- letter and a half, which is exactly the unreadable density this rewrite exists to fix.
	UI.label(pb, { order = 8, text = "Camera", color = COL.dim })

	local camRow1 = UI.row(pb, { order = 9, height = ROW_H })
	for i, name in ipairs({ "Front", "Back", "Left", "Right" }) do
		local b = UI.button(camRow1, {
			order = i, text = name, height = ROW_H,
			onClick = function() Placement.focus(name) end,
		})
		UI.flex(b, 4)
	end

	local camRow2 = UI.row(pb, { order = 10, height = ROW_H })
	for i, name in ipairs({ "Top", "Iso", "Eye" }) do
		local b = UI.button(camRow2, {
			order = i, text = name, height = ROW_H,
			-- Eye gets the accent edge: it's the only preset that shows the ride the way a
			-- player will ever actually see it.
			edge = (name == "Eye") and COL.accent or nil,
			onClick = function() Placement.focus(name) end,
		})
		UI.flex(b, 3)
	end
	UI.label(pb, {
		order = 11,
		text = "Eye = player height, the view players actually get.",
		color = COL.dim,
	})

	local orbitTgl = UI.toggle(pb, {
		order = 12, text = "Auto-orbit", height = ROW_H, on = false,
		onChanged = function(on) Placement.orbit(on) end,
	})

	UI.divider(pb, 13)

	-- Time of day sits next to its own undo, so scrubbing Lighting never feels like a
	-- one-way edit to the author's place file.
	local timeRow = UI.row(pb, { order = 14, height = 34 })
	local timeSlider = UI.slider(timeRow, {
		order = 1, min = 0, max = 24, value = 14, step = 0.25,
		label = "Time of day",
		format = function(n) return ("%02d:%02d"):format(math.floor(n), math.floor((n % 1) * 60)) end,
		onChanged = function(n) Placement.setTime(n) end,
	})
	timeSlider.frame.Size = UDim2.new(0.62, -PAD.sm, 0, 34)
	local resetLight = UI.button(timeRow, {
		order = 2, text = "Reset lighting", height = ROW_H,
		onClick = function()
			Placement.restoreLighting()
			timeSlider.set(14)
		end,
	})
	resetLight.Size = UDim2.new(0.38, 0, 0, ROW_H)

	UI.divider(pb, 15)

	-- Standing-height audit: a whole-ride check that every performer meets the deck, so it
	-- belongs with the other "does this read right sitting somewhere" controls. The status
	-- line only carries a count, hence the caption — the per-point verdicts go to Output and
	-- nothing on screen would otherwise say so.
	UI.button(pb, {
		order = 16, text = "Check standing heights", icon = "📐", height = ROW_H,
		onClick = function() Actions.scanHeights() end,
	})
	UI.label(pb, {
		order = 17,
		text = "Flags performers clipping the floor or floating; full list prints to Output.",
		color = COL.dim,
	})

	--------------------------------------------------------------
	-- Playback
	--------------------------------------------------------------
	local playSec = UI.section(frame, { order = 3, title = "Playback", icon = "▶" })
	local yb = playSec.body

	-- Play is the primary action and the only saturated fill in this section; Stop is
	-- neutral because stopping is never the risky choice.
	local transport = UI.row(yb, { order = 1, height = ROW_H })
	local playBtn = UI.button(transport, {
		order = 1, text = "Play", tone = "primary", height = ROW_H,
		onClick = function() Playback.play() end,
	})
	UI.flex(playBtn, 3)
	local stopBtn = UI.button(transport, {
		order = 2, text = "Stop", height = ROW_H,
		onClick = function() Playback.stop() end,
	})
	UI.flex(stopBtn, 3)
	local loopTgl = UI.toggle(transport, {
		order = 3, text = "Loop", height = ROW_H, on = State.loop == true,
		onChanged = function(on) Playback.setLoop(on) end,
	})
	UI.flex(loopTgl, 3)

	local speedSlider = UI.slider(yb, {
		order = 2, min = 0.1, max = 3, value = State.speed or 1, step = 0.05,
		label = "Speed",
		format = function(n) return ("%.2gx"):format(n) end,
		onChanged = function(n) Playback.setSpeed(n) end,
	})

	UI.divider(yb, 3)

	-- Scrub is the load-bearing control here: parking a clip on one frame is how a rig gets
	-- lined up with the machine it's using, so it gets a full-width slider, a readout and
	-- frame-accurate steppers rather than a corner of the transport row.
	UI.label(yb, { order = 4, text = "Scrub — park a clip on a frame to pose against it", color = COL.dim })

	local scrubSlider = UI.slider(yb, {
		order = 5, min = 0, max = 1, value = 0, step = 0.001,
		label = "Position",
		format = function(n) return ("%d%%"):format(math.floor(n * 100 + 0.5)) end,
		onChanged = function(n) Playback.scrub(n) end,
	})

	local stepRow = UI.row(yb, { order = 6, height = ROW_H })
	local backFrame = UI.button(stepRow, {
		order = 1, text = "◀▌", height = ROW_H,
		onClick = function() Playback.step(-1) end,
	})
	backFrame.Size = UDim2.new(0.22, 0, 0, ROW_H)
	local timeLbl = UI.label(stepRow, {
		order = 2, text = "0.00 / 0.00s", color = COL.dim, mono = true,
		align = Enum.TextXAlignment.Center,
	})
	timeLbl.Size = UDim2.new(0.56, -PAD.sm * 2, 0, ROW_H)
	timeLbl.AutomaticSize = Enum.AutomaticSize.None
	timeLbl.TextYAlignment = Enum.TextYAlignment.Center
	local fwdFrame = UI.button(stepRow, {
		order = 3, text = "▐▶", height = ROW_H,
		onClick = function() Playback.step(1) end,
	})
	fwdFrame.Size = UDim2.new(0.22, 0, 0, ROW_H)

	-- Solo only exists when there IS a selected performer to solo, so it lives in its own
	-- container that refresh() rebuilds rather than a permanently-dimmed control.
	local soloHost = UI.make("Frame", {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		LayoutOrder = 7,
	}, yb)
	UI.list(soloHost, { padding = PAD.sm })

	--------------------------------------------------------------
	-- refresh
	--------------------------------------------------------------
	local function refresh()
		-- Scaffolding first: Stage.load wiped it with the old stage, and the author's
		-- ground/footprint/backdrop/scale-ref choices must follow them to the next ride.
		-- Must run BEFORE paintOffset so freshly rebuilt pieces get the staged offset
		-- applied in the same sweep instead of sitting flush for one refresh.
		Placement.reapply()

		-- Placement offset next: loading a different attraction re-seeds the X/Y/Z/Yaw
		-- boxes from that id's config entry, so a stale number here would be read as this
		-- ride's offset.
		paintOffset()

		-- Whole model: loading/clearing an attraction is what flips it in or out.
		refreshModel()

		-- Placement toggles: read the world, not a remembered flag.
		UI.setToggle(groundTgl, scaffold("Ground"))
		UI.setToggle(footTgl, scaffold("Footprint"))
		UI.setToggle(scaleTgl, scaffold("ScaleRef"))
		-- Gizmos DO have a State flag (Actions.toggleGizmos owns it), so mirror that.
		UI.setToggle(facingTgl, State.gizmos == true)
		UI.setToggle(orbitTgl, State.orbitConn ~= nil)
		paintBackdrop()

		-- Playback.
		UI.setToggle(loopTgl, State.loop == true)
		speedSlider.set(State.speed or 1)

		local len, now = Playback.length(), Playback.time()
		scrubSlider.set(len > 0 and (now / len) or 0)
		timeLbl.Text = ("%.2f / %.2fs"):format(now, len)
		timeLbl.TextColor3 = (State.scrub ~= nil) and COL.warn or COL.dim

		-- Solo.
		UI.clear(soloHost)
		local kind, pt = Stage.selectedStaged()
		if kind == "performer" and pt then
			local name = Rig.ptAnimName(pt)
			UI.toggle(soloHost, {
				order = 1,
				text = "Solo: " .. (name and tostring(name) or "this performer"),
				height = ROW_H,
				on = State.soloPt == pt,
				onChanged = function(on) Playback.solo(on and pt or nil) end,
			})
			UI.label(soloHost, {
				order = 2,
				text = "play only this performer",
				color = COL.dim,
			})
		elseif State.soloPt then
			-- Solo is still ON but its performer isn't selected any more: the author needs a
			-- way out of a state they can no longer see the switch for.
			UI.button(soloHost, {
				order = 1, text = "Clear solo", height = ROW_H, edge = COL.warn,
				onClick = function() Playback.solo(nil) end,
			})
		end
	end

	refresh()

	return { frame = frame, refresh = refresh }
end

return StagePanel
