--!strict
--[[
	CharacterAnimsController (client) — ModuleLoader framework.
	-----------------------------------------------------------
	Puts the custom locomotion set from `Shared/Config/CharacterAnims` on the PLAYER's
	character, instead of the stock Roblox avatar set.

	HOW THE OVERRIDE WORKS
	  The place authors no `Animate` script anywhere (checked: zero in the DataModel) and
	  StarterCharacterScripts is empty, so Roblox injects its own default `Animate`
	  LocalScript into every character at spawn. That script reads its animation ids ONCE
	  at startup, out of the Animation instances parented under it:

	      Animate.idle.Animation1 / .Animation2
	      Animate.walk.WalkAnim
	      Animate.run.RunAnim
	      Animate.jump.JumpAnim

	  So the sequence is: wait for Animate to exist, rewrite those AnimationIds, then
	  force the script to re-read them. Toggling `Disabled` is what does the re-read —
	  editing the ids alone changes nothing, because the tracks were already loaded and
	  cached against the old ids.

	  Only idle/walk/run/jump are ours. fall / climb / swim / sit / tool poses stay stock
	  — there is no published custom take for them, and a half-replaced set looks worse
	  than a consistent stock one.

	⚠️ R15 ONLY. Every clip in CharacterAnims is R15 (see memory rig-types-r6-r15); on an
	R6 character the ids simply refuse to load and the character falls back to stock,
	which is why this fails soft rather than erroring.

	⚠️ WalkSlow is NOT used here. The stock Animate state machine has no "slow walk"
	state — it crossfades walk->run on speed alone — so WalkSlow stays an NPC-only clip.

	Nothing is networked: animation ids are replicated off the Animation instances by the
	engine, so patching them on the client is seen by everyone.

	PLAYBACK SPEED
	  The stock Animate script does not play the locomotion clip at its authored pace —
	  it scales the track by `humanoid speed / 16`. At the park's PlayerWalkSpeed of 48
	  that is a permanent 3x, which makes the walk/run read as sped-up and twitchy.

	  So the ids are only half the job: we also cap what Animate asks for, at
	  GameConfig.Movement.PlayerAnimMaxSpeed. The cap is applied by re-issuing
	  AdjustSpeed on the track AFTER Animate has set it — Animate caches its last
	  requested speed and only re-applies on a state change, so a clamped track stays
	  clamped instead of the two fighting each frame.

	  Only walk/run are watched: idle, jump, fall and the rest are never speed-scaled.
--]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local CharacterAnims = require(ReplicatedStorage.Shared.Config.CharacterAnims)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)

local player = Players.LocalPlayer

local MAX_ANIM_SPEED: number = (GameConfig.Movement and GameConfig.Movement.PlayerAnimMaxSpeed) or 1.4

-- Ids whose playback Animate scales with movement speed. Run variants are included
-- defensively: the player is handed the canonical take today, but a future variant
-- picker must not slip past the clamp.
local LOCO_IDS: { [string]: boolean } = {}
do
	local ids = { CharacterAnims.Walk, CharacterAnims.WalkSlow, CharacterAnims.Run }
	for _, id in ipairs(CharacterAnims.RunVariants or {}) do
		table.insert(ids, id)
	end
	for _, id in ipairs(ids) do
		if type(id) == "string" and id ~= "" then LOCO_IDS[id] = true end
	end
end

-- Tracks currently playing that we are holding down to MAX_ANIM_SPEED.
local watched: { [AnimationTrack]: true } = {}

local function clampWatched()
	for track in pairs(watched) do
		if not track.IsPlaying then
			watched[track] = nil
		elseif track.Speed > MAX_ANIM_SPEED then
			track:AdjustSpeed(MAX_ANIM_SPEED)
		end
	end
end

-- One Heartbeat for the whole session; the table is empty (and this is a no-op) whenever
-- the player is standing still.
RunService.Heartbeat:Connect(clampWatched)

local function watchAnimator(character: Model)
	local humanoid = character:FindFirstChildOfClass("Humanoid") or character:WaitForChild("Humanoid", 10)
	if not (humanoid and humanoid:IsA("Humanoid")) then return end
	local animator = humanoid:FindFirstChildOfClass("Animator") or humanoid:WaitForChild("Animator", 10)
	if not (animator and animator:IsA("Animator")) then return end

	animator.AnimationPlayed:Connect(function(track)
		local anim = track.Animation
		if not (anim and LOCO_IDS[anim.AnimationId]) then return end
		-- Animate calls Play() and THEN AdjustSpeed(), so clamping here would be
		-- overwritten. Heartbeat picks it up on the next frame instead.
		watched[track] = true
		track.Stopped:Connect(function()
			watched[track] = nil
		end)
	end)
end

-- group name under Animate -> { Animation child name -> id }
-- Idle has two takes in the stock script (Animation1 is the common one, Animation2 the
-- occasional "bored" variant); both get the custom idle so it never flickers back to a
-- stock pose while standing still.
local function animMap(): { [string]: { [string]: string } }
	return {
		idle = { Animation1 = CharacterAnims.Idle, Animation2 = CharacterAnims.Idle },
		walk = { WalkAnim = CharacterAnims.Walk },
		-- CharacterAnims.RunFor(seed) would hand out Run/Run2/Run3 deterministically —
		-- that is for CROWDS. The player gets the canonical take.
		run  = { RunAnim = CharacterAnims.Run },
		jump = { JumpAnim = CharacterAnims.Jump },
	}
end

local function applyTo(character: Model)
	local animate = character:FindFirstChild("Animate")
	if not animate then
		-- Roblox parents Animate a frame or two after the character itself.
		animate = character:WaitForChild("Animate", 10)
	end
	if not (animate and animate:IsA("LuaSourceContainer")) then
		warn("[CharacterAnimsController] no Animate script on the character; custom locomotion not applied")
		return
	end

	local changed = 0
	for groupName, clips in pairs(animMap()) do
		local group = animate:FindFirstChild(groupName)
		if group then
			for childName, id in pairs(clips) do
				local anim = group:FindFirstChild(childName)
				if anim and anim:IsA("Animation") and id and id ~= "" then
					if anim.AnimationId ~= id then
						anim.AnimationId = id
						changed += 1
					end
				end
			end
		end
	end

	if changed == 0 then return end

	-- Force the reload. The stock Animate caches its AnimationTracks at startup, so
	-- without this the character keeps playing whatever it loaded first.
	pcall(function()
		(animate :: any).Disabled = true
		task.defer(function()
			if animate.Parent then (animate :: any).Disabled = false end
		end)
	end)
end

local CharacterAnimsController = {}

function CharacterAnimsController:Init() end

function CharacterAnimsController:Start()
	-- Every spawn, not just the first: respawning gets a fresh character with a fresh
	-- stock Animate, so the patch has to be re-applied each time.
	player.CharacterAdded:Connect(function(character)
		table.clear(watched)
		task.spawn(watchAnimator, character)
		task.spawn(applyTo, character)
	end)
	if player.Character then
		task.spawn(watchAnimator, player.Character)
		task.spawn(applyTo, player.Character)
	end
end

return CharacterAnimsController
