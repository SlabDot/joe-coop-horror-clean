--!strict
-- Client mirror of skill XP and levels with a level-up toast. Panels read GetAll and listen to Changed.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Signal = require(ReplicatedStorage.Packages.Signal)
local Skills = require(ReplicatedStorage.Shared.Config.Skills)
local PullRetry = require(ReplicatedStorage.Shared.Util.PullRetry)

local SkillsSnapshot = Packet("SkillsSnapshot", Packet.Any)
local SkillLeveledUp = Packet("SkillLeveledUp", Packet.Any)
local RequestProgressionData = Packet("RequestProgressionData", Packet.Any)

-- Optional ScreenGui built in Studio; Show/Hide toggle it when present.
local PANEL_NAME = "Skills"

export type SkillId = Skills.SkillId

export type SkillView = {
	xp: number,
	level: number,
	levelXp: number,
	nextXp: number?,
}

local SkillsController = {}
SkillsController.Changed = Signal.new()

local skills: { [string]: SkillView } = {}
local received = false

local function toView(raw: any): SkillView?
	if type(raw) ~= "table" then
		return nil
	end
	local xp, level = tonumber(raw.xp), tonumber(raw.level)
	if not xp or not level then
		return nil
	end
	return { xp = xp, level = level, levelXp = tonumber(raw.levelXp) or 0, nextXp = tonumber(raw.nextXp) }
end

local function panel(): ScreenGui?
	local playerGui = Players.LocalPlayer:FindFirstChild("PlayerGui")
	local gui = playerGui and playerGui:FindFirstChild(PANEL_NAME)
	return if gui and gui:IsA("ScreenGui") then gui else nil
end

function SkillsController:Render(data: { [string]: any })
	local nextSkills = {}
	for _, id in ipairs(Skills.Order) do
		local view = toView(data[id])
		if view then
			nextSkills[id] = view
		end
	end
	skills = nextSkills
	self.Changed:Fire(skills)
end

function SkillsController:ShowLevelUp(skill: SkillId, level: number)
	local def = Skills.Skills[skill]
	local Notifications = Loader.NotificationController
	if def and Notifications then
		Notifications:Show(("%s reached level %d!"):format(def.name, level), "success")
	end
end

function SkillsController:GetSkill(skill: SkillId): SkillView?
	return skills[skill]
end

function SkillsController:GetAll(): { [string]: SkillView }
	return skills
end

function SkillsController:Show()
	local gui = panel()
	if gui then
		gui.Enabled = true
	end
end

function SkillsController:Hide()
	local gui = panel()
	if gui then
		gui.Enabled = false
	end
end

function SkillsController:Init() end

function SkillsController:Start()
	SkillsSnapshot.OnClientEvent:Connect(function(data)
		if type(data) ~= "table" or type(data.skills) ~= "table" then
			return
		end
		received = true
		self:Render(data.skills)
	end)
	SkillLeveledUp.OnClientEvent:Connect(function(data)
		if type(data) ~= "table" or type(data.skill) ~= "string" or type(data.level) ~= "number" then
			return
		end
		if (Skills.Skills :: any)[data.skill] then
			self:ShowLevelUp(data.skill, data.level)
		end
	end)
	PullRetry.Run(RequestProgressionData, function()
		return received
	end, "SkillsController")
end

return SkillsController
