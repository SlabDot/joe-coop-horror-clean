--!nonstrict
--[[
	PlacementOffset — the one knob that actually moves a ride once it is placed in game.

	Authors keep hitting the same wall: a ride is modelled with empty space under its base
	(or an off-origin mesh) so it visibly FLOATS above the deck — or sits skewed off its
	placement point — and every instinct (drag the source model, re-pivot it) does nothing.
	AttractionService._ensureTemplates re-roots every template at its bounding-box bottom
	before seating it, so a uniform offset baked into the asset is normalised straight back
	out. (ModelTransform's header says the same thing; this module is the answer to the
	question that leaves open.)

	The knob that DOES survive is AttractionsConfig.PlacementOffset[<id>] — a per-id table
	{ X, Y, Z, Yaw } read by all three placement paths, so one entry fixes all of them:
	  * AttractionService             — the server build
	  * AttractionPlacementController — the client placement ghost
	  * AttractionUseService          — the "press E" prompt height compensation
	Semantics match the runtime exactly: the offset is applied in the PLACEMENT's local
	space (model = placementCF * CFrame.new(X, Y, Z) * yaw), so X/Z slide the ride relative
	to where it was placed, NEGATIVE Y sinks it into the deck, and Yaw adds facing degrees.

	=====================================================================
	CAVEAT — this writes to the Studio-side ModuleScript, not to disk.
	=====================================================================
	Save patches ReplicatedStorage.Config.AttractionsConfig's .Source. The project syncs
	with Argon/Rojo, so with sync RUNNING the edit propagates to
	src/ReplicatedStorage/Config/AttractionsConfig.luau via two-way sync. With sync NOT
	running the edit lives only in the place file, and the next sync can overwrite it.
	After saving, check the file on disk before relying on the change.

	Preview model: the offset is shown by moving the ground/backdrop/footprint/scale-ref
	scaffolding by the INVERSE of the staged offset (about the stage origin), rather than
	moving the staged model. The rendered relationship is identical (the ride sits exactly
	where the game will seat it relative to the deck plane / footprint) and it keeps every
	piece of context — deck, plot rectangle, reference avatar — mutually consistent. Moving
	the model instead would land in ModelTransform's staged pose, which Persist bakes into
	the SOURCE asset on the next Save: harmless in game, but it walks the shipped asset's
	position for a change that was only ever meant to be a preview. Named bug, named fix.

	Layer 4: Const, State, Bus, Stage.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ChangeHistory     = game:GetService("ChangeHistoryService")

local Const = require(script.Parent.Const)
local State = require(script.Parent.State)
local Bus   = require(script.Parent.Bus)
local Stage = require(script.Parent.Stage)

local PlacementOffset = {}

-- The four components, in the order they read and save. Internal keys are lowercase;
-- the config file uses X/Y/Z/Yaw.
local FIELDS = { "x", "y", "z", "yaw" }
local CFG_KEY = { x = "X", y = "Y", z = "Z", yaw = "Yaw" }

-- Stamped on each scaffolding piece: the offset ALREADY baked into its CFrame. Per-piece
-- rather than one module-wide "applied" record because Placement.setGround/setFootprint/
-- setScaleRef rebuild their pieces at the neutral pose whenever the author toggles them, so
-- a single global would leave freshly-created pieces un-moved and silently wrong.
local APPLIED_POS_ATTR = "__PreviewOffsetApplied"    -- Vector3 (X, Y, Z)
local APPLIED_YAW_ATTR = "__PreviewOffsetAppliedYaw" -- number, degrees

-- Staged (uncommitted) values, keyed by attraction id. Keyed rather than a single record so
-- flipping through the list doesn't smear one ride's pending offset onto the next.
local stagedById = {}

-- What THIS session has written into the config. The plugin required AttractionsConfig once
-- at startup and Luau caches that table forever, so after a save the required cfg still
-- reports the old numbers — reading it back would tell the author their save didn't take.
local writtenById = {}

local function zero()
	return { x = 0, y = 0, z = 0, yaw = 0 }
end

local function copy(t)
	return { x = t.x or 0, y = t.y or 0, z = t.z or 0, yaw = t.yaw or 0 }
end

local function isZero(t)
	for _, f in ipairs(FIELDS) do
		if math.abs(t[f] or 0) > 1e-9 then return false end
	end
	return true
end

------------------------------------------------------------------------
-- Which attraction are we talking about
------------------------------------------------------------------------
local function currentId()
	local entry = State.list and State.list[State.index]
	return entry and entry.id or nil
end

------------------------------------------------------------------------
-- Reading
------------------------------------------------------------------------
-- The offset the GAME would use right now: this session's write if there is one, else
-- whatever the config table held when the plugin required it. Always a full {x,y,z,yaw}.
function PlacementOffset.get(attractionId)
	local id = attractionId or currentId()
	if not id then return zero() end
	if writtenById[id] ~= nil then return copy(writtenById[id]) end
	local cfg = State.cfg
	local map = cfg and cfg.PlacementOffset
	local o = map and map[id]
	if type(o) ~= "table" then return zero() end
	return {
		x = tonumber(o.X) or 0,
		y = tonumber(o.Y) or 0,
		z = tonumber(o.Z) or 0,
		yaw = tonumber(o.Yaw) or 0,
	}
end

function PlacementOffset.staged()
	local id = currentId()
	if not id then return zero() end
	local v = stagedById[id]
	if v == nil then return PlacementOffset.get(id) end
	return copy(v)
end

function PlacementOffset.isDirty()
	local id = currentId()
	if not id then return false end
	local s = stagedById[id]
	if s == nil then return false end
	local saved = PlacementOffset.get(id)
	for _, f in ipairs(FIELDS) do
		-- Compared with a tolerance, not ==: the value round-trips through a text box and a
		-- "%.6g" format, so an unchanged 4.5 can come back as 4.5000000001 and light up dirty.
		if math.abs((s[f] or 0) - (saved[f] or 0)) > 1e-6 then return true end
	end
	return false
end

------------------------------------------------------------------------
-- Preview
------------------------------------------------------------------------
-- The world transform the scaffolding gets for offset `o`: the INVERSE of the placement
-- offset, about the stage origin (where Stage.load parks the model, identity rotation).
-- In game the model moves by `o` relative to the deck; here the model must stay put (so
-- ModelTransform/Persist never see the change), so the deck moves by o⁻¹ instead — same
-- relative picture.
local function scaffoldTransform(o)
	local origin = CFrame.new(Const.STAGE_ORIGIN.Position)
	local offCF = CFrame.new(o.x or 0, o.y or 0, o.z or 0)
		* CFrame.Angles(0, math.rad(o.yaw or 0), 0)
	return origin * offCF:Inverse() * origin:Inverse()
end

local function appliedOf(piece)
	local p = piece:GetAttribute(APPLIED_POS_ATTR)
	local yaw = tonumber(piece:GetAttribute(APPLIED_YAW_ATTR)) or 0
	if typeof(p) == "Vector3" then
		return { x = p.X, y = p.Y, z = p.Z, yaw = yaw }
	end
	return { x = 0, y = 0, z = 0, yaw = yaw }
end

local function transformPiece(inst, worldCF)
	if inst:IsA("BasePart") then
		inst.CFrame = worldCF * inst.CFrame
	elseif inst:IsA("Model") then
		pcall(function() inst:PivotTo(worldCF * inst:GetPivot()) end)
	end
end

-- Idempotent: every piece carries the offset already baked into it, so calling this
-- repeatedly (or after Stage.load, or after the author toggles Ground on) converges on the
-- staged value instead of accumulating.
function PlacementOffset.applyToPreview()
	local f = Stage.folder(false)
	local holder = f and f:FindFirstChild(Const.GROUND_NAME)
	if not holder then return end
	local want = PlacementOffset.staged()
	local wantCF = scaffoldTransform(want)
	for _, piece in ipairs(holder:GetChildren()) do
		local cur = appliedOf(piece)
		-- Undo what's baked in, then apply what's wanted, in one world transform.
		local delta = wantCF * scaffoldTransform(cur):Inverse()
		if delta ~= CFrame.identity then
			transformPiece(piece, delta)
		end
		piece:SetAttribute(APPLIED_POS_ATTR, Vector3.new(want.x, want.y, want.z))
		piece:SetAttribute(APPLIED_YAW_ATTR, want.yaw)
	end
end

------------------------------------------------------------------------
-- Staging
------------------------------------------------------------------------
-- Words the author can check against what they're seeing — the Y sign in particular
-- (negative = sunk) never stands as a bare number.
local function describe(o)
	local parts = {}
	if math.abs(o.x) > 1e-9 or math.abs(o.z) > 1e-9 then
		table.insert(parts, ("shifted X %+.4g / Z %+.4g"):format(o.x, o.z))
	end
	if o.y < -1e-9 then
		table.insert(parts, ("sunk %.4g studs into the deck"):format(-o.y))
	elseif o.y > 1e-9 then
		table.insert(parts, ("raised %.4g studs off the deck"):format(o.y))
	end
	if math.abs(o.yaw) > 1e-9 then
		table.insert(parts, ("turned %+.4g°"):format(o.yaw))
	end
	if #parts == 0 then return "flush on the placement point" end
	return table.concat(parts, ", ")
end

-- field is one of "X" | "Y" | "Z" | "Yaw" (case-insensitive).
function PlacementOffset.setField(field, value)
	local id = currentId()
	if not id then
		Bus.setStatus("Load an attraction before setting a placement offset.", "warn")
		return
	end
	local f = tostring(field):lower()
	if CFG_KEY[f] == nil then return end
	local v = tonumber(value)
	if not v then return end
	local o = stagedById[id] or PlacementOffset.get(id)
	o[f] = v
	stagedById[id] = o
	PlacementOffset.applyToPreview()
	Bus.setStatus(("Placement offset %s: %s. Preview only until you Save."):format(id, describe(o)), "info")
	Bus.refreshInspector()
end

function PlacementOffset.nudgeField(field, delta)
	local f = tostring(field):lower()
	if CFG_KEY[f] == nil or typeof(delta) ~= "number" then return end
	local o = PlacementOffset.staged()
	PlacementOffset.setField(f, (o[f] or 0) + delta)
end

function PlacementOffset.revert()
	local id = currentId()
	if not id then return end
	stagedById[id] = nil
	PlacementOffset.applyToPreview()
	Bus.setStatus(("Placement offset back to the saved value (%s)."):format(describe(PlacementOffset.get(id))), "info")
	Bus.refreshInspector()
end

------------------------------------------------------------------------
-- Writing the config
--
-- Source patching, not a data write: AttractionsConfig is a hand-authored ModuleScript that
-- ships, so the edit has to be surgical enough that the diff is one line and the file still
-- reads like a human wrote it. Everything below refuses rather than guesses — a mangled
-- config takes the whole game down at require time, which is far worse than "couldn't save".
------------------------------------------------------------------------
local BLOCK_PATTERN = "Config%.PlacementOffset%s*=%s*{"

local function configScript()
	local folder = ReplicatedStorage:FindFirstChild("Config")
	local mod = folder and folder:FindFirstChild("AttractionsConfig")
	if mod and mod:IsA("ModuleScript") then return mod end
	return nil
end

local function isBareIdentifier(id)
	return string.match(id, "^[A-Za-z_][A-Za-z0-9_]*$") ~= nil
end

local function keyText(id)
	-- Ids in this codebase are plain identifiers (Skeeball, BungeeJump), but a bracketed
	-- key is the only form that survives an id with a space or a leading digit.
	if isBareIdentifier(id) then return id end
	return ('["%s"]'):format(id)
end

local function numberText(v)
	-- "%.6g" so 4.5 stays 4.5 and 12 stays 12 — a float-formatted "12.000000" in a shipped
	-- config is noise in every future diff.
	return ("%.6g"):format(v)
end

-- `{ X = 2, Y = -4.5, Yaw = 90 }` — zero fields omitted so the file stays a list of what's
-- actually offset, in a fixed field order so diffs don't churn.
local function entryText(o)
	local parts = {}
	for _, f in ipairs(FIELDS) do
		if math.abs(o[f] or 0) > 1e-9 then
			table.insert(parts, ("%s = %s"):format(CFG_KEY[f], numberText(o[f])))
		end
	end
	return "{ " .. table.concat(parts, ", ") .. " }"
end

-- Locate the table body. Returns the index of the char after the opening "{" and the index
-- of the matching "}", or nil when the block isn't there in the shape we expect. Depth
-- counting because the per-id values are themselves brace-wrapped tables.
local function findBlock(src)
	local s, e = string.find(src, BLOCK_PATTERN)
	if not s then return nil end
	local depth = 1
	local i = e + 1
	while i <= #src do
		local c = string.sub(src, i, i)
		if c == "{" then
			depth += 1
		elseif c == "}" then
			depth -= 1
			if depth == 0 then return e + 1, i end
		end
		i += 1
	end
	return nil
end

-- Rewrite one line of the block for `id`, or return nil if the id isn't on that line.
-- The trailing comment is preserved verbatim: those comments say WHY a ride is offset
-- ("floats ~4.5 studs on its own base") and are the only record of it. Assumes one entry
-- per line, which is how this block is authored (and how this function re-writes it).
local function patchLine(line, id, o)
	local indent, rest = string.match(line, "^([ \t]*)(.*)$")
	local bare = "^" .. id .. "%s*=%s*"
	local bracket = '^%[%s*["\']' .. id .. '["\']%s*%]%s*=%s*'
	local key
	if string.match(rest, bare) then
		key = id
	elseif string.match(rest, bracket) then
		key = ('["%s"]'):format(id)
	else
		return nil
	end
	if o == nil then return false end -- caller deletes the line
	local comment = string.match(rest, "(%-%-.*)$") or ""
	return ("%s%s = %s,%s"):format(indent, key, entryText(o), comment ~= "" and (" " .. comment) or "")
end

-- Writes the staged offset into the PlacementOffset block. An all-zero offset REMOVES the
-- entry rather than writing "{ }": a table full of no-op entries stops being a list of the
-- rides that need fixing.
function PlacementOffset.save()
	local id = currentId()
	if not id then return false, "No attraction loaded." end
	local value = PlacementOffset.staged()

	local mod = configScript()
	if not mod then
		return false, "ReplicatedStorage.Config.AttractionsConfig not found — nothing to write."
	end

	local ok, src = pcall(function() return mod.Source end)
	if not ok or type(src) ~= "string" or src == "" then
		-- Studio hands back "" for scripts it won't expose (no script-modification permission,
		-- or the plugin was denied). Writing on top of that would blank the config.
		return false, "Couldn't read AttractionsConfig.Source (empty) — grant the plugin script access and retry. Nothing was written."
	end

	local bodyStart, closeAt = findBlock(src)
	if not bodyStart then
		return false, "Couldn't find the `Config.PlacementOffset = {` block in AttractionsConfig — nothing was written. Add the block by hand and retry."
	end

	local head = string.sub(src, 1, bodyStart - 1)
	local body = string.sub(src, bodyStart, closeAt - 1)
	local tail = string.sub(src, closeAt)

	local remove = isZero(value)
	local lines = string.split(body, "\n")
	local found, out = false, {}
	for _, line in ipairs(lines) do
		local patched = patchLine(line, id, remove and nil or value)
		if patched == nil then
			table.insert(out, line)
		else
			found = true
			if patched ~= false then table.insert(out, patched) end -- false = drop the line
		end
	end

	if not found then
		if remove then
			-- Already absent, which IS zero. Treat as success so the author isn't told a
			-- no-op failed.
			stagedById[id] = nil
			writtenById[id] = zero()
			return true, ("%s has no placement offset — nothing to write."):format(id)
		end
		-- New entry goes straight after the opening brace, so it lands inside the block no
		-- matter how the rest of it is formatted.
		table.insert(out, 2, ("\t%s = %s,"):format(keyText(id), entryText(value)))
	end

	local newSrc = head .. table.concat(out, "\n") .. tail
	local rec = ChangeHistory:TryBeginRecording("AttractionPreview_PlacementOffset")
	local wrote = pcall(function() mod.Source = newSrc end)
	if rec then
		ChangeHistory:FinishRecording(rec, wrote and Enum.FinishRecordingOperation.Commit or Enum.FinishRecordingOperation.Cancel)
	end
	if not wrote then
		return false, "Studio refused the write to AttractionsConfig.Source — nothing was changed."
	end

	writtenById[id] = remove and zero() or copy(value)
	stagedById[id] = nil
	local msg = remove
		and ("Cleared %s's placement offset. Check the file on disk if Argon/Rojo sync isn't running."):format(id)
		or ("Saved %s placement offset — %s. Check the file on disk if Argon/Rojo sync isn't running."):format(id, describe(value))
	Bus.setStatus(msg, "ok")
	Bus.refreshInspector()
	return true, msg
end

-- No Stage.onClear hook on purpose. The offset lives on the scaffolding pieces, which die
-- with the stage folder, so there is nothing to un-apply; and the staged VALUES must survive
-- a clear — Stage.load() clears before it stages, so tearing them down there would drop the
-- author's pending offset every time they reloaded the ride they are tuning.

return PlacementOffset
