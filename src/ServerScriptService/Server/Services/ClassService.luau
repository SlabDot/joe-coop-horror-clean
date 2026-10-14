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
local UnlockClassPerk = Packet("UpgradeClass")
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

function ClassService:IsAvailable(classId: string): boolean
	local class = byId[classId]
	return class ~= nil and class.comingSoon ~= true
end

function ClassService:Owns(player: Player, classId: string): boolean
	local data = profileData(player)
	return self:IsAvailable(classId)
		and data ~= nil
		and type(data.OwnedClasses) == "table"
		and data.OwnedClasses[classId] == true
end

function ClassService:Equipped(player: Player): string
	local data = profileData(player)
	local equipped = data and data.EquippedClass
	if type(equipped) == "string" and self:Owns(player, equipped) then
		return equipped
	end
	return DEFAULT_CLASS
end

function ClassService:Level(player: Player, classId: string?): number
	return tracks:GetLevel(player, classId or self:Equipped(player))
end

-- The first perk comes with the class, so an owned class always has at least one.
function ClassService:PerksUnlocked(player: Player, classId: string): number
	local class = byId[classId]
	if not class or not self:Owns(player, classId) then
		return 0
	end
	local data = profileData(player)
	local saved = type(data.ClassPerks) == "table" and tonumber(data.ClassPerks[classId]) or 0
	return math.clamp(math.floor(saved), 1, #class.perks)
end

local function statAt(perk: ClassesConfig.Perk, stat: string, level: number): number?
	local base = (perk.stats :: any)[stat]
	if type(base) ~= "number" then
		return nil
	end
	local perLevel = perk.perLevel and (perk.perLevel :: any)[stat]
	return base + (if type(perLevel) == "number" then perLevel * (level - 1) else 0)
end

-- A stat of the player's equipped class from its unlocked perks at its current level.
-- Multipliers default to 1 and flat additions to 0, so a caller can always apply the result.
function ClassService:Perk(player: Player, stat: string): number
	local isMul = string.sub(stat, -3) == "Mul"
	local value = if isMul then 1 else 0
	local classId = self:Equipped(player)
	local class = byId[classId]
	if not class then
		return value
	end
	local level = tracks:GetLevel(player, classId)
	for index = 1, self:PerksUnlocked(player, classId) do
		local amount = statAt(class.perks[index], stat, level)
		if amount then
			value = if isMul then value * amount else value + amount
		end
	end
	return value
end

function ClassService:KitFor(player: Player): { string }
	local classId = self:Equipped(player)
	local class = byId[classId]
	local items = {}
	for index = 1, self:PerksUnlocked(player, classId) do
		for _, item in class.perks[index].kit or {} do
			table.insert(items, item)
		end
	end
	return items
end

-- Nil when every perk of the class is already unlocked.
function ClassService:NextPerkPrice(player: Player, classId: string): number?
	local class = byId[classId]
	local nextPerk = class and class.perks[self:PerksUnlocked(player, classId) + 1]
	return if nextPerk then nextPerk.price else nil
end

function ClassService:UnlockPerk(player: Player, classId: string): (boolean, string?)
	if not self:Owns(player, classId) then
		return false, "NotOwned"
	end
	if Loader.RoundService:IsInRound(player) then
		return false, "InRound"
	end
	local unlocked = self:PerksUnlocked(player, classId)
	local perk = byId[classId].perks[unlocked + 1]
	if not perk then
		return false, "AllUnlocked"
	end
	if perk.price > 0 and not Loader.CurrencyService:Spend(player, "Currency", perk.price, `ClassPerk:{classId}`) then
		Notify:FireClient(player, { text = "Not enough currency.", kind = "error" })
		return false, "CannotAfford"
	end
	if Loader.DataManager:SetValue(player, `ClassPerks.{classId}`, unlocked + 1) == nil then
		if perk.price > 0 then
			Loader.CurrencyService:Grant(player, "Currency", perk.price, "ClassPerkRefund")
		end
		log:Warn("unlocking %s perk %d for %s failed; refunded", classId, unlocked + 1, player.Name)
		return false, "GrantFailed"
	end
	Notify:FireClient(player, { text = `{byId[classId].name}: {perk.name} unlocked!`, kind = "success" })
	self:SendSnapshot(player)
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
	if not self:IsAvailable(classId) or not PlayerProfile.IsLoaded(player) then
		return false
	end
	if Loader.DataManager:SetValue(player, `OwnedClasses.{classId}`, true) == nil then
		return false
	end
	GameEvents.ClassUnlocked:Fire(player, classId :: any)
	self:SendSnapshot(player)
	return true
end

function ClassService:Equip(player: Player, classId: string): (boolean, string?)
	if not byId[classId] then
		return false, "UnknownClass"
	end
	if not self:IsAvailable(classId) then
		return false, "ComingSoon"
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

local function describe(perk: ClassesConfig.Perk, level: number): string
	local parts = {}
	for stat in perk.stats :: any do
		local text = ClassesConfig.PerkText[stat]
		local value = statAt(perk, stat, level)
		if not text or not value then
			continue
		end
		if text.style == "Mul" then
			local percent = math.floor((value - 1) * 100 + 0.5)
			table.insert(parts, `{if percent >= 0 then "+" else ""}{percent}% {text.label}`)
		elseif text.style == "Percent" then
			table.insert(parts, `{math.floor(value * 100 + 0.5)}% {text.label}`)
		elseif text.style == "Add" then
			table.insert(parts, `+{math.floor(value * 10 + 0.5) / 10} {text.label}`)
		else
			table.insert(parts, text.label)
		end
	end
	table.sort(parts)
	if perk.kit and #perk.kit > 0 then
		local names = {}
		for _, item in perk.kit do
			local recipe = CraftingConfig.GetRecipe(item)
			table.insert(names, if recipe then recipe.Name else item)
		end
		table.insert(parts, `starts with {table.concat(names, " + ")}`)
	end
	return table.concat(parts, ", ")
end

function ClassService:_perkRows(player: Player, classId: string, level: number): { any }
	local unlocked = self:PerksUnlocked(player, classId)
	local rows = {}
	for index, perk in byId[classId].perks do
		table.insert(rows, {
			name = perk.name,
			text = describe(perk, level),
			price = perk.price,
			owned = index <= unlocked,
		})
	end
	return rows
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
			icon = class.icon,
			owned = self:Owns(player, class.id),
			locked = requirement ~= nil and not ShopService:RequirementMet(player, requirement),
			requirement = if requirement then requirement.text else class.unlock.text,
			price = if entry then entry.price else (class.unlock.price or 0),
			level = progress.level,
			levelXp = progress.levelXp,
			nextXp = progress.nextXp,
			comingSoon = class.comingSoon == true,
			nextPerkPrice = self:NextPerkPrice(player, class.id),
			perks = self:_perkRows(player, class.id, progress.level),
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
		if not self:IsAvailable(data.classId) then
			ClassResult:FireClient(player, { classId = data.classId, action = "Unlock", ok = false, reason = "ComingSoon" })
			return
		end
		local ok, reason = Loader.ShopService:Buy(player, data.classId)
		ClassResult:FireClient(player, { classId = data.classId, action = "Unlock", ok = ok, reason = reason })
	end)

	UnlockClassPerk.OnServerEvent:Connect(function(player: Player, data: any)
		if type(data) ~= "table" or type(data.classId) ~= "string" then
			return
		end
		local now = os.clock()
		if now - (lastEquip[player] or 0) < EQUIP_GAP then
			return
		end
		lastEquip[player] = now
		local ok, reason = self:UnlockPerk(player, data.classId)
		ClassResult:FireClient(player, { classId = data.classId, action = "Perk", ok = ok, reason = reason })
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
