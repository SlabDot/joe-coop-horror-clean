--!strict
-- Per-round stamina and the sprint it pays for. Match state, never saved.
--
-- This service is the ONLY writer of a player's Humanoid.WalkSpeed. Starving, exhaustion and
-- sprinting all want the same property, so they are resolved in one place (_speedFor) instead
-- of racing each other; HungerService owns the starving flag and asks for a Refresh.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local ServerScriptService = game:GetService("ServerScriptService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local PacketGuard = require(ServerScriptService.Modules.PacketGuard)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local Log = require(ReplicatedStorage.Shared.Util.Log)

local StaminaState = Packet("StaminaState")
local SprintIntent = Packet("SprintIntent")
local RequestStaminaState = Packet("RequestStaminaState")

local MIN_INTENT_GAP = 0.05

type Entry = {
	value: number,
	sprinting: boolean,
	lastSprintAt: number,
	exhaustedUntil: number,
	lastIntentAt: number,
}

local StaminaService = {}

local log = Log.new("StaminaService")
local entries: { [Player]: Entry } = {}
local lastSent: { [Player]: string } = {}

local function config()
	return GameConfig.Stamina
end

local function entryOf(player: Player): Entry
	local entry = entries[player]
	if not entry then
		entry = {
			value = config().Max,
			sprinting = false,
			lastSprintAt = 0,
			exhaustedUntil = 0,
			lastIntentAt = 0,
		}
		entries[player] = entry
	end
	return entry
end

local function humanoidOf(player: Player): Humanoid?
	local character = player.Character
	local humanoid = character and character:FindFirstChildOfClass("Humanoid")
	return if humanoid and humanoid:IsA("Humanoid") and humanoid.Health > 0 then humanoid else nil
end

local function isStarving(player: Player): boolean
	local HungerService = Loader.HungerService
	return HungerService ~= nil and HungerService:IsStarving(player) == true
end

function StaminaService:Get(player: Player): number
	return entryOf(player).value
end

function StaminaService:IsSprinting(player: Player): boolean
	return entryOf(player).sprinting
end

function StaminaService:IsExhausted(player: Player): boolean
	return os.clock() < entryOf(player).exhaustedUntil
end

-- Starting a sprint costs more than keeping one: SprintUnlockAt stops a player kicking off on
-- fumes and stalling mid-corridor, while an ongoing sprint runs until the bar is actually empty.
function StaminaService:CanSprint(player: Player): boolean
	if isStarving(player) or self:IsExhausted(player) then
		return false
	end
	return entryOf(player).value >= config().SprintUnlockAt
end

function StaminaService:_speedFor(player: Player): number
	local movement = GameConfig.Movement
	if isStarving(player) then
		return movement.PlayerWalkSpeed * GameConfig.Hunger.StarvingWalkSpeedMultiplier
	end
	if self:IsExhausted(player) then
		return config().ExhaustedSpeed
	end
	if entryOf(player).sprinting then
		return movement.PlayerSprintSpeed
	end
	return movement.PlayerWalkSpeed
end

-- Called by HungerService when the starving flag flips, and on every respawn: a fresh character
-- comes back at the stock WalkSpeed with no memory of the penalty it was under.
function StaminaService:Refresh(player: Player)
	local humanoid = humanoidOf(player)
	if humanoid then
		humanoid.WalkSpeed = self:_speedFor(player)
	end
end

function StaminaService:_push(player: Player, force: boolean?)
	if not player.Parent then
		return
	end

	local entry = entryOf(player)
	local exhausted = self:IsExhausted(player)
	local stamp = `{math.floor(entry.value)}|{tostring(entry.sprinting)}|{tostring(exhausted)}`
	if not force and lastSent[player] == stamp then
		return
	end
	lastSent[player] = stamp

	StaminaState:FireClient(player, {
		stamina = entry.value,
		max = config().Max,
		sprinting = entry.sprinting,
		exhausted = exhausted,
		canSprint = self:CanSprint(player),
	})
end

function StaminaService:_setSprinting(player: Player, sprinting: boolean)
	local entry = entryOf(player)
	if sprinting == entry.sprinting then
		return
	end
	if sprinting and not self:CanSprint(player) then
		return
	end

	entry.sprinting = sprinting
	if not sprinting then
		entry.lastSprintAt = os.clock()
	end
	self:Refresh(player)
	self:_push(player, true)
end

-- Returns false when the player cannot pay, so a vault or a window climb can be refused rather
-- than left half-played.
function StaminaService:Spend(player: Player, amount: number): boolean
	if amount <= 0 then
		return true
	end
	local entry = entryOf(player)
	if entry.value < amount then
		return false
	end
	entry.value -= amount
	entry.lastSprintAt = os.clock()
	self:_push(player)
	return true
end

function StaminaService:Reset(player: Player)
	local entry = entryOf(player)
	entry.value = config().Max
	entry.sprinting = false
	entry.exhaustedUntil = 0
	entry.lastSprintAt = 0
	self:Refresh(player)
	self:_push(player, true)
end

function StaminaService:ResetAll()
	for _, player in Players:GetPlayers() do
		self:Reset(player)
	end
end

function StaminaService:_tickPlayer(player: Player, delta: number)
	local entry = entryOf(player)
	local settings = config()
	local now = os.clock()

	if entry.sprinting then
		-- Sprint only burns while the character is actually moving, so holding the key against
		-- a wall or in a menu is not a way to empty your own bar.
		local humanoid = humanoidOf(player)
		if not humanoid then
			self:_setSprinting(player, false)
			return
		end
		if humanoid.MoveDirection.Magnitude > 0.05 then
			entry.value = math.max(0, entry.value - settings.DrainPerSecond * delta)
			if entry.value <= 0 then
				entry.exhaustedUntil = now + settings.ExhaustedSeconds
				self:_setSprinting(player, false)
				return
			end
		end
	elseif entry.value < settings.Max and now - entry.lastSprintAt >= settings.RegenDelay then
		entry.value = math.min(settings.Max, entry.value + settings.RegenPerSecond * delta)
	end

	self:_push(player)
end

function StaminaService:Init() end

function StaminaService:Start()
	PacketGuard.connect(RequestStaminaState, "RequestStaminaState", 1, function(player)
		self:_push(player, true)
	end)

	-- Not behind PacketGuard: a dropped sprint release would leave the player sprinting with no
	-- way to stop. Validated and rate-limited here instead.
	SprintIntent.OnServerEvent:Connect(function(player: Player, data: any)
		if type(data) ~= "table" or type(data.sprinting) ~= "boolean" then
			return
		end
		local entry = entryOf(player)
		local now = os.clock()
		if now - entry.lastIntentAt < MIN_INTENT_GAP then
			return
		end
		entry.lastIntentAt = now
		self:_setSprinting(player, data.sprinting)
	end)

	local function watch(player: Player)
		local function onCharacter(character: Model)
			entryOf(player).sprinting = false
			local humanoid = character:WaitForChild("Humanoid", 10)
			if humanoid and humanoid:IsA("Humanoid") then
				humanoid.Died:Connect(function()
					self:_setSprinting(player, false)
				end)
			end
			self:Refresh(player)
			self:_push(player, true)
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

	GameEvents.RoundStarted:Connect(function()
		self:ResetAll()
	end)

	GameEvents.RoundEnded:Connect(function()
		self:ResetAll()
	end)

	Players.PlayerRemoving:Connect(function(player)
		entries[player] = nil
		lastSent[player] = nil
	end)

	RunService.Heartbeat:Connect(function(delta)
		for _, player in Players:GetPlayers() do
			local ok, err = pcall(function()
				self:_tickPlayer(player, delta)
			end)
			if not ok then
				log:Error("tick failed for %s: %s", player.Name, tostring(err))
			end
		end
	end)
end

return StaminaService
