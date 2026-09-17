local TweenService      = game:GetService("TweenService")
local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService      = game:GetService("SoundService")

local player    = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")
local adminGui  = playerGui:WaitForChild("AdminAbuse"):WaitForChild("Admin Commands")

local background  = adminGui:WaitForChild("Background")
local rightSide   = background:WaitForChild("Content"):WaitForChild("RightSide")
local scrollFrame = rightSide:WaitForChild("scrollingframe")

local events1       = scrollFrame:WaitForChild("1Events")
local vector1       = events1:WaitForChild("Header"):WaitForChild("Vector")
local events2       = scrollFrame:WaitForChild("2EventsButtons")
local give3         = scrollFrame:WaitForChild("3Give")
local vector3       = give3:WaitForChild("Header"):WaitForChild("Vector")
local giveButtons4  = scrollFrame:WaitForChild("4GiveButtons")
local durationInput = rightSide:WaitForChild("Duration"):WaitForChild("input_Box")
local submitButton  = rightSide:WaitForChild("Duration"):WaitForChild("SubmitButton")
local multipliers   = adminGui:WaitForChild("Multipliers")
local npcBoostFrame  = multipliers:WaitForChild("NpcBoost")
local npcBoostValue  = npcBoostFrame:WaitForChild("Value")
local cashBoostFrame = multipliers:WaitForChild("CashBoost")
local cashBoostValue = cashBoostFrame:WaitForChild("Value")

local transitionGui   = playerGui:WaitForChild("AdminAbuse"):WaitForChild("Transition")
transitionGui.Enabled = true
local transitionFrame = transitionGui:WaitForChild("TransitionFrame")

local StartEventRemote     = ReplicatedStorage:WaitForChild("AdminAbuse"):WaitForChild("StartEventRemote")
local EventEndedRemote     = ReplicatedStorage:WaitForChild("AdminAbuse"):WaitForChild("EventEndedRemote")
local AdminActionRemote    = ReplicatedStorage:WaitForChild("AdminAbuse"):WaitForChild("AdminActionRemote")
local EventTransitionReady = ReplicatedStorage:WaitForChild("AdminAbuse"):WaitForChild("EventTransitionReady")

local eventMusic         = nil
local eventActiveLocally = false  -- only run the end transition if this client actually saw the start

local FADE_IN    = 0.65
local FADE_HOLD  = 0.35
local FADE_OUT   = 0.65
local MUSIC_FADE = 1.2
local EVENT_VOL  = 0.5

local tiFadeIn  = TweenInfo.new(FADE_IN,  Enum.EasingStyle.Sine, Enum.EasingDirection.InOut)
local tiFadeOut = TweenInfo.new(FADE_OUT, Enum.EasingStyle.Sine, Enum.EasingDirection.InOut)
local tiVec     = TweenInfo.new(0.18, Enum.EasingStyle.Exponential, Enum.EasingDirection.Out)
local tiAccord  = TweenInfo.new(0.22, Enum.EasingStyle.Exponential, Enum.EasingDirection.Out)
local tiMusic   = TweenInfo.new(MUSIC_FADE, Enum.EasingStyle.Sine, Enum.EasingDirection.Out)

local SIZE_CLOSED   = UDim2.new(1.004, 0, 0.280, 0)
local SIZE_OPEN     = UDim2.new(1.004, 0, 0.586, 0)
local COLOR_DEFAULT = Color3.fromRGB(0, 0, 0)
local COLOR_SELECT  = Color3.fromRGB(255, 0, 0)
local THICK_DEFAULT = 0.053
local THICK_SELECT  = 0.073

local selectedEventId = nil
local isSending       = false

npcBoostFrame.Visible  = false
cashBoostFrame.Visible = false

local function getStroke(btn)
	local os = btn:FindFirstChild("OutsideStroke")
	return os and os:FindFirstChildOfClass("UIStroke")
end

local function deselectAllEvents()
	selectedEventId = nil
	for _, btn in ipairs(events2:GetChildren()) do
		if btn:IsA("ImageButton") then
			local stroke = getStroke(btn)
			if stroke then stroke.Color = COLOR_DEFAULT stroke.Thickness = THICK_DEFAULT end
		end
	end
	durationInput.PlaceholderText = "Enter duration..."
	durationInput.Text = ""
end

local function selectEvent(id, stroke)
	deselectAllEvents()
	selectedEventId       = id
	stroke.Color          = COLOR_SELECT
	stroke.Thickness      = THICK_SELECT
	durationInput.PlaceholderText = "Put a Event Duration"
	durationInput.Text    = ""
end

for _, btn in ipairs(events2:GetChildren()) do
	if btn:IsA("ImageButton") then
		local stroke = getStroke(btn)
		if stroke then
			btn.MouseButton1Click:Connect(function() selectEvent(btn.Name, stroke) end)
		end
	end
end

local function openAccordion(container, arrow, flagRef)
	flagRef[1]        = true
	container.Size    = SIZE_CLOSED
	container.Visible = true
	TweenService:Create(arrow, tiVec, {Rotation = -90}):Play()
	TweenService:Create(container, tiAccord, {Size = SIZE_OPEN}):Play()
end

local function closeAccordion(container, arrow, flagRef)
	flagRef[1] = false
	TweenService:Create(arrow, tiVec, {Rotation = 0}):Play()
	local tw = TweenService:Create(container, tiAccord, {Size = SIZE_CLOSED})
	tw:Play()
	task.delay(tiAccord.Time * 0.08, function()
		if not flagRef[1] then container.Visible = false end
	end)
end

local eventsFlag = {false}
local giveFlag   = {false}
events2.Visible      = false
giveButtons4.Visible = false
vector1.Rotation = 0
vector3.Rotation = 0

vector1.MouseButton1Click:Connect(function()
	if eventsFlag[1] then closeAccordion(events2, vector1, eventsFlag)
	else openAccordion(events2, vector1, eventsFlag) end
end)

vector3.MouseButton1Click:Connect(function()
	if giveFlag[1] then closeAccordion(giveButtons4, vector3, giveFlag)
	else openAccordion(giveButtons4, vector3, giveFlag) end
end)

local function fadeScreen(to, ti)
	local tw = TweenService:Create(transitionFrame, ti, {BackgroundTransparency = to})
	tw:Play()
	tw.Completed:Wait()
end

local function formatMultiplier(mult)
	mult = tonumber(mult) or 1
	if mult == math.floor(mult) then
		return string.format("%d×", mult)
	end
	return string.format("%.2g×", mult)
end

local function showBoostDisplay(multiplier)
	local text = formatMultiplier(multiplier)
	npcBoostValue.Text  = text
	cashBoostValue.Text = text
	npcBoostFrame.Visible  = true
	cashBoostFrame.Visible = true
end

local function hideBoostDisplay()
	npcBoostFrame.Visible  = false
	cashBoostFrame.Visible = false
end

submitButton.MouseButton1Click:Connect(function()
	local dur = tonumber(durationInput.Text)
	if not dur or dur < 1 then return end
	if isSending or not selectedEventId then return end
	isSending = true
	AdminActionRemote:FireServer("event", {eventId = selectedEventId, duration = dur})
	task.wait(0.5)
	isSending = false
end)

StartEventRemote.OnClientEvent:Connect(function(eventId, duration, musicId, iconId, multiplier)
	-- Always process: a new StartEvent during a running event is an *override*
	-- (admin fired a different event mid-way). The server already swapped assets
	-- + boost; the client now needs to swap music + boost UI + run the fade.
	eventActiveLocally = true
	task.spawn(function()
		transitionFrame.BackgroundTransparency = 1
		fadeScreen(0, tiFadeIn)
		EventTransitionReady:InvokeServer(eventId)
		if eventMusic then eventMusic:Destroy() eventMusic = nil end
		if musicId and musicId ~= "rbxassetid://0" and musicId ~= "" then
			eventMusic         = Instance.new("Sound")
			eventMusic.SoundId = musicId
			eventMusic.Looped  = true
			eventMusic.Volume  = 0
			eventMusic.Name    = "EventMusic"
			eventMusic.Parent  = SoundService
			eventMusic:Play()
		end
		showBoostDisplay(multiplier)
		task.wait(FADE_HOLD)
		fadeScreen(1, tiFadeOut)
		if eventMusic then
			TweenService:Create(eventMusic, tiMusic, {Volume = EVENT_VOL}):Play()
		end
	end)
end)

EventEndedRemote.OnClientEvent:Connect(function()
	if not eventActiveLocally then return end  -- this client never saw the start, skip the flash
	eventActiveLocally = false
	task.spawn(function()
		if eventMusic then TweenService:Create(eventMusic, tiMusic, {Volume = 0}):Play() end
		transitionFrame.BackgroundTransparency = 1
		fadeScreen(0, tiFadeIn)
		if eventMusic then eventMusic:Stop() eventMusic:Destroy() eventMusic = nil end
		hideBoostDisplay()
		task.wait(FADE_HOLD)
		fadeScreen(1, tiFadeOut)
	end)
end)

-- Boost UI also tracks the workspace attribute directly. This lets non-admin-
-- event sources drive the same Multipliers frame, and it keeps late-joiners synced. AdminAbuse start/end still call
-- show/hideBoostDisplay explicitly for fade-timed reveal — this listener just
-- ensures any attribute change also reflects in the UI.
local function syncBoostDisplayFromAttribute()
	local mult = tonumber(workspace:GetAttribute("EventCashMultiplier")) or 1
	if mult > 1 then
		showBoostDisplay(mult)
	else
		hideBoostDisplay()
	end
end
workspace:GetAttributeChangedSignal("EventCashMultiplier"):Connect(syncBoostDisplayFromAttribute)
syncBoostDisplayFromAttribute()
