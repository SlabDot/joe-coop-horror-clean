--!strict
--[[
	ConfettiController (client) — ModuleLoader framework (NOT Knit).
	-------------------------------------------------------------------------
	Screen-space confetti burst using the ConfettiGui in PlayerGui:
		ConfettiGui.Sizes      -> colored Frame templates (Red, Orange, ...)
		ConfettiGui.Container  -> where live pieces are parented

	Public API (call via Loader.ConfettiController):
		:Play(count?)   -- rain `count` confetti pieces (default 40)

	NOTE: ConfettiGui has ResetOnSpawn = true, so it is recreated each respawn.
	We therefore re-resolve the gui/templates lazily on every :Play (cached while
	valid), instead of capturing them once at load. Plays the "Prize" sfx.

	Defensive: if ConfettiGui is missing, :Play warns once and no-ops.
--]]

local Players = game:GetService("Players")
local TweenService = game:GetService("TweenService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
local ClientReady = require(ReplicatedStorage.Shared.Util.ClientReady)

local player = Players.LocalPlayer

local ConfettiController = {}

local templates: { Frame } = {}
local container: Instance? = nil

-- Resolve (or refresh) the ConfettiGui pieces. Returns true if usable.
local function resolveGui(): boolean
	if container and container.Parent and #templates > 0 then
		return true
	end

	local playerGui = player:FindFirstChild("PlayerGui")
	if not playerGui then return false end

	-- Silent miss: StarterGui clones into PlayerGui at first character spawn,
	-- which is seconds into the join (CharacterAutoLoads=false) — a Play before
	-- then is a transient, not a config error. Start()'s waiter owns the warn.
	local confettiGui = playerGui:FindFirstChild("ConfettiGui")
	if not confettiGui then
		return false
	end

	local sizes = confettiGui:FindFirstChild("Sizes")
	local cont = confettiGui:FindFirstChild("Container")
	if not sizes or not cont then
		return false
	end

	templates = {}
	for _, child in ipairs(sizes:GetChildren()) do
		if child:IsA("Frame") then
			child.Visible = false
			table.insert(templates, child)
		end
	end
	container = cont
	return #templates > 0
end

-- ── Public API ──────────────────────────────────────────────────────────────

function ConfettiController:Play(count: number?)
	if not resolveGui() then return end
	local n = count or 40

	local SFXController = Loader.SFXController
	if SFXController and typeof(SFXController.Play) == "function" then
		pcall(function() SFXController:Play("Prize") end)
	end

	local cont = container :: Instance
	for _ = 1, n do
		task.spawn(function()
			task.wait(math.random() * 0.25)
			if not cont.Parent then return end

			local template = templates[math.random(1, #templates)]
			if not template then return end
			local piece = template:Clone()
			piece.Parent = cont
			piece.Visible = true
			piece.AnchorPoint = Vector2.new(0.5, 0.5)

			local scaleMult = 0.5 + math.random() * 0.9
			piece.Size = UDim2.new(
				piece.Size.X.Scale * scaleMult, 0,
				piece.Size.Y.Scale * scaleMult, 0
			)

			local startX = math.random(2, 98) / 100
			piece.Position = UDim2.fromScale(startX, -0.06)
			piece.Rotation = math.random(-45, 45)

			local endX = startX + (math.random(-25, 25) / 100)
			local endRotation = piece.Rotation + math.random(-540, 540)
			local duration = 0.7 + math.random() * 0.8

			local tween = TweenService:Create(piece, TweenInfo.new(
				duration, Enum.EasingStyle.Quad, Enum.EasingDirection.In
			), {
				Position = UDim2.fromScale(endX, 1.15),
				Rotation = endRotation,
			})
			tween:Play()
			tween.Completed:Connect(function()
				piece:Destroy()
			end)
		end)
	end
end

-- ── Lifecycle ─────────────────────────────────────────────────────────────────

function ConfettiController:Init() end

function ConfettiController:Start()
	-- Prime the gui cache once the gui actually ARRIVES. StarterGui clones into
	-- PlayerGui at first spawn — late under CharacterAutoLoads=false — so the old
	-- Start-time FindFirstChild always missed and warned "confetti disabled" even
	-- though the gui was on its way. No deadline: late UI binds late, never never
	-- (ClientReady warns once for us if it's suspiciously slow).
	ClientReady.BindGui("ConfettiGui", function()
		pcall(resolveGui)
	end)
end

return ConfettiController
