--!nonstrict
--[[
	Attraction Performer Authoring plugin  (v4 — modular)
	=======================================================================
	Studio EDIT-mode tool to author, per attraction:
	  * WHERE each performer stands / faces / how big they are
	  * WHICH rig + animation they play
	  * WHICH sound plays while they use it
	  * and now: what the whole thing LOOKS LIKE once it's placed on the deck

	This file is only the bootstrap: services, the dock widget, the tab shell, and the Bus
	wiring. Everything else lives in Modules/ — see CONTRACT.md for the layer rules.

	Data contract written into ReplicatedStorage.Assets.Attractions.<model>:
	  StartingAnimationPoint : Attachment. THE performer record — everything the runtime
	    needs lives on this one attachment (AnimName, AnimId, RigScale, StandRel, FinishRel,
	    CamLook, CamFollowX/Y/Z, CamPosRel, SfxMode, PointId + child UseSfx* Sounds).
	  UsePromptPoint : Attachment(s) marking where "press E to use" is stamped; an optional
	    PointId binds a prompt to one specific performer.

	Read by: AttractionService (template bake), AttractionUseController (player use), NpcUse
	(guest use), AttractionSfx (the sound). Those are SHIPPED consumers, so the attribute
	names above are frozen — see CONTRACT.md hard rule #1.

	Preview rigs, gizmos, markers, ground planes and backdrops are scaffolding: they live in
	Workspace.__AttractionPreview and are never saved. Save writes only attributes, the
	point's CFrame, and the UseSfx Sound(s).

	Build:  powershell -ExecutionPolicy Bypass -File tools\AttractionPreviewer\build.ps1
	        (rojo -> %LOCALAPPDATA%\Roblox\Plugins\AttractionPreviewer.rbxmx)
	Nothing here ships in the game.
--]]

if not plugin then return end

local Selection = game:GetService("Selection")

local Modules = script.Modules

local Theme     = require(Modules.Theme)
local UI        = require(Modules.UI)
local Bus       = require(Modules.Bus)
local State     = require(Modules.State)
local Assets    = require(Modules.Assets)
local Stage     = require(Modules.Stage)
local Sfx       = require(Modules.Sfx)
-- Required for its side effect as much as its API: Placement registers a Stage.onClear hook
-- at require time so a cleared stage restores the Lighting it borrowed. Dropping this require
-- would silently leak a modified ClockTime into the author's place.
local Placement = require(Modules.Placement)

local Header         = require(Modules.Panels.Header)
local Footer         = require(Modules.Panels.Footer)
local AttractionList = require(Modules.Panels.AttractionList)
local Inspector      = require(Modules.Panels.Inspector)
local StagePanel     = require(Modules.Panels.StagePanel)

local COL = Theme.COL

------------------------------------------------------------------------
-- Widget shell
------------------------------------------------------------------------
local toolbar = plugin:CreateToolbar("Attractions")
local toggleBtn = toolbar:CreateButton(
	"Previewer",
	"Author attraction performers (rig / anim / scale / pose / sfx) and preview placement",
	"rbxasset://textures/AnimationEditor/icon_checkmark.png")

local widget = plugin:CreateDockWidgetPluginGui("AttractionPreviewer",
	DockWidgetPluginGuiInfo.new(Enum.InitialDockState.Right, false, false, 360, 680, 320, 480))
widget.Title = "Attraction Previewer"

local root = UI.make("Frame", {
	Size = UDim2.fromScale(1, 1),
	BackgroundColor3 = COL.bg,
	BorderSizePixel = 0,
}, widget)
UI.pad(root, Theme.PAD.md)

-- Minimal fixed chrome (2-line header + tabs) at the top, the footer (status + Save) pinned
-- at the bottom, and ONE scrolling region between them.
--
-- This used to carry a 2-line title, a Load row and a 12-button action bar as well — roughly
-- 200px of a 680px widget spent before any content, most of it buttons that were dead
-- without a selection. Those verbs now live in the tab that uses them (Actions.luau holds
-- the logic), so the top is down to ~76px.
local top = UI.make("Frame", {
	Size = UDim2.new(1, 0, 0, 0),
	AutomaticSize = Enum.AutomaticSize.Y,
	BackgroundTransparency = 1,
}, root)
UI.list(top, { padding = Theme.PAD.sm })

local footer = Footer.mount(root)

local content = UI.make("Frame", {
	Size = UDim2.new(1, 0, 1, 0),
	BackgroundTransparency = 1,
}, root)

-- The scroll region is positioned by hand rather than by a layout: it has to end above the
-- pinned footer, and both the chrome above it and the footer itself grow with content.
local function layout()
	local topH = top.AbsoluteSize.Y
	local footH = footer.frame.AbsoluteSize.Y
	content.Position = UDim2.fromOffset(0, topH + Theme.PAD.sm)
	content.Size = UDim2.new(1, 0, 1, -(topH + footH + Theme.PAD.sm * 2))
end
top:GetPropertyChangedSignal("AbsoluteSize"):Connect(layout)
footer.frame:GetPropertyChangedSignal("AbsoluteSize"):Connect(layout)
root:GetPropertyChangedSignal("AbsoluteSize"):Connect(layout)

------------------------------------------------------------------------
-- Tabs. Panes are mounted once and shown/hidden — never rebuilt, so scroll position and
-- collapsed-section state survive a tab switch.
------------------------------------------------------------------------
local TAB_BROWSE, TAB_PERFORM, TAB_STAGE = "Browse", "Perform", "Stage"

local panes = {}

-- `fill` panes are plain Frames: their single child already scrolls internally (the attraction
-- list is a pickList), and nesting that inside an AutomaticCanvasSize scroller would make the
-- canvas depend on a child that sizes itself from the canvas.
local function makePane(name, fill)
	local pane
	if fill then
		pane = UI.make("Frame", {
			Size = UDim2.fromScale(1, 1),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			Visible = false,
		}, content)
	else
		pane = UI.make("ScrollingFrame", {
			Size = UDim2.fromScale(1, 1),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			CanvasSize = UDim2.new(),
			AutomaticCanvasSize = Enum.AutomaticSize.Y,
			ScrollingDirection = Enum.ScrollingDirection.Y,
			ScrollBarThickness = 5,
			ScrollBarImageColor3 = COL.stroke,
			Visible = false,
		}, content)
		UI.list(pane, { padding = Theme.PAD.sm })
	end
	panes[name] = pane
	return pane
end

local browsePane  = makePane(TAB_BROWSE, true)
local performPane = makePane(TAB_PERFORM)
local stagePane   = makePane(TAB_STAGE)

local function selectTab(name)
	for n, pane in pairs(panes) do
		pane.Visible = (n == name)
	end
end

-- Built after the panes so onChanged can close over selectTab; LayoutOrder (not creation
-- order) is what puts the tab strip under the action bar.
local tabs = UI.tabs(top, {
	order = 3,
	names = { TAB_BROWSE, TAB_PERFORM, TAB_STAGE },
	onChanged = selectTab,
})

local headerPanel    = Header.mount(top, 1)
local listPanel      = AttractionList.mount(browsePane, 1)
local inspectorPanel = Inspector.mount(performPane, 1)
local stagePanel     = StagePanel.mount(stagePane, 1)

selectTab(TAB_BROWSE)
tabs.select(TAB_BROWSE)

------------------------------------------------------------------------
-- Bus wiring. Panels never subscribe themselves — doing it here means a reload can't leave
-- a second set of handlers attached to a dead widget.
------------------------------------------------------------------------
Bus.onStatus(function(text, kind) footer.setStatus(text, kind) end)

Bus.onHeader(function() headerPanel.refresh() end)
Bus.onList(function() listPanel.refresh() end)
Bus.onInspector(function()
	inspectorPanel.refresh()
	stagePanel.refresh()
	footer.refresh()
	-- The header carries the staged/unstaged marker, so it has to follow stage changes too.
	headerPanel.refresh()
end)

Selection.SelectionChanged:Connect(function()
	if not widget.Enabled then return end
	Bus.refreshInspector()
end)

------------------------------------------------------------------------
-- Studio theme. The widget is built from settings().Studio.Theme so it matches whatever
-- theme the user runs — this plugin previously shipped a hardcoded dark palette, which on a
-- Light-theme Studio rendered as a black slab bolted into a white IDE.
--
-- Subscribed HERE and nowhere else: panels must not self-subscribe, or a reload leaves a
-- second set of handlers bound to a dead widget.
------------------------------------------------------------------------
do
	-- Colours captured into instance properties at build time go stale on a theme change, and
	-- only the Perform tab rebuilds itself — the root, header, tab strip, footer and the
	-- pooled list rows are built once. So a repaint sweep is required, not just a refresh.
	local function repaint()
		Theme.repaint()
		UI.repaintAll()
		-- The chrome built directly here isn't in the widget kit's registry, so repaint it by
		-- hand. Keep this in step with makePane / the root frame above.
		root.BackgroundColor3 = COL.bg
		for _, pane in pairs(panes) do
			if pane:IsA("ScrollingFrame") then
				pane.ScrollBarImageColor3 = COL.stroke
			end
		end
		Bus.refreshHeader()
		Bus.refreshList()
		Bus.refreshInspector()
	end

	local ok, err = pcall(function()
		settings().Studio.ThemeChanged:Connect(repaint)
	end)
	if not ok then
		Bus.log("could not subscribe to Studio ThemeChanged:", err)
	end
end

------------------------------------------------------------------------
-- Lifecycle
------------------------------------------------------------------------
local function reload()
	State.cfg = Assets.getConfig()
	if not State.cfg then
		Bus.setStatus("AttractionsConfig not found under ReplicatedStorage.Config.", "error")
		return
	end
	State.list = Assets.orderedList(State.cfg)
	State.index = math.clamp(State.index, 1, math.max(1, #State.list))
	Bus.refreshList()
	Bus.refreshHeader()
	Bus.refreshInspector()
end

widget:GetPropertyChangedSignal("Enabled"):Connect(function()
	if widget.Enabled then reload() else Sfx.stopPreview() end
end)
toggleBtn.Click:Connect(function() widget.Enabled = not widget.Enabled end)

plugin.Deactivation:Connect(function() Sfx.stopPreview() end)
plugin.Unloading:Connect(function()
	-- Stage.clear() runs the onClear hooks (which restore Lighting), but call restore directly
	-- too: unloading with nothing staged must still hand the place back as we found it.
	Stage.clear()
	Placement.restoreLighting()
end)

if widget.Enabled then reload() end
