local TweenService      = game:GetService("TweenService")
local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService      = game:GetService("SoundService")

local player    = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")
local adminFolder = playerGui:WaitForChild("AdminAbuse")
local announceGui = adminFolder:WaitForChild("GlobalAnnounceUI")
local adminGui    = adminFolder:WaitForChild("Admin Commands")

local globalAnnounce  = announceGui:WaitForChild("GlobalAnnounce")
local template        = ReplicatedStorage:WaitForChild("AdminAbuse"):WaitForChild("Assets"):WaitForChild("Templates"):WaitForChild("AnnounceTemplate")

local background      = adminGui:WaitForChild("Background")
local leftSide        = background:WaitForChild("Content"):WaitForChild("LeftSide")
local announcements   = leftSide:WaitForChild("Anouncements")
local inputBox        = announcements:WaitForChild("input_Box")
local submitButton    = announcements:WaitForChild("SubmitButton")

local GlobalAnnounceEvent = ReplicatedStorage:WaitForChild("AdminAbuse"):WaitForChild("GlobalAnnounceEvent")
local AdminActionRemote   = ReplicatedStorage:WaitForChild("AdminAbuse"):WaitForChild("AdminActionRemote")

local SOUND_ID   = "rbxassetid://17208361335"
local SIZE_START = UDim2.new(0.798, 0, 0.434, 0)
local SIZE_END   = UDim2.new(0.798, 0, 0.985, 0)
local HOLD_TIME  = 5
local VERIFIED   = utf8.char(0xE000)

local tiShow = TweenInfo.new(0.35, Enum.EasingStyle.Exponential, Enum.EasingDirection.Out)
local tiHide = TweenInfo.new(0.3,  Enum.EasingStyle.Exponential, Enum.EasingDirection.In)

local activeClones = {}

local function playAnnounceSound()
	local sound = Instance.new("Sound")
	sound.SoundId = SOUND_ID
	sound.Volume  = 0.5
	sound.Parent  = SoundService
	sound:Play()
	sound.Ended:Connect(function() sound:Destroy() end)
end

local function showAnnounce(username, message, colorHex)
	playAnnounceSound()
	local clone = template:Clone()
	clone.Parent = globalAnnounce
	local msgLabel = clone.background.Message
	msgLabel.RichText = true
	if username == "__EVENT__" then
		local c = colorHex or "#39ff14"
		msgLabel.Text = '<font color="' .. c .. '">' .. message .. '</font>'
	else
		msgLabel.Text = '<font color="#11e7ff">' .. username .. VERIFIED .. " </font>: " .. message
	end
	clone.Size    = SIZE_START
	clone.Visible = true
	table.insert(activeClones, clone)
	local tweenIn = TweenService:Create(clone, tiShow, {Size = SIZE_END})
	tweenIn:Play()
	tweenIn.Completed:Connect(function()
		task.wait(HOLD_TIME)
		local tweenOut = TweenService:Create(clone, tiHide, {Size = SIZE_START})
		tweenOut:Play()
		tweenOut.Completed:Connect(function()
			for i, c in ipairs(activeClones) do
				if c == clone then table.remove(activeClones, i) break end
			end
			clone:Destroy()
		end)
	end)
end

GlobalAnnounceEvent.OnClientEvent:Connect(showAnnounce)

local isSending = false
submitButton.MouseButton1Click:Connect(function()
	if isSending then return end
	local msg = inputBox.Text
	if #msg:gsub("%s", "") == 0 then return end
	isSending = true
	AdminActionRemote:FireServer("announce", {message = msg})
	inputBox.Text = ""
	task.wait(0.5)
	isSending = false
end)
