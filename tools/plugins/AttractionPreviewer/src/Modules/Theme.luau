--!nonstrict
-- Theme — the single source of colour / spacing / type for the previewer dock.
--
-- This file used to hold a hand-picked dark palette. That was wrong for one decisive reason:
-- Studio ships a Light theme and plenty of users run it, so a hardcoded dark palette renders
-- the widget as a black slab inside a white IDE. Every colour here is now resolved from
-- `settings().Studio.Theme:GetColor(...)`, which is theme-aware by construction and also gets
-- custom/third-party themes right for free.
--
-- The second correction is idiomatic rather than mechanical. Studio's native language is
-- *coloured text on neutral surfaces*, not saturated fills. Its semantic colours darken on
-- light theme so they stay legible against white — which means the old "saturated fill +
-- near-white ink" pattern is unreadable there no matter what we substitute. So the semantic
-- roles below (`okInk`, `warnInk`, `dangerInk`, `infoInk`, `sfxInk`) are inks. The only
-- sanctioned fill+ink pair is `accent`/`accentInk` (DialogMainButton + DialogMainButtonText),
-- reserved for the one primary action on screen.
--
-- CONTRACT — `Theme.COL` is the same table object for the lifetime of the process.
-- Eleven modules do `local COL = Theme.COL` at module scope. Reassigning the table would
-- orphan every one of those references and they would silently keep painting the old theme
-- forever. Instead COL is a permanently-empty table whose `__index` resolves through
-- `Theme.get` on every read, so a repaint is just a cache flush. Do not `rawset` into it.

local Theme = {}

--------------------------------------------------------------------------------------------
-- Studio access
--------------------------------------------------------------------------------------------

-- `settings().Studio` is Plugin Security. It works fine at module scope inside a plugin (both
-- Roblox's official sample and StudioComponents do exactly this), but it throws in a normal
-- game script — and this module is cheap enough that someone will eventually require it from
-- the wrong context. Degrade to a fixed dark palette instead of erroring at require time.
local okStudio, Studio = pcall(function()
	return settings().Studio
end)
if not okStudio then
	Studio = nil
end

-- Never cache the StudioTheme *instance* across events: Studio replaces the object on a theme
-- change rather than mutating it, so a cached handle keeps serving the old palette.
local function studioTheme()
	if not Studio then
		return nil
	end
	local ok, t = pcall(function()
		return Studio.Theme
	end)
	return ok and t or nil
end

--------------------------------------------------------------------------------------------
-- Role -> Enum.StudioStyleGuideColor
--------------------------------------------------------------------------------------------

-- Mapping derived in DESIGN-RESEARCH.md from Roblox's own StudioWidgets and from
-- sircfenner/StudioComponents. Notes on the non-obvious picks, so nobody has to re-derive:
--
--   panel   -> Titlebar          Studio has no "card" colour. Titlebar is the closest thing to
--                                a raised band and is the enum the official sample uses for
--                                section headers (#E6E7EA light / #202227 dark).
--   panel2  -> TableItem         Inset/striped row surface. Sits *just* off bg in both themes,
--                                which is the native amount of separation (not our old
--                                near-black well, which is impossible on light).
--   panelHi -> Titlebar+Hover    Hover/selected surface, taken from the modifier rather than
--                                hand-tinted so it moves the right direction in both themes.
--   disabled-> MainText+Disabled StudioComponents de-emphasises by swapping the *modifier*,
--                                never by picking a second colour.
--   fieldBorder focus            There is no `Focused` modifier. BaseTextInput.luau reuses
--                                `Selected`; callers should pass that.
--   okInk   -> DiffTextAddition  There is genuinely no `SuccessText` enum. DiffTextAddition is
--                                the only theme-aware green Studio tunes for both themes.
--   sfxInk  -> InfoText          No sanctioned "purple". Reusing InfoText keeps SFX affordances
--                                legible rather than inventing an untuned hue.
local ROLE_ENUM = {
	-- Surfaces
	bg = "MainBackground",
	panel = "Titlebar",
	panel2 = "TableItem",
	panelHi = "Titlebar",
	neutral = "Button",
	field = "InputFieldBackground",
	scrollBar = "ScrollBar",

	-- Ink
	text = "MainText",
	dim = "DimmedText",
	disabled = "MainText",
	textOn = "DialogMainButtonText",

	-- Borders
	stroke = "Border",
	fieldBorder = "InputFieldBorder",

	-- Semantic ink
	okInk = "DiffTextAddition",
	warnInk = "WarningText",
	dangerInk = "ErrorText",
	infoInk = "InfoText",
	sfxInk = "InfoText",

	-- Semantic fill (primary action only)
	accent = "DialogMainButton",
	accentInk = "DialogMainButtonText",
}

-- Roles whose *default* state already carries a modifier.
local ROLE_MODIFIER = {
	panelHi = "Hover",
	disabled = "Disabled",
}

-- Old names kept alive so the panels keep rendering while they migrate to the ink roles.
-- `save` and `play` collapse onto `accent` deliberately: there is one primary action colour in
-- Studio, and the old amber/green fills had no theme-aware equivalent.
local ALIAS = {
	ok = "okInk",
	warn = "warnInk",
	danger = "dangerInk",
	sfx = "sfxInk",
	info = "infoInk",
	save = "accent",
	play = "accent",
	rig = "okInk",
}
-- Retired: `load` (superseded by accent) and `shadow` (Studio chrome is flat). Both had zero
-- live references at the time of the rewrite.

-- Last-resort palette: used when `settings()` is unavailable, and per-role when an enum member
-- is missing on an older Studio build. Values are the measured Dark theme, so a fallback looks
-- like a slightly stale plugin rather than a broken one.
local FALLBACK = {
	bg = Color3.fromRGB(25, 26, 31),
	panel = Color3.fromRGB(32, 34, 39),
	panel2 = Color3.fromRGB(39, 41, 48),
	panelHi = Color3.fromRGB(48, 50, 59),
	neutral = Color3.fromRGB(55, 57, 67),
	field = Color3.fromRGB(40, 41, 49),
	scrollBar = Color3.fromRGB(85, 87, 96),
	text = Color3.fromRGB(188, 190, 200),
	dim = Color3.fromRGB(106, 111, 129),
	disabled = Color3.fromRGB(106, 111, 129),
	textOn = Color3.fromRGB(255, 255, 255),
	stroke = Color3.fromRGB(32, 34, 39),
	fieldBorder = Color3.fromRGB(32, 34, 39),
	okInk = Color3.fromRGB(126, 211, 133),
	warnInk = Color3.fromRGB(245, 118, 48),
	dangerInk = Color3.fromRGB(231, 87, 80),
	infoInk = Color3.fromRGB(143, 180, 255),
	sfxInk = Color3.fromRGB(143, 180, 255),
	accent = Color3.fromRGB(51, 95, 255),
	accentInk = Color3.fromRGB(255, 255, 255),
}

local MAGENTA = Color3.fromRGB(255, 0, 255) -- only reachable via an unknown role name

--------------------------------------------------------------------------------------------
-- Resolution
--------------------------------------------------------------------------------------------

-- Flushed wholesale by `repaint()`; keyed "role|modifier" because most reads hit the same
-- handful of roles many times per rebuild.
local cache = {}

function Theme.get(role: string, modifier: string?): Color3
	role = ALIAS[role] or role
	local mod = modifier or ROLE_MODIFIER[role] or "Default"
	local key = role .. "|" .. mod

	local hit = cache[key]
	if hit then
		return hit
	end

	local enumName = ROLE_ENUM[role]
	local c

	if enumName then
		local t = studioTheme()
		if t then
			local ok, res = pcall(function()
				local styleGuide = Enum.StudioStyleGuideColor[enumName]
				local m = Enum.StudioStyleGuideModifier[mod] or Enum.StudioStyleGuideModifier.Default
				return t:GetColor(styleGuide, m)
			end)
			if ok and typeof(res) == "Color3" then
				c = res
			end
		end
		c = c or FALLBACK[role]
	end

	c = c or MAGENTA
	cache[key] = c
	return c
end

-- The stable table every consumer holds. Empty forever — `__index` does the work, so a read
-- after a theme change is automatically fresh without the table identity ever changing.
Theme.COL = setmetatable({}, {
	__index = function(_, role)
		return Theme.get(role)
	end,
	__newindex = function()
		error("Theme.COL is read-only; use Theme.get(role, modifier)", 2)
	end,
})

--------------------------------------------------------------------------------------------
-- Light / dark
--------------------------------------------------------------------------------------------

-- Derived from luminance, never from `Theme.Name == "Dark"`. The name strings are undocumented
-- and custom themes (of which there are many) report their own names while still being dark.
local dark = true

local function computeDark(): boolean
	local bg = Theme.get("bg")
	-- Rec. 601 luma.
	return (0.299 * bg.R + 0.587 * bg.G + 0.114 * bg.B) < 0.5
end

function Theme.isDark(): boolean
	return dark
end

--------------------------------------------------------------------------------------------
-- Metrics
--------------------------------------------------------------------------------------------

-- 4 / 6 / 8 / 12 rhythm. Every gap and inset in the plugin comes from here.
Theme.PAD = { xs = 4, sm = 6, md = 8, lg = 12 }

-- Studio chrome is Source Sans, not Gotham. Gotham is the single loudest "this is a game UI
-- pasted into the IDE" tell, ahead of even the wrong colours.
Theme.FONT = {
	title = Enum.Font.SourceSansBold,
	body = Enum.Font.SourceSans,
	mono = Enum.Font.Code, -- ids and numbers the author compares character-by-character
}

-- StudioComponents' Constants.luau: 14 body. Source Sans renders smaller per point than
-- Gotham, so these numbers are larger than the ones they replace while looking *less* big.
Theme.TEXT = { title = 14, body = 14, small = 13, tiny = 12 }

-- Native heights: button 24, text/numeric input 22, tab strip 30.
-- `small` and `label` are kept for the existing call sites; `small` is the input height.
Theme.SIZE = { row = 24, btn = 24, field = 22, small = 22, label = 16, tab = 30 }

-- Studio chrome is square. Kept only so existing UICorner call sites resolve; prefer 0.
Theme.RADIUS = 0

--------------------------------------------------------------------------------------------
-- Stroke transparency (theme-dependent — this one matters)
--------------------------------------------------------------------------------------------

-- This design separates regions with strokes rather than fills, so STROKE_T is load-bearing:
-- at 0.72 over a light surface every card edge, field border and button outline disappears and
-- the entire visual hierarchy silently evaporates. Light theme's Border (#BCBEC8) is a real
-- line against white and wants full opacity; dark theme's Border sits close to the panel fill
-- and reads better held back.
--
-- Exposed as a plain field (not a function) because the existing call sites assign it straight
-- to `UIStroke.Transparency`. It is rewritten in place by `repaint()`, so anything painted
-- through the repaint registry picks the new value up; anything that read it once at build time
-- has to be repainted anyway, for its colour if nothing else.
local function strokeTransparency(): number
	return if dark then 0.55 else 0
end

Theme.STROKE_T = 0.55 -- real value assigned by the initial repaint at the bottom of this file

--------------------------------------------------------------------------------------------
-- Hover / press
--------------------------------------------------------------------------------------------

-- Prefer `Theme.get(role, "Hover"/"Pressed")` — Studio's modifiers are correct in both themes
-- for free. These two exist for the saturated fills (accent buttons) that no modifier covers.
--
-- Directional on purpose: lerping toward white is right on dark and *backwards* on light,
-- where it lowers contrast against a white page and makes hover read as "going away".
local WHITE = Color3.fromRGB(255, 255, 255)
local BLACK = Color3.fromRGB(0, 0, 0)

function Theme.hover(c: Color3): Color3
	return c:Lerp(if dark then WHITE else BLACK, 0.10)
end

function Theme.press(c: Color3): Color3
	return c:Lerp(if dark then BLACK else WHITE, 0.16)
end

--------------------------------------------------------------------------------------------
-- Repaint
--------------------------------------------------------------------------------------------

local listeners = {}

-- Returns a disconnect function rather than an RBXScriptConnection so callers can't tell (or
-- depend on) whether we're backed by a real signal.
function Theme.onChanged(fn: (any) -> ()): () -> ()
	listeners[fn] = true
	return function()
		listeners[fn] = nil
	end
end

function Theme.repaint()
	table.clear(cache)
	dark = computeDark()
	Theme.STROKE_T = strokeTransparency()
	for fn in listeners do
		local ok, err = pcall(fn)
		if not ok then
			-- One bad listener must not abort the repaint for the rest of the widget.
			warn("[AttractionPreviewer] Theme listener error: " .. tostring(err))
		end
	end
end

-- Paint immediately at require time. ThemeChanged is *not* documented to fire at startup, and
-- Roblox's own sample calls its setter once up front before connecting for exactly this reason.
dark = computeDark()
Theme.STROKE_T = strokeTransparency()

-- The bootstrap also connects ThemeChanged (to drive UI.repaintAll). We connect here as well so
-- that COL and isDark() are never stale even if a consumer is used without that bootstrap —
-- repaint() is idempotent and cheap.
local themeConn
if Studio then
	local ok, conn = pcall(function()
		return Studio.ThemeChanged:Connect(function()
			Theme.repaint()
		end)
	end)
	themeConn = ok and conn or nil
end

function Theme.destroy()
	if themeConn then
		themeConn:Disconnect()
		themeConn = nil
	end
	table.clear(listeners)
end

return Theme
