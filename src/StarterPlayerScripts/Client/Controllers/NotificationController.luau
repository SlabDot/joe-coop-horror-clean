--!strict
--[[
	NotificationController (client) — ported onto the ModuleLoader framework (NOT Knit).
	-------------------------------------------------------------------------
	Listens on the Notify packet (server -> client { text, kind? }) and shows a
	transient toast under the HUD ScreenGui.

	THE TOAST IS A CLONE OF AN AUTHORED HUD TEMPLATE.
	═══════════════════════════════════════════════════════════════════════════════
	This used to build its own label: a grey `GothamBold` pill at TextSize 15 with a
	black UIStroke, invented here and matching nothing else in the game. Every message
	the server sends — "Collected $1.2M in tips!", "You can't place that there!",
	a quest payout — came out looking like debug output pasted over the HUD, which is
	what the 2026-08-28 playtest meant by the notification UI being ugly.

	`HUD.Toast` is that template: a purpose-built notification plate authored in the
	same language as `HUD.OfflineText` (feathered dark band, two-layer FredokaOne
	label with the face drawn 0.05 higher) but shaped for arbitrary server text rather
	than one fixed sentence. Nothing about its look lives here: restyle it in Studio
	and every toast in the game follows, exactly like the panels do.

	`HUD.OfflineText` is kept as the SECOND choice, so a place that has not picked up
	the Toast template yet still gets the game's look rather than the code fallback.

	⚠️ WHY TOAST HAS NO UIAspectRatioConstraint AND OfflineText DOES. OfflineText is
	locked to ratio 10.68, which is right for its one authored sentence and wrong for
	a toast: the constraint drives height from width, so re-basing the clone into the
	toast container makes short and long messages come out at different heights and
	the stack goes ragged. Do not add one to Toast.

	A PRISTINE clone is cached at first use, NOT the live instance. That matters most
	for the OfflineText fallback, which is real HUD art whose position and visibility
	other systems drive (the tutorial nudges it down a step; its own controller
	shows/hides it on the offline payout) — cloning it later would bake whatever state
	it happened to be in into every toast.

	If the banner is missing the code fallback below still runs, but it is now built
	from the same tokens as the rest of the game's text (see Shared/Util/WorldLabel)
	rather than from a fourth invented style.

	`kind` ("info" | "error" | "success" | ...) selects the SOUND and nothing else -
	see the note on FALLBACK_TEXT_COLOR below. The toast never recolours itself.
--]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
local UIKit = require(ReplicatedStorage.Shared.Util.UIKit)
-- Not for world text here — this is a screen toast — but WorldLabel is where the
-- game's text tokens (face, ink, accent) now live, and the code fallback below must
-- not invent its own set.
local WorldLabel = require(ReplicatedStorage.Shared.Util.WorldLabel)

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)

local player = Players.LocalPlayer

--[[
	NO PER-KIND TINT.

	`kind` used to recolour the toast text: white for info, red for error, a bright
	green for success/purchase. That green is the reason this looked wrong against the
	banner - the authored art already has its own colour scheme, and painting the text
	over it made every "success" toast clash with the plate it was sitting on.

	`kind` now decides ONE thing: which sound plays. The toast always looks exactly
	like HUD.OfflineText, because it IS HUD.OfflineText. If a kind ever needs to read
	differently, author a second banner rather than tinting this one.

	Kept for the code fallback only, where there is no authored colour to respect.
]]
local FALLBACK_TEXT_COLOR = Color3.fromRGB(255, 255, 255)

-- The dedicated top layer toasts are drawn on. See _ensureContainer.
local LAYER_NAME = "Notifications"
local DISPLAY_ORDER = 5000

--[[
	HOW MANY TOASTS MAY BE ON SCREEN, AND FOR HOW LONG.

	The 2026-09-05 playtest: a burst of server messages (a quest completing while
	tips collect while a purchase lands) left 5-10 plates stacked down the middle of
	the screen for seconds at a time, which is not a notification any more, it is an
	obstruction. Two knobs fix it:

	  * HOLD_SECONDS - how long a toast sits at full opacity before it fades. Was 3.
	  * MAX_VISIBLE  - the stack is a QUEUE, not a pile. Showing an 4th toast retires
	    the oldest one early (it fades out normally, so it never pops) so the player
	    is only ever reading the three most recent things the game said.

	Countdown toasts (Tip Rush) are PINNED: they own their own lifetime and are never
	retired early by an unrelated notification, though they still count toward the cap
	so the stack can't grow past three either way.
]]
local HOLD_SECONDS = 1.8
local MAX_VISIBLE = 3

local NotificationController = {}

-- ── Container ────────────────────────────────────────────────────────────────

-- Build (once) a vertically-stacked container for toasts under the HUD.
-- `bottom` = anchor near the bottom of the screen (used for placement warnings);
-- otherwise the default top-centre stack — but sitting a bit LOWER than before so
-- it no longer overshadows the top HUD (cash / level bar).
function NotificationController:_ensureContainer(bottom: boolean?): Frame?
	self._containers = self._containers or {}
	local key = bottom and "bottom" or "top"
	local cached = self._containers[key]
	if cached and cached.Parent then
		return cached
	end

	local playerGui = player:WaitForChild("PlayerGui", 30) :: Instance?
	if not playerGui then return nil end

	--[[
		TOASTS GET THEIR OWN ScreenGui, ABOVE EVERYTHING.

		They used to live inside the HUD ScreenGui. ZIndex cannot save you there:
		ordering between two ScreenGuis is decided by DisplayOrder, and only WITHIN one
		does ZIndex apply. The Store / ItemShop / Decorations panels are their own
		ScreenGuis at a higher DisplayOrder, so a toast fired while a shop was open —
		"Not enough cash!", "Coming soon!", a purchase confirmation, i.e. exactly the
		moments a shop IS open — was painted over no matter how high its ZIndex went.

		DISPLAY_ORDER is deliberately far above anything the kit authors. A notification
		is the one thing that must never be occluded; it is the game answering something
		the player just did.
	]]
	local layer = playerGui:FindFirstChild(LAYER_NAME)
	if not (layer and layer:IsA("ScreenGui")) then
		local gui = Instance.new("ScreenGui")
		gui.Name = LAYER_NAME
		gui.DisplayOrder = DISPLAY_ORDER
		gui.IgnoreGuiInset = true
		gui.ResetOnSpawn = false
		gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
		-- Never eat input: a toast is read, not clicked, and it sits over the shop the
		-- player is still using.
		gui.Enabled = true
		layer = gui
		gui.Parent = playerGui
	end
	local parent: Instance = layer

	local name = bottom and "ToastContainerBottom" or "ToastContainer"
	local existing = parent:FindFirstChild(name)
	if existing and existing:IsA("Frame") then
		self._containers[key] = existing
		return existing
	end

	local container = Instance.new("Frame")
	container.Name = name
	container.BackgroundTransparency = 1
	container.Size = UDim2.fromScale(0.5, 0.35)
	container.ZIndex = 50
	-- Not Active: this sits over whatever panel is open, and a transparent frame that
	-- swallowed clicks would make the shop under it unusable while a toast was up.
	container.Active = false
	if bottom then
		-- Just above the bottom edge (clears the hotbar / action buttons).
		container.AnchorPoint = Vector2.new(0.5, 1)
		container.Position = UDim2.fromScale(0.5, 0.86)
	else
		-- Lower than the old 0.08 so it doesn't cover the top HUD.
		container.AnchorPoint = Vector2.new(0.5, 0)
		container.Position = UDim2.fromScale(0.5, 0.2)
	end
	container.Parent = parent

	local layout = Instance.new("UIListLayout")
	layout.FillDirection = Enum.FillDirection.Vertical
	layout.HorizontalAlignment = Enum.HorizontalAlignment.Center
	layout.VerticalAlignment = bottom and Enum.VerticalAlignment.Bottom or Enum.VerticalAlignment.Top
	layout.SortOrder = Enum.SortOrder.LayoutOrder
	layout.Padding = UDim.new(0, 4)
	layout.Parent = container

	self._containers[key] = container
	return container
end

-- ── Show ─────────────────────────────────────────────────────────────────────

function NotificationController:Show(text: string, kind: string?, bottom: boolean?)
	local container = self:_ensureContainer(bottom)
	if not container then return end

	-- optional sound feedback through SFXController (nil-guarded). Maps the toast
	-- kind to one of our real SoundEffects: ErrorSound / Success / Notification.
	local SFXController = Loader.SFXController
	if SFXController and typeof(SFXController.Play) == "function" then
		local soundKey
		if kind == "error" then
			soundKey = "ErrorSound"
		elseif kind == "success" or kind == "purchase" then
			soundKey = "Success"
		else
			soundKey = "Notification"
		end
		pcall(function() SFXController:Play(soundKey) end)
	end

	local toast = self:_makeToast(container, text, kind)

	task.delay(HOLD_SECONDS, function()
		self:_fadeOutToast(toast)
	end)
end

-- ── The authored template ──

-- In preference order. The first one present in the HUD wins.
local TEMPLATE_NAMES = { "Toast", "OfflineText" }
local pristine: GuiObject? = nil
local warnedMissing = false

--[[
	A pristine copy of the first authored template found, taken ONCE.

	Deliberately not re-read per toast: the live banner is driven by other systems
	(TutorialController nudges its Position for a step and restores it after; its own
	controller toggles Visible on the offline payout), so a late clone would inherit
	whatever state it happened to be in. Taken at first use rather than at Start, so
	the HUD has had time to replicate.

	⚠️ A MISS IS NOT CACHED. Toasts fire early — a join notification can easily beat
	the HUD into the tree — and latching "not found" on the first attempt would drop
	the whole game onto the fallback style for the rest of the session over a few
	milliseconds of timing. Only a HIT is remembered; a miss just retries next toast,
	and the warning is printed once so a genuinely missing banner is still visible in
	the log without spamming it.
]]
local function template(): GuiObject?
	if pristine then return pristine end

	local playerGui = player:FindFirstChildOfClass("PlayerGui")
	local hud = playerGui and playerGui:FindFirstChild("HUD")
	if hud then
		for _, name in ipairs(TEMPLATE_NAMES) do
			local live = hud:FindFirstChild(name)
			if live and live:IsA("GuiObject") then
				local copy = (live :: GuiObject):Clone()
				copy.Name = "ToastTemplate"
				copy.Visible = true
				pristine = copy
				return pristine
			end
		end
	end

	if not warnedMissing then
		warnedMissing = true
		warn(("[Notification] no HUD toast template (%s) yet - using the code style until there is")
			:format(table.concat(TEMPLATE_NAMES, " / ")))
	end
	return nil
end

-- Every transparency-ish property on a subtree, with its AUTHORED value. A fade has
-- to return to these rather than to 0: the banner's layers are authored at different
-- transparencies, and fading them all to 0 would flatten its design.
type Fade = { inst: Instance, prop: string, value: number }

local function collectFades(root: Instance): { Fade }
	local out: { Fade } = {}
	local function visit(inst: Instance)
		if inst:IsA("GuiObject") then
			out[#out + 1] = { inst = inst, prop = "BackgroundTransparency", value = inst.BackgroundTransparency }
		end
		if inst:IsA("TextLabel") or inst:IsA("TextButton") or inst:IsA("TextBox") then
			out[#out + 1] = { inst = inst, prop = "TextTransparency", value = (inst :: any).TextTransparency }
			out[#out + 1] = { inst = inst, prop = "TextStrokeTransparency", value = (inst :: any).TextStrokeTransparency }
		end
		if inst:IsA("ImageLabel") or inst:IsA("ImageButton") then
			out[#out + 1] = { inst = inst, prop = "ImageTransparency", value = (inst :: any).ImageTransparency }
		end
		if inst:IsA("UIStroke") then
			out[#out + 1] = { inst = inst, prop = "Transparency", value = inst.Transparency }
		end
		for _, child in ipairs(inst:GetChildren()) do
			visit(child)
		end
	end
	visit(root)
	return out
end

-- `alpha` 0 = fully authored, 1 = fully invisible. Every property is driven from its
-- OWN authored value toward 1, so the design holds together mid-fade.
local function applyFade(fades: { Fade }, alpha: number, seconds: number?)
	local info = TweenInfo.new(seconds or 0.25)
	for _, f in ipairs(fades) do
		local target = f.value + (1 - f.value) * alpha
		if seconds then
			TweenService:Create(f.inst, info, { [f.prop] = target }):Play()
		else
			(f.inst :: any)[f.prop] = target
		end
	end
end

-- The text label inside a cloned banner. Kit labels are two-layer pairs, so this is
-- the OUTER one -- UIKit.SetText writes it and its face together.
local function bannerLabel(root: GuiObject): TextLabel?
	if root:IsA("TextLabel") then return root end
	return root:FindFirstChildWhichIsA("TextLabel", true)
end

--[[
	Write a toast's text, honouring rich-text markup.

	Callers that mark up their copy (the tutorial colours the noun to find and the
	button to press) hand us a string with <font> tags in it. UIKit.SetText alone would
	print those tags literally, because the authored labels are not RichText.

	The two layers are NOT written the same way. A kit label is a dark outer label with
	the coloured face parented inside it, and the outer one exists only to be an offset
	shadow: giving it the tags too would paint the shadow gold and the outline would
	disappear. So the FACE gets the marked-up string and the SHADOW gets the same
	sentence with its tags stripped, which is exactly the silhouette it is meant to be.

	Plain text takes the ordinary path (RichText off), so a server message that happens
	to contain a "<" is never reinterpreted as markup.
]]
local function setToastText(label: TextLabel?, text: string)
	if not label then return end
	text = tostring(text)
	if not text:find("<", 1, true) then
		label.RichText = false
		for _, child in ipairs(label:GetDescendants()) do
			if child:IsA("TextLabel") then child.RichText = false end
		end
		UIKit.SetText(label, text)
		return
	end

	local plain = (text:gsub("<[^<>]->", ""))
	label.RichText = true
	label.Text = plain
	for _, child in ipairs(label:GetDescendants()) do
		if child:IsA("TextLabel") then
			child.RichText = true
			child.Text = text
		end
	end
	-- A lone label (the code fallback has no face layer) has to carry the colour itself.
	if not label:FindFirstChildWhichIsA("TextLabel", true) then
		label.Text = text
	end
end

-- ── Toast construction ──

-- Arrival is a pop with a little overshoot (Back/Out, the kit's entrance ease
-- everywhere else); departure is a quiet shrink on Quad/In, matched to the 0.4s fade
-- so the two finish together.
local TOAST_IN_SCALE = 0.82
local TOAST_OUT_SCALE = 0.92
local TOAST_IN_EASE = TweenInfo.new(0.30, Enum.EasingStyle.Back, Enum.EasingDirection.Out)
local TOAST_OUT_EASE = TweenInfo.new(0.40, Enum.EasingStyle.Quad, Enum.EasingDirection.In)

export type Toast = {
	root: GuiObject,
	label: TextLabel?,
	scale: UIScale?,
	fades: { Fade },
	pinned: boolean?,
	done: boolean?,
}

--[[
	Register a new toast on its container's stack and retire whatever no longer fits.

	Dead entries (already faded and destroyed) are dropped on the way through, so the
	list only ever holds what is actually on screen. Overflow is retired OLDEST-FIRST
	and through the normal fade, so the stack visibly rolls rather than blinking.

	A pinned toast (a countdown) is skipped when choosing what to retire, but it still
	occupies a slot: if the cap is entirely pinned there is simply nothing to retire
	and the newest toast rides along until the countdown ends on its own.
]]
function NotificationController:_track(key: string, toast: Toast)
	self._live = self._live or {}
	local list = self._live[key]
	if not list then
		list = {}
		self._live[key] = list
	end

	for i = #list, 1, -1 do
		if not list[i].root.Parent then
			table.remove(list, i)
		end
	end

	list[#list + 1] = toast

	local overflow = #list - MAX_VISIBLE
	local i = 1
	while overflow > 0 and i <= #list do
		local old = list[i]
		if old ~= toast and not old.pinned then
			table.remove(list, i)
			self:_fadeOutToast(old)
			overflow -= 1
		else
			i += 1
		end
	end
end

--[[
	Build one toast and fade it in. Shared by Show and ShowCountdown, so every toast
	in the game looks identical wherever it came from.
]]
function NotificationController:_makeToast(container: Frame, text: string, kind: string?, pinned: boolean?): Toast
	local root: GuiObject
	local label: TextLabel?

	local proto = template()
	if proto then
		root = proto:Clone()
		root.Name = "Toast"
		root.Visible = true
		-- ZIndex is left exactly as authored. The template stacks its own layers
		-- (backdrop under label under face), and overwriting the root here would put
		-- it below children it is supposed to sit with. The container's own ZIndex is
		-- what lifts the whole stack above the rest of the HUD.
		--[[
			SIZE, TRANSLATED INTO THE CONTAINER'S SPACE.

			The banner is authored in SCALE against the whole HUD, and the toast
			container is a fraction of the screen (0.5 x 0.35). Dropping the clone in
			as-authored would therefore render it at half its intended width. Dividing
			by the container's own scale reproduces its real on-screen size, whatever
			that container is later resized to.
		]]
		local cs = container.Size
		local sx = (cs.X.Scale > 0) and (root.Size.X.Scale / cs.X.Scale) or root.Size.X.Scale
		local sy = (cs.Y.Scale > 0) and (root.Size.Y.Scale / cs.Y.Scale) or root.Size.Y.Scale
		root.Size = UDim2.new(sx, root.Size.X.Offset, sy, root.Size.Y.Offset)
		-- The UIListLayout owns placement; anything authored here fights it.
		root.AnchorPoint = Vector2.new(0.5, 0)
		root.Position = UDim2.fromScale(0.5, 0)

		label = bannerLabel(root)
		if label then
			--[[
				A toast carries arbitrary server text and the banner is authored around
				one fixed sentence, so the text has to scale to the plate rather than run
				off it. A very long message just renders small — the tradeoff of reusing
				a fixed-width banner.

				BOTH LAYERS. A kit label is a pair (dark shadow + light face on top), and
				setting TextScaled on the outer one alone leaves the face at its authored
				TextSize: the shadow shrinks to fit while the face overflows, which reads
				as two different strings printed over each other.
			]]
			label.TextScaled = true
			for _, child in ipairs(label:GetDescendants()) do
				if child:IsA("TextLabel") then child.TextScaled = true end
			end
			-- Text only. The banner's colours are authored and stay authored.
			setToastText(label, tostring(text))
		end
	else
		-- FALLBACK: no authored banner. Built from the game's own text tokens rather
		-- than a bespoke look, so it is merely plainer than the banner, not foreign.
		local plate = Instance.new("Frame")
		plate.Name = "Toast"
		plate.AutomaticSize = Enum.AutomaticSize.X
		plate.Size = UDim2.new(0, 0, 0, 34)
		plate.BackgroundColor3 = WorldLabel.Ink
		plate.BackgroundTransparency = 0.15
		plate.BorderSizePixel = 0
		plate.ZIndex = 51

		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(0, 10)
		corner.Parent = plate

		local edge = Instance.new("UIStroke")
		edge.Color = Color3.new(0, 0, 0)
		edge.Thickness = 2
		edge.Transparency = 0.3
		edge.Parent = plate

		local pad = Instance.new("UIPadding")
		pad.PaddingLeft = UDim.new(0, 14)
		pad.PaddingRight = UDim.new(0, 14)
		pad.Parent = plate

		local txt = Instance.new("TextLabel")
		txt.Name = "Label"
		txt.AutomaticSize = Enum.AutomaticSize.X
		txt.Size = UDim2.new(0, 0, 1, 0)
		txt.BackgroundTransparency = 1
		txt.Font = WorldLabel.Font
		txt.TextSize = 18
		txt.TextColor3 = FALLBACK_TEXT_COLOR
		txt.TextStrokeTransparency = 1
		txt.Text = ""
		txt.ZIndex = 52
		local ts = Instance.new("UIStroke")
		ts.Color = WorldLabel.Ink
		ts.Thickness = 2
		ts.Parent = txt
		txt.Parent = plate

		root = plate
		label = txt
		setToastText(txt, tostring(text))
	end

	root.Parent = container

	-- Fade in: snap to invisible, then tween back to the authored look.
	local fades = collectFades(root)
	applyFade(fades, 1)
	applyFade(fades, 0, 0.25)

	-- ...and a pop on top of the fade. A toast that only fades has no arrival: it is
	-- simply there one moment having not been there the moment before, and a player
	-- mid-action never catches the change. The scale is what the eye actually notices.
	--
	-- SCALE, not position: toasts are stacked by a UIListLayout, which rewrites their
	-- Position every frame — a slide-in would animate nothing and fight the layout
	-- while doing it. UIScale is the one transform a layout leaves alone.
	local scale = Instance.new("UIScale")
	scale.Name = "ToastScale"
	scale.Scale = TOAST_IN_SCALE
	scale.Parent = root
	TweenService:Create(scale, TOAST_IN_EASE, { Scale = 1 }):Play()

	local toast: Toast = { root = root, label = label, fades = fades, scale = scale, pinned = pinned }
	self:_track(container.Name, toast)
	return toast
end

function NotificationController:_fadeOutToast(toast: Toast)
	-- Guarded: a toast retired early by the MAX_VISIBLE cap still has its own
	-- HOLD_SECONDS timer in flight, and re-entering here would start a second fade
	-- and a second destroy on something already on its way out.
	if toast.done or not toast.root.Parent then return end
	toast.done = true
	applyFade(toast.fades, 1, 0.4)
	-- Shrink slightly as it goes, so the toast reads as receding rather than as the
	-- screen forgetting it. Not to 0 — it is already fading, and a simultaneous
	-- collapse to nothing looks like a glitch.
	if toast.scale then
		TweenService:Create(toast.scale, TOAST_OUT_EASE, { Scale = TOAST_OUT_SCALE }):Play()
	end
	task.delay(0.45, function()
		if toast.root.Parent then toast.root:Destroy() end
	end)
end

-- Countdown toast: same look and stack as a normal toast, but it lives
-- `duration` secs and rewrites itself with the remaining time (via `format`,
-- called with whole seconds left) — used by Tip Rush instead of bespoke UI.
-- Plays NO automatic sound; the caller owns its own fanfare.
function NotificationController:ShowCountdown(format: (number) -> string, kind: string?, duration: number)
	local container = self:_ensureContainer(false)
	if not container then return end

	local toast = self:_makeToast(container, format(math.ceil(duration)), kind, true)
	task.spawn(function()
		local endsAt = os.clock() + duration
		while toast.root.Parent do
			local remain = math.ceil(endsAt - os.clock())
			if remain <= 0 then break end
			-- Through UIKit so BOTH layers of a kit label are rewritten; setting .Text
			-- on the outer one alone leaves the face reading the previous second.
			setToastText(toast.label, format(remain))
			task.wait(0.25)
		end
		self:_fadeOutToast(toast)
	end)
end

-- Bottom-of-screen variant (placement warnings etc.). Debounced so repeated
-- clicks on the same blocked spot don't stack duplicate popups.
function NotificationController:ShowBottom(text: string, kind: string?)
	local now = os.clock()
	if self._lastBottom == text and now - (self._lastBottomAt or 0) < 1.5 then
		return
	end
	self._lastBottom = text
	self._lastBottomAt = now
	self:Show(text, kind, true)
end

-- ── Persistent toasts ────────────────────────────────────────────────────────

--[[
	A toast that stays up until the caller takes it down.

	This exists so features with something to SAY — the tutorial, chiefly — say it in
	the same plate as everything else instead of building a second notification UI of
	their own. Before this, the tutorial drew a hand-built ink card with its own
	corners, stroke, padding and progress pips: a whole second notification style,
	visible only during the one minute a new player is least able to absorb a second
	style. Now it is a toast that happens not to expire.

	PINNED, so the MAX_VISIBLE cap never retires it: an instruction the player has not
	carried out yet must not be pushed off screen by a cash notification. It still
	occupies one of the three slots, so the stack cannot grow past the cap either way.

	No sound. A persistent toast is rewritten every time the caller changes its mind,
	and dinging on each rewrite turns a six-step walkthrough into six chimes.

	Returns nil only if the PlayerGui never arrived; callers should treat that as
	"no prompt shown" and carry on.
]]
function NotificationController:ShowPersistent(text: string, kind: string?, bottom: boolean?): Toast?
	local container = self:_ensureContainer(bottom)
	if not container then return nil end
	return self:_makeToast(container, text, kind, true)
end

-- Rewrite a persistent toast in place. Silently does nothing once it has been hidden,
-- so a caller does not have to track its lifetime.
function NotificationController:UpdatePersistent(toast: Toast?, text: string)
	if not (toast and toast.root.Parent) then return end
	setToastText(toast.label, text)
end

-- Take a persistent toast down through the normal fade.
function NotificationController:HidePersistent(toast: Toast?)
	if not toast then return end
	self:_fadeOutToast(toast)
end

-- ── Lifecycle ────────────────────────────────────────────────────────────────

function NotificationController:Init() end

function NotificationController:Start()
	local NotifyPacket = Packet("Notify")
	NotifyPacket.OnClientEvent:Connect(function(data)
		if type(data) == "table" and data.text then
			self:Show(data.text, data.kind)
		end
	end)
end

return NotificationController
