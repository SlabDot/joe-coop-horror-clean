--!strict
-- Staff (GDD §14): hiring and upgrades bought with Cash, and CrewKit workers that take jobs from the sim.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local PacketGuard = require(ServerScriptService.Modules.PacketGuard)
local PlayerProfile = require(ServerScriptService.Modules.PlayerProfile)
local CrewKit = require(ServerScriptService.Modules.CrewKit)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local Staff = require(ReplicatedStorage.Shared.Config.Staff)
local Economy = require(ReplicatedStorage.Shared.Util.Economy)

local StaffSnapshot = Packet("StaffSnapshot", Packet.Any)
local RequestStaffData = Packet("RequestStaffData", Packet.Any)
local HireStaff = Packet("HireStaff", Packet.Any)
local UpgradeStaff = Packet("UpgradeStaff", Packet.Any)
local StaffAction = Packet("StaffAction", Packet.Any)
local ActionResult = Packet("ActionResult", Packet.Any)

local REQUEST_GAP = 2
local ACTION_GAP = 0.5

export type StaffRole = GameEvents.StaffRole

export type StaffEntry = {
	count: number,
	level: number,
}

local StaffService = {}

local crew: CrewKit.Crew

local function staffDef(role: string): Staff.StaffDef?
	return (Staff :: any)[role]
end

local function staffOf(player: Player): { [string]: StaffEntry }?
	local data = PlayerProfile.Get(player)
	if not data then
		return nil
	end
	if type(data.Staff) ~= "table" then
		data.Staff = {}
	end
	return data.Staff
end

function StaffService:GetStaff(player: Player, role: StaffRole): StaffEntry
	local staff = staffOf(player)
	local entry: any = staff and staff[role]
	if type(entry) ~= "table" then
		return { count = 0, level = 0 }
	end
	return { count = tonumber(entry.count) or 0, level = tonumber(entry.level) or 0 }
end

function StaffService:GetAll(player: Player): { [StaffRole]: StaffEntry }
	local all = {}
	for role in pairs(Staff) do
		all[role] = self:GetStaff(player, role)
	end
	return all :: any
end

function StaffService:GetHireCost(player: Player, role: StaffRole): number?
	local def = staffDef(role)
	if not def or self:GetStaff(player, role).count >= def.maxCount then
		return nil
	end
	return def.hireCost
end

function StaffService:GetUpgradeCost(player: Player, role: StaffRole): number?
	local entry = self:GetStaff(player, role)
	if entry.count < 1 then
		return nil
	end
	return Economy.StaffUpgradeCost(role, entry.level)
end

function StaffService:Hire(player: Player, role: StaffRole): (boolean, string?)
	local staff = staffOf(player)
	local cost = self:GetHireCost(player, role)
	if not staff or not staffDef(role) then
		return false, "UnknownRole"
	elseif not cost then
		return false, "MaxStaff"
	end
	if not Loader.CurrencyService:Spend(player, "Cash", cost, "Staff") then
		return false, "CantAfford"
	end
	local entry: StaffEntry = self:GetStaff(player, role)
	staff[role] = { count = entry.count + 1, level = math.max(entry.level, 1) }
	GameEvents.StaffHired:Fire(player, role)
	self:SendUpdate(player)
	return true
end

function StaffService:Upgrade(player: Player, role: StaffRole): (boolean, string?)
	local staff = staffOf(player)
	local cost = self:GetUpgradeCost(player, role)
	if not staff or not staffDef(role) then
		return false, "UnknownRole"
	elseif not cost then
		return false, "MaxLevel"
	end
	if not Loader.CurrencyService:Spend(player, "Cash", cost, "Staff") then
		return false, "CantAfford"
	end
	local entry: StaffEntry = self:GetStaff(player, role)
	staff[role] = { count = entry.count, level = entry.level + 1 }
	self:SendUpdate(player)
	return true
end

function StaffService:SendUpdate(player: Player)
	if not PlayerProfile.IsLoaded(player) then
		return
	end
	local roles = {}
	for role, def in pairs(Staff) do
		local entry = self:GetStaff(player, role)
		roles[role] = {
			count = entry.count,
			level = entry.level,
			maxCount = def.maxCount,
			hireCost = self:GetHireCost(player, role),
			upgradeCost = self:GetUpgradeCost(player, role),
			workRate = Economy.StaffWorkRate(role, math.max(entry.level, 1)),
		}
	end
	StaffSnapshot:FireClient(player, { staff = roles })
end

function StaffService:Init()
	local Restaurant = function()
		return Loader.RestaurantService
	end
	crew = CrewKit.new({
		name = "Staff",
		roster = function(player)
			local roster = {}
			for role in pairs(Staff) do
				local entry = self:GetStaff(player, role)
				if entry.count > 0 then
					roster[role] = { count = entry.count, rate = Economy.StaffWorkRate(role, entry.level) }
				end
			end
			return roster
		end,
		handlers = {
			Cleaner = function(player)
				return Restaurant():StaffClean(player)
			end,
			Chef = function(player)
				return Restaurant():StaffCook(player)
			end,
			Waiter = function(player)
				local served, target = Restaurant():StaffServe(player)
				if served then
					return true, target
				end
				return Restaurant():StaffTakeOrder(player)
			end,
			Rancher = function(player)
				local uid = Loader.RanchService:GetReadyAnimals(player)[1]
				if not uid then
					return false
				end
				return Loader.RanchService:CollectAnimal(player, uid, true) > 0, uid
			end,
			Farmer = function(player)
				local uid = Loader.FarmService:GetReadyPlots(player)[1]
				if not uid then
					return false
				end
				return Loader.FarmService:HarvestCrop(player, uid, true) > 0, uid
			end,
		},
		onWork = function(player, role, target)
			StaffAction:FireClient(player, { role = role, action = "Work", targetUid = target })
		end,
	})
end

function StaffService:Start()
	PacketGuard.connect(RequestStaffData, "RequestStaffData", REQUEST_GAP, function(player)
		self:SendUpdate(player)
	end)
	local function bind(packet: any, action: string, run: (Player, StaffRole) -> (boolean, string?))
		packet.OnServerEvent:Connect(function(player: Player, data: any)
			if type(data) ~= "table" or type(data.role) ~= "string" or not staffDef(data.role) then
				return
			end
			if not PacketGuard.allow(player, action, ACTION_GAP) then
				return
			end
			local ok, reason = run(player, data.role :: StaffRole)
			ActionResult:FireClient(player, { action = action, ok = ok, reason = reason, role = data.role })
		end)
	end
	bind(HireStaff, "HireStaff", function(player, role)
		return self:Hire(player, role)
	end)
	bind(UpgradeStaff, "UpgradeStaff", function(player, role)
		return self:Upgrade(player, role)
	end)
	PlayerProfile.OnLoaded(function(player)
		self:SendUpdate(player)
	end)

	local tick = GameConfig.Restaurant.TickSeconds
	while true do
		task.wait(tick)
		for _, player in ipairs(Players:GetPlayers()) do
			if PlayerProfile.IsLoaded(player) then
				crew:Tick(player, tick)
			end
		end
	end
end

return StaffService
