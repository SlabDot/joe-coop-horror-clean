--!nonstrict
--[[
	TransformSection — the numeric position / rotation editor.

	This is the answer to "modify the Y and rotation": until now the only way to place a
	performer was to drag it with Studio's handles, which is how rigs end up half-sunk in
	the deck or facing the back wall. Everything here is a typed number or a stepped
	button, so a pose is reproducible and reviewable.

	Two things drive the layout:
	  * Y is promoted to its own row with − / + nudges either side, because sinking and
	    floating are the failure everyone actually hits, and the standing-height verdict
	    sits directly under it so cause and effect read together.
	  * the step boxes feed BOTH the nudge buttons and the quick-rotate buttons (via
	    State.step / State.rotStep), so "how far does a click move me" is one control
	    rather than a guess baked into each button.

	Sections are rebuilt from scratch on every Bus.refreshInspector(), and every Transform
	op fires that — so this file holds no state between builds and always re-seeds its
	boxes from Transform.get().

	Layer 6. Path is Panels/Sections/X -> three parents up to Modules/.
--]]

local Theme     = require(script.Parent.Parent.Parent.Theme)
local UI        = require(script.Parent.Parent.Parent.UI)
local State     = require(script.Parent.Parent.Parent.State)
local Rig       = require(script.Parent.Parent.Parent.Rig)
local Stage     = require(script.Parent.Parent.Parent.Stage)
local Transform = require(script.Parent.Parent.Parent.Transform)

local COL, PAD = Theme.COL, Theme.PAD

local TransformSection = {}

-- What the author is about to move, in their words rather than the module's. The tint is a
-- left edge / text colour only — a marker is not important enough to earn a saturated fill.
--
-- Stores a ROLE NAME, not a Color3: the record shape (text alongside tint) is what callers
-- want, but resolving the colour at module scope froze it to whichever theme was live at
-- require time. kindInfo() resolves on each build instead.
local KIND_LABEL = {
	rig    = { text = "preview rig",     role = "rig" },
	finish = { text = "END marker",      role = "accent" },
	cam    = { text = "CAM marker",      role = "accent" },
	prompt = { text = "E prompt",        role = "sfxInk" },
	point  = { text = "performer point", role = "warnInk" },
}

local function kindInfo(kind)
	local rec = KIND_LABEL[kind]
	if not rec then return { text = tostring(kind), tint = COL.dim } end
	return { text = rec.text, tint = COL[rec.role] }
end

-- Rig.clearanceVerdict hands back a severity token rather than a colour (it sits below Theme
-- in the DAG). This is the panel-side half of that split.
local function verdictInk(token)
	if token == "danger" then return COL.dangerInk end
	if token == "warn" then return COL.warnInk end
	if token == "ok" then return COL.okInk end
	return COL.dim -- "unknown": no preview rig, so there is no verdict to colour
end

local ROW_H = 26

------------------------------------------------------------------------
-- Build
------------------------------------------------------------------------
function TransformSection.build(parent, order, pt)
	order = order or 1

	local sec = UI.section(parent, { order = order, title = "Position & rotation", icon = "✥" })
	local body = sec.body
	local o = 0
	local function next_()
		o += 1
		return o
	end

	local t = Transform.get()

	-- Nothing resolvable: say so quietly and get out. An empty selection is the normal
	-- state right after a load, not an error worth shouting about.
	if not t then
		sec.setBadge("—")
		UI.label(body, {
			order = next_(),
			text = "Select a rig or marker in the viewport to move it.",
			color = COL.dim,
		})
		return order + 1
	end

	local info = kindInfo(t.kind)
	sec.setBadge(info.text, info.tint)

	------------------------------------------------------------------
	-- What is being moved
	------------------------------------------------------------------
	-- Unambiguous, because the target is resolved from the selection by priority and the
	-- author can easily believe they're moving the rig when they've grabbed the point.
	UI.label(body, {
		order = next_(),
		text = "Moving: " .. info.text,
		color = info.tint,
		bold = true,
	})

	------------------------------------------------------------------
	-- Y — the one authors reach for
	------------------------------------------------------------------
	UI.label(body, { order = next_(), text = "Height (Y)", color = COL.dim })

	local yBox
	local yRow = UI.row(body, { order = next_(), height = ROW_H })

	local minus = UI.button(yRow, {
		order = 1, text = "−", height = ROW_H, width = 0.18,
		onClick = function()
			Transform.nudge("Y", -(State.step or 0.25))
		end,
	})
	minus.Size = UDim2.new(0.18, 0, 0, ROW_H)

	yBox = UI.numberBox(yRow, {
		order = 2, value = t.y, step = 0.001, width = 0.6, height = ROW_H,
		onCommit = function(n) Transform.setAxis("Y", n) end,
	})
	yBox.Size = UDim2.new(0.6, -PAD.sm, 0, ROW_H)

	local plus = UI.button(yRow, {
		order = 3, text = "+", height = ROW_H, width = 0.18,
		onClick = function()
			Transform.nudge("Y", State.step or 0.25)
		end,
	})
	plus.Size = UDim2.new(0.18, 0, 0, ROW_H)

	------------------------------------------------------------------
	-- Standing height verdict
	------------------------------------------------------------------
	-- Deliberately right under Y: this readout is the reason the author is touching Y at
	-- all. (MarkersSection may show it too — it's cheap and it belongs in both places.)
	local rig = Stage.rigForPoint(pt)
	local clearance = rig and Rig.footClearance(rig, pt) or nil
	-- clearance == nil is exactly the "unknown" token, which verdictInk already dims, so the
	-- old explicit nil override here would only restate it.
	local verdict, token = Rig.clearanceVerdict(clearance)
	UI.label(body, {
		order = next_(),
		text = "feet: " .. verdict,
		color = verdictInk(token),
		mono = true,
	})

	------------------------------------------------------------------
	-- X / Z
	------------------------------------------------------------------
	UI.label(body, { order = next_(), text = "X / Z (studs)", color = COL.dim })

	local xzRow = UI.row(body, { order = next_(), height = ROW_H })
	local xBox = UI.numberBox(xzRow, {
		order = 1, value = t.x, step = 0.001, width = 0.5, height = ROW_H,
		onCommit = function(n) Transform.setAxis("X", n) end,
	})
	xBox.Size = UDim2.new(0.5, -PAD.sm / 2, 0, ROW_H)
	local zBox = UI.numberBox(xzRow, {
		order = 2, value = t.z, step = 0.001, width = 0.5, height = ROW_H,
		onCommit = function(n) Transform.setAxis("Z", n) end,
	})
	zBox.Size = UDim2.new(0.5, -PAD.sm / 2, 0, ROW_H)

	------------------------------------------------------------------
	-- Yaw
	------------------------------------------------------------------
	UI.label(body, { order = next_(), text = "Facing (yaw, degrees)", color = COL.dim })

	local yawBox = UI.numberBox(body, {
		order = next_(), value = t.yaw, step = 0.1, height = ROW_H,
		onCommit = function(n) Transform.setYaw(n) end,
	})

	-- The two step buttons read State.rotStep so the step box below drives them; the 90 /
	-- 180 pair are fixed because "turn it a quarter / half turn" is its own gesture.
	local rotRow = UI.row(body, { order = next_(), height = ROW_H })
	local rotBtns = {
		{ text = "⟲ " .. tostring(State.rotStep or 15) .. "°", deg = -(State.rotStep or 15) },
		{ text = "⟳ " .. tostring(State.rotStep or 15) .. "°", deg = State.rotStep or 15 },
		{ text = "90°",  deg = 90 },
		{ text = "180°", deg = 180 },
	}
	for i, spec in ipairs(rotBtns) do
		local b = UI.button(rotRow, {
			order = i, text = spec.text, height = ROW_H,
			onClick = function() Transform.rotate(spec.deg) end,
		})
		UI.flex(b, #rotBtns)
	end

	------------------------------------------------------------------
	-- Step sizes
	------------------------------------------------------------------
	UI.label(body, { order = next_(), text = "Step: studs / degrees", color = COL.dim })

	local stepRow = UI.row(body, { order = next_(), height = ROW_H })
	local stepBox = UI.numberBox(stepRow, {
		order = 1, value = State.step or 0.25, min = 0.001, max = 64, width = 0.5, height = ROW_H,
		onCommit = function(n) State.step = n end,
	})
	stepBox.Size = UDim2.new(0.5, -PAD.sm / 2, 0, ROW_H)
	local rotStepBox = UI.numberBox(stepRow, {
		order = 2, value = State.rotStep or 15, min = 0.1, max = 180, width = 0.5, height = ROW_H,
		onCommit = function(n)
			State.rotStep = n
			-- Relabel the quick-rotate buttons by rebuilding; the section is cheap and this
			-- keeps the button text honest about what it will do.
			for _, b in ipairs(rotRow:GetChildren()) do
				if b:IsA("TextButton") then b:Destroy() end
			end
			local specs = {
				{ text = "⟲ " .. tostring(n) .. "°", deg = -n },
				{ text = "⟳ " .. tostring(n) .. "°", deg = n },
				{ text = "90°",  deg = 90 },
				{ text = "180°", deg = 180 },
			}
			for i, spec in ipairs(specs) do
				local b = UI.button(rotRow, {
					order = i, text = spec.text, height = ROW_H,
					onClick = function() Transform.rotate(spec.deg) end,
				})
				UI.flex(b, #specs)
			end
		end,
	})
	rotStepBox.Size = UDim2.new(0.5, -PAD.sm / 2, 0, ROW_H)

	------------------------------------------------------------------
	-- Scale (rigs only)
	------------------------------------------------------------------
	-- Transform.setScale refuses anything but a rig, so the control is hidden rather than
	-- shown-and-scolding on markers.
	if t.kind == "rig" then
		UI.slider(body, {
			order = next_(),
			min = 0.1, max = 5, value = t.scale or 1, step = 0.01,
			label = "Rig scale",
			format = function(n) return ("%.2fx"):format(n) end,
			onChanged = function(n) Transform.setScale(n) end,
		})
	end

	UI.divider(body, next_())

	------------------------------------------------------------------
	-- Actions
	------------------------------------------------------------------
	local actRow1 = UI.row(body, { order = next_(), height = ROW_H })
	local snapGround = UI.button(actRow1, {
		order = 1, text = "⤓ Snap to ground", height = ROW_H, edge = COL.rig,
		onClick = function() Transform.snapToGround() end,
	})
	UI.flex(snapGround, 2)
	local snapStep = UI.button(actRow1, {
		order = 2, text = "⊞ Snap to step", height = ROW_H,
		onClick = function() Transform.snapToStep() end,
	})
	UI.flex(snapStep, 2)

	local actRow2 = UI.row(body, { order = next_(), height = ROW_H })
	local face = UI.button(actRow2, {
		order = 1, text = "↻ Face ride", height = ROW_H,
		onClick = function() Transform.faceAttraction() end,
	})
	UI.flex(face, 2)
	local mirror = UI.button(actRow2, {
		order = 2, text = "⇄ Mirror", height = ROW_H,
		onClick = function() Transform.mirror() end,
	})
	UI.flex(mirror, 2)

	------------------------------------------------------------------
	-- Pose clipboard
	------------------------------------------------------------------
	-- Paste is dimmed rather than removed when the clipboard is empty: a control that
	-- vanishes is a control the author stops looking for.
	local hasPose = Transform.hasPose()
	local poseRow = UI.row(body, { order = next_(), height = ROW_H })
	local copy = UI.button(poseRow, {
		order = 1, text = "Copy pose", height = ROW_H,
		onClick = function() Transform.copyPose() end,
	})
	UI.flex(copy, 2)
	local paste = UI.button(poseRow, {
		order = 2, text = "Paste pose", height = ROW_H,
		textColor = hasPose and COL.text or COL.dim,
		onClick = function() Transform.pastePose() end,
	})
	UI.flex(paste, 2)

	------------------------------------------------------------------
	-- Re-seed
	------------------------------------------------------------------
	-- Every op above fires Bus.refreshInspector(), which rebuilds this whole section from
	-- Transform.get() — so this is belt-and-braces for any path that mutates the target
	-- without a rebuild reaching us first.
	local function reseed()
		local cur = Transform.get()
		if not cur then return end
		UI.setNumber(xBox, cur.x)
		UI.setNumber(yBox, cur.y)
		UI.setNumber(zBox, cur.z)
		UI.setNumber(yawBox, cur.yaw)
	end
	reseed()

	return order + 1
end

return TransformSection
