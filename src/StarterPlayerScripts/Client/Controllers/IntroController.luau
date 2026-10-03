--!strict
local CollectionService = game:GetService("CollectionService")
local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Janitor = require(ReplicatedStorage.Packages.Janitor)

local PlayIntro = Packet("PlayIntro")

-- Placeholder cutscene, scripted until the Moon Animator version replaces it. The whole thing has to
-- end inside RoundConfig.Timing.JoeGraceSeconds, because Joe is live while the camera is away.
local DOOR_ID = "Ground Hall_2 - Outside"
local DRIVE_DISTANCE = 70
local DRIVE_SECONDS = 4.5
local SPUTTER_SECONDS = 1.5
local DOOR_SECONDS = 3.5
local STEAL_SECONDS = 4.5
local NIGHT = {
	ClockTime = 0,
	Brightness = 0.4,
	Ambient = Color3.fromRGB(20, 20, 35),
	OutdoorAmbient = Color3.fromRGB(35, 35, 60),
}
local RESTORE_TWEEN = TweenInfo.new(1.5, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
-- The player has just been teleported from the lobby, so the house area may still be streaming in.
local TRUCK_WAIT_SECONDS = 3
local TRUCK_POLL_SECONDS = 0.2

local player = Players.LocalPlayer

local IntroController = {}

local playing = false

local function truckModel(): Model?
	local world = workspace:FindFirstChild("World")
	local camp = world and world:FindFirstChild("SpawnCamp")
	local vehicles = camp and camp:FindFirstChild("Vehicles")
	local truck = vehicles and vehicles:FindFirstChild("Broken Truck")
	return if truck and truck:IsA("Model") then truck else nil
end

local function waitForTruck(): Model?
	local deadline = os.clock() + TRUCK_WAIT_SECONDS
	local truck = truckModel()
	while not truck and os.clock() < deadline do
		task.wait(TRUCK_POLL_SECONDS)
		truck = truckModel()
	end
	return truck
end

local function frontDoor(): Instance?
	for _, door in CollectionService:GetTagged("JoeDoor") do
		if door:GetAttribute("DoorId") == DOOR_ID then
			return door
		end
	end
	return nil
end

local function groundY(position: Vector3, ignore: { Instance }): number
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = ignore
	local hit = workspace:Raycast(position + Vector3.new(0, 40, 0), Vector3.new(0, -120, 0), params)
	return if hit then hit.Position.Y else position.Y
end

local function standOn(model: Model, position: Vector3, facing: Vector3, ignore: { Instance })
	local box, size = model:GetBoundingBox()
	local footOffset = model:GetPivot().Position.Y - (box.Position.Y - size.Y / 2)
	local feet = Vector3.new(position.X, groundY(position, ignore) + footOffset, position.Z)
	model:PivotTo(CFrame.lookAt(feet, Vector3.new(facing.X, feet.Y, facing.Z)))
end

local function joeClone(): Model?
	local joe = workspace:FindFirstChild("JoeNPC")
	if not joe or not joe:IsA("Model") then
		return nil
	end
	local clone = joe:Clone()
	for _, item in clone:GetDescendants() do
		if item:IsA("BaseScript") or item:IsA("Humanoid") then
			item:Destroy()
		elseif item:IsA("BasePart") then
			item.Anchored = true
			item.CanCollide = false
			item.CanQuery = false
		end
	end
	clone.Name = "IntroJoe"
	return clone
end

local function buildOverlay(janitor: any, onSkip: () -> ()): TextLabel
	local gui = Instance.new("ScreenGui")
	gui.Name = "Intro"
	gui.IgnoreGuiInset = true
	gui.DisplayOrder = 100
	gui.ResetOnSpawn = false
	janitor:Add(gui, "Destroy")

	for _, top in { true, false } do
		local bar = Instance.new("Frame")
		bar.BackgroundColor3 = Color3.new(0, 0, 0)
		bar.BorderSizePixel = 0
		bar.Size = UDim2.fromScale(1, 0.12)
		bar.Position = if top then UDim2.fromScale(0, 0) else UDim2.fromScale(0, 0.88)
		bar.Parent = gui
	end

	local caption = Instance.new("TextLabel")
	caption.BackgroundTransparency = 1
	caption.AnchorPoint = Vector2.new(0.5, 0.5)
	caption.Position = UDim2.fromScale(0.5, 0.94)
	caption.Size = UDim2.fromScale(0.8, 0.06)
	caption.Font = Enum.Font.GothamBold
	caption.TextScaled = true
	caption.TextColor3 = Color3.new(1, 1, 1)
	caption.Text = ""
	caption.Parent = gui

	local skip = Instance.new("TextButton")
	skip.AnchorPoint = Vector2.new(1, 0.5)
	skip.Position = UDim2.new(1, -20, 0.06, 0)
	skip.Size = UDim2.fromOffset(110, 40)
	skip.BackgroundColor3 = Color3.fromRGB(30, 30, 30)
	skip.TextColor3 = Color3.new(1, 1, 1)
	skip.Font = Enum.Font.GothamBold
	skip.TextSize = 20
	skip.Text = "Skip"
	skip.Parent = gui
	janitor:Add(skip.Activated:Connect(onSkip), "Disconnect")

	gui.Parent = player:WaitForChild("PlayerGui")
	return caption
end

local function setNight(janitor: any)
	local saved = {}
	local lighting: any = Lighting
	for key, value in NIGHT do
		saved[key] = lighting[key]
		lighting[key] = value
	end
	janitor:Add(function()
		TweenService:Create(Lighting, RESTORE_TWEEN, saved):Play()
	end, true)
end

local function lockControls(janitor: any)
	local ok, controls = pcall(function()
		local module = require(player:WaitForChild("PlayerScripts"):WaitForChild("PlayerModule") :: any)
		return module:GetControls()
	end)
	if ok and controls then
		controls:Disable()
		janitor:Add(function()
			controls:Enable()
		end, true)
	end
end

local function lockCamera(janitor: any): Camera
	local camera = workspace.CurrentCamera
	camera.CameraType = Enum.CameraType.Scriptable
	janitor:Add(function()
		local character = player.Character
		local humanoid = character and character:FindFirstChildOfClass("Humanoid")
		camera.CameraType = Enum.CameraType.Custom
		if humanoid then
			camera.CameraSubject = humanoid
		end
	end, true)
	return camera
end

-- Runs `step(alpha)` every frame for `seconds`; returns false as soon as the intro is skipped.
local function animate(seconds: number, isSkipped: () -> boolean, step: (number) -> ()): boolean
	local started = os.clock()
	while true do
		if isSkipped() then
			return false
		end
		local alpha = math.clamp((os.clock() - started) / seconds, 0, 1)
		step(alpha)
		if alpha >= 1 then
			return true
		end
		RunService.RenderStepped:Wait()
	end
end

local function easeOut(alpha: number): number
	return 1 - (1 - alpha) ^ 3
end

local function play(janitor: any)
	local truck = waitForTruck()
	if not truck then
		warn("[IntroController] World.SpawnCamp.Vehicles['Broken Truck'] not found; skipping intro")
		return
	end
	local door = frontDoor()

	local skipped = false
	local function isSkipped(): boolean
		return skipped or not player.Character
	end

	local restoreUi = Loader.UiCurtain and Loader.UiCurtain.hide()
	if restoreUi then
		janitor:Add(restoreUi, true)
	end
	local caption = buildOverlay(janitor, function()
		skipped = true
	end)
	setNight(janitor)
	lockControls(janitor)
	local camera = lockCamera(janitor)

	local parked = truck:GetPivot()
	janitor:Add(function()
		if truck.Parent then
			truck:PivotTo(parked)
		end
	end, true)
	local look = parked.LookVector
	local right = parked.RightVector
	local start = parked - look * DRIVE_DISTANCE

	local headlight = Instance.new("Part")
	headlight.Transparency = 1
	headlight.Anchored = true
	headlight.CanCollide = false
	headlight.CanQuery = false
	headlight.Size = Vector3.one
	local beam = Instance.new("SpotLight")
	beam.Brightness = 6
	beam.Range = 60
	beam.Angle = 70
	beam.Face = Enum.NormalId.Front
	beam.Parent = headlight
	headlight.Parent = workspace
	janitor:Add(headlight, "Destroy")

	local ignore: { Instance } = { truck, headlight }
	if player.Character then
		table.insert(ignore, player.Character)
	end

	caption.Text = "Late at night, somewhere in the woods..."
	local driven = animate(DRIVE_SECONDS, isSkipped, function(alpha)
		local at = start:Lerp(parked, easeOut(alpha))
		truck:PivotTo(at)
		headlight.CFrame = at + look * 11 + Vector3.new(0, 1, 0)
		camera.CFrame = CFrame.lookAt(parked.Position + right * 28 + look * 6 + Vector3.new(0, 7, 0), at.Position)
	end)
	if not driven then
		return
	end

	caption.Text = "...the engine died."
	local smoke = Instance.new("Smoke")
	smoke.Color = Color3.fromRGB(60, 60, 60)
	smoke.Size = 3
	smoke.RiseVelocity = 4
	smoke.Parent = headlight
	local sputtered = animate(SPUTTER_SECONDS, isSkipped, function(alpha)
		local shake = (1 - alpha) * 0.25
		truck:PivotTo(parked + Vector3.new(math.random() * shake, math.random() * shake, math.random() * shake))
		beam.Brightness = if math.random() < 0.3 then 0 else 6 * (1 - alpha)
	end)
	truck:PivotTo(parked)
	beam.Enabled = false
	if not sputtered then
		return
	end

	local joe = joeClone()
	if joe then
		janitor:Add(joe, "Destroy")
		table.insert(ignore, joe)
		joe.Parent = workspace
	end

	if door and joe then
		-- Outside is -Z: the front gate sits south of this door.
		local doorCenter: CFrame = if door:IsA("Model") then door:GetBoundingBox() else (door :: BasePart).CFrame
		local outside = doorCenter.Position + Vector3.new(0, 0, -7)
		local viewFrom = outside + Vector3.new(4, 4, -18)
		standOn(joe, outside, viewFrom, ignore)
		caption.Text = "You asked the house for help. Joe told you to get lost."
		local atDoor = animate(DOOR_SECONDS, isSkipped, function(alpha)
			camera.CFrame = CFrame.lookAt(viewFrom + Vector3.new(0, 0, alpha * 4), outside + Vector3.new(0, 5, 0))
		end)
		if not atDoor then
			return
		end
	end

	local hood = parked.Position + look * 8 + Vector3.new(0, 1, 0)
	local engine = Instance.new("Part")
	engine.Name = "IntroEngine"
	engine.Anchored = true
	engine.CanCollide = false
	engine.CanQuery = false
	engine.Size = Vector3.new(3, 2.5, 3)
	engine.Material = Enum.Material.DiamondPlate
	engine.Color = Color3.fromRGB(70, 70, 75)
	engine.CFrame = CFrame.new(hood)
	engine.Parent = workspace
	janitor:Add(engine, "Destroy")
	table.insert(ignore, engine)

	local stand = hood + look * 6
	local away = if door then (door :: any):GetPivot().Position else stand + look * 40
	if joe then
		standOn(joe, stand, hood, ignore)
	end
	local joeStart = if joe then joe:GetPivot() else CFrame.new(stand)
	local walkDir = Vector3.new(away.X - stand.X, 0, away.Z - stand.Z).Unit
	local shotFrom = parked.Position - right * 22 + look * 14 + Vector3.new(0, 6, 0)

	caption.Text = "Later that night, Joe stole your engine for his robots."
	local stolen = animate(STEAL_SECONDS, isSkipped, function(alpha)
		local lift = math.clamp(alpha / 0.35, 0, 1)
		local walk = math.clamp((alpha - 0.35) / 0.65, 0, 1)
		local hands = joeStart.Position + Vector3.new(0, 1, 0) + (hood - stand).Unit * 2
		engine.CFrame = CFrame.new(hood:Lerp(hands, lift) + walkDir * walk * 18)
		if joe then
			local facing = if walk > 0 then walkDir else (hood - stand)
			local position = joeStart.Position + walkDir * walk * 18
			joe:PivotTo(CFrame.lookAt(position, position + Vector3.new(facing.X, 0, facing.Z)))
		end
		camera.CFrame = CFrame.lookAt(shotFrom, engine.Position)
		if alpha > 0.85 then
			caption.Text = "Get your engine back. Escape."
		end
	end)
	if stolen then
		task.wait(1)
	end
end

function IntroController:Init() end

function IntroController:Start()
	PlayIntro.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" or playing then
			return
		end
		playing = true
		local janitor = Janitor.new()
		local ok, err = pcall(play, janitor)
		if not ok then
			warn("[IntroController] intro failed: " .. tostring(err))
		end
		janitor:Destroy()
		playing = false
	end)
end

return IntroController
