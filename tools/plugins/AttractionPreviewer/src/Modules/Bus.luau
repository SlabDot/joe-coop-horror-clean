--!nonstrict
--[[
	Bus — the one-way channel from logic to panels.

	Layers below L6 must never touch a panel or hold UI state, but they still need to
	say "the inspector is stale" after they mutate something. They fire a Bus signal;
	whichever panels happen to be mounted redraw. That keeps Stage/Playback/Persist
	testable and lets a panel be unmounted without every caller learning about it.

	Layer 0: requires nothing (not even Const).
--]]

local Bus = {}

-- Handler arrays, one per signal. Firing with nothing registered is a silent no-op —
-- init.server mounts panels after the logic modules already exist, and Unloading tears
-- them down while work may still be in flight.
local statusHandlers    = {}
local inspectorHandlers = {}
local headerHandlers    = {}
local listHandlers      = {}

local function fire(handlers, ...)
	-- Iterate a snapshot: a handler is allowed to disconnect itself while firing.
	for _, fn in ipairs(table.clone(handlers)) do
		local ok, err = pcall(fn, ...)
		if not ok then
			warn("[AttractionPreviewer] handler error: " .. tostring(err))
		end
	end
end

-- Returns a disconnect fn rather than a connection object: callers only ever want to
-- unhook on unmount, and this keeps panels free of Bus bookkeeping.
local function subscribe(handlers, fn)
	table.insert(handlers, fn)
	return function()
		local i = table.find(handlers, fn)
		if i then table.remove(handlers, i) end
	end
end

------------------------------------------------------------------------
-- Output
------------------------------------------------------------------------
function Bus.log(...)
	print("[AttractionPreviewer]", ...)
end

-- Mirrors the old setStatus: the status line is transient, the Output window is the
-- record, so everything shown to the author is also logged.
-- kind: "info" (default) | "ok" | "warn" | "error" — panels decide the colour.
function Bus.setStatus(text, kind)
	fire(statusHandlers, text, kind or "info")
	Bus.log(text)
end

------------------------------------------------------------------------
-- Redraw requests
------------------------------------------------------------------------
function Bus.refreshInspector() fire(inspectorHandlers) end
function Bus.refreshHeader()    fire(headerHandlers) end
function Bus.refreshList()      fire(listHandlers) end

------------------------------------------------------------------------
-- Subscription
------------------------------------------------------------------------
function Bus.onStatus(fn)    return subscribe(statusHandlers, fn) end
function Bus.onInspector(fn) return subscribe(inspectorHandlers, fn) end
function Bus.onHeader(fn)    return subscribe(headerHandlers, fn) end
function Bus.onList(fn)      return subscribe(listHandlers, fn) end

return Bus
