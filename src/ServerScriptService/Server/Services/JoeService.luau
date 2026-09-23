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
local model: Model? = nil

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

-- True means this grab ends the player's round, which is what tells the jumpscare to finish them.
local function onCaught(player: Player): boolean
	return Loader.CatchService:RegisterCatch(player)
end

local function bind(joeModel: Model, bound: any)
	controller = bound
	model = joeModel
	bound:SetTargetFilter(targetable)
	bound:SetCaughtHandler(onCaught)
	if Loader.RoundService:GetPhase() == "Active" then
		bound:Wake(spawnPart())
	else
		bound:Sleep()
	end
end

function JoeService:Model(): Model?
	return model
end

-- Whether Joe is actively after someone, which is what decides if he saw a player hide.
function JoeService:IsHunting(): boolean
	return controller ~= nil and controller.state == "chasing"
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
