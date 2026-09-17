--!strict
--[[
	PlotPromptVisibilityController (client) — ModuleLoader framework (NOT Knit).
	-------------------------------------------------------------------------
	UX filter: hides ProximityPrompts that live inside plots the local player
	does not own (the server still validates ownership on trigger). Adapted for
	this game — our plots are named "Plot 1".."Plot 6" (space-separated)
	rather than the reference's "Plot_N", and ownership is matched by the
	plot's PlotOwner attribute OR by the player's PlotIndex attribute.

	Only generic upgrade/like prompts are hidden on foreign plots; we don't
	know every prompt name in this game, so we match on a small name list AND
	tolerate either naming scheme. Purely cosmetic and fully nil-guarded.

	Expects: workspace.Plots with child plot Models.
--]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Maps = require(ReplicatedStorage.Shared.Util.Maps)

local LocalPlayer = Players.LocalPlayer

local PlotPromptVisibilityController = {}

-- Prompt names that should only be visible on the player's own plot.
local HIDDEN_ON_OTHER_PLOTS = {
	["ProximityPrompt"]   = true,
	["LikeReward"]        = true,
	["UpgradePrompt"]     = true,
	["UnlockPrompt"]      = true,
	-- Both buy things FOR YOUR OWN PLOT, and every plot in the world carries one, so
	-- without this you see six of each across the map. LikePrompt is deliberately NOT
	-- here -- liking someone else's plot is the entire point of it.
	["AutoCollectPrompt"] = true,
	["TipJarPrompt"]      = true,
}

-- Prompts this controller may only ever HIDE, never enable: their own service decides
-- when the owner's copy is lit, and this controller re-runs on every PlotIndex change.
local HIDE_ONLY: { [string]: boolean } = {}

local trackedConnections: { [Instance]: { RBXScriptConnection } } = {}

local function disconnectAll(conns: { RBXScriptConnection })
	for _, c in ipairs(conns) do
		if c.Connected then c:Disconnect() end
	end
end

-- Extract a trailing number ("Plot 3" / "Plot_3" -> 3); nil if none.
local function plotNumber(plot: Instance): number?
	return tonumber(string.match(plot.Name, "(%d+)%s*$"))
end

local function isMyPlot(plot: Instance): boolean
	-- PlotService stamps "Owner" = UserId; this is the authoritative match.
	if plot:GetAttribute("Owner") ~= nil then
		return plot:GetAttribute("Owner") == LocalPlayer.UserId
	end
	-- Legacy fallbacks.
	local owner = plot:GetAttribute("PlotOwner")
	if owner ~= nil then
		return owner == LocalPlayer.Name or owner == LocalPlayer.UserId
	end
	local myIndex = LocalPlayer:GetAttribute("PlotIndex")
	local n = plotNumber(plot)
	return myIndex ~= nil and n ~= nil and n == myIndex
end

-- One prompt, one decision. Hiding always applies; re-enabling is skipped for the
-- server-owned prompts in HIDE_ONLY.
local function applyOne(prompt: ProximityPrompt, mine: boolean)
	if not mine then
		prompt.Enabled = false
	elseif not HIDE_ONLY[prompt.Name] then
		prompt.Enabled = true
	end
end

local function applyPromptVisibility(plot: Instance)
	local mine = isMyPlot(plot)
	for _, d in ipairs(plot:GetDescendants()) do
		if d:IsA("ProximityPrompt") and HIDDEN_ON_OTHER_PLOTS[d.Name] then
			applyOne(d, mine)
		end
	end
end

local function trackPlot(plot: Instance)
	if trackedConnections[plot] then return end
	local conns: { RBXScriptConnection } = {}
	trackedConnections[plot] = conns

	applyPromptVisibility(plot)

	table.insert(conns, plot.DescendantAdded:Connect(function(d)
		if d:IsA("ProximityPrompt") and HIDDEN_ON_OTHER_PLOTS[d.Name] then
			applyOne(d, isMyPlot(plot))
		end
	end))

	table.insert(conns, plot.AncestryChanged:Connect(function(_, parent)
		if parent == nil then
			disconnectAll(conns)
			trackedConnections[plot] = nil
		end
	end))
end

function PlotPromptVisibilityController:Init() end

function PlotPromptVisibilityController:Start()
	local folders = Maps.AllPlotsFolders()
	if #folders == 0 then
		-- Legacy fallback to the old single container.
		local legacy = workspace:WaitForChild("Plots", 30)
		if legacy then folders = { legacy } end
	end
	if #folders == 0 then
		warn("[PlotPromptVisibilityController] no plots folder found (Docks.*.Plots)")
		return
	end

	for _, plotsFolder in ipairs(folders) do
		for _, plot in ipairs(plotsFolder:GetChildren()) do
			if plot:IsA("Model") then trackPlot(plot) end
		end
		plotsFolder.ChildAdded:Connect(function(plot)
			if plot:IsA("Model") then trackPlot(plot) end
		end)
	end

	local function refreshAll()
		for _, plotsFolder in ipairs(folders) do
			for _, plot in ipairs(plotsFolder:GetChildren()) do
				if plot:IsA("Model") then applyPromptVisibility(plot) end
			end
		end
	end
	LocalPlayer:GetAttributeChangedSignal("PlotIndex"):Connect(refreshAll)
end

return PlotPromptVisibilityController
