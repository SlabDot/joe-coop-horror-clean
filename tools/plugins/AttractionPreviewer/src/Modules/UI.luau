--!nonstrict
-- UI — the widget kit every panel builds from.
--
-- Rules encoded here so panels can't break them:
--   * spacing only ever comes from Theme.PAD (4/6/8/12);
--   * colour is named, never literal — every painted property is registered against a *role*
--     so UI.repaintAll() can re-resolve it when Studio's theme flips;
--   * a saturated fill is reserved for the primary action. Everything else is Studio's own
--     idiom: neutral surface, semantic INK, semantic border. Studio's semantic colours darken
--     on light theme, so "white text on a red block" is unreadable there by construction;
--   * every clickable thing gets hover + press feedback, resolved through Studio's
--     Hover/Pressed modifiers rather than colour maths — the palette already encodes the
--     right direction per theme, and lerping toward white is backwards on light;
--   * separation is a 1px stroke, never a hard colour block.

local TweenService = game:GetService("TweenService")

local Theme = require(script.Parent.Theme)

local COL, PAD, FONT, TEXT, SIZE = Theme.COL, Theme.PAD, Theme.FONT, Theme.TEXT, Theme.SIZE

local UI = {}

------------------------------------------------------------------------
-- Colour resolution
------------------------------------------------------------------------

-- Native Studio metrics (StudioComponents Constants.luau). Read once with fallbacks so the
-- kit still loads against an older Theme that lacks the newer keys.
local SZ = {
	btn   = SIZE.btn or 24,
	field = SIZE.field or SIZE.small or 22,
	row   = SIZE.row or 24,
	tab   = SIZE.tab or 30,
	label = SIZE.label or 16,
}

-- Every role this kit paints with, in one list. Used both for the Theme.get fallback and for
-- the reverse lookup below; iterating `pairs(COL)` is not safe because Theme.COL may resolve
-- through a metatable __index, in which case it enumerates as empty.
local ROLES = {
	"bg", "panel", "panel2", "panelHi", "neutral", "field", "scrollBar",
	"text", "dim", "disabled", "textOn",
	"stroke", "fieldBorder",
	"okInk", "warnInk", "dangerInk", "infoInk", "sfxInk",
	"accent", "accentInk",
	"ok", "warn", "danger", "sfx", "rig", "save", "play", "load",
}

-- Degradation path for a Theme that predates a role. Only consulted when Theme.get is absent
-- or returns nil, so it costs nothing once the new Theme lands.
local ALIAS = {
	accentInk = "textOn", okInk = "ok", warnInk = "warn", dangerInk = "danger",
	infoInk = "accent", sfxInk = "sfx", fieldBorder = "stroke", field = "panel2",
	scrollBar = "stroke", disabled = "dim",
}

-- `mod` is a StudioStyleGuideModifier name: "Hover" | "Pressed" | "Selected" | "Disabled".
-- Note there is no "Focused" — Studio's convention is to reuse "Selected" for focus.
local function col(role, mod)
	if typeof(role) == "Color3" then return role end
	if Theme.get then
		local c = Theme.get(role, mod)
		if c then return c end
	end
	return COL[role] or COL[ALIAS[role]] or COL.text
end

-- Panels still hand us raw Color3 values pulled off Theme.COL (`color = COL.warn`). Mapping
-- them back to a role is what lets those call sites survive a theme change without being
-- migrated first; nil just means "we can't repaint this one".
local function roleOf(c)
	if typeof(c) ~= "Color3" then return nil end
	for _, role in ipairs(ROLES) do
		if COL[role] == c then return role end
	end
	return nil
end

------------------------------------------------------------------------
-- Repaint registry
------------------------------------------------------------------------

-- Instances can't carry arbitrary fields, so per-widget state lives in weak-keyed side tables
-- keyed by the Instance; entries drop out when the widget is destroyed.

-- inst -> array of tokens { prop, role, mod, strokeT }. A token is the *recipe* for a colour,
-- not the colour, which is the whole point: only the recipe survives a theme flip.
UI._setters = setmetatable({}, { __mode = "k" })
-- inst -> function(): stateful widgets (buttons, toggles, tabs, list rows) re-derive their own
-- colours from live state instead of from a fixed token.
UI._painters = setmetatable({}, { __mode = "k" })
-- inst -> function(roleOrColor): hover/press-aware background setter, used by setButtonColor.
UI._btnColor = setmetatable({}, { __mode = "k" })

UI._numSetters = setmetatable({}, { __mode = "k" })    -- numberBox -> set(number)
UI._toggleSetters = setmetatable({}, { __mode = "k" }) -- toggle    -> set(boolean)

-- Register `prop` on `inst` as painted by `role`, and paint it now. Returns inst so it chains.
-- `strokeT` additionally re-applies Theme.STROKE_T, which is itself theme-dependent (a 0.72
-- stroke over white erases every border the layout relies on).
function UI.register(inst, prop, role, mod, strokeT)
	if not inst or not role then return inst end
	local list = UI._setters[inst]
	if not list then
		list = {}
		UI._setters[inst] = list
	end
	for _, t in ipairs(list) do
		if t.prop == prop then
			t.role, t.mod, t.strokeT = role, mod, strokeT
			inst[prop] = col(role, mod)
			return inst
		end
	end
	table.insert(list, { prop = prop, role = role, mod = mod, strokeT = strokeT })
	inst[prop] = col(role, mod)
	return inst
end

-- Bulk form for the bootstrap and for chrome built once and never rebuilt:
--   UI.paint(root, { BackgroundColor3 = "bg" })
function UI.paint(inst, map)
	for prop, role in pairs(map or {}) do
		if type(role) == "table" then
			UI.register(inst, prop, role.role, role.mod, role.strokeT)
		else
			UI.register(inst, prop, role)
		end
	end
	return inst
end

-- Register an arbitrary re-derive callback (used internally by the stateful widgets; also the
-- escape hatch for a panel that paints something this kit doesn't model).
function UI.repainter(inst, fn)
	UI._painters[inst] = fn
	return inst
end

-- Re-resolve every registered colour. The tables are weak-keyed and may still hold instances
-- that have been destroyed, hence the Parent guard; a destroyed instance reports Parent == nil.
function UI.repaintAll()
	for inst, tokens in pairs(UI._setters) do
		if inst.Parent ~= nil then
			pcall(function()
				for _, t in ipairs(tokens) do
					inst[t.prop] = col(t.role, t.mod)
					if t.strokeT then inst.Transparency = Theme.STROKE_T end
				end
			end)
		end
	end
	for inst, fn in pairs(UI._painters) do
		if inst.Parent ~= nil then
			pcall(fn)
		end
	end
end

------------------------------------------------------------------------
-- Primitives
------------------------------------------------------------------------

function UI.make(class, props, parent)
	local o = Instance.new(class)
	for k, v in pairs(props or {}) do
		o[k] = v
	end
	if parent then o.Parent = parent end
	return o
end

function UI.corner(inst, radius)
	return UI.make("UICorner", { CornerRadius = UDim.new(0, radius or Theme.RADIUS) }, inst)
end

-- `color` may be a role name or a legacy Color3; only the former can be repainted.
function UI.stroke(inst, color, thickness)
	local st = UI.make("UIStroke", {
		Thickness = thickness or 1,
		Transparency = Theme.STROKE_T,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	}, inst)
	local role = (type(color) == "string" and color) or roleOf(color) or "stroke"
	UI.register(st, "Color", role, nil, true)
	return st
end

-- `n` is either a single inset or {l=,r=,t=,b=}; missing sides fall back to PAD.sm so a
-- partial spec still lands on the rhythm.
function UI.pad(inst, n)
	local l, r, t, b
	if type(n) == "table" then
		l, r, t, b = n.l or PAD.sm, n.r or PAD.sm, n.t or PAD.sm, n.b or PAD.sm
	else
		local v = n or PAD.sm
		l, r, t, b = v, v, v, v
	end
	return UI.make("UIPadding", {
		PaddingLeft = UDim.new(0, l), PaddingRight = UDim.new(0, r),
		PaddingTop = UDim.new(0, t), PaddingBottom = UDim.new(0, b),
	}, inst)
end

function UI.list(parent, opts)
	opts = opts or {}
	return UI.make("UIListLayout", {
		FillDirection = opts.horizontal and Enum.FillDirection.Horizontal or Enum.FillDirection.Vertical,
		Padding = UDim.new(0, opts.padding or PAD.sm),
		SortOrder = opts.sort or Enum.SortOrder.LayoutOrder,
	}, parent)
end

function UI.divider(parent, order)
	-- A 1px line rather than a gap: gaps alone stop reading once a section has >4 rows.
	local d = UI.make("Frame", {
		Size = UDim2.new(1, 0, 0, 1),
		BackgroundTransparency = 0.6,
		BorderSizePixel = 0,
		LayoutOrder = order or 1,
	}, parent)
	return UI.register(d, "BackgroundColor3", "stroke")
end

-- Layout objects are structure, not content — a rebuild must keep them or the container
-- collapses on the next refresh.
function UI.clear(container)
	if not container then return end
	for _, c in ipairs(container:GetChildren()) do
		if not (c:IsA("UIPadding") or c:IsA("UIListLayout") or c:IsA("UICorner") or c:IsA("UIStroke")) then
			c:Destroy()
		end
	end
end

------------------------------------------------------------------------
-- Drag catcher
------------------------------------------------------------------------

-- One transparent full-widget overlay per LayerCollector, shared by every slider in it.
--
-- Exists because a plugin thread may not connect input events on the PluginGui itself
-- ("lacking capability RobloxScript"), which is the obvious place to follow a drag that
-- wanders off its control. A plain Frame has no such restriction. It stays Visible=false
-- until a drag starts, so it never intercepts ordinary clicks; sliders share one because
-- only one drag can be live at a time.
local dragCatchers = setmetatable({}, { __mode = "k" })

local function dragCatcherFor(inst)
	local host = inst:FindFirstAncestorWhichIsA("LayerCollector")
	if not host then return nil end

	local existing = dragCatchers[host]
	if existing and existing.Parent then return existing end

	local catcher = Instance.new("Frame")
	catcher.Name = "__DragCatcher"
	catcher.Size = UDim2.fromScale(1, 1)
	catcher.BackgroundTransparency = 1
	catcher.BorderSizePixel = 0
	catcher.Active = true       -- required, or it won't receive input at all
	catcher.Visible = false
	catcher.ZIndex = 1000       -- above every control while a drag is live
	catcher.Parent = host

	dragCatchers[host] = catcher
	return catcher
end

------------------------------------------------------------------------
-- Interaction feedback
------------------------------------------------------------------------

-- Attaches hover/press states to any GuiButton and returns a setter, so callers that
-- re-tint a button later (toggles, tab selection) keep their states consistent.
--
-- `base` is normally a *role name*, and the states come from Studio's own Hover/Pressed
-- entries for that role — which is the only way to get the tint direction right in both
-- themes. `saturated` opts a genuinely coloured fill (the primary button) back into the
-- Theme.hover/press lerp, because Studio has no modifiers for DialogMainButton that we can
-- rely on. A raw Color3 base is the deprecated path and always lerps.
local function interactive(btn, base, saturated)
	local hovered, pressed = false, false

	local function resolve()
		local mod = (pressed and "Pressed") or (hovered and "Hover") or nil
		if typeof(base) == "Color3" or saturated then
			local c = col(base)
			if pressed then return Theme.press(c) end
			if hovered then return Theme.hover(c) end
			return c
		end
		return col(base, mod)
	end

	local function apply(instant)
		local target = resolve()
		if instant then
			btn.BackgroundColor3 = target
		else
			TweenService:Create(btn, TweenInfo.new(0.09, Enum.EasingStyle.Quad), { BackgroundColor3 = target }):Play()
		end
	end

	btn.MouseEnter:Connect(function() hovered = true; apply() end)
	btn.MouseLeave:Connect(function() hovered, pressed = false, false; apply() end)
	btn.MouseButton1Down:Connect(function() pressed = true; apply(true) end)
	btn.MouseButton1Up:Connect(function() pressed = false; apply() end)

	apply(true)
	-- The button re-derives itself on repaint rather than carrying a token, because its
	-- current base may have been swapped by selection state since it was built.
	UI._painters[btn] = function() apply(true) end

	return function(newBase, newSaturated)
		base = newBase
		if newSaturated ~= nil then saturated = newSaturated end
		apply(true)
	end
end

-- A 2px coloured bar down the left edge. This is how a *neutral* control still says
-- "rig" / "sfx" / "camera" without becoming another saturated block.
-- `xOffset` cancels the host's UIPadding: a UIPadding insets children, so an edge bar meant to
-- sit flush against the button's border has to be pulled back out by the same amount.
local function leftEdge(inst, color, xOffset)
	local e = UI.make("Frame", {
		Size = UDim2.new(0, 2, 1, -PAD.sm),
		Position = UDim2.new(0, xOffset or 0, 0.5, 0),
		AnchorPoint = Vector2.new(0, 0.5),
		BackgroundColor3 = typeof(color) == "Color3" and color or COL.accent,
		BorderSizePixel = 0,
		ZIndex = 2,
	}, inst)
	local role = (type(color) == "string" and color) or roleOf(color)
	if role then UI.register(e, "BackgroundColor3", role) end
	return e
end

------------------------------------------------------------------------
-- Text
------------------------------------------------------------------------

function UI.label(parent, opts)
	opts = opts or {}
	local mono = opts.mono
	local lbl = UI.make("TextLabel", {
		Size = UDim2.new(1, 0, 0, opts.height or SZ.label),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		LayoutOrder = opts.order or 1,
		Text = opts.text or "",
		TextColor3 = typeof(opts.color) == "Color3" and opts.color or COL.text,
		Font = opts.bold and FONT.title or (mono and FONT.mono or FONT.body),
		TextSize = opts.size or (opts.bold and TEXT.title or (mono and TEXT.small or TEXT.body)),
		TextWrapped = opts.wrap ~= false,
		TextXAlignment = opts.align or Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
	}, parent)
	-- opts.color arrives as a Color3 from panels; recover its role so the label repaints.
	local role = (type(opts.color) == "string" and opts.color)
		or roleOf(opts.color)
		or (opts.color == nil and (mono and "dim" or "text"))
	if role then UI.register(lbl, "TextColor3", role) end
	return lbl
end

------------------------------------------------------------------------
-- Buttons & rows
------------------------------------------------------------------------

-- tone → (fill, ink, border). Note that danger/success/warn are NOT saturated fills: Studio
-- renders a failure as ErrorText on the ordinary surface, and its semantic colours darken on
-- light theme so a fixed-contrast ink over them stops being legible. `primary` is the single
-- sanctioned fill+ink pair (DialogMainButton + DialogMainButtonText) and belongs to Save and
-- Play only.
local TONES = {
	default = { fill = "neutral", ink = "text",      border = "stroke" },
	primary = { fill = "accent",  ink = "accentInk", border = "accent", saturated = true },
	danger  = { fill = "neutral", ink = "dangerInk", border = "dangerInk" },
	success = { fill = "neutral", ink = "okInk",     border = "okInk" },
	warn    = { fill = "neutral", ink = "warnInk",   border = "warnInk" },
}

-- opts = {
--   text, icon, order, width, height, textSize, onClick,
--   tone   = "default"|"primary"|"danger"|"success"|"warn",   -- default "default"
--   edge   = role name or Color3,                             -- 2px semantic left bar
--   color, textColor,                                         -- DEPRECATED raw Color3 passthrough
-- }
function UI.button(parent, opts)
	opts = opts or {}
	local tone = TONES[opts.tone or "default"] or TONES.default

	-- Deprecated passthrough: a raw Color3 fill still works (and still lerps its states) so
	-- panels can migrate to `tone` one call site at a time.
	local legacyFill = typeof(opts.color) == "Color3" and opts.color or nil
	local fill = legacyFill and (roleOf(legacyFill) or legacyFill) or tone.fill
	local saturated = legacyFill ~= nil or tone.saturated == true

	local b = UI.make("TextButton", {
		Size = UDim2.new(opts.width or 1, 0, 0, opts.height or SZ.btn),
		AutoButtonColor = false, -- we drive the states ourselves
		BorderSizePixel = 0,
		Text = (opts.icon and (opts.icon .. "  ") or "") .. (opts.text or ""),
		Font = FONT.body,
		TextSize = opts.textSize or TEXT.body,
		TextTruncate = Enum.TextTruncate.AtEnd,
		LayoutOrder = opts.order or 1,
		AutoLocalize = false,
	}, parent)
	UI.corner(b)
	-- 8×4 is Studio's own button padding (BaseButton.luau).
	UI.pad(b, { l = PAD.md, r = PAD.md, t = PAD.xs, b = PAD.xs })

	local inkRole = (type(opts.textColor) == "string" and opts.textColor)
		or roleOf(opts.textColor)
		or (legacyFill and "textOn")
		or tone.ink
	if typeof(opts.textColor) == "Color3" and not roleOf(opts.textColor) then
		b.TextColor3 = opts.textColor
	else
		UI.register(b, "TextColor3", inkRole)
	end

	-- The border carries the semantics for danger/success/warn; a saturated fill separates
	-- itself and would only be muddied by an outline.
	if not saturated then
		UI.stroke(b, tone.border)
	end
	if opts.edge then
		leftEdge(b, opts.edge, -PAD.md)
	end

	local setColor = interactive(b, fill, saturated)
	if opts.onClick then
		b.Activated:Connect(opts.onClick)
	end
	-- Instances reject arbitrary fields, so the state setter lives in a weak side-table and
	-- callers restyle through UI.setButtonColor rather than touching BackgroundColor3.
	UI._btnColor[b] = setColor
	return b
end

-- Restyle a button built by UI.button, keeping its hover/press states in sync. Accepts a role
-- name or a Color3; a Color3 that matches a known role is stored as that role so the button
-- still repaints correctly after a theme change (this is how selection highlighting survives).
function UI.setButtonColor(btn, color)
	local setter = UI._btnColor[btn]
	if not setter then
		if typeof(color) == "Color3" then btn.BackgroundColor3 = color end
		return
	end
	if typeof(color) ~= "Color3" then
		setter(color) -- a role name; keep whatever saturation the button was built with
		return
	end
	local role = roleOf(color)
	if role then
		setter(role)      -- recoverable: repaints correctly after a theme change
	else
		setter(color, true) -- an unknown literal can only be lerped for its states
	end
end

-- Swap a button's whole tone (fill + ink + border) after the fact.
function UI.setButtonTone(btn, toneName)
	local tone = TONES[toneName or "default"] or TONES.default
	local setter = UI._btnColor[btn]
	if setter then setter(tone.fill, tone.saturated == true) end
	UI.register(btn, "TextColor3", tone.ink)
	local st = btn:FindFirstChildOfClass("UIStroke")
	if st then UI.register(st, "Color", tone.border, nil, true) end
end

function UI.row(parent, opts)
	opts = opts or {}
	local f = UI.make("Frame", {
		Size = UDim2.new(1, 0, 0, opts.height or SZ.row),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		LayoutOrder = opts.order or 1,
	}, parent)
	UI.list(f, { horizontal = true, padding = opts.padding or PAD.sm })
	return f
end

-- Share a row's width across n children, accounting for the PAD.sm gaps between them.
function UI.flex(button, n)
	button.Size = UDim2.new(1 / n, -PAD.sm * (n - 1) / n, 1, 0)
end

------------------------------------------------------------------------
-- Section — collapsible card
------------------------------------------------------------------------

function UI.section(parent, opts)
	opts = opts or {}

	local frame = UI.make("Frame", {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y, -- collapsing must actually shrink the card
		BorderSizePixel = 0,
		LayoutOrder = opts.order or 1,
		ClipsDescendants = true,
	}, parent)
	UI.register(frame, "BackgroundColor3", "panel")
	UI.corner(frame, Theme.RADIUS + 1)
	UI.stroke(frame)
	UI.list(frame, { padding = 0 })

	-- Header doubles as the collapse hit-target; the whole row is clickable, not just a chevron.
	local head = UI.make("TextButton", {
		Size = UDim2.new(1, 0, 0, SZ.row),
		AutoButtonColor = false,
		BorderSizePixel = 0,
		Text = "",
		LayoutOrder = 1,
	}, frame)
	UI.corner(head, Theme.RADIUS + 1)
	interactive(head, "panel")
	UI.pad(head, { l = PAD.md, r = PAD.md, t = 0, b = 0 })

	local chev = UI.make("TextLabel", {
		Size = UDim2.new(0, 12, 1, 0),
		BackgroundTransparency = 1,
		Text = "▾",
		Font = FONT.body,
		TextSize = TEXT.small,
	}, head)
	UI.register(chev, "TextColor3", "dim")

	local titleLbl = UI.make("TextLabel", {
		Position = UDim2.new(0, 18, 0, 0),
		Size = UDim2.new(1, -18 - 56, 1, 0),
		BackgroundTransparency = 1,
		Text = (opts.icon and (opts.icon .. "  ") or "") .. (opts.title or ""),
		Font = FONT.title,
		TextSize = TEXT.title,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
	}, head)
	UI.register(titleLbl, "TextColor3", "text")

	-- Badge is a count/status pill on the right of the title row, so a collapsed section still
	-- reports what's inside it.
	local badge = UI.make("TextLabel", {
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, 0, 0.5, 0),
		Size = UDim2.new(0, 0, 0, 16),
		AutomaticSize = Enum.AutomaticSize.X, -- pill hugs its text; counts vary in width
		BorderSizePixel = 0,
		Text = "",
		Font = FONT.mono,
		TextSize = TEXT.small,
		TextXAlignment = Enum.TextXAlignment.Center,
		Visible = false,
	}, head)
	UI.register(badge, "BackgroundColor3", "panel2")
	UI.register(badge, "TextColor3", "dim")
	UI.corner(badge, 3)
	UI.pad(badge, { l = PAD.sm, r = PAD.sm, t = 0, b = 0 })

	local body = UI.make("Frame", {
		Size = UDim2.new(1, 0, 0, 0),
		AutomaticSize = Enum.AutomaticSize.Y,
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		LayoutOrder = 2,
	}, frame)
	UI.pad(body, { l = PAD.md, r = PAD.md, t = 0, b = PAD.md })
	UI.list(body, { padding = PAD.sm })

	local collapsed = opts.collapsed == true

	local function apply()
		body.Visible = not collapsed
		chev.Text = collapsed and "▸" or "▾"
	end
	apply()

	head.Activated:Connect(function()
		collapsed = not collapsed
		apply()
	end)

	return {
		frame = frame,
		body = body,
		setTitle = function(text, icon)
			titleLbl.Text = ((icon or opts.icon) and ((icon or opts.icon) .. "  ") or "") .. (text or "")
		end,
		setBadge = function(text, color)
			local has = text ~= nil and text ~= ""
			badge.Visible = has
			badge.Text = has and tostring(text) or ""
			-- Callers pass COL.ok / COL.warn / nil; recover the role so the pill repaints.
			local role = (type(color) == "string" and color) or roleOf(color) or (color == nil and "dim")
			if role then
				UI.register(badge, "TextColor3", role)
			else
				badge.TextColor3 = color
			end
		end,
		setCollapsed = function(on)
			collapsed = on and true or false
			apply()
		end,
		isCollapsed = function()
			return collapsed
		end,
	}
end

------------------------------------------------------------------------
-- Text input
------------------------------------------------------------------------

local function styleField(tb)
	UI.corner(tb, 4)
	local st = UI.stroke(tb, "fieldBorder")
	UI.pad(tb, { l = PAD.sm, r = PAD.sm, t = 0, b = 0 })
	-- There is no "Focused" modifier; Studio's own BaseTextInput reuses "Selected" for focus.
	tb.Focused:Connect(function()
		UI.register(st, "Color", "fieldBorder", "Selected", true)
		st.Transparency = math.min(Theme.STROKE_T, 0.2)
	end)
	tb.FocusLost:Connect(function()
		UI.register(st, "Color", "fieldBorder", nil, true)
		st.Transparency = Theme.STROKE_T
	end)
end

function UI.textbox(parent, opts)
	opts = opts or {}
	local tb = UI.make("TextBox", {
		Size = UDim2.new(opts.width or 1, 0, 0, opts.height or SZ.field),
		BorderSizePixel = 0,
		Text = opts.text or "",
		PlaceholderText = opts.placeholder or "",
		Font = (opts.mono ~= false) and FONT.mono or FONT.body,
		TextSize = TEXT.small,
		TextXAlignment = Enum.TextXAlignment.Left,
		ClearTextOnFocus = false,
		LayoutOrder = opts.order or 1,
	}, parent)
	UI.register(tb, "BackgroundColor3", "field")
	UI.register(tb, "TextColor3", "text")
	UI.register(tb, "PlaceholderColor3", "dim")
	styleField(tb)
	if opts.onCommit then
		tb.FocusLost:Connect(function()
			opts.onCommit(tb.Text)
		end)
	end
	return tb
end

-- Numeric field with a *last known good* value: garbage input reverts rather than writing a
-- nil/NaN into a saved attribute, which is how the old volume box could silently no-op.
function UI.numberBox(parent, opts)
	opts = opts or {}
	local minV, maxV, step = opts.min, opts.max, opts.step

	local function normalize(n)
		if step and step > 0 then
			n = math.floor(n / step + 0.5) * step
		end
		if minV then n = math.max(minV, n) end
		if maxV then n = math.min(maxV, n) end
		return n
	end

	local function fmt(n)
		-- Trim the float tail so 0.25 doesn't render as 0.250000.
		local s = string.format("%.4f", n):gsub("0+$", ""):gsub("%.$", "")
		return s
	end

	local last = opts.value and normalize(opts.value) or nil

	local tb = UI.make("TextBox", {
		Size = UDim2.new(opts.width or 1, 0, 0, opts.height or SZ.field),
		BorderSizePixel = 0,
		Text = last and fmt(last) or "",
		PlaceholderText = opts.placeholder or "0",
		Font = FONT.mono,
		TextSize = TEXT.small,
		TextXAlignment = Enum.TextXAlignment.Left,
		ClearTextOnFocus = false,
		LayoutOrder = opts.order or 1,
	}, parent)
	UI.register(tb, "BackgroundColor3", "field")
	UI.register(tb, "TextColor3", "text")
	UI.register(tb, "PlaceholderColor3", "dim")
	styleField(tb)

	tb.FocusLost:Connect(function()
		local n = tonumber(tb.Text)
		if not n or n ~= n then -- nil or NaN
			tb.Text = last and fmt(last) or ""
			return
		end
		n = normalize(n)
		last = n
		tb.Text = fmt(n)
		if opts.onCommit then opts.onCommit(n) end
	end)

	-- Callers refresh these from state after every op; give them a way in that doesn't
	-- re-fire onCommit. Numeric last-known-good, not colour — never touched by repaintAll.
	UI._numSetters[tb] = function(n)
		if type(n) ~= "number" then return end
		last = normalize(n)
		tb.Text = fmt(last)
	end
	return tb
end

function UI.setNumber(tb, n)
	local setter = UI._numSetters and UI._numSetters[tb]
	if setter then setter(n) end
end

function UI.search(parent, opts)
	opts = opts or {}
	local tb = UI.textbox(parent, {
		order = opts.order,
		placeholder = opts.placeholder or "search…",
		height = opts.height or SZ.field,
		mono = false,
	})
	if opts.onChanged then
		-- Filter live: waiting for FocusLost makes a picker feel broken.
		tb:GetPropertyChangedSignal("Text"):Connect(function()
			opts.onChanged(tb.Text)
		end)
	end
	return tb
end

------------------------------------------------------------------------
-- Toggle
------------------------------------------------------------------------

function UI.toggle(parent, opts)
	opts = opts or {}
	local on = opts.on == true

	local b = UI.make("TextButton", {
		Size = UDim2.new(opts.width or 1, 0, 0, opts.height or SZ.field),
		AutoButtonColor = false,
		BorderSizePixel = 0,
		Text = "",
		LayoutOrder = opts.order or 1,
	}, parent)
	UI.corner(b)
	UI.stroke(b)
	UI.pad(b, { l = PAD.sm, r = PAD.sm, t = 0, b = 0 })
	local setColor = interactive(b, "neutral")

	local lbl = UI.make("TextLabel", {
		Size = UDim2.new(1, -34, 1, 0),
		BackgroundTransparency = 1,
		Text = opts.text or "",
		Font = FONT.body,
		TextSize = TEXT.small,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
	}, b)
	UI.register(lbl, "TextColor3", "text")

	-- A pill, not a colour swap of the whole button: the state must be readable without
	-- the author remembering which hue meant "on".
	local track = UI.make("Frame", {
		AnchorPoint = Vector2.new(1, 0.5),
		Position = UDim2.new(1, 0, 0.5, 0),
		Size = UDim2.new(0, 26, 0, 14),
		BorderSizePixel = 0,
	}, b)
	UI.corner(track, 7)
	local knob = UI.make("Frame", {
		Size = UDim2.new(0, 10, 0, 10),
		Position = UDim2.new(0, 2, 0.5, 0),
		AnchorPoint = Vector2.new(0, 0.5),
		BorderSizePixel = 0,
	}, track)
	UI.corner(knob, 5)

	local function apply()
		-- Registering rather than assigning is what makes the on/off pill survive a theme
		-- flip: the token, not the resolved colour, is what gets stored.
		UI.register(track, "BackgroundColor3", on and "accent" or "field")
		UI.register(knob, "BackgroundColor3", on and "accentInk" or "dim")
		knob.Position = on and UDim2.new(1, -2, 0.5, 0) or UDim2.new(0, 2, 0.5, 0)
		knob.AnchorPoint = on and Vector2.new(1, 0.5) or Vector2.new(0, 0.5)
		setColor(on and "panelHi" or "neutral")
	end
	apply()
	UI._painters[b] = apply

	b.Activated:Connect(function()
		on = not on
		apply()
		if opts.onChanged then opts.onChanged(on) end
	end)

	-- Boolean state, not colour — repaintAll must not touch this table.
	UI._toggleSetters[b] = function(v)
		on = v and true or false
		apply()
	end
	return b
end

function UI.setToggle(btn, on)
	local setter = UI._toggleSetters and UI._toggleSetters[btn]
	if setter then setter(on) end
end

------------------------------------------------------------------------
-- Slider
------------------------------------------------------------------------

function UI.slider(parent, opts)
	opts = opts or {}
	local minV, maxV = opts.min or 0, opts.max or 1
	local step = opts.step
	local value = math.clamp(opts.value or minV, minV, maxV)
	local format = opts.format or function(n) return string.format("%.2f", n) end

	local frame = UI.make("Frame", {
		Size = UDim2.new(1, 0, 0, opts.label and 34 or 18),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		LayoutOrder = opts.order or 1,
	}, parent)

	local valueLbl
	if opts.label then
		local capLbl = UI.make("TextLabel", {
			Size = UDim2.new(0.6, 0, 0, 14),
			BackgroundTransparency = 1,
			Text = opts.label,
			Font = FONT.body,
			TextSize = TEXT.small,
			TextXAlignment = Enum.TextXAlignment.Left,
		}, frame)
		UI.register(capLbl, "TextColor3", "dim")
		valueLbl = UI.make("TextLabel", {
			AnchorPoint = Vector2.new(1, 0),
			Position = UDim2.new(1, 0, 0, 0),
			Size = UDim2.new(0.4, 0, 0, 14),
			BackgroundTransparency = 1,
			Text = format(value),
			Font = FONT.mono, -- numeric readout is mono so digits don't jitter while dragging
			TextSize = TEXT.small,
			TextXAlignment = Enum.TextXAlignment.Right,
		}, frame)
		UI.register(valueLbl, "TextColor3", "text")
	end

	-- The track is a thin well; the whole 18px band is the hit area so it stays grabbable.
	local band = UI.make("Frame", {
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 0, 1, 0),
		Size = UDim2.new(1, 0, 0, 16),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
	}, frame)

	local track = UI.make("Frame", {
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, 0, 0.5, 0),
		Size = UDim2.new(1, 0, 0, 4),
		BorderSizePixel = 0,
	}, band)
	UI.register(track, "BackgroundColor3", "field")
	UI.corner(track, 2)

	local fill = UI.make("Frame", {
		Size = UDim2.new(0, 0, 1, 0),
		BorderSizePixel = 0,
	}, track)
	UI.register(fill, "BackgroundColor3", "accent")
	UI.corner(fill, 2)

	local knob = UI.make("Frame", {
		AnchorPoint = Vector2.new(0.5, 0.5),
		Position = UDim2.new(0, 0, 0.5, 0),
		Size = UDim2.new(0, 10, 0, 10),
		BorderSizePixel = 0,
		ZIndex = 2,
	}, band)
	UI.register(knob, "BackgroundColor3", "text")
	UI.corner(knob, 5)

	local function normalize(n)
		if step and step > 0 then
			n = math.floor((n - minV) / step + 0.5) * step + minV
		end
		return math.clamp(n, minV, maxV)
	end

	local function render()
		local a = (maxV > minV) and ((value - minV) / (maxV - minV)) or 0
		fill.Size = UDim2.new(a, 0, 1, 0)
		knob.Position = UDim2.new(a, 0, 0.5, 0)
		if valueLbl then valueLbl.Text = format(value) end
	end
	render()

	local dragging = false
	local function setFromX(x)
		local w = track.AbsoluteSize.X
		if w <= 0 then return end
		local a = math.clamp((x - track.AbsolutePosition.X) / w, 0, 1)
		local n = normalize(minV + a * (maxV - minV))
		if n == value then return end
		value = n
		render()
		if opts.onChanged then opts.onChanged(value) end
	end

	-- Track movement across the whole widget, not just the 16px band: a drag that strays a few
	-- pixels off the band must not silently stop following the cursor.
	--
	-- This CANNOT listen on the DockWidgetPluginGui itself. A plugin thread connecting an
	-- input event on the PluginGui throws "lacking capability RobloxScript" — the
	-- LayerCollector's input signals are engine-reserved. An ordinary Frame's are not, so we
	-- overlay a transparent catcher across the widget and listen on that instead, shown only
	-- while a drag is live so it never eats clicks meant for the controls underneath.
	local catcher = dragCatcherFor(frame)

	local function endDrag()
		if not dragging then return end
		dragging = false
		knob.Size = UDim2.new(0, 10, 0, 10)
		if catcher then catcher.Visible = false end
	end

	band.InputBegan:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			dragging = true
			knob.Size = UDim2.new(0, 12, 0, 12)
			if catcher then catcher.Visible = true end
			setFromX(input.Position.X) -- click-to-set, not just drag
		end
	end)
	band.InputEnded:Connect(function(input)
		if input.UserInputType == Enum.UserInputType.MouseButton1 or input.UserInputType == Enum.UserInputType.Touch then
			endDrag()
		end
	end)

	local conns = {}
	if catcher then
		table.insert(conns, catcher.InputChanged:Connect(function(input)
			if dragging and (input.UserInputType == Enum.UserInputType.MouseMovement
				or input.UserInputType == Enum.UserInputType.Touch) then
				setFromX(input.Position.X)
			end
		end))
		table.insert(conns, catcher.InputEnded:Connect(function(input)
			if input.UserInputType == Enum.UserInputType.MouseButton1
				or input.UserInputType == Enum.UserInputType.Touch then
				endDrag()
			end
		end))
	end
	-- Fallback for the no-catcher case (a slider built outside a LayerCollector, e.g. a test
	-- harness): the band alone still drags, just without the off-band grace.
	table.insert(conns, band.InputChanged:Connect(function(input)
		if dragging and not catcher and input.UserInputType == Enum.UserInputType.MouseMovement then
			setFromX(input.Position.X)
		end
	end))

	frame.Destroying:Connect(function()
		for _, c in ipairs(conns) do c:Disconnect() end
	end)

	return {
		frame = frame,
		set = function(n)
			if type(n) ~= "number" then return end
			value = normalize(n)
			render()
		end,
		get = function()
			return value
		end,
	}
end

------------------------------------------------------------------------
-- Tabs
------------------------------------------------------------------------

function UI.tabs(parent, opts)
	opts = opts or {}
	local names = opts.names or {}

	local frame = UI.make("Frame", {
		Size = UDim2.new(1, 0, 0, SZ.tab),
		BorderSizePixel = 0,
		LayoutOrder = opts.order or 1,
	}, parent)
	UI.register(frame, "BackgroundColor3", "bg")
	UI.corner(frame)
	UI.pad(frame, { l = 3, r = 3, t = 3, b = 3 })
	UI.list(frame, { horizontal = true, padding = 2 })

	local buttons, badges = {}, {}
	local current = names[1]

	local function paint()
		for name, b in pairs(buttons) do
			local sel = (name == current)
			UI.setButtonColor(b, sel and "accent" or "neutral")
			UI.register(b, "TextColor3", sel and "accentInk" or "dim")
			b.Font = sel and FONT.title or FONT.body
		end
	end

	local function labelFor(name)
		local badge = badges[name]
		return (badge and badge ~= "") and (name .. "  " .. badge) or name
	end

	for i, name in ipairs(names) do
		local b = UI.make("TextButton", {
			Size = UDim2.new(1 / #names, -2 * (#names - 1) / #names, 1, 0),
			AutoButtonColor = false,
			BorderSizePixel = 0,
			Text = name,
			Font = FONT.body,
			TextSize = TEXT.small,
			TextTruncate = Enum.TextTruncate.AtEnd,
			LayoutOrder = i,
		}, frame)
		UI.corner(b, 4)
		-- The selected tab is the one saturated fill here, so it keeps the lerped states.
		UI._btnColor[b] = interactive(b, "neutral")
		buttons[name] = b
		b.Activated:Connect(function()
			if current == name then return end
			current = name
			paint()
			if opts.onChanged then opts.onChanged(name, i) end
		end)
	end
	paint()
	-- The tab strip is built once and never rebuilt, so it must repaint from its own state.
	UI._painters[frame] = paint

	return {
		frame = frame,
		select = function(name)
			if not buttons[name] or current == name then return end
			current = name
			paint()
			if opts.onChanged then
				for i, n in ipairs(names) do
					if n == name then
						opts.onChanged(name, i)
						break
					end
				end
			end
		end,
		setBadge = function(name, text)
			badges[name] = text
			if buttons[name] then buttons[name].Text = labelFor(name) end
		end,
	}
end

------------------------------------------------------------------------
-- pickList — the one scrolling picker
------------------------------------------------------------------------

local ROW_H, ROW_H_SUB = 20, 30

-- Replaces the four near-identical hand-rolled scrollers in the old plugin (clips, rigs,
-- sounds, pull-from). Rows are *pooled*: filtering flips Visible and reassigns LayoutOrder
-- instead of rebuilding instances, so typing in the search box stays smooth with the
-- several-hundred-clip list.
function UI.pickList(parent, opts)
	opts = opts or {}
	local searchable = opts.searchable ~= false
	local height = opts.height or 132
	local emptyText = opts.empty or "nothing here"

	-- An inset well in Studio is the window background plus a border, not a lighter fill:
	-- "lighter than white" doesn't exist on the light theme.
	local frame = UI.make("Frame", {
		Size = UDim2.new(1, 0, 0, height),
		BorderSizePixel = 0,
		LayoutOrder = opts.order or 1,
	}, parent)
	UI.register(frame, "BackgroundColor3", "bg")
	UI.corner(frame, 4)
	UI.stroke(frame)
	UI.pad(frame, PAD.xs)
	UI.list(frame, { padding = PAD.xs })

	local searchBox
	if searchable then
		searchBox = UI.search(frame, { order = 1, placeholder = opts.placeholder or "filter…" })
	end

	local scroller = UI.make("ScrollingFrame", {
		Size = UDim2.new(1, 0, 1, searchable and -(SZ.field + PAD.xs) or 0),
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		CanvasSize = UDim2.new(),
		AutomaticCanvasSize = Enum.AutomaticSize.Y,
		ScrollingDirection = Enum.ScrollingDirection.Y,
		ScrollBarThickness = 4,
		LayoutOrder = 2,
	}, frame)
	UI.register(scroller, "ScrollBarImageColor3", "scrollBar")
	UI.list(scroller, { padding = 2 })

	local emptyLbl = UI.make("TextLabel", {
		Size = UDim2.new(1, 0, 0, ROW_H),
		BackgroundTransparency = 1,
		Text = emptyText,
		Font = FONT.mono,
		TextSize = TEXT.small,
		TextXAlignment = Enum.TextXAlignment.Left,
		Visible = false,
		LayoutOrder = 1,
	}, scroller)
	UI.register(emptyLbl, "TextColor3", "dim")

	local pool = {}   -- reusable row widgets, index-aligned with `rows`
	local rows = {}
	local query = ""

	local bind -- forward-declared; the pool repainter re-runs it

	local function buildRow(index)
		local b = UI.make("TextButton", {
			Size = UDim2.new(1, 0, 0, ROW_H),
			AutoButtonColor = false,
			BorderSizePixel = 0,
			Text = "",
			LayoutOrder = index,
		}, scroller)
		UI.corner(b, 3)
		-- TableItem is Studio's list-row colour, and its Hover/Selected modifiers are exactly
		-- the states a picker needs.
		local setColor = interactive(b, "panel2")

		local edge = UI.make("Frame", {
			Size = UDim2.new(0, 2, 1, -4),
			Position = UDim2.new(0, 0, 0.5, 0),
			AnchorPoint = Vector2.new(0, 0.5),
			BorderSizePixel = 0,
			Visible = false,
		}, b)
		UI.register(edge, "BackgroundColor3", "accent")

		local main = UI.make("TextLabel", {
			Position = UDim2.new(0, PAD.sm, 0, 0),
			Size = UDim2.new(1, -PAD.sm * 2, 0, ROW_H),
			BackgroundTransparency = 1,
			Font = FONT.mono,
			TextSize = TEXT.small,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Text = "",
		}, b)
		UI.register(main, "TextColor3", "text")

		local sub = UI.make("TextLabel", {
			Position = UDim2.new(0, PAD.sm, 0, ROW_H - 4),
			Size = UDim2.new(1, -PAD.sm * 2, 0, 12),
			BackgroundTransparency = 1,
			Font = FONT.body,
			TextSize = TEXT.tiny,
			TextXAlignment = Enum.TextXAlignment.Left,
			TextTruncate = Enum.TextTruncate.AtEnd,
			Text = "",
			Visible = false,
		}, b)
		UI.register(sub, "TextColor3", "dim")

		local entry = { btn = b, edge = edge, main = main, sub = sub, setColor = setColor, row = nil }
		b.Activated:Connect(function()
			if entry.row and opts.onPick then opts.onPick(entry.row) end
		end)
		return entry
	end

	function bind(entry, row)
		entry.row = row
		entry.main.Text = row.text or tostring(row.id or "")
		-- row.color / row.tint arrive as Color3 off Theme.COL; recover the role so the row
		-- repaints. Rows built before a theme change are never rebuilt (buildRow only runs on
		-- pool growth), which is why this has to go through the registry.
		local inkRole = (type(row.color) == "string" and row.color) or roleOf(row.color) or (row.color == nil and "text")
		if inkRole then
			UI.register(entry.main, "TextColor3", inkRole)
		else
			entry.main.TextColor3 = row.color
		end
		local hasSub = row.sub ~= nil and row.sub ~= ""
		entry.sub.Visible = hasSub
		entry.sub.Text = hasSub and tostring(row.sub) or ""
		entry.btn.Size = UDim2.new(1, 0, 0, hasSub and ROW_H_SUB or ROW_H)
		entry.main.Position = UDim2.new(0, PAD.sm, 0, hasSub and 2 or 0)
		-- Tint is a left edge, never a fill: a list of coloured blocks is exactly the
		-- unreadable thing this rewrite exists to kill.
		entry.edge.Visible = row.tint ~= nil
		if row.tint then
			local tintRole = (type(row.tint) == "string" and row.tint) or roleOf(row.tint)
			if tintRole then
				UI.register(entry.edge, "BackgroundColor3", tintRole)
			else
				entry.edge.BackgroundColor3 = row.tint
			end
		end
	end

	-- Pooled rows are the trap: they outlive every rebuild, so the pool re-derives itself.
	UI._painters[frame] = function()
		for i, entry in ipairs(pool) do
			if rows[i] then bind(entry, rows[i]) end
		end
	end

	local function matches(row)
		if query == "" then return true end
		local hay = string.lower((row.text or "") .. " " .. tostring(row.sub or "") .. " " .. tostring(row.id or ""))
		return string.find(hay, query, 1, true) ~= nil
	end

	local function refilter()
		local shown = 0
		for i, entry in ipairs(pool) do
			local row = rows[i]
			if row and matches(row) then
				shown += 1
				entry.btn.LayoutOrder = shown
				entry.btn.Visible = true
			else
				entry.btn.Visible = false
			end
		end
		emptyLbl.Visible = shown == 0
		emptyLbl.Text = (#rows == 0) and emptyText or ("no match for “" .. query .. "”")
		emptyLbl.LayoutOrder = 0
	end

	local function setRows(newRows)
		rows = newRows or {}
		-- Grow / shrink the pool by the delta only.
		for i = #pool + 1, #rows do
			pool[i] = buildRow(i)
		end
		for i = #rows + 1, #pool do
			pool[i].btn:Destroy()
			pool[i] = nil
		end
		for i, row in ipairs(rows) do
			bind(pool[i], row)
		end
		refilter()
	end

	if searchBox then
		searchBox:GetPropertyChangedSignal("Text"):Connect(function()
			query = string.lower(searchBox.Text)
			refilter()
			if opts.onSearch then opts.onSearch(searchBox.Text) end
		end)
	end

	setRows(opts.rows)

	return {
		frame = frame,
		setRows = setRows,
		focusSearch = function()
			if searchBox then searchBox:CaptureFocus() end
		end,
	}
end

return UI
