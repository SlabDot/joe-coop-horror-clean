--!nonstrict
--[[
	Header — the one block that is always on screen, whatever tab is showing.

	It answers "which attraction am I on, and is there anything authored on it?" without the
	author having to switch to Browse. The counts come from the SOURCE model (not the staged
	clone) on purpose: they must read correctly before anything has been loaded, which is
	exactly when the author is deciding what to load.

	Deliberately TWO lines tall. The previous version spent a 2-line title, a meta line and a
	full button row (◀ / Load / ▶) — and sat above a 12-button action bar, so ~200px of a
	680px widget was chrome before any content. Load is now folded into the name itself:
	clicking the attraction name loads or reloads it, which is what the dedicated button did.

	Layer 6. `refresh` is wired to Bus.onHeader by init.server — this panel never subscribes
	itself (double-subscription on reload is how the old file leaked connections).
--]]

local Theme  = require(script.Parent.Parent.Theme)
local UI     = require(script.Parent.Parent.UI)
local State  = require(script.Parent.Parent.State)
local Assets = require(script.Parent.Parent.Assets)
local Stage  = require(script.Parent.Parent.Stage)
local Bus    = require(script.Parent.Parent.Bus)

local COL, PAD, SIZE = Theme.COL, Theme.PAD, Theme.SIZE

local Panel = {}

function Panel.mount(parent, order)
	local frame = UI.make("Frame", {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		LayoutOrder = order or 1,
	}, parent)
	UI.list(frame, { padding = 2 })

	local nav = UI.row(frame, { order = 1, height = SIZE.btn, padding = PAD.xs })

	-- Stepping the cursor and loading are the same gesture in the original plugin; keep that,
	-- otherwise ◀ / ▶ only move a label and the author has to load every time.
	local function step(delta)
		if #State.list == 0 then return end
		State.index = math.clamp(State.index + delta, 1, #State.list)
		Bus.refreshHeader()
		Bus.refreshList()
		Stage.load(State.list[State.index])
	end

	local prevBtn = UI.button(nav, { order = 1, width = 0.13, text = "◀", onClick = function() step(-1) end })
	local nameBtn = UI.button(nav, {
		order = 2, width = 0.74, text = "—",
		onClick = function()
			local entry = State.list[State.index]
			if entry then Stage.load(entry) end
		end,
	})
	nameBtn.Font = Theme.FONT.title
	nameBtn.TextSize = Theme.TEXT.title
	local nextBtn = UI.button(nav, { order = 3, width = 0.13, text = "▶", onClick = function() step(1) end })

	-- Counts are mono so the digits line up between attractions as the author arrows through.
	local meta = UI.label(frame, { order = 2, mono = true, color = COL.dim, text = "", height = 14 })
	meta.TextSize = Theme.TEXT.tiny

	local function refresh()
		local entry = State.list[State.index]
		if not entry then
			nameBtn.Text = "—"
			meta.Text = State.cfg and "no attractions in config" or "AttractionsConfig not found"
			meta.TextColor3 = COL.warn
			return
		end

		local model = Assets.findModel(State.cfg, entry.id)
		local pts, sfx = Stage.performerCount(model)
		local clips = #Assets.clipsIn(Assets.findAnimFolder(State.cfg, entry.id))

		-- The staged marker (⟳ vs ·) is the only cue that clicking the name RELOADS rather
		-- than loads, which matters because reloading throws away unsaved staged edits.
		local staged = State.stagedModel ~= nil
		nameBtn.Text = (staged and "⟳  " or "") .. entry.id

		meta.Text = ("%d/%d · %s · p%d ♪%d · %d clips"):format(
			State.index, #State.list, tostring(entry.data.Rarity), pts, sfx, clips)
		-- A model with zero clips can't be previewed at all, so say so in the colour.
		meta.TextColor3 = (clips == 0) and COL.warn or COL.dim
	end

	refresh()

	return { frame = frame, refresh = refresh }
end

return Panel
