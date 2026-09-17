--!strict
--[[
	BuildZones.luau — shared placement-zone logic for the buildable surface.
	-------------------------------------------------------------------------
	TWO AUTHORING SCHEMES, one resolver. Both produce the same `Zone` list, so every
	caller below (and every caller of this module) is scheme-agnostic.

	═══ 1. GROUND PLOT (current) ═══════════════════════════════
	The plot model itself is the container. Any BasePart under it with

		CanPlace     = true            -- this floor is buildable
		SectionIndex = number (0-based) -- OPTIONAL; which PlotUnlockable expansion
		                                   this floor belongs to. Absent → 0, i.e.
		                                   the starter ground, always unlocked.

	is a footprint. There are no ceilings on a ground plot, so every CanPlace zone
	is `Open` — the Covered/headroom rule below simply never fires.

		Unlocked     = true            -- set by PlotUpgradeService when THIS section
		                                  is bought (and at plot setup for sections
		                                  bought in an earlier session)

	A ground-plot floor is buildable when its own `Unlocked` flag is set, or when it is
	the starter floor (SectionIndex 0) — NOT when `SectionIndex <= level`. The level is
	a count of sections bought and the signs may be visited in any order, so the count
	rule would open a different patch of ground from the one that was paid for. See
	BuildZones.IsAvailable.

	As authored: the `BuildZones` folder carries CanPlace = true for the nine cells
	inside it (`Cell_Starter` plus `Cell_<sectionName>` for each PlotUnlockable
	section). `OuterFloor` — the entrance walkway — is deliberately CanPlace = false.

	═══ 2. BOAT DECKS (legacy) ═════════════════════════════════════════
	Each boat may carry a `boatplacement` model whose LEAF parts are tagged
	(authored in Studio by the zone tagger) with:

		BuildZone  = true            -- this part is a real placement footprint
		ZoneKind   = "Open" | "Covered"
		ZoneLevel  = number (0-based) -- plot upgrade level at which this deck
		                                unlocks (matches PlotUpgradeService:GetLevel)

	Semantics (authored by the designer painting deck areas):
		* Open    — no ceiling above → ANY height allowed (big items etc.).
		* Covered — there is a deck/ceiling above → only items short enough to fit
		            under the headroom (`CoveredClearance`) may be placed.

	A boat WITHOUT any tagged zones is "zone-less" (skins not yet authored); the
	caller should fall back to its legacy on-surface check in that case — use
	HasZones() to detect this.

	This module is pure (no service deps) so BOTH the server (PlotService /
	DecorService) and the client (DecorController ghost feedback) share one
	source of truth.
--]]

local BuildZones = {}

-- Ground-plot attribute names (scheme 1 above). Kept as constants because
-- PlotService and the Studio authoring pass both have to spell them identically.
local CAN_PLACE = "CanPlace"
local SECTION_INDEX = "SectionIndex"
-- Stamped on a floor by PlotUpgradeService the moment its section is bought (and at
-- plot setup for sections bought in an earlier session). This is what makes a floor
-- buildable — see BuildZones.IsAvailable for why the level count cannot do the job.
local UNLOCKED = "Unlocked"
BuildZones.CanPlaceAttribute = CAN_PLACE
BuildZones.SectionIndexAttribute = SECTION_INDEX
BuildZones.UnlockedAttribute = UNLOCKED

export type Zone = {
	part: BasePart,
	kind: string,
	level: number,
	-- Ground plots only: which PlotUnlockable section this floor belongs to (0 = the
	-- starter floor), and whether that section has actually been bought.
	section: number?,
	unlocked: boolean?,
}

export type Config = {
	CoveredClearance: number?, -- max model height (studs) allowed under a ceiling
	YBand: number?,            -- vertical slack (studs) for matching a point to a deck
	EdgeSlack: number?,        -- horizontal slack (studs) on a footprint's edges
}

type ResolvedConfig = {
	CoveredClearance: number,
	YBand: number,
	EdgeSlack: number,
}

local DEFAULTS: ResolvedConfig = {
	CoveredClearance = 16,
	YBand = 8,
	EdgeSlack = 0.5,
}
BuildZones.Defaults = DEFAULTS

local function withDefaults(cfg: Config?): ResolvedConfig
	if not cfg then return DEFAULTS end
	return {
		CoveredClearance = cfg.CoveredClearance or DEFAULTS.CoveredClearance,
		YBand = cfg.YBand or DEFAULTS.YBand,
		EdgeSlack = cfg.EdgeSlack or DEFAULTS.EdgeSlack,
	}
end

-- Does anything under `root` carry CanPlace = true? Cheap early-out scan used to
-- decide whether root is itself a ground-plot container.
--
-- ANY instance counts, not just parts: partIsZone already accepts the tag on an
-- ancestor folder, and the plot template tags the `BuildZones` FOLDER rather than the
-- nine cells inside it. While this only looked at BaseParts, the only part answering
-- yes was `OuterFloor` — the entrance walkway — so the whole plot resolved as a build
-- container on the strength of a strip you were never meant to build on, and clearing
-- that flag silently turned every zone off (HasZones false ⇒ everything valid).
local function hasCanPlace(root: Instance): boolean
	for _, d in ipairs(root:GetDescendants()) do
		if d:GetAttribute(CAN_PLACE) == true then return true end
	end
	return false
end

-- The placement-zone container.
--   * BOAT (legacy): the `boatplacement` model inside it.
--   * GROUND PLOT: the plot model ITSELF — its buildable floors
--     carry CanPlace directly, with no wrapper model.
-- Returns nil when neither applies (a zone-less root; see HasZones).
function BuildZones.Container(root: Instance?): Instance?
	if not root then return nil end
	local legacy = root:FindFirstChild("boatplacement")
	if legacy then return legacy end
	if hasCanPlace(root) then return root end
	return nil
end

-- Walk from `node` up to (and including) the container, returning the first
-- non-nil value of `attr`. Lets a Folder/Model GROUP carry BuildZone/ZoneKind/
-- ZoneLevel for every zone nested under it, so zones can be organised in folders
-- (e.g. a "Level0" folder holding 2–3 footprints) without tagging each part.
local function ancestorAttr(node: Instance?, container: Instance, attr: string): any
	while node do
		local v = node:GetAttribute(attr)
		if v ~= nil then return v end
		if node == container then break end
		node = node.Parent
	end
	return nil
end

-- A part is a build zone if it — or any ancestor folder up to the container — is
-- tagged BuildZone = true (boats), or CanPlace = true (ground plots).
local function partIsZone(part: Instance, container: Instance): boolean
	return ancestorAttr(part, container, "BuildZone") == true
		or ancestorAttr(part, container, CAN_PLACE) == true
end

-- Name-based fallbacks, used ONLY when no ZoneKind/ZoneLevel attribute exists on
-- the part or any ancestor folder (so a folder/part named "Covered" or "Level2"
-- still classifies). Per-part/-folder attributes always take precedence.
local function inferKind(part: Instance, container: Instance): string
	local node: Instance? = part
	while node do
		local n = node.Name:lower()
		if n:find("cover") then return "Covered" end
		if n:find("open") then return "Open" end
		if node == container then break end
		node = node.Parent
	end
	return "Open"
end

local function inferLevel(part: Instance, container: Instance): number
	local node: Instance? = part
	while node do
		local num = node.Name:match("[Ll][Vv]%a-(%d+)") or node.Name:match("[Ll]evel%s*(%d+)")
		if num then return tonumber(num) or 0 end
		if node == container then break end
		node = node.Parent
	end
	return 0
end

local function resolveZone(part: BasePart, container: Instance): Zone
	local kindAttr = ancestorAttr(part, container, "ZoneKind")
	local levelAttr = ancestorAttr(part, container, "ZoneLevel")
	-- Ground plots have no ceilings anywhere, so a CanPlace floor is ALWAYS Open
	-- unless it was explicitly given a ZoneKind. Its unlock level comes from
	-- SectionIndex (0 = the starter floor, 1..N = the PlotUnlockable expansions),
	-- which is the ground-plot analogue of a boat deck's ZoneLevel.
	local canPlace = ancestorAttr(part, container, CAN_PLACE) == true
	local sectionAttr = canPlace and ancestorAttr(part, container, SECTION_INDEX) or nil

	local kind: string
	if kindAttr ~= nil then
		kind = tostring(kindAttr)
	elseif canPlace then
		kind = "Open"
	else
		kind = inferKind(part, container)
	end

	local level: number
	if levelAttr ~= nil then
		level = tonumber(levelAttr) or 0
	elseif sectionAttr ~= nil then
		level = tonumber(sectionAttr) or 0
	elseif canPlace then
		level = 0
	else
		level = inferLevel(part, container)
	end

	local section = sectionAttr and (tonumber(sectionAttr) or 0) or nil
	return {
		part = part,
		kind = kind,
		level = level,
		section = section,
		unlocked = part:GetAttribute(UNLOCKED) == true,
	}
end

--[[
	Is this zone available to build on?

	GROUND PLOT (a floor carrying SectionIndex): available when its OWN section has
	been bought — the `Unlocked` flag PlotUpgradeService stamps on purchase — or when
	it is the starter floor (section 0). Deliberately NOT `section <= playerLevel`:
	the level is a COUNT of sections bought, and sections are bought by walking up to
	whichever sign you like. Buy the far corner first and the count says 1, so the
	count rule would hand you the floor next to spawn — a different patch of ground
	from the one you just paid for and watched disappear.

	BOAT (legacy): decks stack in a fixed order, so the level comparison is still the
	right rule and nothing about the legacy plots changes.
]]
function BuildZones.IsAvailable(zone: Zone, playerLevel: number): boolean
	if zone.section ~= nil then
		return zone.unlocked == true or zone.section <= 0
	end
	return zone.level <= playerLevel
end

-- Gather every tagged footprint part on the boat (at any nesting depth).
function BuildZones.Collect(boat: Instance?): { Zone }
	local zones: { Zone } = {}
	local container = BuildZones.Container(boat)
	if not container then return zones end
	for _, d in ipairs(container:GetDescendants()) do
		if d:IsA("BasePart") and partIsZone(d, container) then
			table.insert(zones, resolveZone(d, container))
		end
	end
	return zones
end

function BuildZones.HasZones(boat: Instance?): boolean
	local container = BuildZones.Container(boat)
	if not container then return false end
	for _, d in ipairs(container:GetDescendants()) do
		if d:IsA("BasePart") and partIsZone(d, container) then
			return true
		end
	end
	return false
end

-- XZ containment inside the footprint's oriented box, plus a vertical band test
-- so a point is matched to the deck it actually sits on (decks stack in Y).
local function contains(part: BasePart, pos: Vector3, yBand: number, edge: number): boolean
	local lp = part.CFrame:PointToObjectSpace(pos)
	local h = part.Size / 2
	if math.abs(lp.X) > h.X + edge then return false end
	if math.abs(lp.Z) > h.Z + edge then return false end
	if math.abs(lp.Y) > h.Y + yBand then return false end
	return true
end

--[[
	Classify a candidate placement.

	boat        — the player's boat (must have zones; check HasZones first)
	worldPos    — world position of the placement (the item's pivot)
	modelHeight — full height (studs) of the item being placed
	playerLevel — the placer's current plot upgrade level
	cfg         — optional Config overrides

	Returns:
		ok:     boolean
		reason: string?  (nil on success)
		kind:   string?  ("Open" | "Covered" — the winning zone, nil if none)
]]
function BuildZones.Classify(
	boat: Instance?,
	worldPos: Vector3,
	modelHeight: number,
	playerLevel: number,
	cfg: Config?
): (boolean, string?, string?)
	local c = withDefaults(cfg)
	local zones = BuildZones.Collect(boat)

	local inOpen, inCovered = false, false
	for _, z in ipairs(zones) do
		if BuildZones.IsAvailable(z, playerLevel) and contains(z.part, worldPos, c.YBand, c.EdgeSlack) then
			if z.kind == "Covered" then
				inCovered = true
			else
				inOpen = true
			end
		end
	end

	if not inOpen and not inCovered then
		return false, "off buildable area", nil
	end

	-- Open wins where footprints overlap: an open spot can take big stuff.
	if inOpen then
		return true, nil, "Open"
	end

	-- Covered only: enforce the headroom height limit.
	if modelHeight > c.CoveredClearance + 1e-3 then
		return false, "too tall for covered area", "Covered"
	end
	return true, nil, "Covered"
end

--[[
	Footprint-aware placement check. Unlike Classify (which only tests the pivot
	point), this requires the WHOLE oriented footprint to sit on buildable area —
	so you can't hang a model half off the deck.

	Samples the centre + 4 corners of the (yaw-rotated) footprint; EVERY sample
	must land in an unlocked zone. If any sample is covered-only, the headroom
	height limit applies. sizeX/sizeZ are the footprint dimensions (studs).
]]
function BuildZones.ClassifyFootprint(
	boat: Instance?,
	worldPos: Vector3,
	yaw: number,
	sizeX: number,
	sizeZ: number,
	modelHeight: number,
	playerLevel: number,
	cfg: Config?
): (boolean, string?, string?)
	local c = withDefaults(cfg)
	local zones = BuildZones.Collect(boat)
	local hx, hz = sizeX / 2, sizeZ / 2
	local base = CFrame.new(worldPos) * CFrame.Angles(0, yaw or 0, 0)
	local samples = {
		Vector3.new(0, 0, 0),
		Vector3.new(hx, 0, hz), Vector3.new(-hx, 0, hz),
		Vector3.new(hx, 0, -hz), Vector3.new(-hx, 0, -hz),
	}
	local anyOpen = false
	for _, off in ipairs(samples) do
		local p = (base * CFrame.new(off)).Position
		local inOpen, inCovered = false, false
		for _, z in ipairs(zones) do
			if BuildZones.IsAvailable(z, playerLevel) and contains(z.part, p, c.YBand, c.EdgeSlack) then
				if z.kind == "Covered" then inCovered = true else inOpen = true end
			end
		end
		if not inOpen and not inCovered then
			return false, "extends off buildable area", nil
		end
		if not inOpen then
			if modelHeight > c.CoveredClearance + 1e-3 then
				return false, "too tall for covered area", "Covered"
			end
		else
			anyOpen = true
		end
	end
	return true, nil, anyOpen and "Open" or "Covered"
end

--[[
	Deterministic item slot grid laid across the OPEN zones (big/tall stuff
	belongs in the open, never under a ceiling). Returns an ordered list of upright
	world CFrames on the deck surface.

	Ordering is stable: zones are sorted by (level asc, name asc), so a given slot
	index always resolves to the same spot, and unlocking a higher deck only
	APPENDS new slots — existing items never shuffle. Slot N (1-based) is
	`slots[N]`.

	boat        — the player's boat
	playerLevel — current plot upgrade level (locked decks contribute no slots)
	cell        — grid spacing (studs) between item centres
	margin      — inset (studs) kept clear around each footprint's edge
	lift        — vertical offset above the footprint surface (default 0.5)
]]
function BuildZones.OpenSlots(
	boat: Instance?,
	playerLevel: number,
	cell: number,
	margin: number,
	lift: number?
): { CFrame }
	local slots: { CFrame } = {}
	local up = lift or 0.5

	local open: { Zone } = {}
	for _, z in ipairs(BuildZones.Collect(boat)) do
		if z.kind == "Open" and BuildZones.IsAvailable(z, playerLevel) then
			table.insert(open, z)
		end
	end
	table.sort(open, function(a, b)
		if a.level ~= b.level then return a.level < b.level end
		return a.part.Name < b.part.Name
	end)

	for _, z in ipairs(open) do
		local part = z.part
		local size = part.Size
		local usableX = math.max(0, size.X - margin * 2)
		local usableZ = math.max(0, size.Z - margin * 2)
		local cols = math.max(1, math.floor(usableX / cell))
		local rows = math.max(1, math.floor(usableZ / cell))

		-- Upright base at the footprint centre, on its top surface, deck-aligned.
		local _, yaw = part.CFrame:ToOrientation()
		local topY = part.Position.Y + size.Y / 2 + up
		local base = CFrame.new(part.Position.X, topY, part.Position.Z) * CFrame.Angles(0, yaw, 0)

		local stepX = (cols > 1) and (usableX / (cols - 1)) or 0
		local stepZ = (rows > 1) and (usableZ / (rows - 1)) or 0
		for r = 0, rows - 1 do
			for c = 0, cols - 1 do
				local lx = -usableX / 2 + c * stepX
				local lz = -usableZ / 2 + r * stepZ
				table.insert(slots, base * CFrame.new(lx, 0, lz))
			end
		end
	end

	return slots
end

-- Visualization: show each footprint as a translucent GLOWING VOLUME (not just a
-- thin outline) so the player can see where they can place. Call with on=false to
-- clear it. Client-only cosmetic.
--
-- Open = green, Covered = blue, LOCKED = amber with a "SECTION n" label.
--
-- ⚠️ Locked zones used to be skipped entirely, and on a ground plot that was the
-- whole problem: the plot slab is 482x387 studs but the starter cell is 160x128, so
-- a new player saw ONE green rectangle floating in the middle of a large blank floor
-- with nothing to say the other eight sections existed. It read as "the game only
-- lets me build on this tiny patch" rather than "this is section 1 of 9". Drawing the
-- locked ones dimmed shows the whole park at once and makes the unlock signs legible
-- as a goal instead of scenery.
--
-- For each zone we drop a child overlay Part (`_ZoneViz`) sized to the footprint
-- with a small height, Neon fill + a crisp SelectionBox outline. The overlay is
-- tagged BuildZone=false + CanQuery=false so it's never itself treated as a zone and
-- never blocks placement raycasts.
local VIZ_NAME = "_ZoneViz"
local VIZ_LABEL = "_ZoneLabel"
local VIZ_HEIGHT = 4 -- studs of visible volume above the footprint
local VIZ_SAVED_TRANSPARENCY = "_ZoneVizSavedTransparency"

local LOCKED_COLOR = Color3.fromRGB(255, 150, 60)

local function vizColor(kind: string): Color3
	return (kind == "Open") and Color3.fromRGB(60, 255, 120) or Color3.fromRGB(70, 170, 255)
end

-- "SECTION 3" for a locked ground-plot cell; "LOCKED" when there is no section
-- number to name (legacy boat decks).
local function lockedText(z: Zone): string
	local n = tonumber(z.level)
	if n and n > 0 then
		return ("LOCKED\nSECTION %d"):format(n)
	end
	return "LOCKED"
end

function BuildZones.SetVisible(boat: Instance?, on: boolean, playerLevel: number?)
	local level = playerLevel or 999
	for _, z in ipairs(BuildZones.Collect(boat)) do
		local part = z.part
		local viz = part:FindFirstChild(VIZ_NAME) :: BasePart?

		if on then
			local available = BuildZones.IsAvailable(z, level)
			if not viz then
				viz = Instance.new("Part")
				viz.Name = VIZ_NAME
				viz.Anchored = true
				viz.CanCollide = false
				viz.CanQuery = false   -- never block placement raycasts
				viz.CanTouch = false
				viz.CastShadow = false
				viz:SetAttribute("BuildZone", false) -- never collected as a zone
				viz.Material = Enum.Material.Neon
				local outline = Instance.new("SelectionBox")
				outline.Name = "Outline"
				outline.Adornee = viz
				outline.LineThickness = 0.08
				outline.SurfaceTransparency = 1
				outline.Transparency = 0.1
				outline.Parent = viz
				viz.Parent = part
			end
			local col = available and vizColor(z.kind) or LOCKED_COLOR
			-- Footprints are thin slabs of varying height; give the overlay a real
			-- volume sitting just above the surface so it reads as a filled region.
			viz.Size = Vector3.new(part.Size.X, VIZ_HEIGHT, part.Size.Z)
			viz.CFrame = part.CFrame * CFrame.new(0, part.Size.Y / 2 + VIZ_HEIGHT / 2, 0)
			viz.Color = col
			-- Locked sections are drawn much fainter: they are context, not a target,
			-- and at full strength eight of them drown out the one you can build on.
			viz.Transparency = available and 0.55 or 0.88
			local outline = viz:FindFirstChild("Outline") :: SelectionBox?
			if outline then
				outline.Color3 = col
				outline.SurfaceColor3 = col
				outline.Transparency = available and 0.1 or 0.45
			end

			-- Name the locked ones so the overlay reads as "section 3 of 9, not yet
			-- bought" rather than "you cannot build here".
			local label = viz:FindFirstChild(VIZ_LABEL) :: BillboardGui?
			if available then
				if label then label:Destroy() end
			else
				if not label then
					label = Instance.new("BillboardGui")
					label.Name = VIZ_LABEL
					label.Size = UDim2.fromScale(14, 3.5)
					label.AlwaysOnTop = false
					label.MaxDistance = 700
					label.Parent = viz
					local text = Instance.new("TextLabel")
					text.Name = "Text"
					text.BackgroundTransparency = 1
					text.Size = UDim2.fromScale(1, 1)
					text.Font = Enum.Font.GothamBold
					text.TextScaled = true
					text.TextStrokeTransparency = 0.4
					text.Parent = label
				end
				label.StudsOffsetWorldSpace = Vector3.new(0, VIZ_HEIGHT + 6, 0)
				local text = label:FindFirstChild("Text") :: TextLabel?
				if text then
					text.Text = lockedText(z)
					text.TextColor3 = LOCKED_COLOR
				end
			end

			-- Legacy boat decks author VISIBLE footprint parts, so the overlay has to
			-- hide them or it double-draws. Ground-plot cells are already invisible
			-- markers over AvailableFLoor, so this is a no-op there. Save the authored
			-- value first — this used to overwrite it permanently, so a deck that was
			-- meant to be visible never came back after one placement.
			if part.Transparency ~= 1 then
				part:SetAttribute(VIZ_SAVED_TRANSPARENCY, part.Transparency)
				part.Transparency = 1
			end
		else
			if viz then viz:Destroy() end
			local saved = tonumber(part:GetAttribute(VIZ_SAVED_TRANSPARENCY))
			if saved then
				part.Transparency = saved
				part:SetAttribute(VIZ_SAVED_TRANSPARENCY, nil)
			end
		end
	end
end

return BuildZones
