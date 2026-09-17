--!nonstrict
--[[
	Playback — drives the preview animations by hand.

	Edit mode never ticks an Animator for us, so the preview drives it itself: one
	Heartbeat connection calls Animator:StepAnimations(dt) per performer and runs a tiny
	state machine (play -> ended -> hold END_HOLD -> re-loop) so the author can actually
	read the final pose instead of it snapping away.

	New on top of the old file: speed, solo, and a scrub/step transport so a clip can be
	parked on one frame while the rig is positioned.

	Layer 4: State, Rig, Stage, Bus (+ Const and Assets, both lower layers — Assets only
	for the "no AnimId authored yet, fall back to the attraction's first clip" path).
--]]

local RunService      = game:GetService("RunService")
local ContentProvider = game:GetService("ContentProvider")

local Const  = require(script.Parent.Const)
local Bus    = require(script.Parent.Bus)
local State  = require(script.Parent.State)
local Rig    = require(script.Parent.Rig)
local Assets = require(script.Parent.Assets)
local Stage  = require(script.Parent.Stage)

local Playback = {}

-- Animation clips are authored at 30fps, so a "frame" of stepping is 1/30s.
local FRAME = 1 / 30

------------------------------------------------------------------------
-- The step loop
------------------------------------------------------------------------
local function disconnectStep()
	if State.stepConn then
		State.stepConn:Disconnect()
		State.stepConn = nil
	end
end

local function stopStepping()
	disconnectStep()
	for _, p in ipairs(State.performers) do
		if p.rig and p.rig.Parent and p.startCF then Rig.poseRigAt(p.rig, p.startCF) end
	end
	State.performers = {}
end

-- Edit mode never ticks an Animator for us, so the preview drives it by hand.
local function startStepping()
	disconnectStep()
	State.stepConn = RunService.Heartbeat:Connect(function(dt)
		for _, p in ipairs(State.performers) do
			-- Always step, even while scrubbing: stepping is what applies TimePosition to
			-- the bones, so a paused clip still has to be pumped or the rig never moves.
			if p.animator and p.animator.Parent then pcall(function() p.animator:StepAnimations(dt) end) end
			local t = p.track
			if not t then continue end
			if State.scrub ~= nil then continue end -- parked on a frame; the machine is idle
			if p.phase == "play" then
				if t.Length > 0 and t.TimePosition >= t.Length - 0.02 then
					pcall(function() t:AdjustSpeed(0); t.TimePosition = t.Length end)
					p.timer = 0; p.phase = "ended"
				end
			elseif p.phase == "ended" then
				if State.loop then
					p.timer += dt
					if p.timer >= Const.END_HOLD then
						pcall(function() t.TimePosition = 0; t:AdjustSpeed(State.speed or 1); t:Play(0) end)
						p.phase = "play"
					end
				end
			end
		end
	end)
end

local function stopTracks()
	stopStepping()
	for _, t in ipairs(State.tracks) do pcall(function() t:Stop(0) end) end
	State.tracks = {}
	State.scrub = nil
end

------------------------------------------------------------------------
-- Loading performers
------------------------------------------------------------------------
local function loadTrack(rig, animId)
	local hum = rig:FindFirstChildOfClass("Humanoid")
	if not hum then Bus.log("  ! no Humanoid:", rig:GetFullName()); return nil end
	local animator = hum:FindFirstChildOfClass("Animator") or Instance.new("Animator", hum)
	local anim = Instance.new("Animation"); anim.AnimationId = animId
	pcall(function() ContentProvider:PreloadAsync({ anim }) end)
	local ok, track = pcall(function() return animator:LoadAnimation(anim) end)
	if not ok or not track then Bus.log("  ! LoadAnimation FAILED", rig.Name, animId); return nil end
	track.Looped = false; track.Priority = Enum.AnimationPriority.Action4
	pcall(function() track:Play(0); track:AdjustSpeed(State.speed or 1) end)
	table.insert(State.tracks, track)
	return track, animator
end

local function addPerformer(rig, animId, pt)
	local track, animator = loadTrack(rig, animId)
	if not track then return end
	table.insert(State.performers, {
		rig = rig, animator = animator, track = track, pt = pt,
		startCF = Rig.facingCF(rig), phase = "play", timer = 0,
	})
end

------------------------------------------------------------------------
-- Transport
------------------------------------------------------------------------
function Playback.isPlaying()
	return State.stepConn ~= nil and State.scrub == nil
end

function Playback.stop()
	stopTracks()
	Bus.refreshInspector()
end

function Playback.play()
	if not State.stagedModel then Stage.load(State.list[State.index]) end
	if not State.stagedModel then return end
	stopTracks()
	local entry = State.list[State.index]
	if not entry then return end
	local folderClips = Assets.clipsIn(Assets.findAnimFolder(State.cfg, entry.id))
	local skipped = 0
	for _, pt in ipairs(Rig.startPointsIn(State.stagedModel)) do
		-- Solo: judging a multi-performer ride one rig at a time. Everyone else is left
		-- standing in their authored pose rather than removed, so the scene still reads.
		if State.soloPt and pt ~= State.soloPt then
			skipped += 1
			continue
		end
		local rig = Stage.rigForPoint(pt)
		if rig then
			local animId
			local n = Rig.ptAnimId(pt)
			if n then animId = "rbxassetid://" .. tostring(n)
			elseif #folderClips > 0 then animId = folderClips[1].id end
			if animId then addPerformer(rig, animId, pt)
			else Bus.log(("  - %s: no anim -> skipped"):format(tostring(Rig.ptAnimName(pt)))) end
		end
	end
	startStepping()
	if State.soloPt then
		Bus.setStatus(("Playing %s SOLO (%d of %d performers, loop=%s, speed=%.2gx)"):format(
			entry.id, #State.performers, #State.performers + skipped, tostring(State.loop), State.speed or 1), "ok")
	else
		Bus.setStatus(("Playing %s (%d performer(s), loop=%s, speed=%.2gx)"):format(
			entry.id, #State.performers, tostring(State.loop), State.speed or 1), "ok")
	end
end

function Playback.setLoop(on)
	State.loop = on and true or false
	-- The old file restarted the loop so the flag takes effect on a clip already sitting
	-- in the "ended" hold.
	if State.stepConn then startStepping() end
end

-- 0.1x .. 3x. Applied live, so an author can slow a fast clip down without replaying it.
function Playback.setSpeed(s)
	local v = math.clamp(tonumber(s) or 1, 0.1, 3)
	State.speed = v
	if State.scrub == nil then
		for _, p in ipairs(State.performers) do
			-- Only clips actually running: a track parked in the end-hold is deliberately
			-- at speed 0 and must stay there until the re-loop.
			if p.phase == "play" and p.track then pcall(function() p.track:AdjustSpeed(v) end) end
		end
	end
	return v
end

-- Play only this performer (nil = everyone). Replays immediately if already running, so
-- the button reads as an instant change rather than "takes effect next Play".
function Playback.solo(pt)
	State.soloPt = pt
	if State.stepConn then
		Playback.play()
	else
		Bus.refreshInspector()
	end
end

------------------------------------------------------------------------
-- Scrubbing
--
-- Parking a clip on a specific frame is how a pose gets positioned: the author scrubs to
-- the moment the performer touches the machine, then drags the rig to line it up.
------------------------------------------------------------------------

-- Longest loaded clip — the transport is scaled to the slowest performer so a scrub of
-- 1.0 really is the end of the whole thing.
function Playback.length()
	local len = 0
	for _, p in ipairs(State.performers) do
		if p.track and p.track.Length > len then len = p.track.Length end
	end
	return len
end

function Playback.time()
	local t = 0
	for _, p in ipairs(State.performers) do
		if p.track and p.track.TimePosition > t then t = p.track.TimePosition end
	end
	return t
end

-- Seek to `alpha` (0..1) of the longest clip and PAUSE there. Requires performers to be
-- loaded, so a cold scrub plays first and then parks.
local function seekTo(seconds)
	local len = Playback.length()
	if len <= 0 then return end
	local t = math.clamp(seconds, 0, len)
	State.scrub = t / len
	for _, p in ipairs(State.performers) do
		local tr = p.track
		if tr then
			p.phase = "scrub"
			pcall(function()
				tr:AdjustSpeed(0)
				tr.TimePosition = math.clamp(t, 0, tr.Length)
			end)
		end
	end
	Bus.refreshInspector()
end

function Playback.scrub(alpha)
	if #State.performers == 0 then
		Playback.play()
		if #State.performers == 0 then
			Bus.setStatus("Nothing to scrub — no performer has a clip loaded.", "warn")
			return
		end
	end
	seekTo(math.clamp(tonumber(alpha) or 0, 0, 1) * Playback.length())
end

-- Single-frame nudge (negative steps back). Leaves playback paused, which is what makes
-- frame-accurate posing possible.
function Playback.step(frames)
	if #State.performers == 0 then
		Playback.play()
		if #State.performers == 0 then return end
	end
	local n = tonumber(frames) or 1
	seekTo(Playback.time() + n * FRAME)
end

-- Resume from a scrub at the current speed.
function Playback.resume()
	if State.scrub == nil then return end
	State.scrub = nil
	for _, p in ipairs(State.performers) do
		if p.track then
			p.phase = "play"
			p.timer = 0
			pcall(function() p.track:AdjustSpeed(State.speed or 1) end)
		end
	end
	if not State.stepConn then startStepping() end
	Bus.refreshInspector()
end

return Playback
