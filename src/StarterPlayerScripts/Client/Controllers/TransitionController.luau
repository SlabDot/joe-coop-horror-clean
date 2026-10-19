--!strict
local Players = game:GetService("Players")
local ReplicatedFirst = game:GetService("ReplicatedFirst")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local ClientReady = require(ReplicatedStorage.Shared.Util.ClientReady)
local RoundView = require(ReplicatedStorage.Shared.Util.RoundView)
local TimerKit = require(ReplicatedStorage.Shared.Util.TimerKit)

local RoundState = Packet("RoundState")
local Tutorial = Packet("Tutorial")

local IN_TIME = 0.4
local OUT_TIME = 0.6
local SNAP_HOLD = 0.15
local SETTLE_SECONDS = 0.4
local HOLD_TIMEOUT = 8
local MAX_COVER_SECONDS = 15
local JUMPSCARE_TIMEOUT = 6
-- Far beyond a frame of falling or a hiding-spot snap; the house sits thousands of studs from the lobby.
local TELEPORT_STUDS = 250
local POLL_SECONDS = 0.05
local DISPLAY_ORDER = 850
local CURTAIN_EXEMPT = "CurtainExempt"
local JUMPSCARE_ACTIONS = { ["joe/jumpscare"] = true, StartJumpscare = true }

local LINES = {
	RoundStart = "Night falls...",
	Escaped = "You got out.",
	Caught = "Joe caught you.",
	TimeUp = "Time's up.",
	TutorialStart = "Practice night...",
	TutorialEnd = "Back to the lobby.",
}

local FALLBACK_STYLE = {
	Font = Enum.Font.SpecialElite,
	Background = Color3.fromRGB(8, 6, 7),
	Cream = Color3.fromRGB(226, 216, 196),
	SafeMargin = 0.05,
}

local player = Players.LocalPlayer

local TransitionController = {}

local gui: ScreenGui? = nil
local backdrop: Frame? = nil
local caption: TextLabel? = nil
local coverToken = 0
local covered = false
local lastTeleportAt = -math.huge
local lastState: RoundView.Payload? = nil
local scheduledKey: string? = nil
local jumpscareRunning = false
local tutorialActive = false
local loadingDone = false

local function warnTrace(err: any)
	warn("[TransitionController] " .. tostring(err) .. "\n" .. debug.traceback())
end

local function loadStyle(): any
	local module = ReplicatedFirst:WaitForChild("LoadingConfig", 10)
	if not module or not module:IsA("ModuleScript") then
		return FALLBACK_STYLE
	end
	local ok, config = pcall(require, module)
	if ok and type(config) == "table" and type((config :: any).Style) == "table" then
		return (config :: any).Style
	end
	return FALLBACK_STYLE
end

local function build()
	local style = loadStyle()

	local screen = Instance.new("ScreenGui")
	screen.Name = "TransitionWipe"
	screen.IgnoreGuiInset = true
	screen.ResetOnSpawn = false
	screen.DisplayOrder = DISPLAY_ORDER
	screen.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	screen.Enabled = false
	screen:SetAttribute(CURTAIN_EXEMPT, true)

	local frame = Instance.new("Frame")
	frame.Name = "Backdrop"
	frame.BorderSizePixel = 0
	frame.BackgroundColor3 = style.Background
	frame.BackgroundTransparency = 1
	frame.Size = UDim2.fromScale(1, 1)
	frame.Parent = screen

	local text = Instance.new("TextLabel")
	text.Name = "Caption"
	text.BackgroundTransparency = 1
	text.AnchorPoint = Vector2.new(0.5, 0.5)
	text.Position = UDim2.fromScale(0.5, 0.5)
	text.Size = UDim2.fromScale(1 - style.SafeMargin * 2, 0.08)
	text.Font = style.Font
	text.TextColor3 = style.Cream
	text.TextScaled = true
	text.TextTransparency = 1
	text.Text = ""
	local limit = Instance.new("UITextSizeConstraint")
	limit.MaxTextSize = 40
	limit.MinTextSize = 12
	limit.Parent = text
	text.Parent = frame

	screen.Parent = player:WaitForChild("PlayerGui")
	gui, backdrop, caption = screen, frame, text
end

local function fadeTo(transparency: number, seconds: number)
	local frame, text = backdrop, caption
	if not frame or not text then
		return
	end
	local info = TweenInfo.new(seconds, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut)
	pcall(function()
		TweenService:Create(frame, info, { BackgroundTransparency = transparency }):Play()
		TweenService:Create(text, info, { TextTransparency = transparency }):Play()
	end)
end

local function release(token: number)
	if token ~= coverToken or not covered then
		return
	end
	covered = false
	fadeTo(1, OUT_TIME)
	task.delay(OUT_TIME, function()
		if not covered and gui then
			gui.Enabled = false
		end
	end)
end

-- A second trigger while the wipe is up takes it over instead of stacking a second one; the
-- first holder's release then no longer matches the token and is ignored.
local function cover(line: string, instant: boolean?): number
	coverToken += 1
	local token = coverToken
	if caption then
		caption.Text = line
	end
	if not covered then
		covered = true
		if gui then
			gui.Enabled = true
		end
		fadeTo(0, if instant then 0 else IN_TIME)
	end
	task.delay(MAX_COVER_SECONDS, release, token)
	return token
end

local function waitFor(done: () -> boolean, timeout: number)
	local deadline = os.clock() + timeout
	while os.clock() < deadline and not done() do
		task.wait(POLL_SECONDS)
	end
end

local function teleportedSince(t: number): boolean
	return lastTeleportAt >= t
end

local function myStatus(): string?
	return RoundView.StatusOf(lastState, player.UserId)
end

local function phaseOf(state: RoundView.Payload?): any
	return if state then state.phase else nil
end

local function cameraScripted(): boolean
	local camera: Camera? = Workspace.CurrentCamera
	return camera ~= nil and camera.CameraType == Enum.CameraType.Scriptable
end

type Done = (since: number) -> boolean

local function runWipe(line: string | () -> string, done: Done, since: number?)
	local start = since or os.clock()
	task.spawn(function()
		local token: number? = nil
		local ok = xpcall(function()
			-- The jumpscare owns the camera; covering it would hide the scare itself.
			waitFor(function()
				return not jumpscareRunning
			end, JUMPSCARE_TIMEOUT)
			token = cover(if type(line) == "function" then line() else line)
			task.wait(IN_TIME)
			waitFor(function()
				return token ~= coverToken or done(start)
			end, HOLD_TIMEOUT)
			if token ~= coverToken then
				return
			end
			if not done(start) then
				warn("[TransitionController] wipe '" .. tostring(caption and caption.Text) .. "' timed out")
			end
			task.wait(SETTLE_SECONDS)
			release(token :: number)
		end, warnTrace)
		if not ok and token then
			release(token)
		end
	end)
end

local function flash()
	if covered or not loadingDone or jumpscareRunning or cameraScripted() or myStatus() == "Caught" then
		return
	end
	local token = cover("", true)
	task.delay(SNAP_HOLD, release, token)
end

local function roundEndLine(): string
	local status = myStatus()
	if status == "Escaped" then
		return LINES.Escaped
	elseif status == "Caught" then
		return LINES.Caught
	end
	return LINES.TimeUp
end

local function scheduleAtPhaseEnd(data: RoundView.Payload, line: string | () -> string, done: Done)
	if type(data.startedAt) ~= "number" or type(data.duration) ~= "number" then
		return
	end
	local key = tostring(data.matchId) .. ":" .. tostring(data.phase)
	if scheduledKey == key then
		return
	end
	scheduledKey = key
	local endsAt = TimerKit.EndsAt({ startedAt = data.startedAt, duration = data.duration })
	local lead = math.max(0, endsAt - TimerKit.Now() - IN_TIME)
	task.delay(lead, function()
		local state = lastState
		if scheduledKey ~= key or not loadingDone or not state then
			return
		end
		if state.matchId ~= data.matchId or state.phase ~= data.phase then
			return
		end
		if not RoundView.InMatch(state, player.UserId) then
			return
		end
		runWipe(line, done)
	end)
end

local function onRoundState(data: any)
	if type(data) ~= "table" then
		return
	end
	lastState = data
	if not RoundView.InMatch(data, player.UserId) then
		return
	end
	local matchId = data.matchId
	if data.phase == "Countdown" then
		scheduleAtPhaseEnd(data, LINES.RoundStart, function(since)
			return teleportedSince(since) or phaseOf(lastState) ~= "Countdown" or (lastState :: any).matchId ~= matchId
		end)
	elseif data.phase == "Ending" then
		scheduleAtPhaseEnd(data, roundEndLine, function(since)
			return teleportedSince(since) or phaseOf(lastState) ~= "Ending"
		end)
	end
end

local function onJumpscare(action: any, data: any)
	if type(action) ~= "string" or not JUMPSCARE_ACTIONS[action] then
		return
	end
	if type(data) == "table" and data.character ~= nil and data.character ~= player.Character then
		return
	end
	local since = os.clock()
	jumpscareRunning = true
	task.spawn(function()
		-- JoeRuntime takes the camera in its own handler for this event, which may run after this one.
		task.wait()
		waitFor(function()
			return not cameraScripted()
		end, JUMPSCARE_TIMEOUT)
		jumpscareRunning = false
		runWipe(LINES.Caught, function(start)
			return teleportedSince(start) or myStatus() == "Caught"
		end, since)
	end)
end

local function onTutorial(data: any)
	if type(data) ~= "table" or data.Type ~= "State" then
		return
	end
	local active = data.active == true
	if tutorialActive and not active and loadingDone then
		runWipe(LINES.TutorialEnd, function(since)
			return teleportedSince(since) or player:GetAttribute("LobbyReady") == true
		end)
	end
	tutorialActive = active
end

-- The tutorial clears LobbyReady before it seats the player, and a round start only clears it after.
local function onLobbyReadyChanged()
	if player:GetAttribute("LobbyReady") ~= false or not loadingDone or tutorialActive or myStatus() ~= nil then
		return
	end
	runWipe(LINES.TutorialStart, function(since)
		return teleportedSince(since) or tutorialActive
	end)
end

local function watchTeleports()
	local lastRoot: BasePart? = nil
	local lastPosition = Vector3.zero
	RunService.Heartbeat:Connect(function()
		local character = player.Character
		local root = character and character:FindFirstChild("HumanoidRootPart")
		if not root or not root:IsA("BasePart") then
			lastRoot = nil
			return
		end
		local position = root.Position
		if root == lastRoot and (position - lastPosition).Magnitude > TELEPORT_STUDS then
			lastTeleportAt = os.clock()
			flash()
		end
		lastRoot = root
		lastPosition = position
	end)
end

function TransitionController:IsCovered(): boolean
	return covered
end

function TransitionController:Init() end

function TransitionController:Start()
	local ok = xpcall(build, warnTrace)
	if not ok then
		return
	end

	task.spawn(function()
		ClientReady.WaitForLoadingDone()
		loadingDone = true
	end)

	watchTeleports()
	RoundState.OnClientEvent:Connect(onRoundState)
	Tutorial.OnClientEvent:Connect(onTutorial)
	player:GetAttributeChangedSignal("LobbyReady"):Connect(onLobbyReadyChanged)

	task.spawn(function()
		local remote = ReplicatedStorage:WaitForChild("main", 30)
		if remote and remote:IsA("RemoteEvent") then
			remote.OnClientEvent:Connect(onJumpscare)
		else
			warn("[TransitionController] ReplicatedStorage.main not found; no wipe after a catch")
		end
	end)
end

return TransitionController
