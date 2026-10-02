--!strict
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local RoundConfig = require(ReplicatedStorage.Shared.Config.RoundConfig)

local QueueState = Packet("QueueState")
local SetQueueSettings = Packet("SetQueueSettings")

local GUI_NAME = "QueueSettings"
local IDLE_COLOR = Color3.fromRGB(40, 40, 48)
local PICKED_COLOR = Color3.new(1, 1, 1)

local player = Players.LocalPlayer

local QueueSettingsController = {}

local log = Log.new("QueueSettingsController")
local wasHost = false
local picked = { maxPlayers = RoundConfig.Party.MaxPlayers, friendsOnly = false }

local function find(root: Instance, path: string): Instance?
	local current: Instance? = root
	for segment in string.gmatch(path, "[^/]+") do
		current = current and current:FindFirstChild(segment)
	end
	return current
end

local function setPicked(item: TextButton, on: boolean)
	item.BackgroundColor3 = if on then PICKED_COLOR else IDLE_COLOR
	local gradient = item:FindFirstChildOfClass("UIGradient")
	if gradient then
		gradient.Enabled = on
	end
end

function QueueSettingsController:Init() end

function QueueSettingsController:Start()
	local gui = player:WaitForChild("PlayerGui"):WaitForChild(GUI_NAME, 30)
	local panel = gui and find(gui, "Panel")
	local reopen = gui and find(gui, "Group")
	local friends = panel and find(panel, "Friends")
	local done = panel and find(panel, "Done")
	if
		not (panel and panel:IsA("GuiObject"))
		or not (reopen and reopen:IsA("TextButton"))
		or not (friends and friends:IsA("TextButton"))
		or not (done and done:IsA("TextButton"))
	then
		log:Warn("StarterGui.%s is missing Panel, Group, Panel.Friends or Panel.Done; controller idle", GUI_NAME)
		return
	end
	local panelFrame = panel :: GuiObject
	local reopenButton = reopen :: TextButton
	local friendsButton = friends :: TextButton
	local doneButton = done :: TextButton

	local sizeButtons: { [number]: TextButton } = {}
	for size = 1, RoundConfig.Party.MaxPlayers do
		local item = find(panelFrame, `Sizes/Size{size}`)
		if item and item:IsA("TextButton") then
			sizeButtons[size] = item
			item.Activated:Connect(function()
				SetQueueSettings:Fire({ maxPlayers = size })
			end)
		end
	end

	local function paint()
		for size, item in sizeButtons do
			setPicked(item, size == picked.maxPlayers)
		end
		friendsButton.Text = if picked.friendsOnly then "On" else "Off"
		setPicked(friendsButton, picked.friendsOnly)
	end

	panelFrame.Visible = false
	reopenButton.Visible = false
	friendsButton.Activated:Connect(function()
		SetQueueSettings:Fire({ friendsOnly = not picked.friendsOnly })
	end)
	doneButton.Activated:Connect(function()
		panelFrame.Visible = false
		reopenButton.Visible = true
	end)
	reopenButton.Activated:Connect(function()
		reopenButton.Visible = false
		panelFrame.Visible = true
	end)

	QueueState.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" then
			return
		end
		local isHost = data.inQueue == true and data.isHost == true
		if type(data.maxPlayers) == "number" then
			picked.maxPlayers = data.maxPlayers
		end
		picked.friendsOnly = data.friendsOnly == true
		if isHost and not wasHost then
			panelFrame.Visible = true
			reopenButton.Visible = false
		elseif not isHost then
			panelFrame.Visible = false
			reopenButton.Visible = false
		end
		wasHost = isHost
		paint()
	end)
end

return QueueSettingsController
