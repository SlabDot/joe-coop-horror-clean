--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local HudKit = require(ReplicatedStorage.Shared.Util.HudKit)
local RoundConfig = require(ReplicatedStorage.Shared.Config.RoundConfig)

local QueueState = Packet("QueueState")
local SetQueueSettings = Packet("SetQueueSettings")

local PANEL_NAME = "StartGame"
local PICKED_TRANSPARENCY = 0
local IDLE_TRANSPARENCY = 0.55
local START_TEXT = "Start"
local STARTING_TEXT = "Starting..."

local StartGameController = {}

local picked = { maxPlayers = RoundConfig.Party.MaxPlayers, friendsOnly = false }
local starting = false

local function dim(button: Instance?, transparency: number)
	if button and button:IsA("GuiObject") then
		button.BackgroundTransparency = transparency
	end
	local label = button and button:FindFirstChild("TextLabel")
	if label and label:IsA("TextLabel") then
		label.TextTransparency = transparency * 0.6
	end
end

local function setToggle(toggle: Instance?, on: boolean)
	local onImage = toggle and toggle:FindFirstChild("On")
	local offImage = toggle and toggle:FindFirstChild("Off")
	if onImage and onImage:IsA("ImageLabel") then
		onImage.ImageTransparency = if on then 0 else 1
	end
	if offImage and offImage:IsA("ImageLabel") then
		offImage.ImageTransparency = if on then 1 else 0
	end
end

function StartGameController:Init() end

function StartGameController:Start()
	local panel = HudKit.Panel(PANEL_NAME)
	if not panel then
		warn("[StartGameController] Lobby.StartGame not found")
		return
	end
	local sizes = panel:FindFirstChild("ServerSize")
	local friends = panel:FindFirstChild("FriendsOnly")
	local start = panel:FindFirstChild("Start")

	-- The panel may offer more sizes than a round allows; those are hidden, not clamped silently.
	local sizeButtons: { [number]: GuiObject } = {}
	if sizes then
		for _, item in sizes:GetChildren() do
			local size = tonumber(item.Name)
			if not size or not item:IsA("GuiObject") then
				continue
			end
			item.Visible = size <= RoundConfig.Party.MaxPlayers
			if item.Visible then
				sizeButtons[size] = item
				HudKit.Button(item, function()
					SetQueueSettings:Fire({ maxPlayers = size })
				end)
			end
		end
	end

	local function paint()
		for size, item in sizeButtons do
			dim(item, if size == picked.maxPlayers then PICKED_TRANSPARENCY else IDLE_TRANSPARENCY)
		end
		setToggle(friends, picked.friendsOnly)
		HudKit.SetLabel(start, "TextLabel", if starting then STARTING_TEXT else START_TEXT)
	end

	HudKit.Button(friends, function()
		SetQueueSettings:Fire({ friendsOnly = not picked.friendsOnly })
	end)
	HudKit.Button(start, function()
		if starting then
			return
		end
		starting = true
		paint()
		SetQueueSettings:Fire({ start = true })
	end)

	panel.Visible = false
	paint()

	QueueState.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" then
			return
		end
		local isHost = data.inQueue == true and data.isHost == true
		if type(data.maxPlayers) == "number" then
			picked.maxPlayers = data.maxPlayers
		end
		picked.friendsOnly = data.friendsOnly == true
		if not isHost then
			starting = false
		end
		panel.Visible = isHost
		paint()
	end)
end

return StartGameController
