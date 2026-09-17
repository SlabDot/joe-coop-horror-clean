--!strict
--[[
	AnalyticsService (server) — ported onto the ModuleLoader framework (NOT Knit).
	Thin wrapper over Roblox's AnalyticsService for funnel / custom / economy
	events. Everything is pcall-guarded and no-ops when the underlying service is
	unavailable (e.g. unpublished places), so callers never need to guard.

	Auto-tracked:
		* ONBOARDING funnel (Shared.Config.OnboardingFunnel) — the tutorial steps come
		  from TutorialService -> :LogTutorialStep; later steps are fired by gameplay
		  services through :LogOnboardingStep. Deduped per player LIFETIME against the
		  persisted FunnelStep field, since later steps usually land in a later session.
		* JOIN funnel — where inside the join players fall off (see JOIN_STEPS).
		* LEAVES — an anonymous [Leave] line per quit, bucketed by where they left.

	Call directly from other services for the rest:
		:LogCustom(player, eventName, value?, customData?)
		:LogCashSource(player, amount, sku)   -- cash EARNED  (see SKU_TX for buckets)
		:LogCashSink(player, amount, sku)     -- cash SPENT
		:LogEconomyEvent(...)                 -- raw passthrough; prefer the two above

	PUBLIC API (Loader.AnalyticsService).
--]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
local Steps = require(ReplicatedStorage.Shared.Config.TutorialSteps)
local Funnel = require(ReplicatedStorage.Shared.Config.OnboardingFunnel)
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)

local JoinTelemetryPacket = Packet("JoinTelemetry")

local AnalyticsService = {}

local RobloxAnalytics: any -- game:GetService("AnalyticsService")

-- Keyed by userId, not the play session: later steps land in a different session
-- than the tutorial, and a session-keyed series would open a one-step "session" for
-- each of them. Roblox's built-in onboarding funnel (LogOnboardingFunnelStepEvent) is
-- per-player already.
local ONBOARDING_FUNNEL_NAME = "onboarding funnel"

-- Where inside the JOIN itself do players fall off? Session-scoped, one pass per
-- join. Steps 1-4 fire server-side along the join path (PlayerAdded → profile →
-- plot → character); step 5 is the client's word that the loading screen actually
-- handed off — the only step that proves the player SAW the game. A player who
-- reaches 4 but never 5 is the "stuck on the loading screen" bucket that
-- [JoinTiming] prints can't see. Names are dashboard-stable — don't rename.
local JOIN_FUNNEL_NAME = "join funnel"
local JOIN_STEPS: { string } = {
	"Joined",       -- 1: PlayerAdded
	"DataLoaded",   -- 2: profile + mirror live (DataManager)
	"PlotAssigned", -- 3: plot built + assigned (PlotService.AssignPlot)
	"Spawned",      -- 4: character loaded onto the lot (PlotService.SpawnPlayer)
	"Revealed",     -- 5: client loading screen fully handed off (JoinTelemetry)
}

-- [player.UserId] = highest onboarding step reached, mirroring the persisted
-- FunnelStep. Written through to the profile on every advance; read on hot paths so
-- those cost a table lookup and an integer compare, not a profile read.
local funnelStep: { [number]: number } = {}
-- [player.UserId] = { [step] = true } — dedupe join-funnel steps (respawns re-run
-- SpawnPlayer; only the first join counts).
local loggedJoinSteps: { [number]: { [number]: boolean } } = {}

local function safeLog(fn: (...any) -> ...any, ...)
	local ok, err = pcall(fn, ...)
	if not ok then
		warn("[AnalyticsService] Log failed: " .. tostring(err))
	end
end

local function getSessionId(player: Player): string
	local id = player:GetAttribute("AnalyticsSessionId")
	if not id then
		id = player.UserId .. "_" .. tostring(os.time()) .. "_" .. tostring(math.random(1000, 9999))
		player:SetAttribute("AnalyticsSessionId", id)
	end
	return tostring(id)
end

-- The persisted step, cached. Returns nil while the profile hasn't landed — the
-- cache must NOT be seeded from an unloaded profile, because every key reads as
-- its default there and a pinned 0 would replay steps the player passed sessions
-- ago. Callers treat nil as "not ready, do nothing".
local function readFunnelStep(player: Player): number?
	local cached = funnelStep[player.UserId]
	if cached then return cached end
	if player:GetAttribute("DataLoaded") ~= true then return nil end
	local DataManager = Loader.DataManager
	if not DataManager then return nil end
	local saved = tonumber(DataManager:GetValue(player, "FunnelStep")) or 0
	funnelStep[player.UserId] = saved
	return saved
end

-- Raise the stored step WITHOUT logging anything. Used to back-fill players who
-- are already past a step when the funnel first sees them so they don't replay old
-- steps as if they'd just happened.
function AnalyticsService:MarkOnboardingStep(player: Player, step: number)
	if not player or not player.Parent then return end
	step = math.floor(tonumber(step) or 0)
	if step <= 0 then return end
	local prev = readFunnelStep(player)
	if not prev or prev >= step then return end
	funnelStep[player.UserId] = step
	local DataManager = Loader.DataManager
	if DataManager then
		pcall(function() DataManager:SetValue(player, "FunnelStep", step) end)
	end
end

-- ADMIN/TEST ONLY: wipe the onboarding funnel back to zero so the steps can be
-- walked (and logged) again. Needed because the dedupe is persisted: without this,
-- /resettutorial replays the overlay but every step is silently swallowed as
-- "already logged", which reads as the funnel being broken. Clears the cache AND
-- the profile field — clearing only the field would leave the stale cache in front
-- of it. Deliberately double-counts that account in the dashboard; it's gated
-- behind an admin command, so that's the right trade for being able to test.
function AnalyticsService:ResetFunnel(player: Player)
	if not player then return end
	funnelStep[player.UserId] = nil
	local DataManager = Loader.DataManager
	if DataManager then
		pcall(function() DataManager:SetValue(player, "FunnelStep", 0) end)
	end
end

-- Highest onboarding step this player has reached (0 = nothing yet / not loaded).
function AnalyticsService:GetOnboardingStep(player: Player): number
	if not player then return 0 end
	return readFunnelStep(player) or 0
end

-- Fire onboarding-funnel step `step`, at most once per player LIFETIME. Steps are
-- a ladder: reaching step N implies every step below it, so a player who somehow
-- skips one (grants, admin, a client that never reported a tutorial step) has the
-- gap filled in rather than logged out of order. Returns true if anything new was
-- logged.
function AnalyticsService:LogOnboardingStep(player: Player, step: number): boolean
	if not player or not player.Parent then return false end
	step = math.floor(tonumber(step) or 0)
	local stepName = Funnel.Names[step]
	if not stepName or step < Funnel.Started then return false end -- 0/NotStarted isn't a step

	local prev = readFunnelStep(player)
	if not prev or prev >= step then return false end

	-- Persist FIRST: later steps are one-shots spread across sessions.
	funnelStep[player.UserId] = step
	local DataManager = Loader.DataManager
	if DataManager then
		pcall(function() DataManager:SetValue(player, "FunnelStep", step) end)
	end

	if not RobloxAnalytics then return true end
	local funnelKey = tostring(player.UserId)
	for s = prev + 1, step do
		local name = Funnel.Names[s]
		if name then
			safeLog(function()
				RobloxAnalytics:LogOnboardingFunnelStepEvent(player, s, name)
			end)
			safeLog(function()
				RobloxAnalytics:LogFunnelStepEvent(player, ONBOARDING_FUNNEL_NAME, funnelKey, s, name)
			end)
		end
	end
	return true
end

-- Entry point for TutorialService. The tutorial's own numbering IS the funnel's
-- first steps — see OnboardingFunnel.
function AnalyticsService:LogTutorialStep(player: Player, step: number)
	self:LogOnboardingStep(player, step)
end

-- Steps 1-4 are called from the server join path (see JOIN_STEPS); step 5 arrives
-- over the JoinTelemetry packet. Deduped per session (respawns re-enter
-- SpawnPlayer). Returns true if the step was NEWLY logged.
function AnalyticsService:LogJoinStep(player: Player, step: number): boolean
	if not player or not player.Parent then return false end
	local stepName = JOIN_STEPS[step]
	if not stepName then return false end

	local userId = player.UserId
	loggedJoinSteps[userId] = loggedJoinSteps[userId] or {}
	if loggedJoinSteps[userId][step] then return false end
	loggedJoinSteps[userId][step] = true

	if RobloxAnalytics then
		local sessionId = getSessionId(player)
		safeLog(function()
			RobloxAnalytics:LogFunnelStepEvent(player, JOIN_FUNNEL_NAME, sessionId, step, stepName)
		end)
	end
	return true
end

function AnalyticsService:LogTutorialCompleted(player: Player)
	if not RobloxAnalytics then return end
	if not player or not player.Parent then return end
	safeLog(function()
		RobloxAnalytics:LogCustomEvent(player, "TutorialCompleted", 1)
	end)
end

function AnalyticsService:LogCustom(player: Player, eventName: string, value: number?, customData: any?)
	if not RobloxAnalytics then return end
	if not player or not player.Parent then return end

	safeLog(function()
		if customData then
			RobloxAnalytics:LogCustomEvent(player, eventName, value or 1, customData)
		else
			RobloxAnalytics:LogCustomEvent(player, eventName, value or 1)
		end
	end)
end

-- Real API:
--   LogEconomyEvent(player, flowType, currencyType, amount, endingBalance,
--                   transactionType, itemSku, customFields?)
--
-- ROBLOX LIMITS (per experience) — every one of these is enforced by the design below:
--   5 currency types    -> we emit exactly ONE, "Cash".
--   20 transaction types-> we only ever use the built-in enum names.
--   100 unique SKUs     -> skus are "<Bucket>:<detail>"; every bucket is declared in
--                          SKU_TX below. Over the cap SKUs are DROPPED SILENTLY, so keep
--                          detail values bounded (bucket by tier, never by raw id).
local CURRENCY_CASH = "Cash"

-- Sku bucket -> Roblox transaction type. The bucket is the part of the sku before ":".
-- Anything unlisted falls back to Gameplay rather than dropping the event.
local SKU_TX: { [string]: string } = {
	Offline    = "TimedReward",        -- offline earnings claim
	Daily      = "TimedReward",        -- daily reward
	Playtime   = "TimedReward",        -- playtime reward
	Quest      = "Gameplay",
	Tutorial   = "Onboarding",
	Group      = "Gameplay",
	RobuxCash  = "IAP",                -- cash pack bought with Robux
	Admin      = "Gameplay",           -- /cash — dev only, still worth seeing
	Decor      = "Shop",               -- SINK: bought decor (bucketed, see limits)
	Item       = "Shop",               -- SINK: boost/item bought with cash
	TipJarTier = "Shop",               -- SINK: jar upgrade paid in cash (if ever)
}

local function txTypeFor(sku: string): string
	local bucket = string.match(sku, "^([^:]+)") or sku
	return SKU_TX[bucket] or "Gameplay"
end

local function cashBalance(player: Player): number
	local DataManager = Loader.DataManager
	if not DataManager then return 0 end
	return tonumber(DataManager:GetValue(player, "Cash")) or 0
end

-- Roblox gives exactly three custom fields and caps the experience at 8,000 unique
-- COMBINATIONS of their values, so every value must be BUCKETED, never raw.
local CF3 = Enum.AnalyticsCustomFieldKeys.CustomField03.Name -- how long they've played

-- Time in THIS session. JoinTime is stamped on join (same attribute the [Leave] line
-- uses), so this is session length, not lifetime playtime — it answers "how far into a
-- sitting does this income arrive", which is the pacing question.
local function sessionBucket(player: Player): string
	local joinTime = tonumber(player:GetAttribute("JoinTime"))
	if not joinTime then return "t:?" end
	local secs = os.time() - joinTime
	if secs < 300 then return "t:0-5m" end
	if secs < 900 then return "t:5-15m" end
	if secs < 1800 then return "t:15-30m" end
	if secs < 3600 then return "t:30-60m" end
	if secs < 7200 then return "t:1-2h" end
	return "t:2h+"
end

local function dimensions(player: Player): { [string]: string }
	return {
		[CF3] = sessionBucket(player),
	}
end

-- Low-level passthrough, correct signature. Prefer LogCashSource/LogCashSink.
function AnalyticsService:LogEconomyEvent(
	player: Player, flowType: any, currencyType: string, amount: number,
	endingBalance: number, transactionType: string, itemSku: string, customFields: any?
)
	if not RobloxAnalytics then return end
	if not player or not player.Parent then return end

	safeLog(function()
		if customFields then
			RobloxAnalytics:LogEconomyEvent(player, flowType, currencyType, amount,
				endingBalance, transactionType, itemSku, customFields)
		else
			RobloxAnalytics:LogEconomyEvent(player, flowType, currencyType, amount,
				endingBalance, transactionType, itemSku)
		end
	end)
end

--[[
	TRICKLE INCOME IS BATCHED, NOT LOGGED EVENT-BY-EVENT.
	A source that pays many times a minute, per player, forever, would fire hundreds
	of economy events a minute on a busy server — Studio prints a line per event, and
	on a live server it is a lot of traffic for a number the dashboard only ever shows
	summed.

	So skus whose bucket is in TRICKLE_BUCKETS accumulate per (flow, sku) and go out as
	ONE event per window. The TOTALS the dashboard charts are identical — only the
	event COUNT drops. Anything discrete (a purchase, a quest reward) still goes
	straight out.

	`endingBalance` on a flushed event is the balance AT FLUSH TIME, which is what
	that field means for a summed flow.

	The buffer is flushed on the window timer, when a player leaves (before their
	caches are cleared — see PlayerRemoving), and on shutdown.
]]
local COALESCE_WINDOW = 30

-- Per-customer income buckets join this set when the M1 serving loop starts paying.
local TRICKLE_BUCKETS: { [string]: boolean } = {}

local function isTrickle(sku: string): boolean
	local bucket = string.match(sku, "^([^:]+)") or sku
	return TRICKLE_BUCKETS[bucket] == true
end

type Bucket = { flow: any, sku: string, amount: number }
local coalesced: { [Player]: { [string]: Bucket } } = {}

local function accumulate(player: Player, flow: any, sku: string, amount: number)
	local buckets = coalesced[player]
	if not buckets then
		buckets = {}
		coalesced[player] = buckets
	end
	-- Keyed on flow AND sku: a source and a sink with the same sku are different
	-- events and must never be summed into each other.
	local key = tostring(flow) .. "|" .. sku
	local bucket = buckets[key]
	if bucket then
		bucket.amount += amount
	else
		buckets[key] = { flow = flow, sku = sku, amount = amount }
	end
end

local function flushPlayer(player: Player)
	local buckets = coalesced[player]
	coalesced[player] = nil
	if not buckets then return end
	-- A player who left mid-window loses the tail of their trickle rather than
	-- erroring: the API needs a live player, and this is aggregate data.
	if not (player and player.Parent) then return end

	local balance, dims = cashBalance(player), dimensions(player)
	for _, bucket in pairs(buckets) do
		if bucket.amount > 0 then
			AnalyticsService:LogEconomyEvent(player, bucket.flow, CURRENCY_CASH,
				bucket.amount, balance, txTypeFor(bucket.sku), bucket.sku, dims)
		end
	end
end

local function flushAll()
	for player in pairs(coalesced) do
		flushPlayer(player)
	end
end

-- Cash ENTERED the economy. Call at the point money is EARNED.
function AnalyticsService:LogCashSource(player: Player, amount: number, sku: string)
	if not player or not player.Parent then return end
	amount = math.floor(tonumber(amount) or 0)
	if amount <= 0 then return end
	if isTrickle(sku) then
		accumulate(player, Enum.AnalyticsEconomyFlowType.Source, sku, amount)
		return
	end
	self:LogEconomyEvent(player, Enum.AnalyticsEconomyFlowType.Source, CURRENCY_CASH,
		amount, cashBalance(player), txTypeFor(sku), sku, dimensions(player))
end

-- Cash LEFT the economy (spent on something).
function AnalyticsService:LogCashSink(player: Player, amount: number, sku: string)
	if not player or not player.Parent then return end
	amount = math.floor(tonumber(amount) or 0)
	if amount <= 0 then return end
	self:LogEconomyEvent(player, Enum.AnalyticsEconomyFlowType.Sink, CURRENCY_CASH,
		amount, cashBalance(player), txTypeFor(sku), sku, dimensions(player))
end

function AnalyticsService:Init()
	local ok, svc = pcall(function()
		return game:GetService("AnalyticsService")
	end)
	if ok and svc then
		RobloxAnalytics = svc
	else
		warn("[AnalyticsService] Roblox AnalyticsService unavailable; logging disabled")
	end
end

-- Answers ONE question: WHERE do players quit? Deliberately carries no UserId and no
-- name — we want the shape of the drop-off, not who dropped. Every leave is bucketed
-- into a single `where=` value so the distribution is eyeball-able in the log, and a
-- running tally per server turns those lines into percentages without any spreadsheet.
--
-- Read through the PlayerData MIRROR, not DataManager. DataManager releases the
-- profile in its own PlayerRemoving handler and ProfileService's ListenToRelease
-- immediately nils profiles[player] — so whichever handler runs second sees a dead
-- profile and every GetValue returns nil, i.e. every field reads as its default.
-- The mirror is a child of the Player instance and survives until the player is
-- destroyed, so it's still truthful here regardless of handler order.
local function mirrorValue(player: Player, key: string): any
	local pd = player:FindFirstChild("PlayerData")
	local v = pd and pd:FindFirstChild(key)
	return v and (v :: any).Value or nil
end

-- Running per-server distribution. Reset when the server dies (nothing persists).
local leaveTally: { [string]: number } = {}
local leaveTotal = 0
local TALLY_EVERY = 10 -- dump the distribution every N leaves (plus on shutdown)

-- Ordered most-broken to least, so a player is always attributed to the EARLIEST
-- thing that went wrong for them:
--   Join:*      — never got to play at all. Cross-reference [JoinTiming].
--   Tutorial:*  — quit mid-onboarding, at this exact step.
--   Playing     — finished the tutorial and quit while playing.
local function leaveBucket(player: Player): string
	if player:GetAttribute("DataLoaded") ~= true then
		return "Join:DuringProfileLoad"
	end
	-- WasPlayable, NOT PlotIndex: ReleasePlot nils PlotIndex in its own PlayerRemoving
	-- handler, and handler order vs this one is nondeterministic per boot — on the
	-- wrong ordering every ordinary quit read as "Join:NeverPlayable".
	if player:GetAttribute("WasPlayable") ~= true then
		return "Join:NeverPlayable"
	end
	if mirrorValue(player, "TutorialCompleted") ~= true then
		local step = tonumber(mirrorValue(player, "TutorialStep")) or 0
		return "Tutorial:" .. (Steps.Names[step] or ("Step" .. tostring(step)))
	end
	return "Playing"
end

local function dumpTally(reason: string)
	if leaveTotal <= 0 then return end
	-- Sort worst-first so the biggest leak is always the first thing you read.
	local rows = {}
	for bucket, n in pairs(leaveTally) do
		table.insert(rows, { bucket = bucket, n = n })
	end
	table.sort(rows, function(a, b) return a.n > b.n end)
	local parts = {}
	for _, r in ipairs(rows) do
		table.insert(parts, ("%s=%d(%d%%)"):format(r.bucket, r.n, math.floor(r.n / leaveTotal * 100 + 0.5)))
	end
	print(("[LeaveStats] %s — %d leave(s) this server | %s"):format(reason, leaveTotal, table.concat(parts, "  ")))
end

-- Session length collapsed into a handful of named bands, so dashboard rows aggregate
-- instead of every distinct second minting a new entry.
local function sessionBand(session: number): string
	if session < 0 then return "?" end
	if session <= 10 then return "0-10s" end
	if session <= 60 then return "10-60s" end
	if session <= 300 then return "1-5m" end
	if session <= 1800 then return "5-30m" end
	return "30m+"
end

local function logLeave(player: Player)
	local joinTime = tonumber(player:GetAttribute("JoinTime"))
	local session = joinTime and (os.time() - joinTime) or -1
	local bucket = leaveBucket(player)

	leaveTally[bucket] = (leaveTally[bucket] or 0) + 1
	leaveTotal += 1

	-- Operator line for the error dashboard. The dashboard groups by UNIQUE MESSAGE
	-- TEXT, so everything in it must be bounded: no names/ids, no raw seconds — session
	-- is BANDED. Exact seconds still go to the plain console log (prints never reach
	-- the dashboard).
	print(("[Leave] where=%s session=%ss"):format(bucket, session >= 0 and tostring(session) or "?"))
	warn(("[Leave] where=%s band=%s"):format(bucket, sessionBand(session)))

	-- Louder still for the ones that are OUR fault rather than the player losing
	-- interest: anyone who never reached playable left because of the join path, not
	-- the game.
	if bucket:sub(1, 5) == "Join:" then
		warn(("[Leave] where=%s band=%s — player never became playable; see [JoinTiming]")
			:format(bucket, sessionBand(session)))
	end

	if leaveTotal % TALLY_EVERY == 0 then dumpTally("rolling") end
end

function AnalyticsService:Start()
	-- Operator join line, the pair to the [Leave] warn: fired once the profile lands so
	-- it can say what they arrived WITH. Anonymous + bounded values only.
	local function logJoin(player: Player)
		AnalyticsService:LogJoinStep(player, 1) -- Joined
		if not player:GetAttribute("DataLoaded") then
			player:GetAttributeChangedSignal("DataLoaded"):Wait()
		end
		-- DataLoaded resolves to FALSE on a failed load (player is being kicked) — no
		-- [Join] line for someone who never actually got in.
		if not player.Parent or player:GetAttribute("DataLoaded") ~= true then return end
		AnalyticsService:LogJoinStep(player, 2) -- DataLoaded
		local step = tonumber(mirrorValue(player, "TutorialStep")) or 0
		local completed = mirrorValue(player, "TutorialCompleted") == true
		local tutorial = completed and "done" or (Steps.Names[step] or ("Step" .. tostring(step)))

		-- Back-fill the onboarding funnel for anyone already past the tutorial, silently,
		-- so no historical step is ever reported as if it just happened.
		if completed then
			AnalyticsService:MarkOnboardingStep(player, Funnel.TutorialFinal)
		end

		warn(("[Join] tutorial=%s funnel=%s"):format(
			tutorial, Funnel.NameFor(AnalyticsService:GetOnboardingStep(player))))
	end
	Players.PlayerAdded:Connect(function(player) task.spawn(logJoin, player) end)
	for _, player in ipairs(Players:GetPlayers()) do task.spawn(logJoin, player) end

	-- Join funnel step 5 + the "how long did joining FEEL" scalar, straight from
	-- the client's loading screen. Dedupe rides on LogJoinStep so a spoofed/repeat
	-- packet can't spam the custom event.
	JoinTelemetryPacket.OnServerEvent:Connect(function(player, data)
		if AnalyticsService:LogJoinStep(player, 5) then -- Revealed
			local secs = (type(data) == "table") and tonumber(data.revealSeconds) or nil
			if secs and secs == secs and secs >= 0 then
				secs = math.clamp(math.round(secs), 0, 600)
				AnalyticsService:LogCustom(player, "JoinRevealSeconds", secs)
				print(("[JoinTiming] #%s client REVEALED after %ds (loading screen handed off)")
					:format(tostring(player:GetAttribute("JoinTag") or "?"), secs))
			end
		end
	end)

	-- Trickle income goes out one summed event per window per player.
	task.spawn(function()
		while true do
			task.wait(COALESCE_WINDOW)
			flushAll()
		end
	end)

	Players.PlayerRemoving:Connect(function(player)
		pcall(logLeave, player)
		-- Their last part-window of trickle income, while the player is still valid.
		pcall(flushPlayer, player)
		loggedJoinSteps[player.UserId] = nil
		funnelStep[player.UserId] = nil
	end)

	-- Final distribution on shutdown, so a server that never hit the rolling threshold
	-- still reports what it saw instead of throwing the numbers away.
	game:BindToClose(function()
		pcall(flushAll)
		dumpTally("server closing")
	end)
end

return AnalyticsService
