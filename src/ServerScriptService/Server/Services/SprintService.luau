--!strict
-- Sprinting and crouching. There is no stamina resource: the cost of running is hunger, which drains faster on
-- its own because HungerService scales drain by the character's real speed.
--
-- This service is the ONLY writer of a player's Humanoid.WalkSpeed. Sprinting and starving both
-- want that property, so they are resolved in one place (_speedFor) instead of racing each other;
-- HungerService owns the starving flag and asks for a Refresh when it flips.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local JoeConfig = require(ReplicatedStorage.Shared.Config.JoeConfig)
local Log = require(ReplicatedStorage.Shared.Util.Log)

local SprintIntent = Packet("SprintIntent")
local CrouchIntent = Packet("CrouchIntent")

local MIN_INTENT_GAP = 0.05
local CROUCH_ATTRIBUTE = "Crouching"

export type Stance = "Still" | "Walking" | "Sprinting" | "Crouched"

local SprintService = {}

local log = Log.new("SprintService")
local sprinting: { [Player]: boolean } = {}
local crouching: { [Player]: boolean } = {}
local lastIntentAt: { [Player]: number } = {}
local lastCrouchIntentAt: { [Player]: number } = {}
local stepClock = 0

local function humanoidOf(player: Player): Humanoid?
	local character = player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	return if humanoid and humanoid:IsA("Humanoid") and humanoid.Health > 0 then humanoid else nil
end

local function isStarving(player: Player): boolean
	local HungerService = Loader.HungerService
	return HungerService ~= nil and HungerService:IsStarving(player) == true
end

function SprintService:IsSprinting(player: Player): boolean
	return sprinting[player] == true
end

function SprintService:CanSprint(player: Player): boolean
	return not isStarving(player)
end

function SprintService:IsCrouching(player: Player): boolean
	return crouching[player] == true
end

function SprintService:StanceOf(player: Player): Stance
	local humanoid = humanoidOf(player)
	local root = humanoid and humanoid.RootPart
	if crouching[player] then
		return "Crouched"
	end
	if not root then
		return "Still"
	end
	local velocity = root.AssemblyLinearVelocity
	if Vector3.new(velocity.X, 0, velocity.Z).Magnitude < JoeConfig.Perception.StillSpeed then
		return "Still"
	end
	return if sprinting[player] then "Sprinting" else "Walking"
end

function SprintService:_speedFor(player: Player): number
	local movement = GameConfig.Movement
	local ClassService = Loader.ClassService
	local walkMul = if ClassService then ClassService:Perk(player, "WalkSpeedMul") else 1
	if crouching[player] then
		return movement.PlayerCrouchSpeed * walkMul
	end
	if isStarving(player) then
		return movement.PlayerWalkSpeed * GameConfig.Hunger.StarvingWalkSpeedMultiplier
	end
	local walk = movement.PlayerWalkSpeed * walkMul
	if sprinting[player] then
		return movement.PlayerSprintSpeed * (if ClassService then ClassService:Perk(player, "SprintSpeedMul") else 1)
	end
	return walk
end

-- Called by HungerService when the starving flag flips, and on every respawn: a fresh character
-- comes back at the stock WalkSpeed with no memory of the penalty it was under.
function SprintService:Refresh(player: Player)
	local humanoid = humanoidOf(player)
	if humanoid then
		humanoid.WalkSpeed = self:_speedFor(player)
	end
end

function SprintService:_set(player: Player, wants: boolean)
	local allowed = wants and self:CanSprint(player)
	if allowed == (sprinting[player] == true) then
		return
	end
	sprinting[player] = allowed
	if allowed then
		self:_setCrouch(player, false)
	end
	self:Refresh(player)
end

function SprintService:_setCrouch(player: Player, wants: boolean)
	if wants == (crouching[player] == true) then
		return
	end
	crouching[player] = wants
	if wants then
		sprinting[player] = false
	end
	local character = player.Character
	if character then
		character:SetAttribute(CROUCH_ATTRIBUTE, wants)
	end
	self:Refresh(player)
end

-- Walking and sprinting are heard; crouching and standing still are silent.
local function emitSteps()
	for _, player in Players:GetPlayers() do
		if not Loader.RoundService:IsInRound(player) then
			continue
		end
		local stance = SprintService:StanceOf(player)
		local kind = if stance == "Sprinting" then "Sprint" elseif stance == "Walking" then "Footstep" else nil
		local humanoid = humanoidOf(player)
		local root = humanoid and humanoid.RootPart
		if kind and root and humanoid.FloorMaterial ~= Enum.Material.Air then
			GameEvents.NoiseEmitted:Fire(player, kind :: any, root.Position, JoeConfig.Hearing[kind].loudness)
		end
	end
end

function SprintService:Stop(player: Player)
	self:_set(player, false)
end

function SprintService:Init() end

function SprintService:Start()
	-- Not behind PacketGuard: a dropped sprint release would leave the player sprinting with no
	-- way to stop. Validated and rate-limited here instead.
	SprintIntent.OnServerEvent:Connect(function(player: Player, data: any)
		if type(data) ~= "table" or type(data.sprinting) ~= "boolean" then
			return
		end
		local now = os.clock()
		if now - (lastIntentAt[player] or 0) < MIN_INTENT_GAP then
			return
		end
		lastIntentAt[player] = now
		self:_set(player, data.sprinting)
	end)

	CrouchIntent.OnServerEvent:Connect(function(player: Player, data: any)
		if type(data) ~= "table" or type(data.crouching) ~= "boolean" then
			return
		end
		local now = os.clock()
		if now - (lastCrouchIntentAt[player] or 0) < MIN_INTENT_GAP then
			return
		end
		lastCrouchIntentAt[player] = now
		self:_setCrouch(player, data.crouching and humanoidOf(player) ~= nil)
	end)

	RunService.Heartbeat:Connect(function(delta: number)
		stepClock += delta
		if stepClock < JoeConfig.Stimulus.StepSeconds then
			return
		end
		stepClock = 0
		local ok, problem = pcall(emitSteps)
		if not ok then
			log:Warn("footstep noise failed: %s", tostring(problem))
		end
	end)

	local function watch(player: Player)
		local function onCharacter(character: Model)
			sprinting[player] = false
			crouching[player] = false
			character:SetAttribute(CROUCH_ATTRIBUTE, false)
			local humanoid = character:WaitForChild("Humanoid", 10)
			if humanoid and humanoid:IsA("Humanoid") then
				humanoid.Died:Connect(function()
					self:Stop(player)
					self:_setCrouch(player, false)
				end)
			end
			self:Refresh(player)
		end

		player.CharacterAdded:Connect(onCharacter)
		if player.Character then
			task.spawn(onCharacter, player.Character)
		end
	end

	-- Ignite can land after a player is already in, so PlayerAdded alone would miss them.
	for _, player in Players:GetPlayers() do
		watch(player)
	end
	Players.PlayerAdded:Connect(watch)

	Players.PlayerRemoving:Connect(function(player)
		sprinting[player] = nil
		crouching[player] = nil
		lastIntentAt[player] = nil
		lastCrouchIntentAt[player] = nil
	end)

	log:Debug("sprint speed %d, walk %d", GameConfig.Movement.PlayerSprintSpeed, GameConfig.Movement.PlayerWalkSpeed)
end

return SprintService
