--!strict
--[[
	EffectController (client) — ported onto the ModuleLoader framework (NOT Knit).
	-------------------------------------------------------------------------
	Local VFX/SFX renderer driven by ReplicatedStorage.Shared.EffectRegistry:
		* 3D positional sounds (and 2D UI sounds)
		* runtime particle bursts + multi-color confetti (no texture uploads)
		* trauma-based camera shake with distance falloff

	It also auto-binds a click sound to every GUI button (current + future), so
	the whole HUD/Store/Decor UI feels responsive with zero per-button work.

	PUBLIC API (callable via Loader.EffectController):
		:Play(effectId, cfOrPosition, params?)   -- full registry effect by id
		:PlaySound(soundKey, cfOrPosition?)      -- single sound preset

	cfOrPosition may be a CFrame or a Vector3 (or nil for 2D/no-position effects).

	NOTE: there is no server -> client Effect trigger packet yet. This controller
	only exposes the local :Play API + UI sounds. (See report: a server "Effect"
	packet would be needed to trigger these remotely — NOT added to PacketSync.)
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")
local Workspace = game:GetService("Workspace")
local RunService = game:GetService("RunService")
local Debris = game:GetService("Debris")
local Players = game:GetService("Players")

local EffectRegistry = require(ReplicatedStorage.Shared.EffectRegistry)
local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)

type Params = { [string]: any }

local EffectController = {}

-- ── Camera shake (trauma model) ──────────────────────────────────────────────
local trauma = 0          -- 0..1, decays every frame
local MAX_OFFSET = 1.2    -- studs
local MAX_TILT = 0.05     -- radians

local function addTrauma(amount: number)
	trauma = math.clamp(trauma + amount, 0, 1)
end

-- ── Helpers ──────────────────────────────────────────────────────────────────

-- Normalize a CFrame | Vector3 | nil into a CFrame? for positioning.
local function toCFrame(cfOrPosition: any): CFrame?
	if typeof(cfOrPosition) == "CFrame" then
		return cfOrPosition
	elseif typeof(cfOrPosition) == "Vector3" then
		return CFrame.new(cfOrPosition)
	end
	return nil
end

local function rand(range: { number }?, default: number): number
	if range then
		return range[1] + math.random() * (range[2] - range[1])
	end
	return default
end

local function makeEmitterPart(cf: CFrame): Part
	local part = Instance.new("Part")
	part.Anchored = true
	part.CanCollide = false
	part.CanQuery = false
	part.CanTouch = false
	part.Transparency = 1
	part.Size = Vector3.new(0.2, 0.2, 0.2)
	part.CFrame = cf
	part.Parent = Workspace
	return part
end

local function playSound(soundKey: string?, cf: CFrame?)
	if not soundKey then return end
	local preset = EffectRegistry.Sounds[soundKey]
	if not preset then return end
	if not preset.SoundId or preset.SoundId == 0 then
		-- No authored asset id. If the preset names a `Library` sound, play THAT
		-- from the game's own SoundService.SoundEffects via SFXController (which
		-- also owns the player's SFX mute) — so effects aren't silently waiting
		-- on marketplace ids. No Library either -> stay silent, no error.
		local lib = preset.Library
		if not lib then return end
		local sfx = Loader.SFXController
		if not sfx then return end
		local props = { Volume = preset.Volume }
		if cf and typeof(sfx.PlayAt) == "function" then
			pcall(function() sfx:PlayAt(lib, cf.Position, props) end)
		elseif typeof(sfx.Play) == "function" then
			pcall(function() sfx:Play(lib, props) end)
		end
		return
	end

	-- Honour the player's SFX mute (these Sounds are created here, not via SFXController,
	-- so they'd otherwise ignore the setting). Fail-audible until the manager resolves.
	local sfx = Loader.SFXController
	if sfx and typeof(sfx.SfxEnabled) == "function" and not sfx:SfxEnabled() then
		return
	end

	local sound = Instance.new("Sound")
	sound.SoundId = "rbxassetid://" .. tostring(preset.SoundId)
	sound.Volume = preset.Volume or 0.5
	sound.PlaybackSpeed = rand(preset.PitchRange, 1)
	-- Route through the shared SFX group so a mute mid-playback lands here too (the check
	-- above only gates the START of a clip).
	if sfx and typeof(sfx.GetGroup) == "function" then
		pcall(function() sound.SoundGroup = sfx:GetGroup() end)
	end
	-- Destroy promptly when it finishes instead of lingering the full Debris window.
	sound.Ended:Once(function() sound:Destroy() end)

	if cf then
		-- 3D positional: parent to a tiny temp part.
		sound.RollOffMaxDistance = preset.RollOffMax or 80
		sound.RollOffMode = Enum.RollOffMode.InverseTapered
		local part = makeEmitterPart(cf)
		sound.Parent = part
		sound:Play()
		Debris:AddItem(part, 6)
	else
		-- 2D UI sound.
		sound.Parent = SoundService
		sound:Play()
		Debris:AddItem(sound, 6)
	end
end

local function playBurst(burst: any, cf: CFrame, params: Params?)
	local color: Color3
	if params and params.color then
		color = params.color
	else
		color = EffectRegistry.RarityColors[burst.rarity] or Color3.new(1, 1, 1)
	end
	local count = (params and params.count) or burst.count or 30
	local speed = burst.speed or 16
	local spread = burst.spread or 6

	local part = makeEmitterPart(cf)
	local emitter = Instance.new("ParticleEmitter")
	emitter.Texture = EffectRegistry.DefaultParticleTexture
	emitter.Color = ColorSequence.new(color)
	emitter.Lifetime = NumberRange.new(0.5, 0.9)
	emitter.Speed = NumberRange.new(speed * 0.6, speed)
	emitter.SpreadAngle = Vector2.new(spread * 6, spread * 6)
	emitter.Rotation = NumberRange.new(0, 360)
	emitter.RotSpeed = NumberRange.new(-200, 200)
	emitter.Acceleration = Vector3.new(0, -30, 0)
	emitter.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.8),
		NumberSequenceKeypoint.new(0.2, 0.5),
		NumberSequenceKeypoint.new(1, 0),
	})
	emitter.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0),
		NumberSequenceKeypoint.new(1, 1),
	})
	emitter.Rate = 0
	emitter.Parent = part
	emitter:Emit(count)
	Debris:AddItem(part, 1.2)
end

local CONFETTI_COLORS = ColorSequence.new({
	ColorSequenceKeypoint.new(0.0, Color3.fromRGB(255, 70, 70)),
	ColorSequenceKeypoint.new(0.25, Color3.fromRGB(255, 200, 40)),
	ColorSequenceKeypoint.new(0.5, Color3.fromRGB(80, 200, 120)),
	ColorSequenceKeypoint.new(0.75, Color3.fromRGB(70, 130, 255)),
	ColorSequenceKeypoint.new(1.0, Color3.fromRGB(200, 90, 240)),
})

local function playConfetti(confetti: any, cf: CFrame, params: Params?)
	local count = (params and params.count) or confetti.count or 120
	local speed = confetti.speed or 26
	local spread = confetti.spread or 16

	local part = makeEmitterPart(cf)
	local emitter = Instance.new("ParticleEmitter")
	emitter.Texture = EffectRegistry.DefaultParticleTexture
	emitter.Color = CONFETTI_COLORS
	emitter.Lifetime = NumberRange.new(1.2, 2.2)
	emitter.Speed = NumberRange.new(speed * 0.5, speed)
	emitter.SpreadAngle = Vector2.new(spread * 8, spread * 8)
	emitter.Rotation = NumberRange.new(0, 360)
	emitter.RotSpeed = NumberRange.new(-300, 300)
	emitter.Acceleration = Vector3.new(0, -22, 0)
	emitter.Drag = 2
	emitter.Size = NumberSequence.new(0.55)
	emitter.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0),
		NumberSequenceKeypoint.new(0.8, 0),
		NumberSequenceKeypoint.new(1, 1),
	})
	emitter.Rate = 0
	emitter.Parent = part
	emitter:Emit(count)
	Debris:AddItem(part, 3)
end

local function applyShake(shake: any, cf: CFrame)
	local camera = Workspace.CurrentCamera
	if not camera then return end
	local radius = shake.radius or 80
	local dist = (camera.CFrame.Position - cf.Position).Magnitude
	if dist > radius then return end
	local falloff = 1 - (dist / radius)
	addTrauma((shake.magnitude or 0.5) * falloff)
end

-- ── Public API ───────────────────────────────────────────────────────────────

-- Play a single named sound preset (2D unless a position is given).
function EffectController:PlaySound(soundKey: string, cfOrPosition: any?)
	playSound(soundKey, toCFrame(cfOrPosition))
end

-- Play a full registry effect (sound + burst + confetti + shake).
function EffectController:Play(effectId: string, cfOrPosition: any?, params: Params?)
	local effect = EffectRegistry.Effects[effectId]
	if not effect then
		warn(("[EffectController] Unknown effect '%s'"):format(tostring(effectId)))
		return
	end

	local cf = toCFrame(cfOrPosition)

	if effect.Sound then
		playSound(effect.Sound, cf)
	end
	-- Burst/confetti/shake need a world position; fall back to the camera focus.
	local worldCf = cf
	if not worldCf and (effect.Burst or effect.Confetti or effect.Shake) then
		local camera = Workspace.CurrentCamera
		worldCf = camera and (camera.CFrame * CFrame.new(0, 0, -12)) or CFrame.new()
	end
	if effect.Burst and worldCf then
		playBurst(effect.Burst, worldCf, params)
	end
	if effect.Confetti and worldCf then
		playConfetti(effect.Confetti, worldCf, params)
	end
	if effect.Shake and worldCf then
		applyShake(effect.Shake, worldCf)
	end
end

-- ── UI click SFX auto-binding ────────────────────────────────────────────────

local function bindButton(inst: Instance)
	if inst:IsA("GuiButton") then
		inst.Activated:Connect(function()
			playSound("UIClick", nil)
		end)
	end
end

function EffectController:_bindUiSounds()
	local player = Players.LocalPlayer
	local playerGui = player:WaitForChild("PlayerGui", 30) :: Instance?
	if not playerGui then return end
	for _, d in ipairs(playerGui:GetDescendants()) do
		bindButton(d)
	end
	playerGui.DescendantAdded:Connect(bindButton)
end

-- ── Lifecycle ────────────────────────────────────────────────────────────────

function EffectController:Init()
	-- Camera shake driver.
	RunService.RenderStepped:Connect(function(dt)
		if trauma <= 0 then return end
		trauma = math.max(0, trauma - dt * 1.6)
		local camera = Workspace.CurrentCamera
		if not camera then return end
		local shake = trauma * trauma
		local offset = CFrame.new(
			(math.random() * 2 - 1) * MAX_OFFSET * shake,
			(math.random() * 2 - 1) * MAX_OFFSET * shake,
			0
		) * CFrame.Angles(
			(math.random() * 2 - 1) * MAX_TILT * shake,
			(math.random() * 2 - 1) * MAX_TILT * shake,
			(math.random() * 2 - 1) * MAX_TILT * shake
		)
		camera.CFrame = camera.CFrame * offset
	end)
end

function EffectController:Start()
	self:_bindUiSounds()

	-- Render effects the server fires via EffectService:PlayAt / :PlayFor.
	local PlayEffectPacket = Packet("PlayEffect")
	PlayEffectPacket.OnClientEvent:Connect(function(data)
		if type(data) ~= "table" then return end
		local id = data.id
		if type(id) ~= "string" then return end
		self:Play(id, data.pos)
	end)
end

return EffectController
