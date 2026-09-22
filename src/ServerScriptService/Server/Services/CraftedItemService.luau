--!strict
--[[
	What a crafted item actually does. Effects are registered, not hard-coded, so a new item
	is a config block plus (only if its effect is new) one handler:

		CraftedItemService:DefineUse(Enums.ItemUse.Heal, function(player, context)
			return true
		end)

	A handler returns `ok, reason?`. Returning false leaves the charge unspent, so a use that
	could not land never costs the player anything.

	Resolution order is item id first, then the recipe's Use, so one item can opt out of the
	shared behaviour without a branch inside it.
--]]
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local CraftingConfig = require(ReplicatedStorage.Shared.Config.CraftingConfig)
local Enums = require(ReplicatedStorage.Shared.Config.Enums)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local Maps = require(ReplicatedStorage.Shared.Util.Maps)
local TimerKit = require(ReplicatedStorage.Shared.Util.TimerKit)

local UseItem = Packet("UseItem")
local DropItem = Packet("DropItem")
local InteractResult = Packet("InteractResult")

local REACH_SLACK = 4

-- The tag and id attribute each ItemTarget is looked up by.
local TARGET_LOOKUP: { [string]: { tag: string, attribute: string } } = {
	[Enums.ItemTarget.Door] = { tag = "JoeDoor", attribute = "DoorId" },
	[Enums.ItemTarget.Prop] = { tag = "JoeSabotage", attribute = "SabotageId" },
}

export type UseContext = {
	itemId: string,
	recipe: CraftingConfig.Recipe,
	target: Instance?,
	targetPlayer: Player?,
	position: Vector3,
}

export type UseHandler = (player: Player, context: UseContext) -> (boolean, string?)

local CraftedItemService = {}

local log = Log.new("CraftedItemService")
local byUse: { [string]: UseHandler } = {}
local byItem: { [string]: UseHandler } = {}
local cooldowns: { [Player]: { [string]: TimerKit.Timer } } = {}
local warnedMissing: { [string]: boolean } = {}

local function reply(player: Player, itemId: string, ok: boolean, reason: string?)
	InteractResult:FireClient(player, { kind = "UseItem", uid = itemId, ok = ok, reason = reason })
end

-- Systems this depends on land in later milestones. Saying so once per use, rather than
-- failing silently, is what keeps a half-built item from looking like a bug.
local function notImplemented(system: string): UseHandler
	return function(_player, context)
		if not warnedMissing[context.itemId] then
			warnedMissing[context.itemId] = true
			log:Warn("'%s' needs %s, which does not exist yet; the use is rejected", context.itemId, system)
		end
		return false, "NotImplemented"
	end
end

function CraftedItemService:DefineUse(use: Enums.ItemUse, handler: UseHandler)
	byUse[use] = handler
end

function CraftedItemService:DefineItem(itemId: string, handler: UseHandler)
	byItem[itemId] = handler
end

function CraftedItemService:HandlerFor(itemId: string): UseHandler?
	local direct = byItem[itemId]
	if direct then
		return direct
	end
	local recipe = CraftingConfig.GetRecipe(itemId)
	return if recipe then byUse[recipe.Use] else nil
end

function CraftedItemService:CooldownRemaining(player: Player, itemId: string): number
	local forPlayer = cooldowns[player]
	local timer = forPlayer and forPlayer[itemId]
	return if timer then TimerKit.Remaining(timer) else 0
end

local function startCooldown(player: Player, itemId: string, seconds: number)
	if seconds <= 0 then
		return
	end
	local forPlayer = cooldowns[player]
	if not forPlayer then
		forPlayer = {}
		cooldowns[player] = forPlayer
	end
	forPlayer[itemId] = TimerKit.Start(seconds)
end

local function resolveTarget(recipe: CraftingConfig.Recipe, uid: any): (Instance?, string?)
	local lookup = TARGET_LOOKUP[recipe.Target]
	if not lookup then
		return nil, nil
	end
	if type(uid) ~= "string" then
		return nil, "NoTarget"
	end

	for _, instance in Maps.Tagged(lookup.tag) do
		if instance:GetAttribute(lookup.attribute) == uid then
			return instance, nil
		end
	end
	return nil, "UnknownTarget"
end

local function positionOf(instance: Instance): Vector3?
	if instance:IsA("BasePart") then
		return instance.Position
	end
	if instance:IsA("Model") then
		local pivot = instance:GetPivot()
		return pivot.Position
	end
	return nil
end

function CraftedItemService:Use(player: Player, itemId: string, targetUid: any, targetUserId: any): boolean
	local RoundService = Loader.RoundService
	if not RoundService or not RoundService:IsInRound(player) then
		reply(player, itemId, false, "NotInRound")
		return false
	end

	local recipe = CraftingConfig.GetRecipe(itemId)
	if not recipe then
		reply(player, itemId, false, "UnknownItem")
		return false
	end

	local InventoryService = Loader.InventoryService
	if not InventoryService:FindItem(player, itemId) then
		reply(player, itemId, false, "NotCarried")
		return false
	end
	if self:CooldownRemaining(player, itemId) > 0 then
		reply(player, itemId, false, "OnCooldown")
		return false
	end

	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if not root or not root:IsA("BasePart") then
		reply(player, itemId, false, "NoCharacter")
		return false
	end

	local target, targetProblem = resolveTarget(recipe, targetUid)
	if targetProblem then
		reply(player, itemId, false, targetProblem)
		return false
	end
	if target then
		local targetPosition = positionOf(target)
		if not targetPosition then
			reply(player, itemId, false, "UnknownTarget")
			return false
		end
		if (root.Position - targetPosition).Magnitude > GameConfig.Interaction.Reach + REACH_SLACK then
			reply(player, itemId, false, "OutOfReach")
			return false
		end
	end

	local targetPlayer: Player? = nil
	if recipe.Target == Enums.ItemTarget.Player then
		if type(targetUserId) ~= "number" then
			reply(player, itemId, false, "NoTarget")
			return false
		end
		targetPlayer = Players:GetPlayerByUserId(targetUserId)
		if not targetPlayer then
			reply(player, itemId, false, "UnknownTarget")
			return false
		end
	end

	local handler = self:HandlerFor(itemId)
	if not handler then
		reply(player, itemId, false, "NoHandler")
		log:Warn("no handler for '%s' (Use=%s)", itemId, tostring(recipe.Use))
		return false
	end

	local context: UseContext = {
		itemId = itemId,
		recipe = recipe,
		target = target,
		targetPlayer = targetPlayer,
		position = root.Position,
	}

	local ok, result, reason = pcall(handler, player, context)
	if not ok then
		log:Error("handler for '%s' errored: %s", itemId, tostring(result))
		reply(player, itemId, false, "HandlerError")
		return false
	end
	if not result then
		reply(player, itemId, false, reason or "Failed")
		return false
	end

	-- The charge is spent only once the effect has actually landed.
	InventoryService:ConsumeCharge(player, itemId)
	startCooldown(player, itemId, recipe.Cooldown)
	reply(player, itemId, true, nil)
	GameEvents.ObjectUsed:Fire(player, itemId, if target then target.Name else nil)
	return true
end

function CraftedItemService:Init() end

function CraftedItemService:Start()
	self:DefineUse(Enums.ItemUse.UnlockDoor, notImplemented("DoorService"))
	self:DefineUse(Enums.ItemUse.DisableTrap, notImplemented("JoeSabotageService"))
	self:DefineUse(Enums.ItemUse.Objective, notImplemented("ObjectiveService"))
	self:DefineUse(Enums.ItemUse.Reach, notImplemented("a placeable-prop system"))

	-- A distraction is a noise at a chosen point rather than a bespoke system, so it works as
	-- soon as anything listens to NoiseEmitted.
	self:DefineUse(Enums.ItemUse.Distract, function(player, context)
		local target = context.target
		local position = if target then positionOf(target) or context.position else context.position
		GameEvents.NoiseEmitted:Fire(player, Enums.NoiseKind.Throw :: any, position, 1)
		return true
	end)

	self:DefineUse(Enums.ItemUse.Stun, function(player, context)
		local JoeService = Loader.JoeService
		if not JoeService or typeof(JoeService.Stun) ~= "function" then
			return notImplemented("JoeService")(player, context)
		end
		JoeService:Stun(player, context.position)
		return true
	end)

	self:DefineUse(Enums.ItemUse.Heal, function(player, context)
		local target = context.targetPlayer
		if not target then
			return false, "NoTarget"
		end
		GameEvents.PlayerRevived:Fire(target, player)
		return true
	end)

	-- A full player is rejected rather than fed nothing, so the charge is never burnt for zero.
	self:DefineUse(Enums.ItemUse.Eat, function(player, context)
		local HungerService = Loader.HungerService
		if not HungerService then
			return notImplemented("HungerService")(player, context)
		end
		if HungerService:Feed(player, context.recipe.Nutrition or 0) <= 0 then
			return false, "NotHungry"
		end
		return true
	end)

	-- Reveal is display-only: the client draws it from the state the server already sends.
	self:DefineUse(Enums.ItemUse.Reveal, function()
		return true
	end)

	UseItem.OnServerEvent:Connect(function(player: Player, data: any)
		if type(data) ~= "table" or type(data.itemId) ~= "string" then
			return
		end
		self:Use(player, data.itemId, data.targetUid, data.targetUserId)
	end)

	DropItem.OnServerEvent:Connect(function(player: Player, data: any)
		if type(data) ~= "table" or type(data.itemId) ~= "string" then
			return
		end
		local RoundService = Loader.RoundService
		if not RoundService or not RoundService:IsInRound(player) then
			return
		end
		Loader.InventoryService:RemoveItem(player, data.itemId)
	end)

	GameEvents.RoundEnded:Connect(function()
		table.clear(cooldowns)
	end)

	Players.PlayerRemoving:Connect(function(player)
		cooldowns[player] = nil
	end)
end

return CraftedItemService
