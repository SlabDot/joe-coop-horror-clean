--!strict
-- Sends sprint and crouch intent. It never touches WalkSpeed: SprintService decides whether the sprint is
-- allowed and how fast the character actually moves. The cost is hunger, billed by HungerService.
local ContextActionService = game:GetService("ContextActionService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TweenService = game:GetService("TweenService")
local UserInputService = game:GetService("UserInputService")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)

local SprintIntent = Packet("SprintIntent")
local CrouchIntent = Packet("CrouchIntent")

local ACTION_NAME = "JoeSprint"
local CROUCH_ACTION = "JoeCrouch"
local CROUCH_ATTRIBUTE = "Crouching"
local CROUCH_CAMERA_OFFSET = Vector3.new(0, -1.2, 0)
local CROUCH_TWEEN = TweenInfo.new(0.3, Enum.EasingStyle.Sine, Enum.EasingDirection.Out)

local SprintController = {}

local held = false
local crouched = false

local function send(sprinting: boolean)
	if sprinting == held then
		return
	end
	held = sprinting
	SprintIntent:Fire({ sprinting = sprinting })
end

function SprintController:IsHeld(): boolean
	return held
end

-- Touch has no shift key and holding a stick click is tiring, so those toggle instead of tracking a hold.
local function isToggle(input: InputObject?): boolean
	if input and input.KeyCode == Enum.KeyCode.ButtonL3 then
		return true
	end
	return GameConfig.Mobile.SprintIsToggle and UserInputService.TouchEnabled and not UserInputService.KeyboardEnabled
end

local function typing(): boolean
	return UserInputService:GetFocusedTextBox() ~= nil
end

local function onAction(_: string, state: Enum.UserInputState, input: InputObject?): Enum.ContextActionResult?
	if state == Enum.UserInputState.Begin then
		if typing() then
			return Enum.ContextActionResult.Pass
		end
		send(if isToggle(input) then not held else true)
	elseif state ~= Enum.UserInputState.Change and not isToggle(input) then
		send(false)
	end
	return Enum.ContextActionResult.Pass
end

function SprintController:IsCrouched(): boolean
	return crouched
end

local function onCrouchAction(_: string, state: Enum.UserInputState): Enum.ContextActionResult?
	if state == Enum.UserInputState.Begin and not typing() then
		CrouchIntent:Fire({ crouching = not crouched })
	end
	return Enum.ContextActionResult.Pass
end

-- The server owns the crouch and mirrors it on the character, so a sprint that cancels it
-- server-side lifts the camera here too.
local function followCrouch(character: Model)
	local function apply()
		crouched = character:GetAttribute(CROUCH_ATTRIBUTE) == true
		local humanoid = character:FindFirstChildOfClass("Humanoid")
		if humanoid then
			local offset = if crouched then CROUCH_CAMERA_OFFSET else Vector3.zero
			TweenService:Create(humanoid, CROUCH_TWEEN, { CameraOffset = offset }):Play()
		end
	end
	character:GetAttributeChangedSignal(CROUCH_ATTRIBUTE):Connect(apply)
	apply()
end

function SprintController:Init() end

function SprintController:Start()
	-- CreateTouchButton gives phones the button the keyboard gets for free.
	ContextActionService:BindAction(ACTION_NAME, onAction, true, Enum.KeyCode.LeftShift, Enum.KeyCode.RightShift, Enum.KeyCode.ButtonL3)
	ContextActionService:SetTitle(ACTION_NAME, "Sprint")
	ContextActionService:BindAction(CROUCH_ACTION, onCrouchAction, true, Enum.KeyCode.LeftControl, Enum.KeyCode.ButtonR3)
	ContextActionService:SetTitle(CROUCH_ACTION, "Crouch")

	local player = Players.LocalPlayer

	-- A character that dies mid-sprint never releases the key, so the intent is dropped here as
	-- well as on the server.
	local function watch(character: Model)
		local humanoid = character:WaitForChild("Humanoid", 10)
		if humanoid and humanoid:IsA("Humanoid") then
			humanoid.Died:Connect(function()
				send(false)
			end)
		end
	end

	if player.Character then
		watch(player.Character)
		followCrouch(player.Character)
	end
	player.CharacterAdded:Connect(function(character)
		held = false
		watch(character)
		followCrouch(character)
	end)

	UserInputService.WindowFocusReleased:Connect(function()
		send(false)
	end)
end

return SprintController
