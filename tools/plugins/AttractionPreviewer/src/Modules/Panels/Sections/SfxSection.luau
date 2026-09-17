--!nonstrict
--[[
	SfxSection — the use-sound editor for one performer.

	The Sound instances under the point ARE the shipped data, so every control here is a
	direct edit of a Sound property or of the point's SfxMode / SeqDelay attributes. The
	only preview-only thing involved is the ▶ button, which drives Sfx's single Studio
	playback.

	Two things the old flat layout kept getting wrong, and which the copy below exists to
	fix: SeqDelay is meaningless in Random mode (so it dims, but stays editable — you set
	the timings *then* flip the mode), and removing a sound here only stages the removal
	until Save.

	Layer 6: may require anything.
--]]

local Bus   = require(script.Parent.Parent.Parent.Bus)
local Sfx   = require(script.Parent.Parent.Parent.Sfx)
local Theme = require(script.Parent.Parent.Parent.Theme)
local UI    = require(script.Parent.Parent.Parent.UI)

local COL, PAD, SIZE, TEXT = Theme.COL, Theme.PAD, Theme.SIZE, Theme.TEXT

local Section = {}

-- The id row packs four controls into one line, so widths are set explicitly rather than
-- left to UI.flex: the id box has to stay wide enough to read an asset id at a glance.
local GAP = PAD.xs

local function sizeIn(inst, scale, offset)
	inst.Size = UDim2.new(scale, offset, 1, 0)
	inst.AutomaticSize = Enum.AutomaticSize.None
end

------------------------------------------------------------------------
-- Mode
------------------------------------------------------------------------
-- Two mutually exclusive buttons rather than a switch: "Random" and "Sequence" are
-- different behaviours, not on/off, and naming both keeps the author from having to
-- remember which way the switch pointed.
local function buildMode(parent, order, pt, mode)
	local row = UI.row(parent, { order = order, height = SIZE.small, padding = GAP })

	local function modeBtn(val, ord)
		local on = (mode == val)
		-- The ● and an accent EDGE carry the selection; a filled accent block would read as a
		-- primary action, which mode selection is not.
		local b = UI.button(row, {
			order = ord,
			text = (on and "● " or "") .. val,
			edge = on and COL.accent or nil,
			height = SIZE.small,
			onClick = function()
				if mode == val then return end
				pt:SetAttribute("SfxMode", val)
				Bus.setStatus("SFX mode -> " .. val, "ok")
				Bus.refreshInspector()
			end,
		})
		UI.flex(b, 2)
	end
	modeBtn("Random", 1)
	modeBtn("Sequence", 2)

	UI.label(parent, {
		order = order + 1,
		text = (mode == "Sequence")
			and "Sequence: play ALL of them in order, each at its delay in seconds (e.g. bowling rolling@0, then boom@2.5)."
			or "Random: play ONE at random per use (karaoke variety).",
		color = COL.dim,
		size = TEXT.small,
	})

	return order + 2
end

------------------------------------------------------------------------
-- One sound
------------------------------------------------------------------------
local function buildOneSound(parent, order, pt, snd, mode)
	local o = order

	-- Duration is only shown when Sfx.duration answers: Studio reports 0 for an asset it
	-- hasn't streamed yet, and "0s" would read as "instant" rather than "don't know".
	local dur = Sfx.duration(snd)
	UI.label(parent, {
		order = o,
		text = ("%s   %s%s"):format(
			snd.Name,
			snd.Looped and "looped" or "one-shot",
			dur and ("   %.2fs"):format(dur) or ""),
		color = COL.dim,
		size = TEXT.small,
		mono = true,
	}); o += 1

	-- id row: [id][Set][▶ / ■][✕]
	local idRow = UI.row(parent, { order = o, height = SIZE.small, padding = GAP }); o += 1

	local idBox = UI.textbox(idRow, {
		order = 1,
		text = snd.SoundId,
		placeholder = "sound id / rbxassetid://…",
		height = SIZE.small,
	})
	sizeIn(idBox, 0.55, -GAP * 3 * 0.55)

	local setBtn = UI.button(idRow, {
		order = 2,
		text = "Set",
		edge = COL.accent,
		height = SIZE.small,
		onClick = function()
			local id = Sfx.normalizeId(idBox.Text)
			if not id then
				Bus.setStatus("Bad sound id: " .. idBox.Text, "error")
				return
			end
			snd.SoundId = id
			Sfx.stopPreview()
			Bus.setStatus(snd.Name .. " id -> " .. id, "ok")
			Bus.refreshInspector()
		end,
	})
	sizeIn(setBtn, 0.15, -GAP * 3 * 0.15)

	local playing = Sfx.isPreviewing(snd)
	local prevBtn = UI.button(idRow, {
		order = 3,
		text = playing and "■" or "▶",
		-- Stop is a danger tone (semantic ink + border, neutral fill); idle ▶ carries the sfx
		-- family as ink alone, which is what ties it to the ♪ badge and the Add sound edge.
		tone = playing and "danger" or nil,
		textColor = (not playing) and COL.sfxInk or nil,
		height = SIZE.small,
		onClick = function()
			if Sfx.isPreviewing(snd) then
				Sfx.stopPreview()
				Bus.setStatus("Preview stopped.")
			elseif snd.SoundId == "" then
				Bus.setStatus("No sound id set on " .. snd.Name .. ".", "warn")
				return
			elseif Sfx.play(snd) then
				Bus.setStatus("Previewing " .. snd.SoundId, "ok")
			else
				Bus.setStatus("Could not play " .. snd.SoundId, "error")
			end
			Bus.refreshInspector()
		end,
	})
	sizeIn(prevBtn, 0.15, -GAP * 3 * 0.15)

	local rmBtn = UI.button(idRow, {
		order = 4,
		text = "✕",
		tone = "danger",
		height = SIZE.small,
		onClick = function()
			if Sfx.isPreviewing(snd) then Sfx.stopPreview() end
			snd:Destroy()
			-- Staged only: the Sound on the SOURCE point survives until Save syncs the delete.
			Bus.setStatus("Sound removed here — Save Performers to clear it from the source.", "warn")
			Bus.refreshInspector()
		end,
	})
	sizeIn(rmBtn, 0.15, -GAP * 3 * 0.15)

	-- params row: [vol][Looped][delay]
	local pRow = UI.row(parent, { order = o, height = SIZE.small, padding = GAP }); o += 1

	local volBox = UI.numberBox(pRow, {
		order = 1,
		value = snd.Volume,
		min = 0,
		max = 10,
		placeholder = "vol",
		height = SIZE.small,
		onCommit = function(v)
			snd.Volume = v
			Bus.setStatus(("%s vol -> %.2f"):format(snd.Name, snd.Volume))
		end,
	})
	sizeIn(volBox, 0.28, -GAP * 2 * 0.28)

	local loopBtn = UI.toggle(pRow, {
		order = 2,
		text = "Loop",
		on = snd.Looped,
		height = SIZE.small,
		onChanged = function(on)
			snd.Looped = on
			Bus.setStatus(snd.Name .. " looped -> " .. tostring(on))
		end,
	})
	sizeIn(loopBtn, 0.44, -GAP * 2 * 0.44)

	local delayBox = UI.numberBox(pRow, {
		order = 3,
		value = tonumber(snd:GetAttribute("SeqDelay")) or 0,
		min = 0,
		placeholder = "delay s",
		height = SIZE.small,
		onCommit = function(d)
			snd:SetAttribute("SeqDelay", d)
			Bus.setStatus(("%s delay -> %ss"):format(snd.Name, tostring(d)))
		end,
	})
	sizeIn(delayBox, 0.28, -GAP * 2 * 0.28)
	-- Dimmed, not disabled: the delay only bites in Sequence, but authors set the timings
	-- first and flip the mode afterwards. `dim` is DimmedText over the field background in
	-- both themes, so the box stays legible enough to type into — leaving the field itself
	-- fully interactive is the point, and a Disabled ink would undersell that.
	if mode ~= "Sequence" then
		delayBox.TextColor3 = COL.dim
	end

	return o
end

------------------------------------------------------------------------
function Section.build(parent, order, pt)
	local sounds = Sfx.listOf(pt)
	local mode = Sfx.modeOf(pt)

	local sec = UI.section(parent, { order = order, title = "Use SFX", icon = "♪" })
	sec.setBadge(tostring(#sounds), (#sounds > 0) and COL.sfx or COL.dim)

	local o = 1
	o = buildMode(sec.body, o, pt, mode)

	if #sounds == 0 then
		UI.label(sec.body, {
			order = o,
			text = "None authored — add one below.",
			color = COL.dim,
			size = TEXT.small,
		}); o += 1
	end

	for i, snd in ipairs(sounds) do
		if i > 1 then
			UI.divider(sec.body, o); o += 1
		end
		o = buildOneSound(sec.body, o, pt, snd, mode)
	end

	UI.button(sec.body, {
		order = o,
		text = "＋ Add sound",
		edge = COL.sfx,
		onClick = function()
			Sfx.add(pt)
			Bus.setStatus("Sound added — set its id.", "ok")
			Bus.refreshInspector()
		end,
	}); o += 1

	return order + 1
end

return Section
