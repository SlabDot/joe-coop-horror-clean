--!nonstrict
--[[
	AttractionList — the Browse tab.

	One UI.pickList over Assets.orderedList. Each row carries the same at-a-glance facts
	the old flat list did (●/○ has-animation, id, performer + sfx counts), but the picker
	is searchable, which matters: the config is well past the point where scrolling to an
	attraction by eye is reasonable, and the old list had no filter at all.

	Layer 6. `refresh` is wired to Bus.onList by init.server.
--]]

local Theme  = require(script.Parent.Parent.Theme)
local UI     = require(script.Parent.Parent.UI)
local State  = require(script.Parent.Parent.State)
local Assets = require(script.Parent.Parent.Assets)
local Stage  = require(script.Parent.Parent.Stage)
local Bus    = require(script.Parent.Parent.Bus)

local COL = Theme.COL

local Panel = {}

function Panel.mount(parent, order)
	local frame = UI.make("Frame", {
		Size = UDim2.new(1, 0, 1, 0),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		LayoutOrder = order or 1,
	}, parent)

	local picker
	picker = UI.pickList(frame, {
		order = 1,
		searchable = true,
		placeholder = "filter attractions…",
		empty = "no attractions (is AttractionsConfig present?)",
		onPick = function(row)
			if not row.index then return end
			State.index = row.index
			Bus.refreshHeader()
			Stage.load(State.list[State.index])
			-- Redraw ourselves so the accent edge follows the cursor. The search query
			-- lives in the picker's own TextBox, so setRows keeps the current filter.
			Bus.refreshList()
		end,
	})
	-- pickList sizes itself to a fixed height; the Browse tab is a full-height pane, so
	-- let it fill instead of leaving dead space under a 132px well.
	picker.frame.Size = UDim2.new(1, 0, 1, 0)

	local function refresh()
		local rows = {}
		if State.cfg then
			-- Rebuild State.list here too: it and this list must never disagree about what
			-- index N means, and this is the only place the ordering is materialised.
			State.list = Assets.orderedList(State.cfg)
			if #State.list > 0 then
				State.index = math.clamp(State.index, 1, #State.list)
			end
			for i, entry in ipairs(State.list) do
				local hasAnim = #Assets.clipsIn(Assets.findAnimFolder(State.cfg, entry.id)) > 0
				local pts, sfx = Stage.performerCount(Assets.findModel(State.cfg, entry.id))
				table.insert(rows, {
					index = i,
					id = entry.id,
					text = ("%s %s  p%d ♪%d"):format(hasAnim and "●" or "○", entry.id, pts, sfx),
					-- "has clips" vs "nothing to preview", as theme INK rather than the two
					-- hardcoded pastels this used to carry: those were tuned to sit on a dark
					-- row and turned near-invisible on a light one. Read here, inside refresh,
					-- so a theme change repaints on the next list rebuild.
					color = hasAnim and COL.okInk or COL.warnInk,
					tint = (i == State.index) and COL.accent or nil,
				})
			end
		end
		picker.setRows(rows)
	end

	refresh()

	return { frame = frame, refresh = refresh }
end

return Panel
