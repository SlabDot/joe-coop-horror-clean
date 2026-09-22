--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local ControllerRegistry = require(ServerStorage.Modules.JoeAI.ControllerRegistry)

local JoeService = {}

local log = Log.new("JoeService")
local controller: any = nil

local function inRound(player: Player): boolean
	return Loader.RoundService:IsInRound(player)
end

local function spawnPart(): BasePart?
	local part = Loader.HouseService:JoeSpawn()
	if not part then
		log:Warn("no JoeSpawn in the house; Joe starts the round wherever he stood")
	end
	return part
end

local function onCaught(player: Player)
	GameEvents.PlayerCaught:Fire(player, Loader.RoundService:SecondsRemaining())
end

local function bind(_model: Model, bound: any)
	controller = bound
	bound:SetTargetFilter(inRound)
	bound:SetCaughtHandler(onCaught)
	if Loader.RoundService:GetPhase() == "Active" then
		bound:Wake(spawnPart())
	else
		bound:Sleep()
	end
end

function JoeService:Init() end

function JoeService:Start()
	GameEvents.RoundStarted:Connect(function()
		if controller then
			controller:Wake(spawnPart())
		end
	end)
	GameEvents.RoundEnded:Connect(function()
		if controller then
			controller:Sleep()
		end
	end)
	ControllerRegistry.Observe(bind)
end

return JoeService
