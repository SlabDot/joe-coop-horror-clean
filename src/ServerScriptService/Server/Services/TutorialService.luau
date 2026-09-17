--!strict
--[[
	TutorialService (server) — ported onto the ModuleLoader framework (NOT Knit).
	Drives the first-visit tutorial. The client TutorialController only acts on a
	{ Type = "Start", SavedStep = N } packet, so this service:
		* pushes Start on join (and answers the client's "Request" pull) while
		  TutorialCompleted is false,
		* persists TutorialStep as the client reports "Step" progress,
		* grants a one-time "place your first item" cash reward,
		* marks TutorialCompleted on "Complete".

	Steps live in Shared.Config.TutorialSteps (the client owns the actual UI walk
	and reports each step as the player COMPLETES it).

	PUBLIC API (Loader.TutorialService):
		:IsTutorialCompleted(player) -> boolean
		:CompleteTutorial(player)
		:ResetForPlayer(player)   -- admin: wipe progress + replay from step 0
--]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
local Steps = require(ReplicatedStorage.Shared.Config.TutorialSteps)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)

local Tutorial = Packet("Tutorial")

local PLACE_REWARD = 350

local TutorialService = {}

local DataManager: any
local CashService: any

local function waitForData(player: Player): boolean
	local t = 0
	while player.Parent and not player:GetAttribute("DataLoaded") and t < 30 do
		task.wait(0.1)
		t += 0.1
	end
	return player.Parent ~= nil
end

function TutorialService:IsTutorialCompleted(player: Player): boolean
	-- Master switch (GameConfig.TutorialEnabled). Reporting "completed" here is the
	-- single point that switches the whole feature off: _sendStart and the step/reward
	-- handlers all funnel through it. Deliberately does NOT write TutorialCompleted to
	-- the profile, so re-enabling the tutorial resumes each player's real saved progress.
	if GameConfig.TutorialEnabled == false then return true end
	DataManager = DataManager or Loader.DataManager
	if not DataManager then return false end
	return DataManager:GetValue(player, "TutorialCompleted") == true
end

function TutorialService:_sendStart(player: Player)
	if not player or not player.Parent then return end
	if self:IsTutorialCompleted(player) then return end
	local savedStep = DataManager:GetValue(player, "TutorialStep") or 0
	pcall(function()
		Tutorial:FireClient(player, { Type = "Start", SavedStep = savedStep })
	end)
end

function TutorialService:_bootstrap(player: Player)
	task.spawn(function()
		if not waitForData(player) then return end
		local completed = self:IsTutorialCompleted(player)
		player:SetAttribute("TutorialCompleted", completed)
		if completed then return end
		-- Best-effort push; the client also fires { Type = "Request" } once its
		-- listener connects, which is the reliable path.
		self:_sendStart(player)
	end)
end

function TutorialService:CompleteTutorial(player: Player)
	DataManager = DataManager or Loader.DataManager
	if not DataManager then return end
	if self:IsTutorialCompleted(player) then
		player:SetAttribute("TutorialCompleted", true)
		return
	end
	DataManager:SetValue(player, "TutorialCompleted", true)
	player:SetAttribute("TutorialCompleted", true)

	local Analytics = Loader.AnalyticsService
	if Analytics and typeof(Analytics.LogTutorialCompleted) == "function" then
		pcall(function() Analytics:LogTutorialCompleted(player) end)
	end
end

-- Admin: wipe tutorial progress and replay it from the start. Clears the completed
-- flag, the saved step and the one-time place reward (so it can be earned again on
-- the replay), then re-pushes Start so the client overlay kicks off immediately.
function TutorialService:ResetForPlayer(player: Player)
	DataManager = DataManager or Loader.DataManager
	if not DataManager then return end
	if GameConfig.TutorialEnabled == false then
		warn("[TutorialService] /resettutorial ignored — GameConfig.TutorialEnabled is false")
		return
	end
	DataManager:SetValue(player, "TutorialCompleted", false)
	DataManager:SetValue(player, "TutorialStep", 0)
	DataManager:SetValue(player, "TutorialPlaceRewardGranted", false)
	player:SetAttribute("TutorialCompleted", false)
	player:SetAttribute("TutorialActive", false)
	-- The onboarding funnel dedupes against a PERSISTED step, so a replay would log
	-- nothing at all unless it's reset too (looks like the funnel is dead when you're
	-- testing it). Admin-only path — see AnalyticsService:ResetFunnel.
	local Analytics = Loader.AnalyticsService
	if Analytics and typeof(Analytics.ResetFunnel) == "function" then
		pcall(function() Analytics:ResetFunnel(player) end)
	end
	self:_sendStart(player)
end

function TutorialService:Init()
	DataManager = Loader.DataManager
end

function TutorialService:Start()
	DataManager = DataManager or Loader.DataManager
	CashService = Loader.CashService

	Tutorial.OnServerEvent:Connect(function(player, data)
		if type(data) ~= "table" then return end
		local t = data.Type

		if t == "Request" then
			task.spawn(function()
				if not waitForData(player) then return end
				self:_sendStart(player)
			end)

		elseif t == "Complete" then
			self:CompleteTutorial(player)

		elseif t == "Step" then
			local step = tonumber(data.Step)
			if not step then return end
			if self:IsTutorialCompleted(player) then return end
			local current = DataManager:GetValue(player, "TutorialStep") or 0
			if step > current then
				DataManager:SetValue(player, "TutorialStep", step)
				local Analytics = Loader.AnalyticsService
				if Analytics and typeof(Analytics.LogTutorialStep) == "function" then
					pcall(function() Analytics:LogTutorialStep(player, step) end)
				end
				if step >= Steps.Final then
					self:CompleteTutorial(player)
				end
			end

		elseif t == "GrantPlaceReward" then
			if self:IsTutorialCompleted(player) then return end
			-- One-shot: profile flag persists so a rejoiner can't re-farm it.
			if DataManager:GetValue(player, "TutorialPlaceRewardGranted") then return end
			DataManager:SetValue(player, "TutorialPlaceRewardGranted", true)
			CashService = CashService or Loader.CashService
			do
				-- Economy analytics: the tutorial's seed grant. Onboarding, not gameplay —
				-- it's the float players start with, and folding it into earned income
				-- would flatter the early-game curve.
				local Analytics = Loader.AnalyticsService
				if Analytics then
					pcall(function() Analytics:LogCashSource(player, PLACE_REWARD, "Tutorial") end)
				end
			end
			if CashService and typeof(CashService.AddCash) == "function" then
				CashService:AddCash(player, PLACE_REWARD, false)
			else
				DataManager:AdjustValue(player, "Cash", PLACE_REWARD)
			end
		end
	end)

	Players.PlayerAdded:Connect(function(player)
		self:_bootstrap(player)
	end)
	for _, player in ipairs(Players:GetPlayers()) do
		self:_bootstrap(player)
	end
end

return TutorialService
