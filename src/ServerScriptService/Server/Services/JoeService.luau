--!strict
local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local JoeConfig = require(ReplicatedStorage.Shared.Config.JoeConfig)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local RoomGraph = require(ReplicatedStorage.Shared.Config.RoomGraph)
local StimulusKit = require(ReplicatedStorage.Shared.Util.StimulusKit)
local TimerKit = require(ReplicatedStorage.Shared.Util.TimerKit)
local Awareness = require(ServerStorage.Modules.JoeAI.Awareness)
local ControllerRegistry = require(ServerStorage.Modules.JoeAI.ControllerRegistry)
local TargetModifiers = require(ServerStorage.Modules.JoeAI.Perception.TargetModifiers)

local JoeStunnedPacket = Packet("JoeStunned")
local SuspicionUpdate = Packet("SuspicionUpdate")
local JoeHint = Packet("JoeHint")

local REACH_SLACK = GameConfig.Interaction.ReachSlack
-- Alarms and objective machinery: Joe hears these wherever he is.
local GLOBAL_NOISE = "Scripted"
local THROW_NOISE = "Throw"
local WAKE_TIMEOUT_SECONDS = 2
local SUSPICION_SEND_SECONDS = 0.15
-- Sent values are snapped to this step, so a meter holding still costs no packets.
local SUSPICION_STEP = 0.02
local LIGHT_TAG = "JoeLight"
-- Exposure is read every sight scan; stance and light only change at walking pace.
local EXPOSURE_CACHE_SECONDS = 0.25
local HUNTING_STATES = { shocked = true, chasing = true, jumpscare = true }
local BLIND_STATES = { dormant = true, carEvent = true }

local JoeService = {}

local log = Log.new("JoeService")
local controller: any = nil
local model: Model? = nil
local stunsThisRound = 0
local stunSecondsThisRound = 0
local stunsByPlayer: { [Player]: number } = {}
local immuneUntil: TimerKit.Timer? = nil
local sentSuspicion: { [Player]: number } = {}
local hinting: { [Player]: boolean } = {}
local exposureCache: { [Player]: { at: number, value: number } } = {}

-- Joe's eligible targets: in the round, and not hidden from him. A player he watched climb into
-- a spot is not concealed, so he keeps coming.
local function targetable(player: Player): boolean
	if not Loader.RoundService:IsInRound(player) then
		return false
	end
	if Loader.CatchService:IsInGrace(player) then
		return false
	end
	local HidingService = Loader.HidingService
	return not (HidingService and HidingService:IsConcealed(player))
end

local function spawnPart(): BasePart?
	local part = Loader.HouseService:JoeSpawn()
	if not part then
		log:Warn("no JoeSpawn in the house; Joe starts the round wherever he stood")
	end
	return part
end

-- Joe's senses and speed come from the stage, and his calm routine stays on its open floors.
local function applyStage(bound: any)
	bound:SetDifficulty(Loader.RoundService:GetStage().joe)
	bound:SetPlaceFilter(function(position: Vector3): boolean
		return Loader.StageService:IsOpenAt(position)
	end)
end

local function wallMul(position: Vector3): number
	local joeAt = JoeService:Position()
	local HouseService = Loader.HouseService
	if not joeAt or not HouseService then
		return 1
	end
	local noiseRoom = HouseService:RoomAt(position)
	local joeRoom = HouseService:RoomAt(joeAt)
	local hops = noiseRoom and joeRoom and RoomGraph.Hops(noiseRoom, joeRoom)
	if not hops or hops <= 1 then
		return 1
	end
	return JoeConfig.HearingPerWallMul ^ (hops - 1)
end

-- True means this grab ends the player's round, which is what tells the jumpscare to finish them.
local function onCaught(player: Player): boolean
	return Loader.CatchService:RegisterCatch(player)
end

local function lightLevelAt(position: Vector3): number
	local perception = JoeConfig.Perception
	local level = perception.DefaultLight
	local HouseService = Loader.HouseService
	local roomId = HouseService and HouseService:RoomAt(position)
	local room = roomId and HouseService:GetRoom(roomId)
	if room then
		for _, part in room.parts do
			local authored = part:GetAttribute("LightLevel")
			if type(authored) == "number" then
				level = math.clamp(authored, 0, 1)
				break
			end
		end
	end

	local unlitNear = false
	for _, light in CollectionService:GetTagged(LIGHT_TAG) do
		local radius = light:GetAttribute("Radius")
		if not light:IsA("PVInstance") or type(radius) ~= "number" then
			continue
		end
		if (light:GetPivot().Position - position).Magnitude <= radius then
			if light:GetAttribute("Lit") == true then
				return 1
			end
			unlitNear = true
		end
	end
	return if unlitNear then math.min(level, perception.UnlitLevel) else level
end

local function stanceFactor(player: Player): number
	local perception = JoeConfig.Perception
	local stance = Loader.SprintService:StanceOf(player)
	if stance == "Crouched" then
		return perception.CrouchFactor
	elseif stance == "Still" then
		return perception.StillFactor
	elseif stance == "Sprinting" then
		return perception.SprintFactor
	end
	return 1
end

local function exposureOf(player: Player): number
	local now = os.clock()
	local cached = exposureCache[player]
	if cached and now - cached.at < EXPOSURE_CACHE_SECONDS then
		return cached.value
	end
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	local value = stanceFactor(player)
	if root and root:IsA("BasePart") then
		local dark = JoeConfig.Perception.DarkFactor
		value *= dark + (1 - dark) * lightLevelAt(root.Position)
	end
	exposureCache[player] = { at = now, value = value }
	return value
end

local function suspicionOf(player: Player): number
	local bound = controller
	local perception = bound and bound.perception
	if not perception or BLIND_STATES[bound.state] or not Loader.RoundService:IsInRound(player) then
		return 0
	end
	if HUNTING_STATES[bound.state] and perception:GetTargetPlayer() == player then
		return 1
	end
	local record = perception:GetSightRecord(player)
	return if record then math.clamp(record.confidence, 0, 1) else 0
end

local function hintFor(player: Player): { [string]: any }?
	local joeAt = JoeService:Position()
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if not joeAt or not root or not root:IsA("BasePart") then
		return nil
	end
	local offset = joeAt - root.Position
	local flat = Vector3.new(offset.X, 0, offset.Z)
	local direction = if flat.Magnitude > 0.01 then flat.Unit else Vector3.zero
	local record = controller and controller.perception:GetSightRecord(player)
	return {
		distance = math.floor(offset.Magnitude + 0.5),
		dirX = direction.X,
		dirZ = direction.Z,
		visible = record ~= nil and (record.lastFraction or 0) > 0,
	}
end

local function sendSuspicion()
	for _, player in Players:GetPlayers() do
		local raw = suspicionOf(player)
		local value = math.floor(raw / SUSPICION_STEP + 0.5) * SUSPICION_STEP
		if value ~= (sentSuspicion[player] or 0) then
			sentSuspicion[player] = value
			SuspicionUpdate:FireClient(player, { value = value })
		end

		local hint = if raw >= JoeConfig.Suspicion.SuspiciousAt then hintFor(player) else nil
		if hint then
			hinting[player] = true
			JoeHint:FireClient(player, hint)
		elseif hinting[player] then
			hinting[player] = nil
			JoeHint:FireClient(player, { distance = -1 })
		end
	end
end

local function bind(joeModel: Model, bound: any)
	controller = bound
	model = joeModel
	bound:SetTargetFilter(targetable)
	bound:SetCaughtHandler(onCaught)
	bound:SetSpotChecker({
		pick = function(near: Vector3, skip: { [string]: boolean }): string?
			return Loader.HidingService:PickSpotToCheck(near, skip)
		end,
		stand = function(spotId: string): (Vector3?, Vector3?, Vector3?)
			return Loader.HidingService:CheckStand(spotId)
		end,
		check = function(spotId: string, keepGoing: () -> boolean)
			Loader.HidingService:CheckSpot(spotId, keepGoing)
		end,
	})
	if Loader.RoundService:GetPhase() == "Active" then
		applyStage(bound)
		bound:Wake(spawnPart())
	else
		bound:Sleep()
	end
end

function JoeService:Model(): Model?
	return model
end

function JoeService:Controller(): any
	return controller
end

function JoeService:Position(): Vector3?
	local rig = model
	local root = rig and rig:FindFirstChild("HumanoidRootPart")
	return if root and root:IsA("BasePart") then root.Position else nil
end

-- Every stun goes through here so the per-round, per-player and immunity caps hold no matter
-- which system caused it. `from` is where the stunning player stood; nil skips the reach check.
function JoeService:Stun(player: Player?, cause: GameEvents.StunCause, from: Vector3?): (boolean, string?)
	if not controller or Loader.RoundService:GetPhase() ~= "Active" then
		return false, "NoJoe"
	end
	if immuneUntil and not TimerKit.IsDone(immuneUntil) then
		return false, "Immune"
	end
	if stunsThisRound >= JoeConfig.Stun.MaxPerRound then
		return false, "RoundCap"
	end
	local disabledLeft = JoeConfig.Stun.MaxDisabledSecondsPerRound - stunSecondsThisRound
	if disabledLeft <= 0 then
		return false, "DisabledCap"
	end
	if player and (stunsByPlayer[player] or 0) >= JoeConfig.Stun.MaxPerPlayer then
		return false, "PlayerCap"
	end
	local position: Vector3? = self:Position()
	if from and (not position or (position - from).Magnitude > GameConfig.Interaction.Reach + REACH_SLACK) then
		return false, "OutOfReach"
	end

	local seconds = JoeConfig.Stun[cause]
	if type(seconds) ~= "number" then
		return false, "Busy"
	end
	local stun = JoeConfig.Stun
	seconds *= math.max(stun.DiminishFactor ^ stunsThisRound, stun.DiminishFloor)
	local attackerAt: Vector3? = from
	if player then
		seconds *= Loader.ClassService:Perk(player, "StunDurationMul")
		local root = player.Character and player.Character:FindFirstChild("HumanoidRootPart")
		if not attackerAt and root and root:IsA("BasePart") then
			attackerAt = root.Position
		end
	end
	seconds = math.min(seconds, disabledLeft)
	if not controller:Stun(seconds, player, attackerAt) then
		return false, "Busy"
	end

	stunsThisRound += 1
	stunSecondsThisRound += seconds
	if player then
		stunsByPlayer[player] = (stunsByPlayer[player] or 0) + 1
	end
	immuneUntil = TimerKit.Start(seconds + JoeConfig.Stun.ImmunitySeconds)
	GameEvents.JoeStunned:Fire(player, cause, seconds)
	JoeStunnedPacket:Fire({ seconds = seconds, cause = cause })
	log:Info("Joe stunned for %.1fs by %s (%s)", seconds, if player then player.Name else "the house", cause)
	return true, nil
end

-- Sends Joe straight to a hiding spot to check it, bringing him over when he is far away. Outside
-- a round he is asleep, so he is woken for the check and put back to sleep after it. Yields until
-- he has been sent; the check itself runs in his own state loop.
function JoeService:SendToCheck(spotId: string): (boolean, string?)
	local bound = controller
	if not bound then
		return false, "NoJoe"
	end
	local roundActive = Loader.RoundService:GetPhase() == "Active"
	if bound.state == "dormant" then
		bound:Wake(nil)
		local deadline = os.clock() + WAKE_TIMEOUT_SECONDS
		while bound.state == "dormant" and os.clock() < deadline do
			task.wait(0.1)
		end
	end
	if not bound:CheckSpot(spotId, true) then
		return false, "Busy (" .. tostring(bound.state) .. ")"
	end
	if not roundActive then
		task.spawn(function()
			while bound.state == "checkingSpot" do
				task.wait(0.25)
			end
			if Loader.RoundService:GetPhase() ~= "Active" and bound.state ~= "dormant" then
				bound:Sleep()
			end
		end)
	end
	return true, nil
end

-- Whether Joe is actively after someone, which is what decides if he saw a player hide.
function JoeService:IsHunting(): boolean
	return controller ~= nil and controller.state == "chasing"
end

function JoeService:Init() end

function JoeService:Start()
	GameEvents.NoiseEmitted:Connect(function(player: Player?, kind: string, position: Vector3, loudness: number)
		-- Only the round's players can draw Joe; the tutorial's noises belong to its own puppet.
		if player and Loader.RoundService:IsInRound(player) then
			local ClassService = Loader.ClassService
			local isGlobal = kind == GLOBAL_NOISE
			local strength = StimulusKit.Strength(kind, loudness) * ClassService:Perk(player, "NoiseMul")
			if not isGlobal then
				strength *= wallMul(position)
			end
			local linger = nil
			if kind == THROW_NOISE then
				strength *= ClassService:Perk(player, "ThrowNoiseMul")
				linger = ClassService:Perk(player, "DistractLingerMul")
			end
			Awareness.ReportNoise(player, position, strength, kind == GLOBAL_NOISE, linger, kind)
		end
	end)

	GameEvents.RoundStarted:Connect(function()
		stunsThisRound = 0
		stunSecondsThisRound = 0
		table.clear(stunsByPlayer)
		immuneUntil = nil
		if controller then
			applyStage(controller)
			controller:Wake(spawnPart())
		end
	end)
	GameEvents.RoundEnded:Connect(function()
		if controller then
			controller:Sleep()
		end
	end)
	Players.PlayerRemoving:Connect(function(player)
		stunsByPlayer[player] = nil
		sentSuspicion[player] = nil
		hinting[player] = nil
		exposureCache[player] = nil
	end)
	TargetModifiers.SetExposure(exposureOf)
	task.spawn(function()
		while true do
			task.wait(SUSPICION_SEND_SECONDS)
			local ok, problem = xpcall(sendSuspicion, debug.traceback)
			if not ok then
				log:Warn("suspicion send failed: %s", tostring(problem))
			end
		end
	end)
	ControllerRegistry.Observe(bind)
end

return JoeService
