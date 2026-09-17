--!strict
--[[
	SFXController (client) — the central SOUND MANAGER (ModuleLoader, NOT Knit).
	-------------------------------------------------------------------------
	One place that plays + tracks every sound in the game:

		SFX     — one-shot effects from SoundService.SoundEffects.<name>
		Music   — the looping playlist (owned by BGMusicController, which REPORTS
		          its current track here so the debug overlay can show it)
		Ambience— low beds like OceanAmbience (also reported by BGMusicController)

	Public API (call via Loader.SFXController):
		:Play(name, props?, source?)   props = { Volume = n?, PlaybackSpeed = n? }
		                               source = a short tag for the debug overlay
		:SetMusic(name?)               BGMusicController reports the current track
		:SetAmbience(name, on)         BGMusicController reports a bed on/off
		:ToggleDebugOverlay()          show/hide the on-screen "what's playing" panel
		:SetDebug(on)                  console-log every play/stop
		:GetPlaying()                  snapshot { sfx = {...}, music = name?, ... }

	Behaviour:
	* Clones the named Sound under SoundEffects, plays it, destroys the clone when
	  it ends (Debris is a hard safety net).
	* Respects PlayerData.Settings.SFX (BoolValue): false => :Play no-ops.
	* Auto-binds the "ButtonClick" sfx to EVERY GuiButton (current + future). This is
	  the SINGLE owner of the UI click sound — UITweenController must NOT also play it
	  (that caused the double-click).
	* DEBUG: GameConfig.Debug.Sound prints every play/stop; F9 toggles a live overlay
	  listing every sound currently playing (aggregated by name + source).

	Defensive: missing sounds warn once and no-op; never errors.
--]]

local SoundService = game:GetService("SoundService")
local Players = game:GetService("Players")
local Debris = game:GetService("Debris")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Workspace = game:GetService("Workspace")

local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local ClientReady = require(ReplicatedStorage.Shared.Util.ClientReady)

local player = Players.LocalPlayer

local SFXController = {}

local soundEffects: Instance? = nil
local sfxValue: BoolValue? = nil           -- mirror of PlayerData.Settings.SFX
local warned: { [string]: boolean } = {}   -- de-dupe missing-sound warnings

-- Every SFX we spawn is routed through this SoundGroup so the SFX toggle can mute audio
-- that is ALREADY PLAYING, not just refuse to start new clips.
--
-- A start-time `if not SfxEnabled()` check can't stop LOOPED clips that are already
-- playing. A group volume is retroactive: flipping it silences in-flight loops instantly,
-- and it catches any future play site that forgets to check the flag.
local sfxGroup: SoundGroup? = nil
local SFX_GROUP_NAME = "SfxGroup"

-- Key that toggles the on-screen sound debug overlay.
local DEBUG_KEY = Enum.KeyCode.F9

-- ── Debug / registry state ─────────────────────────────────────────────────────
type ActiveEntry = { name: string, source: string, started: number }
local activeSfx: { [Sound]: ActiveEntry } = {} -- currently-playing one-shots
local currentMusic: string? = nil              -- reported by BGMusicController
local activeAmbience: { [string]: boolean } = {} -- name -> playing
local DEBUG = (GameConfig.Debug and GameConfig.Debug.Sound) == true
local overlay: ScreenGui? = nil
local overlayLabel: TextLabel? = nil

local function logDebug(symbol: string, name: string, source: string)
	if DEBUG then
		print(("[Sound] %s %s (%s)"):format(symbol, name, source))
	end
end

-- Per-source volume scale applied on top of each sound's authored Volume, so a whole
-- category can be turned down without re-tuning every clip (keeps their relative mix).
-- "npc" = customer reaction/tip sounds. Lower and the 3D falloff makes them inaudible
-- from normal camera range; per-name cooldowns already stop the many-at-once pileup.
local SOURCE_VOLUME_SCALE: { [string]: number } = {
	npc = 0.8,
}

local function applySourceScale(clone: Sound, source: string?)
	local scale = source and SOURCE_VOLUME_SCALE[source]
	if scale then clone.Volume = clone.Volume * scale end
end

-- Authored-volume outliers, normalized in code so the mix is consistent without
-- editing the place file: most SoundEffects sit at 0.5, but Claim was authored at
-- 1.2 (blew everything else away) and Prize at 0.1 (the VIP fanfare was
-- inaudible). Applied to the clone BEFORE props — an explicit props.Volume from a
-- caller still wins.
local VOLUME_NORMALIZE: { [string]: number } = {
	Claim = 0.5,
	Prize = 0.6,
}
local function applyNormalize(clone: Sound, name: string)
	local v = VOLUME_NORMALIZE[name]
	if v then clone.Volume = v end
end

-- Sounds with multiple takes: a random id is chosen each play so repeats aren't
-- identical. Add new ids here as they're uploaded under the group.
local VARIANTS: { [string]: { string } } = {
	Whistle = { "135339776411761", "9120675895", "129175569741725" },
	Notification = { "136001454409424", "122293143209564" },
	MoneyLand = { "74054153559436", "9113818926", "9113820124" },
}

-- Code-defined sounds: created under SoundEffects on Init if missing, so they're
-- playable by name without authoring the Sound instance in the place file.
local DEFINED: { [string]: string } = {
	Chaching = "129022784031041", -- money collected
	MoneyLand = "74054153559436", -- a coin landing (EffectRegistry CashPickup)
	Impact = "124623492043035", -- a placed item hitting the ground (BuildFXController)
}

-- ── Helpers ──────────────────────────────────────────────────────────────────

-- Recursive find so nested SoundEffects sub-folders (Ramps/impression/…) work.
local function findSound(name: string): Sound?
	if not soundEffects then return nil end
	local inst = soundEffects:FindFirstChild(name, true)
	if inst and inst:IsA("Sound") then
		return inst :: Sound
	end
	return nil
end

-- The shared SFX SoundGroup, created on first use. Any code that spawns its own Sound
-- (EffectController, cutscenes) should route it through this so
-- the SFX toggle can mute it mid-play:  sound.SoundGroup = SFXController:GetGroup()
function SFXController:GetGroup(): SoundGroup?
	if sfxGroup and sfxGroup.Parent then return sfxGroup end
	local existing = SoundService:FindFirstChild(SFX_GROUP_NAME)
	if existing and existing:IsA("SoundGroup") then
		sfxGroup = existing
	else
		local g = Instance.new("SoundGroup")
		g.Name = SFX_GROUP_NAME
		g.Volume = 1
		g.Parent = SoundService
		sfxGroup = g
	end
	-- Reflect the current setting immediately (the group may be created after the
	-- toggle already resolved to OFF).
	sfxGroup.Volume = self:SfxEnabled() and 1 or 0
	return sfxGroup
end

-- Route a sound through the SFX group. Safe on any Sound; no-ops if the group is missing.
local function routeToGroup(sound: Sound)
	local g = SFXController:GetGroup()
	if g then pcall(function() sound.SoundGroup = g end) end
end

--[[
	THE THROTTLE — one gate, so no caller can machine-gun a sound.
	-------------------------------------------------------------------------------
	Effects fire per THING, not per sound: a cash burst rings MoneyLand on each coin
	landing, a crowd of customers all tip at once. Twelve copies of the same 0.6s clip starting inside
	400ms is not twelve sounds, it is one loud rasp — and it is the same clip, so
	they phase against each other and it reads as broken audio rather than as money.

	Three limits, all here rather than at the call sites (there are dozens, and each
	one that forgets is a regression):

	  GAP           the same NAME cannot restart faster than this. A play inside the
	                window is dropped outright, not queued — a late duplicate of a
	                sound you already heard adds nothing.
	  MAX_LIVE      how many copies of one name may be sounding at once.
	  DUCK          each copy already playing takes the next one down a notch, so a
	                burst still has texture but stacks toward one sound, not N.

	Tuned per name where a clip needs it; everything else takes the defaults, which
	only stop the true same-frame doubles.
]]
local DEFAULT_GAP = 0.06
local GAP: { [string]: number } = {
	-- The money chain. These are the ones that prompted the throttle: a collect
	-- burst is 10-20 landings, and past ~7/sec they stop being individual coins.
	MoneyLand = 0.13,
	Chaching = 0.12,
	Notification = 0.25,
	-- Deliberately short: this IS one-per-input, and swallowing one makes the input
	-- feel dropped.
	ButtonClick = 0.04,
}

local DEFAULT_MAX_LIVE = 4
local MAX_LIVE: { [string]: number } = {
	MoneyLand = 3,
	Chaching = 2,
}

-- Volume multiplier for the Nth simultaneous copy of a name (index = how many are
-- ALREADY sounding). Past the end of the list it holds at the last value.
local DUCK = { 1, 0.7, 0.5, 0.4 }

local lastPlayed: { [string]: number } = {}
local liveCount: { [string]: number } = {}

--[[
	May this play, and how loud relative to its authored volume?
	Returns (false, 0) when the play should be dropped.
]]
local function gate(name: string): (boolean, number)
	local now = os.clock()
	local gap = GAP[name] or DEFAULT_GAP
	local last = lastPlayed[name]
	if last and now - last < gap then return false, 0 end

	local live = liveCount[name] or 0
	if live >= (MAX_LIVE[name] or DEFAULT_MAX_LIVE) then return false, 0 end

	lastPlayed[name] = now
	return true, DUCK[math.min(live + 1, #DUCK)]
end

-- ── Public API ───────────────────────────────────────────────────────────────

--[[
	Play a named one-shot. Returns TRUE if a sound was actually started.

	THE RETURN VALUE AND THE TRACE EXIST BECAUSE THIS FUNCTION HAD FOUR SILENT EXITS.
	Every one of them — setting off, folder not resolved yet, name not found, bad
	argument — returned nothing and looked identical from the call site, so "I don't
	hear it" could not be told apart from "it never tried". A caller can now check, and
	SFX_TRACE prints the reason to the console.

	Leave SFX_TRACE off in a shipped build: it prints once per sound played, and the
	tap minigame plays one per tap.
]]
-- Prints a line per play, so it follows GameConfig.Debug.Sound, the same switch the F9
-- overlay's console logging uses.
local SFX_TRACE = DEBUG

local function trace(...)
	if SFX_TRACE then print("[SFX]", ...) end
end

function SFXController:Play(soundName: string, props: { Volume: number?, PlaybackSpeed: number?, MaxDistance: number? }?, source: string?): boolean
	if type(soundName) ~= "string" then
		trace("REJECT non-string sound name:", typeof(soundName))
		return false
	end

	-- Gate on the player setting (only once it's resolved).
	if sfxValue and not sfxValue.Value then
		trace("MUTED by the player's SFX setting:", soundName)
		return false
	end
	if not soundEffects then
		trace("NO SoundEffects folder resolved yet — dropping:", soundName)
		return false
	end

	local sound = findSound(soundName)
	if not sound then
		if not warned[soundName] then
			warned[soundName] = true
			warn(("[SFXController] Sound '%s' not found in SoundEffects"):format(soundName))
		end
		trace("NOT FOUND in SoundEffects:", soundName)
		return false
	end

	-- Too soon after the last one, or too many already sounding (see THE THROTTLE).
	local allowed, duck = gate(soundName)
	if not allowed then
		trace("THROTTLED:", soundName, "src=" .. tostring(source))
		return false
	end

	-- Pick a random take for multi-variant sounds before cloning.
	local variants = VARIANTS[soundName]
	if variants and #variants > 0 then
		sound.SoundId = "rbxassetid://" .. variants[math.random(#variants)]
	end

	local clone = sound:Clone()
	applyNormalize(clone, soundName)
	if props then
		if props.Volume then clone.Volume = props.Volume end
		if props.PlaybackSpeed then clone.PlaybackSpeed = props.PlaybackSpeed end
	end
	applySourceScale(clone, source)
	-- Each copy already sounding takes this one down a notch.
	clone.Volume = clone.Volume * duck
	routeToGroup(clone)
	clone.Parent = soundEffects
	clone:Play()

	-- Register for the debug overlay / console log.
	local entry: ActiveEntry = { name = soundName, source = source or "code", started = os.clock() }
	activeSfx[clone] = entry
	liveCount[soundName] = (liveCount[soundName] or 0) + 1
	logDebug("\u{25B6}", soundName, entry.source)

	-- Clean up when finished; Debris is a hard safety net if Ended never fires.
	local function unregister()
		if activeSfx[clone] then
			activeSfx[clone] = nil
			liveCount[soundName] = math.max((liveCount[soundName] or 1) - 1, 0)
			logDebug("\u{25A0}", soundName, entry.source)
		end
	end
	clone.Ended:Once(function()
		unregister()
		clone:Destroy()
	end)
	clone.Destroying:Once(unregister) -- covers the Debris path
	--[[
		AND A TIMED RELEASE, because the live count gates future plays.

		`Ended` does not fire for a clone whose asset hasn't streamed in yet — the
		trace shows those as `len=0.00` — so a sound could sit "live" until Debris
		collected it ten seconds later, and MAX_LIVE would silence that name for the
		whole ten seconds. Releasing on its own length (or a second, when the length
		is not known yet) bounds that. unregister is idempotent, so whichever of the
		three paths runs first wins and the rest are no-ops.
	]]
	local playLength = clone.TimeLength > 0
		and clone.TimeLength / math.max(clone.PlaybackSpeed, 0.1)
		or 1
	task.delay(math.clamp(playLength, 0.2, 10), unregister)
	Debris:AddItem(clone, 10)

	trace(("PLAY %s src=%s vol=%.2f speed=%.2f len=%.2f group=%s")
		:format(soundName, tostring(source), clone.Volume, clone.PlaybackSpeed, clone.TimeLength,
			clone.SoundGroup and ("%s@%.2f"):format(clone.SoundGroup.Name, clone.SoundGroup.Volume) or "none"))
	return true
end

-- Positional one-shot: the sound emits FROM `where` (a BasePart, a Model, or a
-- Vector3) so it attenuates with distance instead of playing 2D everywhere — use
-- this for world sounds like NPC reactions. Falls back to :Play (2D) if it can't
-- resolve a position. props.MaxDistance overrides the falloff range (default 70).
function SFXController:PlayAt(
	soundName: string,
	where: (BasePart | Model | Vector3)?,
	props: { Volume: number?, PlaybackSpeed: number?, MaxDistance: number? }?,
	source: string?
)
	if type(soundName) ~= "string" then return end
	if sfxValue and not sfxValue.Value then return end
	if not soundEffects then return end

	-- Resolve an emitter part. A bare Vector3 gets a throwaway anchored part.
	local emitter: BasePart? = nil
	local temp: BasePart? = nil
	if typeof(where) == "Instance" then
		if where:IsA("BasePart") then
			emitter = where
		elseif where:IsA("Model") then
			emitter = where.PrimaryPart or where:FindFirstChildWhichIsA("BasePart", true)
		end
	elseif typeof(where) == "Vector3" then
		temp = Instance.new("Part")
		temp.Name = "_SfxEmitter"
		temp.Anchored = true
		temp.CanCollide = false
		temp.CanQuery = false
		temp.CanTouch = false
		temp.Transparency = 1
		temp.Size = Vector3.one
		temp.Position = where
		temp.Parent = Workspace
		emitter = temp
	end
	if not emitter then
		-- Couldn't resolve a position → 2D so the cue isn't lost.
		return self:Play(soundName, props, source)
	end

	local sound = findSound(soundName)
	if not sound then
		if not warned[soundName] then
			warned[soundName] = true
			warn(("[SFXController] Sound '%s' not found in SoundEffects"):format(soundName))
		end
		if temp then temp:Destroy() end
		return
	end

	-- Same throttle as the 2D path: a crowd of customers all tipping at once is the
	-- other place this piles up.
	local allowed, duck = gate(soundName)
	if not allowed then
		if temp then temp:Destroy() end
		trace("THROTTLED (3D):", soundName, "src=" .. tostring(source))
		return
	end

	local variants = VARIANTS[soundName]
	if variants and #variants > 0 then
		sound.SoundId = "rbxassetid://" .. variants[math.random(#variants)]
	end

	local clone = sound:Clone()
	applyNormalize(clone, soundName)
	-- Local-ish 3D falloff so it reads as coming FROM the emitter, not everywhere.
	clone.RollOffMode = Enum.RollOffMode.InverseTapered
	clone.RollOffMinDistance = 10
	clone.RollOffMaxDistance = (props and props.MaxDistance) or 70
	if props then
		if props.Volume then clone.Volume = props.Volume end
		if props.PlaybackSpeed then clone.PlaybackSpeed = props.PlaybackSpeed end
	end
	applySourceScale(clone, source)
	clone.Volume = clone.Volume * duck
	routeToGroup(clone)
	clone.Parent = emitter
	clone:Play()

	local entry: ActiveEntry = { name = soundName, source = source or "world", started = os.clock() }
	activeSfx[clone] = entry
	liveCount[soundName] = (liveCount[soundName] or 0) + 1
	logDebug("\u{25B6}", soundName, entry.source)

	local function unregister()
		if activeSfx[clone] then
			activeSfx[clone] = nil
			liveCount[soundName] = math.max((liveCount[soundName] or 1) - 1, 0)
			logDebug("\u{25A0}", soundName, entry.source)
		end
	end
	clone.Ended:Once(function()
		unregister()
		clone:Destroy()
		if temp then temp:Destroy() end
	end)
	clone.Destroying:Once(unregister)
	-- Same timed release as the 2D path — see the note there.
	local playLength = clone.TimeLength > 0
		and clone.TimeLength / math.max(clone.PlaybackSpeed, 0.1)
		or 1
	task.delay(math.clamp(playLength, 0.2, 10), unregister)
	Debris:AddItem(clone, 10)
	if temp then Debris:AddItem(temp, 10) end
end

-- BGMusicController reports the current looping track (nil when music is off).
function SFXController:SetMusic(name: string?)
	currentMusic = name
end

-- BGMusicController reports an ambience bed turning on/off (e.g. OceanAmbience).
function SFXController:SetAmbience(name: string, on: boolean)
	if type(name) ~= "string" then return end
	activeAmbience[name] = on or nil
end

-- Snapshot of everything currently playing (handy from the command bar).
function SFXController:GetPlaying(): { sfx: { ActiveEntry }, music: string?, ambience: { string } }
	local sfx: { ActiveEntry } = {}
	for _, e in pairs(activeSfx) do
		table.insert(sfx, e)
	end
	local amb: { string } = {}
	for n in pairs(activeAmbience) do
		table.insert(amb, n)
	end
	return { sfx = sfx, music = currentMusic, ambience = amb }
end

function SFXController:SetDebug(on: boolean)
	DEBUG = on == true
end

-- Is SFX currently enabled (the player's PlayerData.Settings.SFX toggle)? Other sound
-- sources that create their OWN Sound instances (EffectController, CutsceneController)
-- must honour this so muting SFX actually silences everything, not just manager-played
-- clips. Returns true until the setting resolves (fail-audible, matching :Play).
function SFXController:SfxEnabled(): boolean
	return not sfxValue or sfxValue.Value == true
end

-- ── Debug overlay ──────────────────────────────────────────────────────────────

function SFXController:_ensureOverlay(): ScreenGui?
	if overlay and overlay.Parent then return overlay end
	local pg = player:WaitForChild("PlayerGui", 30) :: Instance?
	if not pg then return nil end

	local gui = Instance.new("ScreenGui")
	gui.Name = "SoundDebugOverlay"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 9999
	gui.Enabled = false

	local frame = Instance.new("Frame")
	frame.Name = "Panel"
	frame.AnchorPoint = Vector2.new(0, 0.5)
	frame.Position = UDim2.fromScale(0.01, 0.5)
	frame.Size = UDim2.fromOffset(280, 220)
	frame.AutomaticSize = Enum.AutomaticSize.Y
	frame.BackgroundColor3 = Color3.fromRGB(12, 12, 16)
	frame.BackgroundTransparency = 0.25
	frame.BorderSizePixel = 0
	frame.Parent = gui

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 8)
	corner.Parent = frame
	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0, 8)
	pad.PaddingBottom = UDim.new(0, 8)
	pad.PaddingLeft = UDim.new(0, 10)
	pad.PaddingRight = UDim.new(0, 10)
	pad.Parent = frame

	local label = Instance.new("TextLabel")
	label.Name = "List"
	label.BackgroundTransparency = 1
	label.Size = UDim2.new(1, 0, 1, 0)
	label.AutomaticSize = Enum.AutomaticSize.Y
	label.Font = Enum.Font.Code
	label.TextSize = 14
	label.TextColor3 = Color3.fromRGB(235, 235, 245)
	label.TextXAlignment = Enum.TextXAlignment.Left
	label.TextYAlignment = Enum.TextYAlignment.Top
	label.RichText = true
	label.Text = ""
	label.Parent = frame

	overlay = gui
	overlayLabel = label
	gui.Parent = pg
	return gui
end

-- Build the overlay text from the registries, aggregating SFX by name+source.
local function buildOverlayText(): string
	local lines = { "<b>\u{266A} SOUND DEBUG</b>  <font color='#888888'>(F9)</font>" }

	if currentMusic then
		table.insert(lines, ("<font color='#7FD4FF'>\u{266A} music:</font> %s"):format(currentMusic))
	else
		table.insert(lines, "<font color='#666666'>\u{266A} music: (off)</font>")
	end

	for name in pairs(activeAmbience) do
		table.insert(lines, ("<font color='#9AE6B4'>~ ambience:</font> %s"):format(name))
	end

	-- Aggregate one-shots by name+source so 3 ButtonClicks read as "x3".
	type Agg = { name: string, source: string, count: number }
	local agg: { [string]: Agg } = {}
	local order: { string } = {}
	for _, e in pairs(activeSfx) do
		local key = e.name .. " / " .. e.source
		local a = agg[key]
		if not a then
			a = { name = e.name, source = e.source, count = 0 }
			agg[key] = a
			table.insert(order, key)
		end
		a.count += 1
	end
	if #order == 0 then
		table.insert(lines, "<font color='#666666'>\u{25B6} sfx: (none)</font>")
	else
		for _, key in ipairs(order) do
			local a = agg[key]
			local suffix = (a.count > 1) and (" <font color='#FFD479'>x" .. a.count .. "</font>") or ""
			table.insert(lines, ("<font color='#FFB86C'>\u{25B6}</font> %s <font color='#888888'>(%s)</font>%s"):format(a.name, a.source, suffix))
		end
	end

	return table.concat(lines, "\n")
end

function SFXController:ToggleDebugOverlay()
	local gui = self:_ensureOverlay()
	if not gui then return end
	gui.Enabled = not gui.Enabled
	DEBUG = gui.Enabled -- console logging follows the overlay
	if gui.Enabled and overlayLabel then
		overlayLabel.Text = buildOverlayText()
	end
end

-- ── UI click auto-binding ──────────────────────────────────────────────────────

function SFXController:_bindButton(inst: Instance)
	if inst:IsA("GuiButton") then
		-- Guard against double-binding (e.g. a button reparented after creation).
		if inst:GetAttribute("_SfxBound") then return end
		inst:SetAttribute("_SfxBound", true)
		inst.Activated:Connect(function()
			self:Play("ButtonClick", nil, "ui-button")
		end)
	end
end

function SFXController:_bindUiSounds()
	local playerGui = player:WaitForChild("PlayerGui", 30) :: Instance?
	if not playerGui then
		warn("[SFXController] PlayerGui not found; click sounds not bound")
		return
	end
	for _, d in ipairs(playerGui:GetDescendants()) do
		self:_bindButton(d)
	end
	playerGui.DescendantAdded:Connect(function(d)
		self:_bindButton(d)
	end)
end

-- ── Lifecycle ──────────────────────────────────────────────────────────────────

function SFXController:Init()
	soundEffects = SoundService:WaitForChild("SoundEffects", 30)
	if not soundEffects then
		warn("[SFXController] SoundService.SoundEffects not found")
		return
	end
	-- Ensure code-defined sounds exist so :Play("<name>") works without authoring them.
	for name, id in pairs(DEFINED) do
		if not soundEffects:FindFirstChild(name, true) then
			local s = Instance.new("Sound")
			s.Name = name
			s.SoundId = "rbxassetid://" .. id
			s.Parent = soundEffects
		end
	end
end

function SFXController:Start()
	-- Auto-bind UI click sounds (the single owner of the click sound).
	self:_bindUiSounds()

	-- Make sure the group exists before anything plays.
	self:GetGroup()

	-- Resolve the SFX toggle once PlayerData replicates (non-blocking, never
	-- gives up — a slow load binds the toggle late instead of never).
	task.spawn(function()
		local playerData = ClientReady.GetPlayerData()
		local settingsFolder = playerData and playerData:WaitForChild("Settings", 10)
		local value = settingsFolder and settingsFolder:WaitForChild("SFX", 10)
		if value and value:IsA("BoolValue") then
			sfxValue = value
			-- Drive the group volume from the setting, so flipping it OFF silences
			-- clips that are ALREADY PLAYING (looped clips in particular).
			local function apply()
				local g = self:GetGroup()
				if g then g.Volume = value.Value and 1 or 0 end
			end
			apply()
			value:GetPropertyChangedSignal("Value"):Connect(apply)
		end
	end)

	-- F9 toggles the sound-debug overlay. Studio only — never expose it in a live server.
	if RunService:IsStudio() then
		UserInputService.InputBegan:Connect(function(input, gpe)
			if gpe then return end
			if input.KeyCode == DEBUG_KEY then
				self:ToggleDebugOverlay()
			end
		end)
	end

	-- Refresh the overlay a few times a second while it's open.
	local accum = 0
	RunService.Heartbeat:Connect(function(dt)
		if not (overlay and overlay.Enabled and overlayLabel) then return end
		accum += dt
		if accum < 0.2 then return end
		accum = 0
		overlayLabel.Text = buildOverlayText()
	end)
end

return SFXController
