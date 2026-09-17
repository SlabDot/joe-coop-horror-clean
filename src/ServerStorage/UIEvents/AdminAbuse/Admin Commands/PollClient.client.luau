local TweenService      = game:GetService("TweenService")
local Players           = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local player    = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")
local adminGui  = playerGui:WaitForChild("AdminAbuse"):WaitForChild("Admin Commands")
local background = adminGui:WaitForChild("Background")
local leftSide   = background:WaitForChild("Content"):WaitForChild("LeftSide")
local pollPanel  = leftSide:WaitForChild("Poll")

local opt1Input = pollPanel.Options.Option01.input_Box
local opt2Input = pollPanel.Options.Option02.input_Box
local timeInput = pollPanel.Time.input_Box
local msgInput  = pollPanel.PollMessage.input_Box
local submitBtn = pollPanel.SubmitButton

local PollStartRemote   = ReplicatedStorage:WaitForChild("AdminAbuse"):WaitForChild("PollStartRemote")
local PollVoteRemote    = ReplicatedStorage:WaitForChild("AdminAbuse"):WaitForChild("PollVoteRemote")
local PollUpdateRemote  = ReplicatedStorage:WaitForChild("AdminAbuse"):WaitForChild("PollUpdateRemote")
local PollEndRemote     = ReplicatedStorage:WaitForChild("AdminAbuse"):WaitForChild("PollEndRemote")
local AdminActionRemote = ReplicatedStorage:WaitForChild("AdminAbuse"):WaitForChild("AdminActionRemote")

local pollUI     = playerGui:WaitForChild("AdminAbuse"):WaitForChild("PollUI")
pollUI.Enabled = false
local canvas     = pollUI:WaitForChild("Canvas")
local mainText   = canvas:WaitForChild("MainText")
local barHolder  = canvas:WaitForChild("BarHolder")
local bar        = barHolder:WaitForChild("Bar")
local greenFill  = bar:WaitForChild("GreenFill")
local redFill    = bar:WaitForChild("RedFill")
local greenPct   = greenFill:WaitForChild("Percentage")
local redPct     = redFill:WaitForChild("Percentage")
local greenVotes = barHolder:WaitForChild("GreenVotes")
local redVotes   = barHolder:WaitForChild("RedVotes")
local optBtns    = canvas:WaitForChild("OptionBtns")
local option1Btn = optBtns:WaitForChild("Option1Btn")
local option2Btn = optBtns:WaitForChild("Option2Btn")

local CANVAS_SIZE = canvas.Size
local SIZE_END    = CANVAS_SIZE
local SIZE_START  = UDim2.new(CANVAS_SIZE.X.Scale * 0.05, 0, CANVAS_SIZE.Y.Scale * 0.05, 0)

local tiShow = TweenInfo.new(0.35, Enum.EasingStyle.Exponential, Enum.EasingDirection.Out)
local tiHide = TweenInfo.new(0.3,  Enum.EasingStyle.Exponential, Enum.EasingDirection.In)
local tiBar  = TweenInfo.new(0.4,  Enum.EasingStyle.Exponential, Enum.EasingDirection.Out)

local hasVoted     = false
local pollActive   = false
local pollGen      = 0    -- bumps on each PollStartRemote so stale handlers can early-exit
local safetyThread = nil  -- forces hideCanvas after duration + buffer if PollEndRemote never arrives

local SAFETY_BUFFER = 10  -- seconds beyond duration before we force-hide

local function cancelSafetyTimer()
	if safetyThread then
		task.cancel(safetyThread)
		safetyThread = nil
	end
end

canvas.Visible = false
canvas.Size    = SIZE_START

greenFill.AnchorPoint = Vector2.new(0, 0.5)
greenFill.Position    = UDim2.new(0, 0, 0.5, 0)
greenFill.Size        = UDim2.new(0, 0, 1, 0)
redFill.AnchorPoint   = Vector2.new(1, 0.5)
redFill.Position      = UDim2.new(1, 0, 0.5, 0)
redFill.Size          = UDim2.new(0, 0, 1, 0)

local function resetBars()
	greenFill.Size  = UDim2.new(0, 0, 1, 0)
	redFill.Size    = UDim2.new(0, 0, 1, 0)
	greenPct.Text   = "0%"
	redPct.Text     = "0%"
	greenVotes.Text = "0 Votes"
	redVotes.Text   = "0 Votes"
end

local function updateBars(v1, v2, pct1, pct2)
	TweenService:Create(greenFill, tiBar, {Size = UDim2.new(pct1 / 100, 0, 1, 0)}):Play()
	TweenService:Create(redFill,   tiBar, {Size = UDim2.new(pct2 / 100, 0, 1, 0)}):Play()
	greenPct.Text   = pct1 .. "%"
	redPct.Text     = pct2 .. "%"
	greenVotes.Text = v1 .. " Votes"
	redVotes.Text   = v2 .. " Votes"
end

local function showCanvas()
	pollUI.Enabled = true
	canvas.Size    = SIZE_START
	canvas.Visible = true
	TweenService:Create(canvas, tiShow, {Size = SIZE_END}):Play()
end

local function hideCanvas()
	if not canvas.Visible then return end
	canvas.Size = SIZE_END
	local tw = TweenService:Create(canvas, tiHide, {Size = SIZE_START})
	tw:Play()
	tw.Completed:Wait()
	canvas.Visible = false
	canvas.Size    = SIZE_START
	pollUI.Enabled = false
end

local function setVotedState(optNum)
	local selected   = Color3.fromRGB(255, 220, 50)
	local unselected = Color3.fromRGB(255, 255, 255)
	option1Btn.Text.TextColor3 = optNum == 1 and selected or unselected
	option2Btn.Text.TextColor3 = optNum == 2 and selected or unselected
	option1Btn.Active = false
	option2Btn.Active = false
end

PollStartRemote.OnClientEvent:Connect(function(question, opt1, opt2, duration)
	pollGen   += 1
	local myGen = pollGen
	hasVoted    = false
	pollActive  = true
	mainText.Text        = question
	option1Btn.Text.Text = opt1
	option2Btn.Text.Text = opt2
	option1Btn.Text.TextColor3 = Color3.fromRGB(255, 255, 255)
	option2Btn.Text.TextColor3 = Color3.fromRGB(255, 255, 255)
	option1Btn.Active = true
	option2Btn.Active = true
	resetBars()
	showCanvas()

	-- Safety: force-hide if PollEndRemote never arrives (e.g. MessagingService drop).
	-- Captures myGen so a stale safety from an earlier poll can't kill a fresh one.
	cancelSafetyTimer()
	local safetyDelay = (tonumber(duration) or 60) + SAFETY_BUFFER
	safetyThread = task.delay(safetyDelay, function()
		safetyThread = nil
		if pollGen ~= myGen then return end           -- a new poll started — leave it alone
		if pollActive or canvas.Visible then
			pollActive = false
			hideCanvas()
		end
	end)
end)

PollUpdateRemote.OnClientEvent:Connect(updateBars)

PollEndRemote.OnClientEvent:Connect(function()
	local myGen = pollGen
	pollActive = false
	-- Don't cancel the safety timer — let it linger as a backstop in case the tween/
	-- hideCanvas below ever fails or yields. The safety's pollGen check makes it
	-- harmless if a new poll starts in between.
	task.wait(3)
	if pollGen ~= myGen then return end               -- a new poll started during the result-hold
	hideCanvas()
end)

option1Btn.MouseButton1Click:Connect(function()
	if not pollActive or hasVoted then return end
	hasVoted = true
	setVotedState(1)
	PollVoteRemote:FireServer(1)
end)

option2Btn.MouseButton1Click:Connect(function()
	if not pollActive or hasVoted then return end
	hasVoted = true
	setVotedState(2)
	PollVoteRemote:FireServer(2)
end)

local isSending = false
submitBtn.MouseButton1Click:Connect(function()
	if isSending then return end
	local question = msgInput.Text
	local opt1     = opt1Input.Text
	local opt2     = opt2Input.Text
	local duration = tonumber(timeInput.Text)
	if #question:gsub("%s","") == 0 then return end
	if #opt1:gsub("%s","") == 0 or #opt2:gsub("%s","") == 0 then return end
	if not duration or duration < 1 then return end
	isSending = true
	AdminActionRemote:FireServer("poll_start", {
		question = question, opt1 = opt1, opt2 = opt2, duration = duration
	})
	task.wait(0.5)
	isSending = false
end)
