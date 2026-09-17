--!strict
-- Staff hire/upgrade panel data: StaffSnapshot mirror, Hire/Upgrade intents and results; toggles the StaffPanel gui.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Signal = require(ReplicatedStorage.Packages.Signal)
local PullRetry = require(ReplicatedStorage.Shared.Util.PullRetry)
local Staff = require(ReplicatedStorage.Shared.Config.Staff)

local StaffSnapshot = Packet("StaffSnapshot", Packet.Any)
local RequestStaffData = Packet("RequestStaffData", Packet.Any)
local HireStaff = Packet("HireStaff", Packet.Any)
local UpgradeStaff = Packet("UpgradeStaff", Packet.Any)
local ActionResult = Packet("ActionResult", Packet.Any)

-- Optional ScreenGui built in Studio.
local PANEL_NAME = "StaffPanel"

local FAILURES: { [string]: string } = {
	CantAfford = "You can't afford that yet.",
	MaxStaff = "You've hired as many as you can.",
	MaxLevel = "Already at max level.",
}

export type StaffRole = Staff.StaffRole

export type RoleView = {
	count: number,
	level: number,
	maxCount: number,
	hireCost: number?,
	upgradeCost: number?,
	workRate: number,
}

local StaffPanelController = {}
StaffPanelController.Changed = Signal.new()

local roles: { [string]: RoleView } = {}
local received = false

local function panel(): ScreenGui?
	local playerGui = Players.LocalPlayer:FindFirstChild("PlayerGui")
	local gui = playerGui and playerGui:FindFirstChild(PANEL_NAME)
	return if gui and gui:IsA("ScreenGui") then gui else nil
end

local function notify(text: string, kind: string)
	local Notifications = Loader.NotificationController
	if Notifications then
		Notifications:Show(text, kind)
	end
end

function StaffPanelController:Render(nextRoles: { [string]: RoleView })
	roles = nextRoles
	self.Changed:Fire(roles)
end

function StaffPanelController:GetRoles(): { [string]: RoleView }
	return roles
end

function StaffPanelController:Hire(role: StaffRole)
	HireStaff:Fire({ role = role })
end

function StaffPanelController:Upgrade(role: StaffRole)
	UpgradeStaff:Fire({ role = role })
end

function StaffPanelController:Show()
	local gui = panel()
	if gui then
		gui.Enabled = true
	end
end

function StaffPanelController:Hide()
	local gui = panel()
	if gui then
		gui.Enabled = false
	end
end

function StaffPanelController:IsOpen(): boolean
	local gui = panel()
	return gui ~= nil and gui.Enabled
end

function StaffPanelController:Init() end

function StaffPanelController:Start()
	StaffSnapshot.OnClientEvent:Connect(function(data)
		if type(data) ~= "table" or type(data.staff) ~= "table" then
			return
		end
		local nextRoles = {}
		for role, raw in pairs(data.staff) do
			if type(role) == "string" and type(raw) == "table" then
				nextRoles[role] = {
					count = tonumber(raw.count) or 0,
					level = tonumber(raw.level) or 0,
					maxCount = tonumber(raw.maxCount) or 0,
					hireCost = tonumber(raw.hireCost),
					upgradeCost = tonumber(raw.upgradeCost),
					workRate = tonumber(raw.workRate) or 0,
				}
			end
		end
		received = true
		self:Render(nextRoles)
	end)
	ActionResult.OnClientEvent:Connect(function(data)
		if type(data) ~= "table" or (data.action ~= "HireStaff" and data.action ~= "UpgradeStaff") then
			return
		end
		local def = (Staff :: any)[data.role]
		local name = if def then def.name else "staff member"
		if data.ok then
			notify(if data.action == "HireStaff" then ("Hired a %s!"):format(name) else ("%s upgraded!"):format(name), "success")
		else
			notify(FAILURES[tostring(data.reason)] or "Couldn't do that.", "error")
		end
	end)
	PullRetry.Run(RequestStaffData, function()
		return received
	end, "StaffPanelController")
end

return StaffPanelController
