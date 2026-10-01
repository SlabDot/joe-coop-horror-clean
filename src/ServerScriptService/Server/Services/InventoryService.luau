--!strict
-- The per-round carry: materials and crafted items. Match state, never saved. A player who is
-- caught for good or leaves mid-round puts what they held back in the house for the team.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local CraftingConfig = require(ReplicatedStorage.Shared.Config.CraftingConfig)
local Enums = require(ReplicatedStorage.Shared.Config.Enums)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local Log = require(ReplicatedStorage.Shared.Util.Log)

local CarrySnapshot = Packet("CarrySnapshot")

local ITEM_SPREAD = 2

export type CarriedItem = {
	itemId: string,
	charges: number,
}

export type Carry = {
	materials: { [string]: number },
	items: { CarriedItem },
}

local InventoryService = {}

local log = Log.new("InventoryService")
local carried: { [Player]: Carry } = {}

local function materialCapacity(player: Player): number
	local ClassService = Loader.ClassService
	local bonus = if ClassService then ClassService:Perk(player, "CarryCapacityAdd") else 0
	return CraftingConfig.Carry.MaterialCapacity + math.floor(bonus)
end

local function emptyCarry(): Carry
	return { materials = {}, items = {} }
end

local function carryOf(player: Player): Carry
	local carry = carried[player]
	if not carry then
		carry = emptyCarry()
		carried[player] = carry
	end
	return carry
end

-- The map holds only positive counts, so a spent-out material is removed rather than left at 0
-- and shown as an empty row on the client.
local function setMaterial(carry: Carry, materialId: string, count: number)
	local materials = carry.materials :: { [string]: number? }
	materials[materialId] = if count > 0 then count else nil
end

local function materialUnits(carry: Carry): number
	local total = 0
	for _, count in carry.materials do
		total += count
	end
	return total
end

local function rootPosition(player: Player): Vector3?
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	return if root and root:IsA("BasePart") then root.Position else nil
end

local function push(player: Player)
	if not player.Parent then
		return
	end
	local carry = carryOf(player)
	CarrySnapshot:FireClient(player, {
		materials = table.clone(carry.materials),
		items = table.clone(carry.items),
		materialUnits = materialUnits(carry),
		materialCapacity = materialCapacity(player),
		itemCapacity = CraftingConfig.Carry.ItemCapacity,
	})
end

function InventoryService:Get(player: Player): Carry
	return carryOf(player)
end

function InventoryService:MaterialCount(player: Player, materialId: string): number
	return carryOf(player).materials[materialId] or 0
end

function InventoryService:FreeMaterialSpace(player: Player): number
	return math.max(0, materialCapacity(player) - materialUnits(carryOf(player)))
end

-- How many units of `materialId` this player could actually take right now: the smaller of the
-- total carry headroom and what is left of that material's own stack.
function InventoryService:RoomFor(player: Player, materialId: string): number
	local material = CraftingConfig.Materials[materialId]
	if not material then
		return 0
	end
	local stackRoom = math.max(0, material.StackSize - self:MaterialCount(player, materialId))
	return math.min(stackRoom, self:FreeMaterialSpace(player))
end

function InventoryService:AddMaterial(player: Player, materialId: string, amount: number): number
	local room = self:RoomFor(player, materialId)
	local granted = math.min(room, math.max(0, amount))
	if granted <= 0 then
		return 0
	end

	local carry = carryOf(player)
	carry.materials[materialId] = (carry.materials[materialId] or 0) + granted
	push(player)
	return granted
end

function InventoryService:HasMaterials(player: Player, cost: { [string]: number }): boolean
	local carry = carryOf(player)
	for materialId, needed in cost do
		if (carry.materials[materialId] or 0) < needed then
			return false
		end
	end
	return true
end

-- Every material in `cost` at once, or nothing: a partial spend would strand the player with
-- an uncraftable remainder and no way to get the rest back.
function InventoryService:SpendMaterials(player: Player, cost: { [string]: number }): boolean
	if not self:HasMaterials(player, cost) then
		return false
	end

	local carry = carryOf(player)
	for materialId, needed in cost do
		setMaterial(carry, materialId, (carry.materials[materialId] or 0) - needed)
	end
	push(player)
	return true
end

-- The freed space can be refilled while a craft runs, so a refund that no longer fits lands at
-- the player's feet. Without a character there is nowhere to put it, so it is kept over capacity.
function InventoryService:RefundMaterials(player: Player, cost: { [string]: number })
	local carry = carryOf(player)
	local at = rootPosition(player)
	local overflow: { [string]: number } = {}
	for materialId, amount in cost do
		local kept = if at then math.min(amount, self:RoomFor(player, materialId)) else amount
		carry.materials[materialId] = (carry.materials[materialId] or 0) + kept
		if amount > kept then
			overflow[materialId] = amount - kept
		end
	end
	if at and next(overflow) then
		Loader.MaterialService:Spill(at, overflow)
	end
	push(player)
end

function InventoryService:MissingFor(player: Player, cost: { [string]: number }): { [string]: number }
	local carry = carryOf(player)
	local missing: { [string]: number } = {}
	for materialId, needed in cost do
		local short = needed - (carry.materials[materialId] or 0)
		if short > 0 then
			missing[materialId] = short
		end
	end
	return missing
end

function InventoryService:ItemCount(player: Player): number
	return #carryOf(player).items
end

function InventoryService:HasItemSpace(player: Player): boolean
	return self:ItemCount(player) < CraftingConfig.Carry.ItemCapacity
end

function InventoryService:FindItem(player: Player, itemId: string): CarriedItem?
	for _, item in carryOf(player).items do
		if item.itemId == itemId then
			return item
		end
	end
	return nil
end

function InventoryService:AddItem(player: Player, itemId: string, charges: number): boolean
	if not self:HasItemSpace(player) then
		return false
	end
	table.insert(carryOf(player).items, { itemId = itemId, charges = charges })
	push(player)
	return true
end

function InventoryService:RemoveItem(player: Player, itemId: string): boolean
	local items = carryOf(player).items
	for index, item in items do
		if item.itemId == itemId then
			table.remove(items, index)
			push(player)
			return true
		end
	end
	return false
end

function InventoryService:CountItem(player: Player, itemId: string): number
	local total = 0
	for _, item in carryOf(player).items do
		if item.itemId == itemId then
			total += 1
		end
	end
	return total
end

function InventoryService:HasItems(player: Player, cost: { [string]: number }): boolean
	for itemId, needed in cost do
		if self:CountItem(player, itemId) < needed then
			return false
		end
	end
	return true
end

function InventoryService:MissingItemsFor(player: Player, cost: { [string]: number }): { [string]: number }
	local missing: { [string]: number } = {}
	for itemId, needed in cost do
		local short = needed - self:CountItem(player, itemId)
		if short > 0 then
			missing[itemId] = short
		end
	end
	return missing
end

-- Every item in `cost` at once, or nothing, and the removed entries come back so a cancel can
-- restore them with the charges they actually had rather than a fresh full stack.
function InventoryService:SpendItems(player: Player, cost: { [string]: number }): { CarriedItem }?
	if not self:HasItems(player, cost) then
		return nil
	end

	local items = carryOf(player).items
	local removed: { CarriedItem } = {}
	for itemId, needed in cost do
		for _ = 1, needed do
			for index, item in items do
				if item.itemId == itemId then
					table.insert(removed, table.remove(items, index) :: CarriedItem)
					break
				end
			end
		end
	end
	push(player)
	return removed
end

-- Deliberately skips the capacity check: these entries were already the player's, and a full
-- pack at refund time must not be what makes them disappear.
function InventoryService:RestoreItems(player: Player, removed: { CarriedItem })
	if #removed == 0 then
		return
	end
	local items = carryOf(player).items
	for _, item in removed do
		table.insert(items, item)
	end
	push(player)
end

-- Spends one charge and drops the item when the last one goes. Returns false when the player
-- does not hold the item at all, which is the caller's cue to reject the intent.
function InventoryService:ConsumeCharge(player: Player, itemId: string): boolean
	local item = self:FindItem(player, itemId)
	if not item then
		return false
	end

	item.charges -= 1
	if item.charges <= 0 then
		self:RemoveItem(player, itemId)
	else
		push(player)
	end
	return true
end

-- Half the carried materials, rounded down, per CraftingConfig.Carry.DropFractionOnDown.
-- Returns what was lost so the caller can spill it into the world.
function InventoryService:DropOnDown(player: Player): { [string]: number }
	local carry = carryOf(player)
	local dropped: { [string]: number } = {}

	for materialId, count in carry.materials do
		local lose = math.floor(count * CraftingConfig.Carry.DropFractionOnDown)
		if lose > 0 then
			dropped[materialId] = lose
			setMaterial(carry, materialId, count - lose)
		end
	end

	if next(dropped) then
		push(player)
	end
	return dropped
end

local function isObjectiveKey(itemId: string): boolean
	local recipe = CraftingConfig.GetRecipe(itemId)
	return recipe ~= nil and recipe.Found == true and recipe.Use == Enums.ItemUse.Objective
end

-- Everything the player carries goes back into the house, so a lost crafter never takes the
-- team's only Ladder or Crowbar with them. Objective keys are ObjectiveService's to return.
function InventoryService:SpillAll(player: Player, reason: string)
	Loader.CraftingService:Cancel(player, reason)
	local carry = carried[player]
	if not carry then
		return
	end
	local at = rootPosition(player)
	if at then
		local spilled = 0
		for _, item in carry.items do
			if isObjectiveKey(item.itemId) then
				continue
			end
			local angle = spilled * math.pi * 2 / CraftingConfig.Carry.ItemCapacity
			spilled += 1
			local offset = Vector3.new(math.cos(angle), 0, math.sin(angle)) * ITEM_SPREAD
			Loader.ItemSpawnService:Drop(item.itemId, item.charges, at + offset)
		end
		if next(carry.materials) then
			Loader.MaterialService:Spill(at, table.clone(carry.materials))
		end
	else
		log:Warn("%s has no character, so their carry is lost", player.Name)
	end
	if player.Parent then
		self:Clear(player)
	else
		carried[player] = nil
	end
end

function InventoryService:Clear(player: Player)
	carried[player] = emptyCarry()
	push(player)
end

function InventoryService:ClearAll()
	for player in carried do
		carried[player] = emptyCarry()
		push(player)
	end
end

function InventoryService:Push(player: Player)
	push(player)
end

function InventoryService:Init() end

function InventoryService:Start()
	GameEvents.RoundStarted:Connect(function()
		self:ClearAll()
	end)

	GameEvents.RoundEnded:Connect(function()
		self:ClearAll()
	end)

	-- A grab fires before the catch sends the player back to the yard, so the materials land
	-- where Joe caught them.
	local function spill(player: Player)
		local character = player.Character
		local root = character and character:FindFirstChild("HumanoidRootPart")
		local dropped = self:DropOnDown(player)
		if next(dropped) and root and root:IsA("BasePart") then
			Loader.MaterialService:Spill(root.Position, dropped)
			log:Debug("%s dropped materials on being caught", player.Name)
		end
	end
	GameEvents.PlayerDowned:Connect(spill)
	GameEvents.PlayerGrabbed:Connect(spill)
	GameEvents.PlayerCaught:Connect(function(player: Player)
		self:SpillAll(player, "Caught")
	end)

	-- Deferred so RoundService's own PlayerRemoving can still spill the carry into the house.
	Players.PlayerRemoving:Connect(function(player)
		task.defer(function()
			carried[player] = nil
		end)
	end)
end

return InventoryService
