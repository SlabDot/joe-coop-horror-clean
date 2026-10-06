--!strict
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local PacketGuard = require(ServerScriptService.Modules.PacketGuard)
local PlayerProfile = require(ServerScriptService.Modules.PlayerProfile)
local ProgressionKit = require(ServerScriptService.Modules.ProgressionKit)
local ClassesConfig = require(ReplicatedStorage.Shared.Config.ClassesConfig)
local CraftingConfig = require(ReplicatedStorage.Shared.Config.CraftingConfig)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local Log = require(ReplicatedStorage.Shared.Util.Log)

local ClassSnapshot = Packet("ClassSnapshot")
local RequestClasses = Packet("RequestClasses")
local EquipClass = Packet("EquipClass")
local UnlockClass = Packet("UnlockClass")
local UpgradeClass = Packet("UpgradeClass")
local ClassResult = Packet("ClassResult")
local ClassLeveledUp = Packet("ClassLeveledUp")
local Notify = Packet("Notify")

local DEFAULT_CLASS = "Mechanic"
local EQUIP_GAP = 0.3
-- Perks the client applies to its own feel (prompt holds, material pings), mirrored as
-- "Perk<Name>" Player attributes. The server never reads these back.
local CLIENT_PERKS = { "InteractSpeedMul", "MaterialPingRadius" }

local ClassService = {}

local log = Log.new("ClassService")
local byId: { [string]: ClassesConfig.Class } = {}
local classIds: { string } = {}
local lastEquip: { [Player]: number } = {}

for _, class in ClassesConfig.Classes do
	byId[class.id] = class
	table.insert(classIds, class.id)
end

local function profileData(player: Player): any
	return PlayerProfile.Get(player)
end

local tracks = ProgressionKit.Tracks.new({
	name = "Class",
	tracks = classIds,
	maxLevel = ClassesConfig.MaxLevel,
	xpForLevel = function(level: number): number
		return math.floor(ClassesConfig.XpBase * ClassesConfig.XpGrowth ^ (level - 1))
	end,
	getState = function(player: Player): any
		local data = profileData(player)
		if not data then
			return nil
		end
		if type(data.ClassXp) ~= "table" then
			data.ClassXp = {}
		end
		return data.ClassXp
	end,
	onChanged = function(player: Player)
		(ClassService :: any):SendSnapshot(player)
	end,
	onLevelUp = function(player: Player, classId: string, level: number)
		ClassLeveledUp:FireClient(player, { classId = classId, level = level })
		GameEvents.ClassLevelUp:Fire(player, classId :: any, level)
		Notify:FireClient(player, { text = `{byId[classId].name} reached level {level}!`, kind = "success" })
	end,
})

function ClassService:Owns(player: Player, classId: string): boolean
	local data = profileData(player)
	return data ~= nil and type(data.OwnedClasses) == "table" and data.OwnedClasses[classId] == true
end

function ClassService:Equipped(player: Player): string
	local data = profileData(player)
	local equipped = data and data.EquippedClass
	if type(equipped) == "string" and byId[equipped] and self:Owns(player, equipped) then
		return equipped
	end
	return DEFAULT_CLASS
end

function ClassService:Level(player: Player, classId: string?): number
	return tracks:GetLevel(player, classId or self:Equipped(player))
end

-- A perk of the player's equipped class at its current level. Multipliers default to 1 and
-- flat additions to 0, so a caller can always apply the result.
function ClassService:Perk(player: Player, perk: string): number
	local classId = self:Equipped(player)
	local value = self:PerkAt(classId, perk, tracks:GetLevel(player, classId))
	if value then
		return value
	end
	return if string.sub(perk, -3) == "Mul" then 1 else 0
end

function ClassService:PerkAt(classId: string, perk: string, level: number): number?
	local class = byId[classId]
	local base = class and (class.base :: any)[perk]
	if type(base) ~= "number" then
		return nil
	end
	local perLevel = (class.perLevel :: any)[perk]
	return base + (if type(perLevel) == "number" then perLevel * (level - 1) else 0)
end

function ClassService:KitFor(player: Player): { string }
	local class = byId[self:Equipped(player)]
	local level = self:Level(player)
	local items = {}
	for _, entry in (class and class.kit) or {} do
		if level >= entry.level then
			table.insert(items, entry.item)
		end
	end
	return items
end

-- Nil once the class is at max level.
function ClassService:UpgradeCost(player: Player, classId: string): number?
	local level = tracks:GetLevel(player, classId)
	if level >= ClassesConfig.MaxLevel then
		return nil
	end
	return math.floor(ClassesConfig.UpgradeCostBase * ClassesConfig.UpgradeCostGrowth ^ (level - 1) / 10 + 0.5) * 10
end

function ClassService:Upgrade(player: Player, classId: string): (boolean, string?)
	if not byId[classId] then
		return false, "UnknownClass"
	end
	if not self:Owns(player, classId) then
		return false, "NotOwned"
	end
	if Loader.RoundService:IsInRound(player) then
		return false, "InRound"
	end
	local cost = self:UpgradeCost(player, classId)
	if not cost then
		return false, "MaxLevel"
	end
	local progress = tracks:GetProgress(player, classId)
	local missing = if progress.nextXp then progress.nextXp - progress.levelXp else 0
	if missing <= 0 then
		return false, "MaxLevel"
	end
	if not Loader.CurrencyService:Spend(player, "Currency", cost, `ClassUpgrade:{classId}`) then
		Notify:FireClient(player, { text = "Not enough currency.", kind = "error" })
		return false, "CannotAfford"
	end
	if not tracks:AddXP(player, classId, missing) then
		Loader.CurrencyService:Grant(player, "Currency", cost, "ClassUpgradeRefund")
		log:Warn("upgrading %s for %s failed; refunded", classId, player.Name)
		return false, "GrantFailed"
	end
	return true, nil
end

function ClassService:AddXP(player: Player, amount: number): boolean
	local classId = self:Equipped(player)
	local ok = tracks:AddXP(player, classId, amount)
	if ok then
		GameEvents.ClassXP:Fire(player, classId :: any, amount)
	end
	return ok
end

function ClassService:Grant(player: Player, classId: string): boolean
	if not byId[classId] or not PlayerProfile.IsLoaded(player) then
		return false
	end
	Loader.DataManager:SetValue(player, `OwnedClasses.{classId}`, true)
	GameEvents.ClassUnlocked:Fire(player, classId :: any)
	self:SendSnapshot(player)
	return true
end

function ClassService:Equip(player: Player, classId: string): (boolean, string?)
	if not byId[classId] then
		return false, "UnknownClass"
	end
	if not self:Owns(player, classId) then
		return false, "NotOwned"
	end
	-- Perks are read live, so swapping mid-round would change a player's speed and carry mid-chase.
	if Loader.RoundService:IsInRound(player) then
		return false, "InRound"
	end
	Loader.DataManager:SetValue(player, "EquippedClass", classId)
	GameEvents.ClassEquipped:Fire(player, classId :: any)
	self:SendSnapshot(player)
	return true, nil
end

function ClassService:_perkLines(classId: string, level: number): { string }
	local class = byId[classId]
	local lines = {}
	for perk in class.base :: any do
		local text = ClassesConfig.PerkText[perk]
		local value = self:PerkAt(classId, perk, level)
		if not text or not value then
			continue
		end
		local shown
		if text.style == "Mul" then
			local percent = math.floor((value - 1) * 100 + 0.5)
			shown = `{if percent >= 0 then "+" else ""}{percent}% {text.label}`
		elseif text.style == "Percent" then
			shown = `{math.floor(value * 100 + 0.5)}% {text.label}`
		else
			shown = `+{math.floor(value * 10 + 0.5) / 10} {text.label}`
		end
		table.insert(lines, shown)
	end
	table.sort(lines)
	for _, entry in class.kit or {} do
		local recipe = CraftingConfig.GetRecipe(entry.item)
		local name = if recipe then recipe.Name else entry.item
		table.insert(lines, if level >= entry.level then `Starts with: {name}` else `Lv {entry.level}: starts with {name}`)
	end
	return lines
end

function ClassService:_publishClientPerks(player: Player)
	for _, perk in CLIENT_PERKS do
		player:SetAttribute(`Perk{perk}`, self:Perk(player, perk))
	end
end

function ClassService:SendSnapshot(player: Player)
	if not PlayerProfile.IsLoaded(player) then
		return
	end
	self:_publishClientPerks(player)
	local ShopService = Loader.ShopService
	local equipped = self:Equipped(player)
	local list = {}
	for _, class in ClassesConfig.Classes do
		local progress = tracks:GetProgress(player, class.id)
		local entry = ShopService:FindEntry(class.id)
		local requirement = entry and entry.requirement
		table.insert(list, {
			id = class.id,
			name = class.name,
			blurb = class.blurb,
			owned = self:Owns(player, class.id),
			locked = requirement ~= nil and not ShopService:RequirementMet(player, requirement),
			requirement = if requirement then requirement.text else class.unlock.text,
			price = if entry then entry.price else (class.unlock.price or 0),
			level = progress.level,
			levelXp = progress.levelXp,
			nextXp = progress.nextXp,
			upgradeCost = self:UpgradeCost(player, class.id),
			perks = self:_perkLines(class.id, progress.level),
		})
	end
	ClassSnapshot:FireClient(player, { equipped = equipped, classes = list })
end

function ClassService:Init() end

function ClassService:Start()
	PacketGuard.connect(RequestClasses, "RequestClasses", 1, function(player)
		self:SendSnapshot(player)
	end)

	EquipClass.OnServerEvent:Connect(function(player: Player, data: any)
		if type(data) ~= "table" or type(data.classId) ~= "string" then
			return
		end
		local now = os.clock()
		if now - (lastEquip[player] or 0) < EQUIP_GAP then
			return
		end
		lastEquip[player] = now
		local ok, reason = self:Equip(player, data.classId)
		ClassResult:FireClient(player, { classId = data.classId, action = "Equip", ok = ok, reason = reason })
	end)

	UnlockClass.OnServerEvent:Connect(function(player: Player, data: any)
		if type(data) ~= "table" or type(data.classId) ~= "string" then
			return
		end
		local ok, reason = Loader.ShopService:Buy(player, data.classId)
		ClassResult:FireClient(player, { classId = data.classId, action = "Unlock", ok = ok, reason = reason })
	end)

	UpgradeClass.OnServerEvent:Connect(function(player: Player, data: any)
		if type(data) ~= "table" or type(data.classId) ~= "string" then
			return
		end
		local now = os.clock()
		if now - (lastEquip[player] or 0) < EQUIP_GAP then
			return
		end
		lastEquip[player] = now
		local ok, reason = self:Upgrade(player, data.classId)
		ClassResult:FireClient(player, { classId = data.classId, action = "Upgrade", ok = ok, reason = reason })
	end)

	PlayerProfile.OnLoaded(function(player)
		local data = profileData(player)
		if data and type(data.OwnedClasses) == "table" and not data.OwnedClasses[DEFAULT_CLASS] then
			Loader.DataManager:SetValue(player, `OwnedClasses.{DEFAULT_CLASS}`, true)
		end
		self:SendSnapshot(player)
	end)

	Players.PlayerRemoving:Connect(function(player)
		lastEquip[player] = nil
	end)

	log:Debug("%d classes loaded", #classIds)
end

return ClassService
