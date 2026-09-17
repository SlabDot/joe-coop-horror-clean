--!strict
--[[
	LikeService (server) — ported from the reference skating game onto the
	ModuleLoader framework (NOT Knit).
	Lets visitors "like" another player's plot via the `LikePrompt` baked into
	the plot's LikeSign. Likes are stored per-owner in profile.PlotLikedBy
	([tostring(userId)] = true) and the running count is rendered onto the sign's
	SurfaceGui (LikeSign.Main.LikePlotFrame.Frame.TextLabel).

	The LikeSign can sit nested inside the plot, so it is resolved RECURSIVELY.

	PlotService:AssignPlot calls LikeService:SetupPlot(plotModel, owner) so the
	service knows which player owns each plot and can seed the sign text.

	PUBLIC API (Loader.LikeService):
		:SetupPlot(plotModel, owner)
		:GetLikeCount(owner) -> number
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ProximityPromptService = game:GetService("ProximityPromptService")
local Players = game:GetService("Players")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)

local NotifyPacket = Packet("Notify", Packet.Any)

-- Feature tunables live in GameConfig.Social.Likes.
local LIKES_CFG = (GameConfig.Social and GameConfig.Social.Likes) or {}
local LIKES_ENABLED = LIKES_CFG.Enabled ~= false

local LikeService = {}

local DataManager: any

-- plotModel -> owner Player
local plotOwners: { [Instance]: Player } = {}

local function notify(player: Player, text: string, kind: string?)
	pcall(function()
		NotifyPacket:FireClient(player, { text = text, kind = kind or "info" })
	end)
end

-- Resolved recursively, under either authored name ("LikeSign" or "Like").
local function findLikeSign(plotModel: Instance): Instance?
	return plotModel:FindFirstChild("LikeSign", true) or plotModel:FindFirstChild("Like", true)
end

-- Walk up from the prompt to the owning "Plot_*" model.
local function findPlotFromPart(part: Instance?): Instance?
	local current = part
	while current do
		if string.match(current.Name, "^Plot_") then
			return current
		end
		current = current.Parent
	end
	return nil
end

local function updateSignText(plotModel: Instance, likeCount: number)
	local likeSign = findLikeSign(plotModel)
	if not likeSign then return end
	local label = likeSign:FindFirstChild("TextLabel", true)
	if label and label:IsA("TextLabel") then
		label.Text = tostring(likeCount) .. " Likes"
	end
end

function LikeService:GetLikeCount(owner: Player): number
	DataManager = DataManager or Loader.DataManager
	if not DataManager then return 0 end
	local likedBy = DataManager:GetValue(owner, "PlotLikedBy") or {}
	local count = 0
	for _ in pairs(likedBy) do count += 1 end
	return count
end

function LikeService:TryLike(liker: Player, plotModel: Instance)
	DataManager = DataManager or Loader.DataManager
	if not DataManager then return end

	local owner = plotOwners[plotModel]
	if not owner then
		notify(liker, "This plot has no owner!", "error")
		return
	end
	if owner == liker then
		notify(liker, "You can't like your own plot!", "error")
		return
	end

	local likedBy = DataManager:GetValue(owner, "PlotLikedBy") or {}
	local likerKey = tostring(liker.UserId)
	if likedBy[likerKey] then
		notify(liker, "You already liked this plot!", "error")
		return
	end

	likedBy[likerKey] = true
	DataManager:SetValue(owner, "PlotLikedBy", likedBy)

	local count = 0
	for _ in pairs(likedBy) do count += 1 end
	updateSignText(plotModel, count)

	notify(liker, "You liked " .. owner.DisplayName .. "'s plot!", "success")
	notify(owner, liker.DisplayName .. " liked your plot!", "success")
end

-- Called from PlotService:AssignPlot once the plot has an owner.
function LikeService:SetupPlot(plotModel: Instance, owner: Player)
	plotOwners[plotModel] = owner
	updateSignText(plotModel, self:GetLikeCount(owner))
end

-- Called when the owner leaves so a vacated plot drops its owner and the sign
-- resets (otherwise it keeps showing the departed player's like count).
function LikeService:ClearPlot(plotModel: Instance)
	plotOwners[plotModel] = nil
	updateSignText(plotModel, 0)
end

function LikeService:Init()
	DataManager = Loader.DataManager
end

function LikeService:Start()
	if not LIKES_ENABLED then
		warn("[LikeService] Likes disabled via GameConfig.Social.Likes.Enabled")
		return
	end

	ProximityPromptService.PromptTriggered:Connect(function(prompt, player)
		if prompt.Name ~= "LikePrompt" then return end
		local plotModel = findPlotFromPart(prompt.Parent)
		if plotModel then
			self:TryLike(player, plotModel)
		end
	end)

	-- Drop the ownership mapping when a plot's owner leaves.
	Players.PlayerRemoving:Connect(function(player)
		for plotModel, owner in pairs(plotOwners) do
			if owner == player then
				plotOwners[plotModel] = nil
			end
		end
	end)
end

return LikeService
