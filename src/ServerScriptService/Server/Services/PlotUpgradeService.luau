--!strict
--[[
	PlotUpgradeService (server) — lot expansion level.

	Inert until it becomes LandService (Land Plots 1-5, docs/ROADMAP.md): the section
	price table it sold from was removed, so every lot sits at level 0 with nothing
	to buy. The public API is kept for PlotService and the RequestUpgradeInfo pull.

	PUBLIC API (Loader.PlotUpgradeService)
		:SetupPlot(plotModel, owner)      -- called by PlotService:AssignPlot
		:ClearPlot(plotModel)
		:ResetPlot(plotModel)             -- called by PlotService:_cleanPlot
		:GetLevel(player)       -> number
		:GetNextCost(player)    -> number?
		:CanUnlock(player)      -> boolean
		:UnlockNextArea(player, section?) -> ok, newLevel
		:PushLevel(player)
		:IsParkFull(player)     -> boolean
		:NudgeExpand(player, why)
--]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local PacketGuard = require(ServerScriptService.Modules.PacketGuard)

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)

local UpgradeUpdate = Packet("UpgradeUpdate")
local RequestUpgradeInfo = Packet("RequestUpgradeInfo")

local MAX_LEVEL = 0

local PlotUpgradeService = {}

function PlotUpgradeService:GetLevel(_player: Player): number
	return 0
end

function PlotUpgradeService:GetNextCost(_player: Player): number?
	return nil
end

function PlotUpgradeService:CanUnlock(_player: Player): boolean
	return false
end

function PlotUpgradeService:PushLevel(player: Player)
	if not player or not player.Parent then return end
	pcall(function()
		UpgradeUpdate:FireClient(player, {
			Level = self:GetLevel(player),
			NextCost = self:GetNextCost(player),
			MaxLevel = MAX_LEVEL,
		})
	end)
end

function PlotUpgradeService:SetupPlot(_plotModel: Model, owner: Player)
	if not owner then return end
	self:PushLevel(owner)
end

function PlotUpgradeService:ClearPlot(_plotModel: Model) end

function PlotUpgradeService:ResetPlot(_plotModel: Model) end

function PlotUpgradeService:UnlockNextArea(player: Player, _section: Model?): (boolean, number)
	return false, self:GetLevel(player)
end

function PlotUpgradeService:IsParkFull(_player: Player): boolean
	return false
end

function PlotUpgradeService:NudgeExpand(_player: Player, _why: string) end

function PlotUpgradeService:Init() end

function PlotUpgradeService:Start()
	local function pushWhenReady(player: Player)
		task.spawn(function()
			if not player:GetAttribute("DataLoaded") then
				player:GetAttributeChangedSignal("DataLoaded"):Wait()
			end
			if player.Parent then self:PushLevel(player) end
		end)
	end
	Players.PlayerAdded:Connect(pushWhenReady)
	for _, player in ipairs(Players:GetPlayers()) do
		pushWhenReady(player)
	end

	PacketGuard.connect(RequestUpgradeInfo, "RequestUpgradeInfo", 1, function(player)
		self:PushLevel(player)
	end)
end

return PlotUpgradeService
