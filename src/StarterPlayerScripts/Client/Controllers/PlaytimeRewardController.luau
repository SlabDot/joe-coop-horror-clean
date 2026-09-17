--!strict
--[[
	PlaytimeRewardController.luau — ModuleLoader framework (NOT Knit).
	-------------------------------------------------------------------------
	Drives the playtime-reward UI.

	Our HUD has a "Quests" frame containing a "QuestTemplate" (ImageButton)
	with Task / Progress text labels and a RewardIcon (+ amount TextLabel) —
	this matches the reference's playtime template shape, so we surface
	playtime progress there. We clone the template into a live "PlaytimeQuest"
	entry so the original keeps serving as a template, and update it from
	PlaytimeRewardUpdate packets. Clicking it claims when eligible.

	If the Quests/QuestTemplate UI is absent, the controller no-ops gracefully
	(listens to packets + exposes :Claim()) and warns once.

	Packets (already registered, do NOT add):
		PlaytimeRewardUpdate server -> client
		ClaimPlaytimeReward  client -> server
		RequestPlaytimeData  client -> server
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Format = require(ReplicatedStorage.Shared.Util.Format)

local PlaytimeRewardUpdatePacket = Packet("PlaytimeRewardUpdate", Packet.Any)
local ClaimPlaytimeRewardPacket = Packet("ClaimPlaytimeReward", Packet.Any)
local RequestPlaytimeDataPacket = Packet("RequestPlaytimeData", Packet.Any)

local player = Players.LocalPlayer

local PlaytimeRewardController = {}

-- ── State ─────────────────────────────────────────────────────────────────────

local rewardData: any = nil
local entry: Instance? = nil      -- the live quest entry we update
local isClaiming = false

-- ── Helpers ───────────────────────────────────────────────────────────────────


local function updateEntry()
	if not entry or not rewardData then return end
	local e = entry :: Instance

	local taskLabel = e:FindFirstChild("Task")
	local progress = e:FindFirstChild("Progress")
	local rewardIcon = e:FindFirstChild("RewardIcon")

	if rewardData.Completed then
		if taskLabel and taskLabel:IsA("TextLabel") then taskLabel.Text = "Playtime rewards complete!" end
		if progress and progress:IsA("TextLabel") then progress.Text = "Done" end
		return
	end

	if taskLabel and taskLabel:IsA("TextLabel") then
		taskLabel.Text = "Play for " .. tostring(math.floor((rewardData.TotalTime or 0) / 60)) .. " min"
	end
	if progress and progress:IsA("TextLabel") then
		if rewardData.CanClaim then
			progress.Text = "CLAIM!"
		else
			progress.Text = Format.Clock(rewardData.ElapsedTime or 0) .. " / " .. Format.Clock(rewardData.TotalTime or 0)
		end
	end
	if rewardIcon and rewardIcon:IsA("ImageLabel") then
		if rewardData.Icon and rewardData.Icon ~= "" then
			rewardIcon.Image = rewardData.Icon
		end
		local amt = rewardIcon:FindFirstChild("TextLabel")
		if amt and amt:IsA("TextLabel") and rewardData.AmountText then
			amt.Text = rewardData.AmountText
		end
	end
end

-- Locate the Quests template and make a live, visible entry from it.
local function setupEntry()
	local playerGui = player:WaitForChild("PlayerGui", 30)
	if not playerGui then return end
	local hud = playerGui:WaitForChild("HUD", 30)
	if not hud then return end

	local quests = hud:FindFirstChild("Quests", true)
	local template = quests and quests:FindFirstChild("QuestTemplate", true)
	if not quests or not template or not template:IsA("GuiObject") then
		warn("[PlaytimeRewardController] No Quests/QuestTemplate UI found — running headless (listen + :Claim() only).")
		return
	end

	-- Reuse an existing live entry if we already made one (re-Start safety).
	local existing = quests:FindFirstChild("PlaytimeQuest")
	if existing then
		entry = existing
	else
		local clone = template:Clone()
		clone.Name = "PlaytimeQuest"
		clone.Visible = true
		clone.LayoutOrder = -1 -- show first
		clone.Parent = quests
		entry = clone
	end

	-- Click to claim when eligible.
	local e = entry :: Instance
	if e:IsA("GuiButton") then
		(e :: GuiButton).Activated:Connect(function()
			PlaytimeRewardController:Claim()
		end)
	else
		local btn = e:FindFirstChildWhichIsA("GuiButton", true)
		if btn then
			btn.Activated:Connect(function()
				PlaytimeRewardController:Claim()
			end)
		end
	end
end

-- ── Public API ────────────────────────────────────────────────────────────────

function PlaytimeRewardController:GetData()
	return rewardData
end

function PlaytimeRewardController:CanClaim(): boolean
	return rewardData ~= nil and rewardData.CanClaim == true and rewardData.Completed ~= true
end

function PlaytimeRewardController:Claim()
	if isClaiming then return end
	if not self:CanClaim() then return end
	isClaiming = true
	ClaimPlaytimeRewardPacket:Fire({})

	-- Reward feedback (nil-guarded).
	local SFXController = Loader.SFXController
	if SFXController and typeof(SFXController.Play) == "function" then
		pcall(function() SFXController:Play("Claim") end)
	end
	local ConfettiController = Loader.ConfettiController
	if ConfettiController and typeof(ConfettiController.Play) == "function" then
		pcall(function() ConfettiController:Play(40) end)
	end

	task.delay(2, function()
		isClaiming = false
	end)
end

-- ── Lifecycle ─────────────────────────────────────────────────────────────────

function PlaytimeRewardController:Init() end

function PlaytimeRewardController:Start()
	PlaytimeRewardUpdatePacket.OnClientEvent:Connect(function(data)
		rewardData = data
		isClaiming = false
		updateEntry()
	end)

	pcall(setupEntry)

	-- Pull so we never miss the initial push on a laggy join.
	task.defer(function()
		pcall(function()
			RequestPlaytimeDataPacket:Fire({})
		end)
	end)
end

return PlaytimeRewardController
