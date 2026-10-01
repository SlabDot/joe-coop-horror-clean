--!strict
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local SoundService = game:GetService("SoundService")
local TweenService = game:GetService("TweenService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local ClientSettings = require(ReplicatedStorage.Shared.Util.ClientSettings)
local MusicConfig = require(ReplicatedStorage.Shared.Config.MusicConfig)
local PullRetry = require(ReplicatedStorage.Shared.Util.PullRetry)
local RoundView = require(ReplicatedStorage.Shared.Util.RoundView)

local RoundState = Packet("RoundState")
local RequestRoundState = Packet("RequestRoundState")
local JoeStateChanged = Packet("JoeStateChanged")

type Layer = { sound: Sound, base: number, weight: number, tween: Tween? }

local player = Players.LocalPlayer

local MusicController = {}

local group: SoundGroup? = nil
local layers: { [string]: Layer } = {}
local groupTween: Tween? = nil

local roundAnswered = false
local inRound = false
local outOfRound = false
local lastPhase: string? = nil
local lastStatus: string? = nil
local joeState = "idle"
local tripAway = false
local joePosition: Vector3? = nil
local joeSeenAt = 0

local function isIn(list: { string }, value: string): boolean
	return table.find(list, value) ~= nil
end

local function reportMusic(name: string?)
	local sfx = Loader.SFXController
	if sfx and typeof(sfx.SetMusic) == "function" then
		pcall(function()
			sfx:SetMusic(name)
		end)
	end
end

local function playStinger(key: string)
	local name = MusicConfig.Stingers[key]
	local sound = name and group and group:FindFirstChild(name, true)
	if sound and sound:IsA("Sound") then
		sound.TimePosition = 0
		sound:Play()
	end
end

local function joeDistance(): number?
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if not (root and root:IsA("BasePart") and joePosition) then
		return nil
	end
	if os.clock() - joeSeenAt > MusicConfig.JoeSnapshotStaleSeconds then
		return nil
	end
	return (root.Position - joePosition).Magnitude
end

local function targetWeights(): { [string]: number }
	if outOfRound then
		return {}
	end
	if not inRound then
		return { Lobby = 1 }
	end
	local away = tripAway or isIn(MusicConfig.AwayStates, joeState)
	if away then
		return { Tension_Bed = MusicConfig.AwayBedScale }
	end
	local weights: { [string]: number } = { Tension_Bed = 1 }
	local distance = joeDistance()
	if isIn(MusicConfig.PulseStates, joeState) or (distance and distance <= MusicConfig.PulseDistance) then
		weights.Tension_Pulse = 1
	end
	if isIn(MusicConfig.ChaseStates, joeState) then
		weights.Tension_Chase = 1
	end
	return weights
end

local function fadeLayer(name: string, layer: Layer, weight: number)
	if layer.weight == weight then
		return
	end
	local fades = MusicConfig.Layers[name]
	local seconds = if weight > layer.weight then fades.fadeIn else fades.fadeOut
	layer.weight = weight
	if layer.tween then
		layer.tween:Cancel()
	end
	if weight > 0 and not layer.sound.IsPlaying then
		layer.sound:Play()
	end
	local tween = TweenService:Create(layer.sound, TweenInfo.new(seconds, Enum.EasingStyle.Sine), {
		Volume = layer.base * weight,
	})
	layer.tween = tween
	tween:Play()
end

local function refresh()
	local weights = targetWeights()
	local loudest: string? = nil
	local loudestWeight = 0
	for name, layer in layers do
		local weight = weights[name] or 0
		fadeLayer(name, layer, weight)
		if weight > loudestWeight then
			loudest, loudestWeight = name, weight
		end
	end
	reportMusic(loudest)
end

local function setJoeState(state: string)
	if state == joeState then
		return
	end
	local wasChasing = isIn(MusicConfig.ChaseStates, joeState)
	joeState = state
	if inRound and not wasChasing and state == "chasing" then
		playStinger("Alert")
	end
end

local function onRoundState(data: any)
	if type(data) ~= "table" then
		return
	end
	roundAnswered = true
	local phase = if type(data.phase) == "string" then data.phase else nil
	local status = RoundView.StatusOf(data, player.UserId)
	local active = phase == "Countdown" or phase == "Active"

	if status == "Alive" and phase == "Active" and lastPhase ~= "Active" then
		playStinger("RoundStart")
	end
	if status ~= lastStatus and lastStatus == "Alive" then
		if status == "Escaped" then
			playStinger("Escaped")
		elseif status == "Caught" then
			playStinger("Caught")
		end
	end

	inRound = active and status == "Alive"
	outOfRound = active and status ~= nil and status ~= "Alive"
	if not inRound then
		tripAway = false
	end
	lastPhase = phase
	lastStatus = status
end

local function onJoeRemote(action: any, data: any)
	if type(action) ~= "string" or type(data) ~= "table" then
		return
	end
	if action == "joe/snapshot" or action == "joe/bootstrap" then
		if typeof(data.cframe) == "CFrame" then
			joePosition = data.cframe.Position
			joeSeenAt = os.clock()
		end
	end
	if (action == "joe/state" or action == "joe/bootstrap") and type(data.state) == "string" then
		setJoeState(data.state)
	end
end

local function applySetting(on: boolean)
	local current = group
	if not current then
		return
	end
	if groupTween then
		groupTween:Cancel()
	end
	local tween = TweenService:Create(current, TweenInfo.new(MusicConfig.SettingFadeSeconds), {
		Volume = if on then MusicConfig.GroupVolume else 0,
	})
	groupTween = tween
	tween:Play()
end

local function collectLayers(container: Instance)
	for name: string in MusicConfig.Layers :: { [string]: any } do
		local sound = container:FindFirstChild(name, true)
		if sound and sound:IsA("Sound") then
			layers[name] = { sound = sound, base = sound.Volume, weight = 0, tween = nil }
			sound.Looped = true
			sound.Volume = 0
		else
			warn(("[MusicController] SoundService.%s.%s missing"):format(MusicConfig.GroupName, name))
		end
	end
end

function MusicController:Init() end

function MusicController:Start()
	local container = SoundService:WaitForChild(MusicConfig.GroupName, 30)
	if not (container and container:IsA("SoundGroup")) then
		warn("[MusicController] SoundService." .. MusicConfig.GroupName .. " SoundGroup not found; no music")
		return
	end
	group = container
	collectLayers(container)

	container.Volume = if ClientSettings.Get("Music") then MusicConfig.GroupVolume else 0
	ClientSettings.Observe("Music", applySetting)

	RoundState.OnClientEvent:Connect(onRoundState)
	JoeStateChanged.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" or type(data.state) ~= "string" then
			return
		end
		tripAway = data.state == "Away"
	end)

	local remote = ReplicatedStorage:WaitForChild("main", 30)
	if remote and remote:IsA("RemoteEvent") then
		remote.OnClientEvent:Connect(onJoeRemote)
	end

	local elapsed = 0
	RunService.Heartbeat:Connect(function(dt)
		elapsed += dt
		if elapsed < MusicConfig.TickSeconds then
			return
		end
		elapsed = 0
		refresh()
	end)

	PullRetry.Run(RequestRoundState, function()
		return roundAnswered
	end, "MusicController")
end

return MusicController
