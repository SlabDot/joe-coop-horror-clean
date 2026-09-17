--!nonstrict
--[[
	Footer — the status line plus the only two buttons that touch the real asset.

	Save used to live in the stack of chrome above the content, third row down among ten
	other buttons, styled the same as "Dir: On". It is the one irreversible action in the
	plugin and the one you always need, so it is pinned to the bottom next to the status it
	produces: you press Save, and the result appears directly above it.

	Layer 6. `setStatus` is driven by Bus.onStatus from init.server.
--]]

local Theme   = require(script.Parent.Parent.Theme)
local UI      = require(script.Parent.Parent.UI)
local State   = require(script.Parent.Parent.State)
local Actions = require(script.Parent.Parent.Actions)

local COL, PAD, SIZE = Theme.COL, Theme.PAD, Theme.SIZE

-- Resolved per call, not once at require: this is the plugin's primary feedback channel, and
-- a table of Color3s built at module scope would keep whichever theme was live when the plugin
-- first loaded — surviving even a full rebuild, so the status line alone would stay dark on a
-- light Studio. Reading COL here means every setStatus paints with the current theme.
local function statusInk(kind)
	if kind == "ok" then return COL.okInk end
	if kind == "warn" then return COL.warnInk end
	if kind == "error" then return COL.dangerInk end
	return COL.dim -- "info" and anything unrecognised
end

local Panel = {}

function Panel.mount(parent)
	-- Anchored to the bottom of its parent rather than laid out, so it stays put while the
	-- content above it scrolls.
	local frame = UI.make("Frame", {
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 0, 1, 0),
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
	}, parent)
	UI.list(frame, { padding = PAD.xs })

	local status = UI.make("TextLabel", {
		Size = UDim2.new(1, 0, 0, 28),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundColor3 = COL.panel2,
		BorderSizePixel = 0,
		Text = "Ready.",
		TextColor3 = COL.dim,
		Font = Theme.FONT.mono,
		TextSize = Theme.TEXT.small,
		TextWrapped = true,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		LayoutOrder = 1,
	}, frame)
	UI.corner(status, 4)
	UI.pad(status, PAD.sm)

	local row = UI.row(frame, { order = 2, height = SIZE.btn })
	local saveBtn = UI.button(row, {
		-- One of only two primary buttons in the plugin (the other is Play): Save is the single
		-- irreversible action here, so it keeps a real accent fill while everything else on the
		-- bar is neutral.
		order = 1, width = 0.72, text = "Save Performers", icon = "💾",
		tone = "primary", onClick = Actions.save,
	})
	local clearBtn = UI.button(row, { order = 2, width = 0.28, text = "Clear", onClick = Actions.clear })

	local function setStatus(text, kind)
		status.Text = text
		status.TextColor3 = statusInk(kind)
	end

	-- Nothing staged means nothing to write or throw away; dimming beats a button that
	-- silently no-ops, which is most of what made the old bar feel dead.
	local function refresh()
		local live = State.stagedModel ~= nil
		-- accentInk, not plain white: the ink on a primary fill is a separate theme entry
		-- precisely so it can flip with the accent.
		saveBtn.TextColor3 = live and COL.accentInk or COL.dim
		clearBtn.TextColor3 = live and COL.text or COL.dim
	end

	refresh()

	return { frame = frame, refresh = refresh, setStatus = setStatus }
end

return Panel
