--!strict
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local ItemGrip = require(ReplicatedStorage.Shared.Util.ItemGrip)
local ItemPreview = require(ReplicatedStorage.Shared.Util.ItemPreview)
local Log = require(ReplicatedStorage.Shared.Util.Log)

local HoldItem = Packet("HoldItem")

local HELD_NAME = "HeldItem"
local CARRYING_PROP = "CarryingProp"
local POLL_SECONDS = 0.5
-- Roblox's own "holding a tool" poses, the ones the default Animate script plays for an equipped
-- Tool: they raise the right arm forward so the item points out in front.
local HOLD_ANIMATIONS: { [Enum.HumanoidRigType]: string } = {
	[Enum.HumanoidRigType.R15] = "rbxassetid://507768375",
	[Enum.HumanoidRigType.R6] = "rbxassetid://182393478",
}
local HOLD_FADE = 0.15
local STRIPPED = { "BaseScript", "ProximityPrompt", "Sound", "ClickDetector" }

type Held = {
	itemId: string,
	model: Model?,
	character: Model?,
	pose: AnimationTrack?,
}

-- Shows the crafted item a player has chosen in their hand, for everyone. Display only: the
-- server still checks the item is carried on every use.
local HeldItemService = {}

local log = Log.new("HeldItemService")
local held: { [Player]: Held } = {}

local function canShow(player: Player, itemId: string): boolean
	if not Loader.RoundService:IsInRound(player) and not Loader.TutorialService:IsActive(player) then
		return false
	end
	local character = player.Character
	if character and character:GetAttribute(CARRYING_PROP) == true then
		return false
	end
	return Loader.InventoryService:FindItem(player, itemId) ~= nil and not Loader.HidingService:IsHidden(player)
end

local function buildModel(itemId: string): Model?
	local template = ItemPreview.Template("Item", itemId)
	if not template then
		return nil
	end
	local model: Model
	if template:IsA("Model") then
		model = template:Clone()
	elseif template:IsA("BasePart") then
		model = Instance.new("Model")
		local part = template:Clone()
		part.Parent = model
		model.PrimaryPart = part
	else
		return nil
	end
	model.Name = HELD_NAME
	model:SetAttribute("ItemId", itemId)
	for _, descendant in model:GetDescendants() do
		for _, className in STRIPPED do
			if descendant:IsA(className) then
				descendant:Destroy()
				break
			end
		end
	end
	local root = model.PrimaryPart or model:FindFirstChildWhichIsA("BasePart", true)
	if not root then
		model:Destroy()
		return nil
	end
	model.PrimaryPart = root
	for _, part in model:GetDescendants() do
		if part:IsA("BasePart") then
			part.Anchored = false
			part.CanCollide = false
			part.CanQuery = false
			part.CanTouch = false
			part.Massless = true
		end
	end
	return model
end

local function playPose(character: Model): AnimationTrack?
	local humanoid = character:FindFirstChildOfClass("Humanoid")
	local animator = humanoid and humanoid:FindFirstChildOfClass("Animator")
	local id = humanoid and HOLD_ANIMATIONS[humanoid.RigType]
	if not animator or not id then
		return nil
	end
	local animation = Instance.new("Animation")
	animation.AnimationId = id
	local ok, track = pcall(function()
		return animator:LoadAnimation(animation)
	end)
	if not ok or not track then
		return nil
	end
	track.Priority = Enum.AnimationPriority.Action
	track.Looped = true
	track:Play(HOLD_FADE)
	return track
end

local function detach(entry: Held)
	if entry.model then
		entry.model:Destroy()
		entry.model = nil
	end
	if entry.pose then
		entry.pose:Stop(HOLD_FADE)
		entry.pose:Destroy()
		entry.pose = nil
	end
	entry.character = nil
end

local function attach(player: Player, entry: Held)
	local character = player.Character
	local hand = character and ItemGrip.Hand(character)
	if not character or not hand then
		return
	end
	local model = buildModel(entry.itemId)
	if not model then
		return
	end
	ItemGrip.PlaceInHand(model, character, entry.itemId)
	for _, part in model:GetDescendants() do
		if part:IsA("BasePart") then
			local weld = Instance.new("WeldConstraint")
			weld.Part0 = hand
			weld.Part1 = part
			weld.Parent = part
		end
	end
	model.Parent = character
	entry.model = model
	entry.character = character
	entry.pose = playPose(character)
end

-- Shows or hides the model to match what is allowed right now: the item can be spent, the round
-- can end, or the player can climb into a locker while it is chosen.
local function refresh(player: Player, entry: Held)
	local allowed = canShow(player, entry.itemId)
	local current = entry.model ~= nil and entry.model.Parent ~= nil and entry.character == player.Character
	if allowed and not current then
		detach(entry)
		attach(player, entry)
	elseif not allowed and entry.model then
		detach(entry)
	end
end

function HeldItemService:Held(player: Player): string?
	local entry = held[player]
	return if entry then entry.itemId else nil
end

function HeldItemService:Set(player: Player, itemId: string?)
	local entry = held[player]
	if entry and entry.itemId == itemId then
		return
	end
	if entry then
		detach(entry)
		held[player] = nil
	end
	if not itemId or Loader.InventoryService:FindItem(player, itemId) == nil then
		return
	end
	local fresh: Held = { itemId = itemId, model = nil, character = nil, pose = nil }
	held[player] = fresh
	if canShow(player, itemId) then
		attach(player, fresh)
	end
	log:Debug("%s holds %s", player.Name, itemId)
end

function HeldItemService:Init() end

function HeldItemService:Start()
	HoldItem.OnServerEvent:Connect(function(player: Player, data: any)
		if type(data) ~= "table" then
			return
		end
		local itemId = data.itemId
		if itemId ~= nil and type(itemId) ~= "string" then
			return
		end
		self:Set(player, itemId)
	end)

	Players.PlayerRemoving:Connect(function(player)
		local entry = held[player]
		if entry then
			detach(entry)
		end
		held[player] = nil
	end)

	task.spawn(function()
		while true do
			task.wait(POLL_SECONDS)
			for player, entry in held do
				if not player.Parent or Loader.InventoryService:FindItem(player, entry.itemId) == nil then
					detach(entry)
					held[player] = nil
				else
					local ok, err = pcall(refresh, player, entry)
					if not ok then
						log:Error("refresh failed for %s: %s", player.Name, tostring(err))
					end
				end
			end
		end
	end)
end

return HeldItemService
