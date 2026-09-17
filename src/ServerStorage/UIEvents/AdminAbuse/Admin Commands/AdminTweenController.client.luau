local TweenService      = game:GetService("TweenService")
local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local player    = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

local AdminActionRemote = ReplicatedStorage:WaitForChild("AdminAbuse"):WaitForChild("AdminActionRemote")
local AdminCheckResult  = ReplicatedStorage:WaitForChild("AdminAbuse"):WaitForChild("AdminCheckResult")

local adminGui    = playerGui:WaitForChild("AdminAbuse"):WaitForChild("Admin Commands")
adminGui.Enabled = false
local openButton  = adminGui:WaitForChild("OpenButton")
local background  = adminGui:WaitForChild("Background")
local camera      = workspace.CurrentCamera

-- Domyślnie ukryj panel i przycisk do czasu weryfikacji
openButton.Visible  = false
background.Visible  = false

local CLOSED_POS  = UDim2.new(0.5, 0, 0.562, 0)
local CLOSED_SIZE = UDim2.new(0.339, 0, 0.398, 0)
local OPEN_POS    = UDim2.new(0.5, 0, 0.481, 0)
local OPEN_SIZE   = UDim2.new(0.495, 0, 0.602, 0)
local BASE_FOV    = 70
local OPEN_FOV    = BASE_FOV - 8

local tiMove = TweenInfo.new(0.3,  Enum.EasingStyle.Exponential, Enum.EasingDirection.Out)
local tiFOV  = TweenInfo.new(0.35, Enum.EasingStyle.Exponential, Enum.EasingDirection.Out)

local isOpen      = false
local activeTween = nil
local activeFOV   = nil
local hideThread  = nil

local function cancelAll()
	if activeTween then activeTween:Cancel() activeTween = nil end
	if activeFOV   then activeFOV:Cancel()   activeFOV   = nil end
	if hideThread  then task.cancel(hideThread) hideThread = nil end
end

local function openGUI()
	cancelAll()
	isOpen            = true
	background.Visible = true
	activeTween = TweenService:Create(background, tiMove, {Position = OPEN_POS, Size = OPEN_SIZE})
	activeFOV   = TweenService:Create(camera, tiFOV, {FieldOfView = OPEN_FOV})
	activeTween:Play()
	activeFOV:Play()
end

local function closeGUI()
	cancelAll()
	isOpen = false
	activeTween = TweenService:Create(background, tiMove, {Position = CLOSED_POS, Size = CLOSED_SIZE})
	activeFOV   = TweenService:Create(camera, tiFOV, {FieldOfView = BASE_FOV})
	activeTween:Play()
	activeFOV:Play()
	hideThread = task.delay(tiMove.Time * 0.15, function()
		if not isOpen then
			background.Visible  = false
			background.Position = CLOSED_POS
			background.Size     = CLOSED_SIZE
			camera.FieldOfView  = BASE_FOV
		end
	end)
end

local function initAdminGUI()
	adminGui.Enabled    = true
	background.Position = CLOSED_POS
	background.Size     = CLOSED_SIZE
	openButton.Visible  = true  -- pokaż przycisk tylko adminowi

	local openBtn  = openButton:WaitForChild("OpenButton")
	local closeBtn = background:WaitForChild("Header"):WaitForChild("CloseButton")

	openBtn.MouseButton1Click:Connect(function()
		if isOpen then closeGUI() else openGUI() end
	end)
	closeBtn.MouseButton1Click:Connect(closeGUI)

	player.CharacterAdded:Connect(function()
		task.wait(0.1)
		camera = workspace.CurrentCamera
		cancelAll()
		isOpen             = false
		background.Visible  = false
		background.Position = CLOSED_POS
		background.Size     = CLOSED_SIZE
		camera.FieldOfView  = BASE_FOV
	end)
end

AdminCheckResult.OnClientEvent:Connect(function(isAdmin)
	if isAdmin then
		initAdminGUI()
	end
	-- non-admin: nie robimy NIC - GUI zostaje, tylko OpenButton jest ukryty
end)

task.wait(1)
AdminActionRemote:FireServer("check_admin", {})
