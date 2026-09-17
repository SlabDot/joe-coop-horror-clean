--!strict
--[[
	TipJarService (server) — the Grey/Gold tip-jar UPGRADE on each plot.
	Two jar models sit behind the stand in PlotTemplate."Main Stuffs":
		"Gray Jar"  → tier 1 (3 R$,  tips ×1.5)
		"Tip Jar"   → tier 2 (9 R$,  tips ×3)   ← the "gold" jar
	Tier is persisted as profile.TipJarTier (0 = none, ×1). Each tier MULTIPLIES
	tip income via GetMultiplier().

	Progression / visibility:
		tier 0 → only the Gray jar is shown, with a "Buy" ProximityPrompt. Gold hidden.
		tier 1 → Gray shown (owned); Gold revealed with an "Upgrade" prompt.
		tier 2 → both shown, no prompts (maxed).

	Robux purchase is routed through MonetizationService:PromptTipJar (handles real
	dev-product ids + dev FakePurchases). Config: Shared.Config.Monetization.TipJars.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
local Monetization = require(ReplicatedStorage.Shared.Config.Monetization)

local MAX_TIER: number = Monetization.MAX_TIP_JAR_TIER or 2
local PROMPT_NAME = "TipJarPrompt"

local TipJarService = {}

local DataManager
local PlotService

local function getTier(player: Player): number
	DataManager = DataManager or Loader.DataManager
	if not DataManager then return 0 end
	local t = tonumber(DataManager:GetValue(player, "TipJarTier")) or 0
	return math.clamp(t, 0, MAX_TIER)
end

-- Public: the tip-income multiplier for this player's current jar tier (1 if none).
function TipJarService:GetMultiplier(player: Player): number
	local info = Monetization.TipJars and Monetization.TipJars[getTier(player)]
	return (info and info.multiplier) or 1
end

local function setJarVisible(model: Instance, visible: boolean)
	for _, d in ipairs(model:GetDescendants()) do
		if d:IsA("BasePart") then
			-- Remember the authored transparency once so re-showing restores glass etc.
			if d:GetAttribute("OrigTransparency") == nil then
				d:SetAttribute("OrigTransparency", d.Transparency)
			end
			d.Transparency = visible and (d:GetAttribute("OrigTransparency") or 0) or 1
			d.CanQuery = visible
		end
	end
end

local function clearPrompt(model: Instance)
	local existing = model:FindFirstChild(PROMPT_NAME, true)
	if existing then existing:Destroy() end
end

local function addPrompt(model: Instance, player: Player, buyTier: number, actionText: string)
	clearPrompt(model)
	local host = model:FindFirstChildWhichIsA("BasePart") :: BasePart?
	if not host then return end
	local info = Monetization.TipJars[buyTier]
	local prompt = Instance.new("ProximityPrompt")
	prompt.Name = PROMPT_NAME
	prompt.ActionText = actionText
	prompt.ObjectText = info and (tostring(info.robux) .. " R$") or ""
	prompt.HoldDuration = 0
	prompt.MaxActivationDistance = 10
	prompt.RequiresLineOfSight = false
	prompt.Parent = host
	prompt.Triggered:Connect(function(triggerPlayer)
		if triggerPlayer ~= player then return end
		local Mon = Loader.MonetizationService
		if Mon and typeof(Mon.PromptTipJar) == "function" then
			Mon:PromptTipJar(player, buyTier)
		end
	end)
end

-- Show the right jars + buy/upgrade prompts for the player's current tier.
function TipJarService:Update(player: Player)
	PlotService = PlotService or Loader.PlotService
	if not PlotService or typeof(PlotService.GetPlot) ~= "function" then return end
	local plot = PlotService:GetPlot(player)
	if not plot then return end

	local tiers = Monetization.TipJars
	if not tiers then return end
	local tier = getTier(player)

	-- Which jar model represents the player's CURRENT state. At tier 0 we preview the
	-- first tier's jar (so there's something to buy); otherwise the owned tier's jar.
	-- The model swaps Gray→Gold at whichever tier the config's `model` changes.
	local shownInfo = tiers[math.max(tier, 1)]
	local shownModelName = shownInfo and shownInfo.model

	-- Show only the current model; hide every other distinct jar model in the config.
	local seen: { [string]: boolean } = {}
	for _, info in pairs(tiers) do
		if info.model and not seen[info.model] then
			seen[info.model] = true
			local jar = plot:FindFirstChild(info.model, true)
			if jar then
				clearPrompt(jar)
				setJarVisible(jar, info.model == shownModelName)
			end
		end
	end

	-- Buy/upgrade prompt for the NEXT tier, placed on the currently-shown jar.
	local nextTier = tier + 1
	if shownModelName and tiers[nextTier] then
		local shownJar = plot:FindFirstChild(shownModelName, true)
		if shownJar then
			addPrompt(shownJar, player, nextTier, tier == 0 and "Buy Tip Jar" or "Upgrade Tip Jar")
		end
	end
end

-- Called by MonetizationService right after granting a tier.
function TipJarService:Refresh(player: Player)
	self:Update(player)
end

function TipJarService:Init()
	DataManager = Loader.DataManager
	PlotService = Loader.PlotService
end

function TipJarService:Start()
	local function hook(player: Player)
		local function tryUpdate()
			PlotService = PlotService or Loader.PlotService
			-- Plots are assigned async after DataLoaded; retry until one exists.
			for _ = 1, 30 do
				if not player.Parent then return end
				local plot = PlotService and typeof(PlotService.GetPlot) == "function"
					and PlotService:GetPlot(player) or nil
				if plot then
					self:Update(player)
					return
				end
				task.wait(2)
			end
		end
		if player:GetAttribute("PlotIndex") then task.spawn(tryUpdate) end
		player:GetAttributeChangedSignal("PlotIndex"):Connect(function() task.spawn(tryUpdate) end)
	end

	for _, player in ipairs(Players:GetPlayers()) do hook(player) end
	Players.PlayerAdded:Connect(hook)
end

return TipJarService
