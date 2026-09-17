--!strict
--[[
	QuestController (client) — ModuleLoader framework.
	-------------------------------------------------------------------------
	Renders the HUD.Quests panel from QuestSnapshot (server -> client). Each active
	quest is a clone of HUD.Quests.QuestTemplate, stacked by the frame's UIListLayout.

	Tapping a card does one of two things:
	  * claimable -> CLAIM it (as before)
	  * otherwise -> TRACK it: QuestTracker points the player at whatever the quest
	    is actually asking for (the shop, the inventory, the next locked section).

	The panel GROWS with the number of quests: the Quests frame is re-sized (and its
	AspectRatioConstraint removed) so each card keeps the single-card shape, and
	HUD.ButtonDoubles is re-seated directly beneath it.

	── WHY THIS DIFFS INSTEAD OF REBUILDING ────────────────────────────────────
	render() used to Destroy every card and re-clone on EVERY snapshot, and an
	update lands on every bit of progress. That was survivable when a card was three
	static labels; it is not once cards animate — an appear tween would restart on
	every tip, a progress bar could never tween because its "previous" value was
	destroyed, and the tracked-quest state would be wiped constantly. So: when the set
	of quest ids is unchanged we UPDATE the existing cards in place (and tween the
	bar from where it actually was), and only rebuild when the set itself changes.

	Packets (registered in PacketSync):
		QuestSnapshot     server -> client  { board, complete, quests = {...} }
		ClaimQuest        client -> server  { id }
		RequestQuestData  client -> server  {}
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Sfx = require(ReplicatedStorage.Shared.Util.Sfx)
local Format = require(ReplicatedStorage.Shared.Util.Format)
local Images = require(ReplicatedStorage.Shared.Config.ImagesConfig)

local player = Players.LocalPlayer


local QuestSnapshot = Packet("QuestSnapshot", Packet.Any)
local ClaimQuest = Packet("ClaimQuest", Packet.Any)
local RequestQuestData = Packet("RequestQuestData", Packet.Any)

-- Single-card geometry, captured from the authored template/frame so multi-card
-- layouts keep the same look.
local PANEL_W = 0.1665                    -- Quests panel width (scale of screen)
local SINGLE_H = 0.1507                   -- panel height (scale) per quest card
local LIST_PAD = 0.025                    -- UIListLayout padding (scale of frame)
local TOP_Y = 0.25                        -- fixed top of the panel (anchor 1,0)
local GAP = 0.015                         -- gap below the panel before ButtonDoubles

local CLAIM_COLOR = Color3.fromRGB(120, 235, 120)
local CLAIMED_COLOR = Color3.fromRGB(150, 150, 150)
local PROGRESS_COLOR = Color3.fromRGB(255, 255, 255)
local MAIN_COLOR = Color3.fromRGB(255, 215, 0)
local TRACK_COLOR = Color3.fromRGB(120, 235, 120)

local BAR_TWEEN = TweenInfo.new(0.45, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)

local QuestController = {}

local questsFrame: Frame? = nil
local template: ImageButton? = nil
local doubles: GuiObject? = nil

-- id -> { card, quest, bar, fill, stroke, conn }
local cards: { [string]: any } = {}
local order: { string } = {}      -- current id order, for cheap set comparison

-- ── Layout ──────────────────────────────────────────────────────────────────────
local function relayout(n: number)
	local frame = questsFrame
	if not frame then return end
	local count = math.max(n, 1)

	frame.AnchorPoint = Vector2.new(1, 0)
	frame.Position = UDim2.new(0.99, 0, TOP_Y, 0)
	frame.Size = UDim2.new(PANEL_W, 0, SINGLE_H * count, 0)
	frame.Visible = n > 0

	if doubles and doubles.Parent then
		local bottom = (n > 0) and (TOP_Y + SINGLE_H * count) or TOP_Y
		doubles.AnchorPoint = Vector2.new(1, 0)
		doubles.Position = UDim2.new(0.99, 0, bottom + GAP, 0)
	end
end

-- ── Card chrome built in code ───────────────────────────────────────────────────
-- The authored QuestTemplate has no progress bar and no stroke. Rather than require a
-- place-file edit (the HUD lives in the place, not in src), build them on the clone —
-- which also means the panel still works if the template is re-authored.
--
-- The bar is laid UNDER the authored "Progress" label rather than somewhere else on the
-- card, and the label is raised on top of it. The template already prints "0 / 3" there,
-- so a bar anywhere else just reads as two progress indicators fighting each other. One
-- pill, count centred on it — the usual task-list look.
local function ensureBar(card: ImageButton): (Frame, Frame)
	local existing = card:FindFirstChild("QuestBar")
	if existing and existing:IsA("Frame") then
		local existingFill = existing:FindFirstChild("Fill")
		if existingFill and existingFill:IsA("Frame") then
			return existing, existingFill
		end
	end

	-- Track styling matters here: this HUD is bright saturated fills with thick black
	-- outlines, so a dark slab behind the count reads as a dead/disabled BUTTON rather
	-- than an empty groove — especially at 0%, where the whole pill is track. A light
	-- translucent groove with the same black outline as everything else sits in the
	-- style instead of fighting it.
	local bar = Instance.new("Frame")
	bar.Name = "QuestBar"
	bar.BackgroundColor3 = Color3.fromRGB(255, 255, 255)
	bar.BackgroundTransparency = 0.62
	bar.BorderSizePixel = 0

	-- Sit exactly where the authored count label sits, so the two become one control.
	local label = card:FindFirstChild("Progress")
	if label and label:IsA("TextLabel") then
		bar.AnchorPoint = label.AnchorPoint
		bar.Position = label.Position
		bar.Size = label.Size
		bar.ZIndex = label.ZIndex
		-- Text over fill. Both get bumped so neither can be swallowed by the card art.
		label.ZIndex = label.ZIndex + 2
		label.BackgroundTransparency = 1
	else
		bar.AnchorPoint = Vector2.new(0.5, 1)
		bar.Position = UDim2.fromScale(0.5, 0.94)
		bar.Size = UDim2.fromScale(0.86, 0.09)
		bar.ZIndex = (card.ZIndex or 1) + 2
	end
	bar.Parent = card

	local barCorner = Instance.new("UICorner")
	barCorner.CornerRadius = UDim.new(1, 0)
	barCorner.Parent = bar

	-- Same black outline the Task/Progress/Reward labels already carry, so the groove
	-- belongs to the card instead of looking pasted on.
	local barStroke = Instance.new("UIStroke")
	barStroke.Color = Color3.fromRGB(0, 0, 0)
	barStroke.Thickness = 1.5
	barStroke.Transparency = 0.45
	barStroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	barStroke.Parent = bar

	local fill = Instance.new("Frame")
	fill.Name = "Fill"
	fill.Size = UDim2.fromScale(0, 1)
	fill.BackgroundColor3 = CLAIM_COLOR
	fill.BorderSizePixel = 0
	fill.ZIndex = bar.ZIndex + 1
	fill.Parent = bar
	local fillCorner = Instance.new("UICorner")
	fillCorner.CornerRadius = UDim.new(1, 0)
	fillCorner.Parent = fill

	return bar, fill
end

local function ensureStroke(card: ImageButton): UIStroke
	local stroke = card:FindFirstChildOfClass("UIStroke")
	if not stroke then
		stroke = Instance.new("UIStroke")
		stroke.Thickness = 0
		stroke.Color = TRACK_COLOR
		stroke.Transparency = 1
		stroke.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
		stroke.Parent = card
	end
	return stroke
end

local function ensureScale(card: ImageButton): UIScale
	local s = card:FindFirstChildOfClass("UIScale")
	if not s then
		s = Instance.new("UIScale")
		s.Parent = card
	end
	return s
end

-- ── Animations ──────────────────────────────────────────────────────────────────
local function tweenFill(fill: Frame, fraction: number)
	fraction = math.clamp(fraction, 0, 1)
	TweenService:Create(fill, BAR_TWEEN, { Size = UDim2.fromScale(fraction, 1) }):Play()
end

-- A short scale bounce. Used when a card first appears and when it becomes claimable.
local function pop(card: ImageButton, from: number)
	local scale = ensureScale(card)
	scale.Scale = from
	TweenService:Create(
		scale,
		TweenInfo.new(0.32, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
		{ Scale = 1 }
	):Play()
end

-- Persistent glow while a card is claimable, so a finished quest advertises itself.
local claimPulses: { [string]: Tween } = {}
local function setClaimPulse(id: string, stroke: UIStroke, on: boolean)
	local existing = claimPulses[id]
	if existing then
		pcall(function() existing:Cancel() end)
		claimPulses[id] = nil
	end
	if not on then
		stroke.Thickness = 0
		stroke.Transparency = 1
		return
	end
	stroke.Color = CLAIM_COLOR
	stroke.Transparency = 0.15
	stroke.Thickness = 1.5
	local tw = TweenService:Create(
		stroke,
		TweenInfo.new(0.7, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut, -1, true),
		{ Thickness = 4, Transparency = 0.45 }
	)
	tw:Play()
	claimPulses[id] = tw
end

local function setTrackedLook(entry: any, tracked: boolean)
	local stroke: UIStroke = entry.stroke
	-- The claim pulse owns the stroke when a quest is claimable; tracking a claimable
	-- quest isn't a thing (tapping it claims), so there's no contention here.
	if entry.quest and entry.quest.claimable then return end
	if tracked then
		stroke.Color = TRACK_COLOR
		stroke.Thickness = 2.5
		stroke.Transparency = 0.2
	else
		stroke.Thickness = 0
		stroke.Transparency = 1
	end
end

-- ── Card content ────────────────────────────────────────────────────────────────
local function applyQuest(entry: any, quest: any, animateBar: boolean)
	local card: ImageButton = entry.card
	entry.quest = quest

	local task_ = card:FindFirstChild("Task")
	if task_ and task_:IsA("TextLabel") then
		task_.Text = (quest.main and "★ " or "") .. quest.task
		task_.TextColor3 = quest.main and MAIN_COLOR or Color3.fromRGB(255, 255, 255)
	end

	--[[
		The reward amount belongs to the label NEXT TO THE ICON (RewardIcon.TextLabel),
		not the card-level "TextLabel" — that one is the static "Reward:" caption. This
		used to write the amount over the caption, so the card read "+250" where it
		should say "Reward:", while the real amount label kept its authored "+10K"
		forever. Fall back to the card-level label for a kit without a RewardIcon.

		No "$": the cash icon is sitting right beside the number, so Format.Short (not
		Format.Money) is what the rest of this HUD shows.
	]]
	local rewardIcon = card:FindFirstChild("RewardIcon")
	if rewardIcon and rewardIcon:IsA("ImageLabel") then
		rewardIcon.Image = Images.Icon("Cash")
	end
	local rewardLbl = (rewardIcon and rewardIcon:FindFirstChildWhichIsA("TextLabel"))
		or card:FindFirstChild("TextLabel")
	if rewardLbl and rewardLbl:IsA("TextLabel") then
		rewardLbl.Text = "+" .. Format.Short(quest.reward)
	end

	-- This label now sits ON the bar (see ensureBar), so its colour is picked for
	-- contrast against the FILL behind it — a green "CLAIM!" on a full green bar was
	-- invisible.
	local progress = card:FindFirstChild("Progress")
	if progress and progress:IsA("TextLabel") then
		if quest.claimed then
			progress.Text = "CLAIMED"
			progress.TextColor3 = CLAIMED_COLOR
		elseif quest.claimable then
			progress.Text = "CLAIM!"
			-- White on the full green fill, carried by the label's existing black stroke —
			-- the idiomatic look for this HUD. (Green-on-green was invisible; near-black
			-- read as a disabled button.)
			progress.TextColor3 = Color3.fromRGB(255, 255, 255)
		else
			progress.Text = quest.progressText
			progress.TextColor3 = PROGRESS_COLOR
		end
	end

	-- Progress bar. `progress`/`target` come from the server (QuestService:GetPayload);
	-- fall back to full-or-empty if an older server build omits them.
	local target = tonumber(quest.target)
	local fraction: number
	if target and target > 0 then
		fraction = (tonumber(quest.progress) or 0) / target
	else
		fraction = quest.claimable and 1 or 0
	end
	if animateBar then
		tweenFill(entry.fill, fraction)
	else
		entry.fill.Size = UDim2.fromScale(math.clamp(fraction, 0, 1), 1)
	end
	entry.fill.BackgroundColor3 = quest.claimable and CLAIM_COLOR or Color3.fromRGB(90, 190, 255)

	-- Claimable glow, and a one-shot bounce the moment it flips to claimable.
	local wasClaimable = entry.wasClaimable == true
	setClaimPulse(quest.key, entry.stroke, quest.claimable == true)
	if quest.claimable and not wasClaimable then
		pop(card, 0.88)
		-- "Claim" (not "Pop" — that isn't an authored sound; SFXController resolves names
		-- against the place's SoundEffects folder and would just warn).
		local SFXController = Loader.SFXController
		if SFXController and typeof(SFXController.Play) == "function" then
			pcall(function() SFXController:Play("Claim") end)
		end
	end
	entry.wasClaimable = quest.claimable == true

	-- Cards are now ALWAYS interactive: claim when ready, otherwise track.
	card.AutoButtonColor = false
	card.Active = true
	card.Selectable = true
end

local function bindClick(entry: any)
	local card: ImageButton = entry.card
	if entry.conn then entry.conn:Disconnect() end
	entry.conn = card.Activated:Connect(function()
		local quest = entry.quest
		if not quest then return end
		if quest.claimable then
			pop(card, 1.12)
			Sfx.Play("Chaching")
			pcall(function() ClaimQuest:Fire({ id = quest.id }) end)
			return
		end
		-- Not ready: show the player what it wants.
		local Tracker = Loader.QuestTracker
		if not (Tracker and typeof(Tracker.Track) == "function") then return end
		local nowTracked = false
		pcall(function() nowTracked = Tracker:Track(quest) == true end)
		-- Only one quest is tracked at a time — clear the look on all the others.
		for id, other in pairs(cards) do
			setTrackedLook(other, nowTracked and id == quest.key)
		end
		-- No click sfx here on purpose: SFXController auto-binds "ButtonClick" to EVERY
		-- GuiButton, so playing it explicitly would double it up.
	end)
end

-- ── Render ──────────────────────────────────────────────────────────────────────
local function destroyCard(id: string)
	local entry = cards[id]
	if not entry then return end
	if entry.conn then entry.conn:Disconnect() end
	local pulse = claimPulses[id]
	if pulse then
		pcall(function() pulse:Cancel() end)
		claimPulses[id] = nil
	end
	if entry.card and entry.card.Parent then entry.card:Destroy() end
	cards[id] = nil
end

local function sameSet(list: { any }): boolean
	if #list ~= #order then return false end
	for i, quest in ipairs(list) do
		if order[i] ~= quest.key then return false end
	end
	return true
end

-- Server views carry numeric ids and a rewards table; cards are keyed by tostring(id).
local function toCard(view: any): any?
	if type(view) ~= "table" or view.id == nil then return nil end
	local progress = tonumber(view.progress) or 0
	local target = tonumber(view.target) or 0
	local rewards = type(view.rewards) == "table" and view.rewards or {}
	return {
		id = view.id,
		key = tostring(view.id),
		task = tostring(view.text or view.name or ""),
		reward = tonumber(rewards.cash) or 0,
		progress = progress,
		target = target,
		progressText = Format.Comma(progress) .. " / " .. Format.Comma(target),
		claimable = view.claimable == true,
		claimed = false,
		main = false,
		track = view.track,
	}
end

-- Set the first time a payload actually arrives, so the pull retry below knows when
-- to stop asking. See Start.
local receivedAny = false

local function render(payload: any)
	if type(payload) ~= "table" then return end
	receivedAny = true
	local list = {}
	for _, view in ipairs(type(payload.quests) == "table" and payload.quests or {}) do
		local quest = toCard(view)
		if quest then table.insert(list, quest) end
	end
	if not (questsFrame and template) then return end

	-- Same quests as last time → update in place so bars tween and tracking survives.
	if sameSet(list) then
		for _, quest in ipairs(list) do
			local entry = cards[quest.key]
			if entry then applyQuest(entry, quest, true) end
		end
		return
	end

	-- The set changed (claimed / new day / new slot) → rebuild.
	for id in pairs(cards) do destroyCard(id) end
	table.clear(order)

	local n = #list
	relayout(n)
	local perCardH = (n > 0) and ((1 - (n - 1) * LIST_PAD) / n) or 1

	for i, quest in ipairs(list) do
		local card = template:Clone()
		card.Name = "Quest_" .. tostring(quest.id)
		card:SetAttribute("NoHover", true) -- skip UITweenController hover/click zoom
		card.Size = UDim2.new(0.998, 0, perCardH, 0)
		card.LayoutOrder = i
		card.Visible = true
		card.Parent = questsFrame

		local bar, fill = ensureBar(card)
		local entry = {
			card = card,
			bar = bar,
			fill = fill,
			stroke = ensureStroke(card),
			quest = quest,
			wasClaimable = quest.claimable == true,
		}
		cards[quest.key] = entry
		order[i] = quest.key

		applyQuest(entry, quest, false)
		bindClick(entry)

		-- Staggered entrance so a multi-card panel cascades instead of snapping in.
		local scale = ensureScale(card)
		scale.Scale = 0.9
		task.delay(0.05 * (i - 1), function()
			if card.Parent then
				TweenService:Create(
					scale,
					TweenInfo.new(0.28, Enum.EasingStyle.Back, Enum.EasingDirection.Out),
					{ Scale = 1 }
				):Play()
			end
		end)
	end

	-- A rebuild means the tracked quest may be gone; re-assert the look on whatever
	-- survived so the outline and the card can't disagree.
	local Tracker = Loader.QuestTracker
	local trackedId = (Tracker and typeof(Tracker.TrackedId) == "function") and Tracker:TrackedId() or nil
	for id, entry in pairs(cards) do
		setTrackedLook(entry, trackedId ~= nil and id == tostring(trackedId))
	end
	if trackedId and not cards[tostring(trackedId)] and Tracker and typeof(Tracker.Clear) == "function" then
		pcall(function() Tracker:Clear() end)
	end
end

-- ── Lifecycle ───────────────────────────────────────────────────────────────
function QuestController:Init() end

function QuestController:Start()
	local playerGui = player:WaitForChild("PlayerGui", 30)
	if not playerGui then return end
	local hud = playerGui:WaitForChild("HUD", 30)
	if not hud then return end

	local frame = hud:FindFirstChild("Quests")
	if not (frame and frame:IsA("Frame")) then
		warn("[QuestController] HUD.Quests frame not found")
		return
	end
	questsFrame = frame
	-- The frame's aspect constraint pins its height to (width / aspect), which blocks
	-- vertical growth — remove it so the panel can grow per quest count.
	local arc = frame:FindFirstChildOfClass("UIAspectRatioConstraint")
	if arc then arc:Destroy() end
	frame.ClipsDescendants = false -- don't crop the stacked cards / their shadows
	doubles = hud:FindFirstChild("ButtonDoubles")

	local proto = frame:FindFirstChild("QuestTemplate")
	if proto and proto:IsA("ImageButton") then
		proto.Visible = true -- clones are shown; the prototype itself is pulled out below
		proto:SetAttribute("NoHover", true) -- template + its clones skip the zoom hook
		template = proto
		-- Remove the prototype from the frame so the UIListLayout doesn't reserve a
		-- slot for it (an invisible-but-present child still pushes the real cards down).
		proto.Parent = nil
	else
		warn("[QuestController] QuestTemplate not found")
		return
	end

	QuestSnapshot.OnClientEvent:Connect(render)

	--[[
		PULL UNTIL WE GET AN ANSWER, not once and hope.

		The server pushes the quest list about a second after the profile loads, and this
		controller pulls once on top of that in case the push beat its own listener into
		existence. If BOTH miss — the push lands during the loading handoff, the pull goes
		out before the service's handler is live, a packet is dropped — nothing else ever
		asks again, and the panel stays empty for the whole session with no error anywhere
		to say why. That is a silent, permanent loss of the feature over one dropped
		packet, which is not a trade worth making for one saved round trip.

		RETRY_GAP is above the server's 5s PacketGuard window on this endpoint: asking
		faster than the guard accepts would spend the retries on packets the server is
		contractually going to drop.
	]]
	local RETRY_GAP = 6
	local RETRY_TRIES = 5
	task.spawn(function()
		for attempt = 1, RETRY_TRIES do
			if receivedAny then return end
			pcall(function() RequestQuestData:Fire({}) end)
			local waited = 0
			while waited < RETRY_GAP and not receivedAny do
				task.wait(0.5)
				waited += 0.5
			end
			if receivedAny then return end
			if attempt == RETRY_TRIES then
				warn(("[QuestController] no quest data after %d requests — the panel will stay empty. " ..
					"Check the server output for [QuestService]."):format(RETRY_TRIES))
			end
		end
	end)
end

return QuestController
