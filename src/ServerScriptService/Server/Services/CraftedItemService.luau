--!strict

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local CraftingConfig = require(ReplicatedStorage.Shared.Config.CraftingConfig)
local Enums = require(ReplicatedStorage.Shared.Config.Enums)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local HotbarConfig = require(ReplicatedStorage.Shared.Config.HotbarConfig)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local Maps = require(ReplicatedStorage.Shared.Util.Maps)
local RoundConfig = require(ReplicatedStorage.Shared.Config.RoundConfig)
local TimerKit = require(ReplicatedStorage.Shared.Util.TimerKit)

local UseItem = Packet("UseItem")
local DropItem = Packet("DropItem")
local InteractResult = Packet("InteractResult")
local Notify = Packet("Notify")

local REACH_SLACK = GameConfig.Interaction.ReachSlack

-- The tag and id attribute each ItemTarget is looked up by. When the client names no target, the
-- nearest one in reach is used, and `prefer` picks the likelier intent among several (a locked
-- door over an open one, an unrigged prop over a rigged one).
local TARGET_LOOKUP: { [string]: { tag: string, attribute: string, prefer: (Instance) -> boolean } } = {
	[Enums.ItemTarget.Door] = {
		tag = "JoeDoor",
		attribute = "DoorId",
		prefer = function(door)
			return door:GetAttribute("Locked") == true
		end,
	},
	[Enums.ItemTarget.Prop] = {
		tag = "JoeSabotage",
		attribute = "SabotageId",
		prefer = function(prop)
			return prop:GetAttribute("Rigged") ~= true
		end,
	},
}

export type UseContext = {
	itemId: string,
	recipe: CraftingConfig.Recipe,
	target: Instance?,
	targetPlayer: Player?,
	position: Vector3,
	facing: Vector3,
	power: number,
}

export type UseHandler = (player: Player, context: UseContext) -> (boolean, string?)

-- A system whose prompts take an item (boards, padlocks, ladder spots, the vault) answers here.
-- Returns nil when nothing of its own is in reach, true when it used the item, false and a reason
-- when it refused. A timed prompt answers false, "HoldPrompt" and the prompt, so the client holds
-- that prompt and the server times the hold like any other.
export type WorldUse = (player: Player, itemId: string, position: Vector3) -> (boolean?, string?, ProximityPrompt?)

local CraftedItemService = {}

local log = Log.new("CraftedItemService")
local byUse: { [string]: UseHandler } = {}
local byItem: { [string]: UseHandler } = {}
local worldUses: { WorldUse } = {}
local cooldowns: { [Player]: { [string]: TimerKit.Timer } } = {}
local warnedMissing: { [string]: boolean } = {}

local function reply(player: Player, itemId: string, ok: boolean, reason: string?, prompt: ProximityPrompt?)
	InteractResult:FireClient(player, { kind = "UseItem", uid = itemId, ok = ok, reason = reason, prompt = prompt })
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

function CraftedItemService:DefineWorldUse(handler: WorldUse)
	table.insert(worldUses, handler)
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

local function resolveTarget(recipe: CraftingConfig.Recipe, uid: any, from: Vector3): (Instance?, string?)
	local lookup = TARGET_LOOKUP[recipe.Target]
	if not lookup then
		return nil, nil
	end

	if type(uid) == "string" then
		for _, instance in Maps.Tagged(lookup.tag) do
			if instance:GetAttribute(lookup.attribute) == uid then
				return instance, nil
			end
		end
		return nil, "UnknownTarget"
	end

	local best: Instance? = nil
	local bestPreferred = false
	local bestDistance = GameConfig.Interaction.Reach + REACH_SLACK
	for _, instance in Maps.Tagged(lookup.tag) do
		local position = positionOf(instance)
		if not position then
			continue
		end
		local distance = (position - from).Magnitude
		if distance > GameConfig.Interaction.Reach + REACH_SLACK then
			continue
		end
		local preferred = lookup.prefer(instance)
		if (preferred and not bestPreferred) or (preferred == bestPreferred and distance < bestDistance) then
			best, bestPreferred, bestDistance = instance, preferred, distance
		end
	end
	if not best then
		return nil, "NoTarget"
	end
	return best, nil
end

local function isHurt(player: Player): boolean
	return Loader.CatchService:CatchesUsed(player) > 0
end

local function distanceTo(other: Player, from: Vector3): number?
	local character = other.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	return if root and root:IsA("BasePart") then (root.Position - from).Magnitude else nil
end

local function nearestHurtTeammate(player: Player, from: Vector3): Player?
	local RoundService = Loader.RoundService
	local best: Player? = nil
	local bestDistance = GameConfig.Interaction.Reach + REACH_SLACK
	for _, other in RoundService:GetPlayers() do
		if other == player or not RoundService:IsInRound(other) or not isHurt(other) then
			continue
		end
		local distance = distanceTo(other, from)
		if distance and distance <= bestDistance then
			best, bestDistance = other, distance
		end
	end
	return best
end

-- A named teammate must be in the round and in reach. Unnamed, the nearest hurt teammate wins,
-- then the user, so a hurt player standing beside a healthy one can still heal.
local function playerTarget(player: Player, from: Vector3, targetUserId: any): (Player?, string?)
	if type(targetUserId) == "number" then
		local target = Players:GetPlayerByUserId(targetUserId)
		if not target or (target ~= player and not Loader.RoundService:IsInRound(target)) then
			return nil, "NoTarget"
		end
		local distance = distanceTo(target, from)
		if not distance or distance > GameConfig.Interaction.Reach + REACH_SLACK then
			return nil, "OutOfReach"
		end
		return target, nil
	end
	local target = nearestHurtTeammate(player, from) or (if isHurt(player) then player else nil)
	if not target then
		return nil, "NotHurt"
	end
	return target, nil
end

local function throwPower(value: any): number
	if type(value) ~= "number" or value ~= value or math.abs(value) == math.huge then
		return 1
	end
	return math.clamp(value, 0, 1)
end

function CraftedItemService:Use(player: Player, itemId: string, targetUid: any, targetUserId: any, power: any): boolean
	if not Loader.RoundService:IsInRound(player) and not Loader.TutorialService:IsActive(player) then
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

	for _, worldUse in worldUses do
		local ok, used, reason, prompt = pcall(worldUse, player, itemId, root.Position)
		if not ok then
			log:Error("world use for '%s' errored: %s", itemId, tostring(used))
		elseif used ~= nil then
			reply(player, itemId, used, if used then nil else reason or "Failed", prompt)
			if used then
				startCooldown(player, itemId, recipe.Cooldown)
				GameEvents.ObjectUsed:Fire(player, itemId, nil)
			end
			return used
		end
	end

	local target, targetProblem = resolveTarget(recipe, targetUid, root.Position)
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
		local problem: string? = nil
		targetPlayer, problem = playerTarget(player, root.Position, targetUserId)
		if not targetPlayer then
			reply(player, itemId, false, problem or "NoTarget")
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
		facing = root.CFrame.LookVector,
		power = throwPower(power),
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
	self:DefineUse(Enums.ItemUse.UnlockDoor, function(player: Player, context: UseContext): (boolean, string?)
		local door = context.target
		if not door or not door:IsA("Model") then
			return false, "NoTarget"
		end
		return Loader.DoorService:Unlock(player, door, context.itemId)
	end)

	self:DefineUse(Enums.ItemUse.DisableTrap, function(player: Player, context: UseContext): (boolean, string?)
		local prop = context.target
		if not prop then
			return false, "NoTarget"
		end
		return Loader.JoeSabotageService:Rig(player, prop)
	end)
	self:DefineUse(Enums.ItemUse.Objective, function(player: Player, context: UseContext): (boolean, string?)
		return false, "UseAtObjective"
	end)
	self:DefineUse(Enums.ItemUse.Reach, function(): (boolean, string?)
		return false, "UseAtLadderSpot"
	end)

	-- A distraction is a noise at a chosen point rather than a bespoke system, so it works as
	-- soon as anything listens to NoiseEmitted.
	self:DefineUse(Enums.ItemUse.Distract, function(player, context)
		local target = context.target
		local position = if target then positionOf(target) else nil
		if not position then
			local params = RaycastParams.new()
			params.FilterType = Enum.RaycastFilterType.Exclude
			params.FilterDescendantsInstances = if player.Character then { player.Character } else {}
			local reach = HotbarConfig.Throw
			local distance = reach.MinDistance + (reach.MaxDistance - reach.MinDistance) * context.power
			local flat = Vector3.new(context.facing.X, 0, context.facing.Z)
			local throw = (if flat.Magnitude > 1e-3 then flat.Unit else Vector3.zAxis) * distance
			local hit = workspace:Raycast(context.position, throw, params)
			position = if hit then hit.Position else context.position + throw
		end
		GameEvents.NoiseEmitted:Fire(player, Enums.NoiseKind.Throw :: any, position :: Vector3, 1)
		return true
	end)

	self:DefineUse(Enums.ItemUse.Stun, function(player: Player, context: UseContext): (boolean, string?)
		return Loader.JoeService:Stun(player, "Item", context.position)
	end)

	self:DefineUse(Enums.ItemUse.Heal, function(player, context)
		local target = context.targetPlayer
		if not target then
			return false, "NoTarget"
		end
		if not Loader.CatchService:Heal(target) then
			return false, "NotHurt"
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

	-- A reveal names the room Joe is in right now; it never shows the player where that is.
	self:DefineUse(Enums.ItemUse.Reveal, function(player)
		local joe = Loader.JoeService:Position()
		local controller = Loader.JoeService:Controller()
		local text = "You can't pick up Joe's signal."
		if controller and controller.state == "carEvent" then
			text = "Joe is away from the house."
		elseif joe then
			local room = Loader.HouseService:RoomAt(joe)
			text = if room then `Joe is in the {room}.`
				elseif joe.Y < RoundConfig.Basement.DepthY then "Joe is in the basement."
				else "Joe is outside."
		end
		Notify:FireClient(player, { text = text, kind = "info" })
		return true
	end)

	UseItem.OnServerEvent:Connect(function(player: Player, data: any)
		if type(data) ~= "table" or type(data.itemId) ~= "string" then
			return
		end
		self:Use(player, data.itemId, data.targetUid, data.targetUserId, data.power)
	end)

	DropItem.OnServerEvent:Connect(function(player: Player, data: any)
		if type(data) ~= "table" or type(data.itemId) ~= "string" then
			return
		end
		local RoundService = Loader.RoundService
		if not RoundService or not RoundService:IsInRound(player) then
			return
		end
		-- Keys and the keycard are one of a kind per round; dropping one would lose it for good.
		local recipe = CraftingConfig.GetRecipe(data.itemId)
		if recipe and recipe.Found and recipe.Use == Enums.ItemUse.Objective then
			reply(player, data.itemId, false, "CannotDrop")
			return
		end
		local InventoryService = Loader.InventoryService
		local carried = InventoryService:FindItem(player, data.itemId)
		local character = player.Character
		local root = character and character:FindFirstChild("HumanoidRootPart")
		if not carried or not root or not root:IsA("BasePart") then
			return
		end
		local charges = carried.charges
		if InventoryService:RemoveItem(player, data.itemId) then
			Loader.ItemSpawnService:Drop(data.itemId, charges, root.Position)
		end
	end)

	GameEvents.RoundEnded:Connect(function()
		table.clear(cooldowns)
	end)

	Players.PlayerRemoving:Connect(function(player)
		cooldowns[player] = nil
	end)
end

return CraftedItemService
