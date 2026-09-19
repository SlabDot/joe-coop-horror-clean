--!strict
local CollectionService = game:GetService("CollectionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Log = require(ReplicatedStorage.Shared.Util.Log)

local HOUSE_TELEPORT_TAG = "JoeHouseTeleport"
local PLAYER_SPAWN_TAG = "JoePlayerSpawn"
local EXPECTED_PLAYER_SPAWNS = 4
local PROMPT_DISTANCE = 10
-- Slack on top of the prompt distance for the server's own reach check, so a player at the
-- very edge of the prompt is not rejected over a frame of movement.
local REACH_SLACK = 4
local TELEPORT_COOLDOWN = 1
local SPAWN_CLEARANCE = 4
local SPAWN_LIFT = 3
local STREAM_TIMEOUT = 5

local SpawnService = {}

local log = Log.new("SpawnService")
local lastTeleport: { [Player]: number } = {}

local function playerSpawns(): { BasePart }
	local spawns = {}
	for _, instance in CollectionService:GetTagged(PLAYER_SPAWN_TAG) do
		if instance:IsA("BasePart") and instance:IsDescendantOf(workspace) then
			table.insert(spawns, instance)
		end
	end
	table.sort(spawns, function(a, b)
		return (a:GetAttribute("SpawnIndex") or math.huge) < (b:GetAttribute("SpawnIndex") or math.huge)
	end)
	return spawns
end

local function isOccupied(spawn: BasePart): boolean
	for _, player in Players:GetPlayers() do
		local character = player.Character
		local root = character and character:FindFirstChild("HumanoidRootPart")
		if root and root:IsA("BasePart") and (root.Position - spawn.Position).Magnitude < SPAWN_CLEARANCE then
			return true
		end
	end
	return false
end

function SpawnService:PickHouseSpawn(): BasePart?
	local spawns = playerSpawns()
	for _, spawn in spawns do
		if not isOccupied(spawn) then
			return spawn
		end
	end
	return spawns[1]
end

function SpawnService:SendToHouse(player: Player): boolean
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if not character or not root then
		return false
	end

	local spawn = self:PickHouseSpawn()
	if not spawn then
		log:Warn("no parts tagged %s; cannot send %s to the house", PLAYER_SPAWN_TAG, player.Name)
		return false
	end

	local target = spawn.CFrame + Vector3.new(0, SPAWN_LIFT, 0)
	-- The house is far from the lobby, so it is not streamed in for this client yet; without
	-- this the character can land before the floor under it exists and fall through.
	local streamed = pcall(function()
		player:RequestStreamAroundAsync(target.Position, STREAM_TIMEOUT)
	end)
	if not streamed then
		log:Debug("stream-around for %s timed out; teleporting anyway", player.Name)
	end

	if player.Character ~= character or not character.Parent then
		return false
	end
	character:PivotTo(target)
	log:Info("%s -> house spawn %s", player.Name, tostring(spawn:GetAttribute("SpawnIndex")))
	return true
end

local function bindPad(instance: Instance)
	if not instance:IsA("BasePart") or instance:FindFirstChild("EnterHousePrompt") then
		return
	end
	local pad = instance

	local prompt = Instance.new("ProximityPrompt")
	prompt.Name = "EnterHousePrompt"
	prompt.ActionText = "Enter house"
	prompt.ObjectText = "Test teleport"
	prompt.HoldDuration = 0
	prompt.MaxActivationDistance = PROMPT_DISTANCE
	prompt.RequiresLineOfSight = false
	prompt.Parent = pad

	prompt.Triggered:Connect(function(player)
		local now = os.clock()
		if now - (lastTeleport[player] or -math.huge) < TELEPORT_COOLDOWN then
			return
		end

		local character = player.Character
		local root = character and character:FindFirstChild("HumanoidRootPart")
		if not root or not root:IsA("BasePart") then
			return
		end
		if (root.Position - pad.Position).Magnitude > PROMPT_DISTANCE + REACH_SLACK then
			log:Warn("%s triggered the house pad from out of reach; ignored", player.Name)
			return
		end

		lastTeleport[player] = now
		SpawnService:SendToHouse(player)
	end)
end

function SpawnService:Init() end

function SpawnService:Start()
	local spawnCount = #playerSpawns()
	if spawnCount ~= EXPECTED_PLAYER_SPAWNS then
		log:Warn("expected %d parts tagged %s, found %d", EXPECTED_PLAYER_SPAWNS, PLAYER_SPAWN_TAG, spawnCount)
	end

	for _, pad in CollectionService:GetTagged(HOUSE_TELEPORT_TAG) do
		bindPad(pad)
	end
	CollectionService:GetInstanceAddedSignal(HOUSE_TELEPORT_TAG):Connect(bindPad)

	Players.PlayerRemoving:Connect(function(player)
		lastTeleport[player] = nil
	end)
end

return SpawnService
