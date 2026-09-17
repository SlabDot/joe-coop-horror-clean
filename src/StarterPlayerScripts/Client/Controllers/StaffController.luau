--!strict
-- Client mirror of hired staff and their work pulses (StaffAction), for staff rigs and effects to listen to.
local ReplicatedStorage = game:GetService("ReplicatedStorage")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Signal = require(ReplicatedStorage.Packages.Signal)
local Staff = require(ReplicatedStorage.Shared.Config.Staff)

local StaffSnapshot = Packet("StaffSnapshot", Packet.Any)
local StaffAction = Packet("StaffAction", Packet.Any)

export type StaffRole = Staff.StaffRole

export type StaffMember = {
	role: StaffRole,
	count: number,
	level: number,
}

export type StaffActionData = {
	role: StaffRole,
	action: string,
	targetUid: string?,
}

local StaffController = {}
StaffController.Changed = Signal.new()
StaffController.ActionPlayed = Signal.new()

local members: { StaffMember } = {}

function StaffController:ApplySnapshot(nextMembers: { StaffMember })
	members = nextMembers
	self.Changed:Fire(members)
end

function StaffController:PlayAction(data: StaffActionData)
	self.ActionPlayed:Fire(data)
end

function StaffController:GetMembers(): { StaffMember }
	return members
end

function StaffController:ClearAll()
	self:ApplySnapshot({})
end

function StaffController:Init() end

function StaffController:Start()
	StaffSnapshot.OnClientEvent:Connect(function(data)
		if type(data) ~= "table" or type(data.staff) ~= "table" then
			return
		end
		local nextMembers = {}
		for role, raw in pairs(data.staff) do
			local count = type(raw) == "table" and tonumber(raw.count) or 0
			if (Staff :: any)[role] and count and count > 0 then
				table.insert(nextMembers, { role = role, count = count, level = tonumber(raw.level) or 1 })
			end
		end
		self:ApplySnapshot(nextMembers)
	end)
	StaffAction.OnClientEvent:Connect(function(data)
		if type(data) ~= "table" or not (Staff :: any)[data.role] then
			return
		end
		self:PlayAction({
			role = data.role,
			action = tostring(data.action),
			targetUid = if type(data.targetUid) == "string" then data.targetUid else nil,
		})
	end)
end

return StaffController
