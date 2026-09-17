--!strict
--[[
	PlacementHudController (client) — drives the placement button bar during a
	placement so the player can Place / Rotate / TopView with on-screen buttons
	instead of (or alongside) the keyboard.

	The active placement controller (DecorController) calls
	:Show{ confirm = fn, rotate = fn } when a ghost starts and :Hide() when it
	ends. We just forward button presses to those callbacks — no coupling to the
	placement internals.

		Place   -> confirm()  (the placement controller itself ignores invalid spots)
		Rotate  -> rotate()
		TopView -> toggle a top-down camera over the player (restored on Hide)
--]]

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local Workspace = game:GetService("Workspace")

local LocalPlayer = Players.LocalPlayer

local PlacementHudController = {}

-- The on-screen Place/Rotate/TopView buttons show on every device. On PC they sit
-- alongside the keyboard/mouse bindings the placement controllers own (LMB to place,
-- R to rotate, Esc to cancel) — both drive the same callbacks.

local frame: Frame? = nil
local current: { confirm: (() -> ())?, rotate: (() -> ())? }? = nil

-- While a placement is running the rest of the HUD gets out of the way: every other
-- HUD element is hidden so only the Place/Rotate/TopView buttons remain (the tool
-- hotbar is CoreGui, so it stays). Previous Visible states are remembered here and
-- restored on :Hide().
local hiddenHud: { [GuiObject]: boolean } = {}

local function setHudHidden(on: boolean)
	local pb = frame
	if not pb then return end
	local hud = pb:FindFirstAncestorWhichIsA("ScreenGui")
	if not hud then return end
	if on then
		-- Hide every GuiObject in the HUD except the placement buttons frame and
		-- its ancestors (e.g. Center), walking each level down to the frame.
		local keepChain: { [Instance]: boolean } = { [pb] = true }
		local a: Instance? = pb.Parent
		while a and a ~= hud do
			keepChain[a] = true
			a = a.Parent
		end
		local function hideSiblings(container: Instance)
			for _, child in ipairs(container:GetChildren()) do
				if child:IsA("GuiObject") and not keepChain[child] then
					if child.Visible then
						hiddenHud[child] = true
						child.Visible = false
					end
				elseif keepChain[child] and child ~= pb then
					hideSiblings(child)
				end
			end
		end
		hideSiblings(hud)
	else
		for obj in pairs(hiddenHud) do
			if obj.Parent then obj.Visible = true end
		end
		table.clear(hiddenHud)
	end
end

-- ── Place-button feedback ────────────────────────────────────────────────────
--[[
	The ghost already says green/red out in the world, but on mobile the player's eyes
	live on the Place button, not on the model — and tapping a Place button that looks
	perfectly tappable, only to get a "can't build here" toast, is the single most
	annoying thing about the flow. So the button mirrors the ghost: green and gently
	breathing when the spot is good, dimmed red and still when it isn't.

	Both the colour and the pop ride on things the kit doesn't author — ImageColor3 /
	BackgroundColor3 (captured and restored on :Hide, so a re-import can restyle the
	button freely) and a UIScale we add ourselves. UIScale, not Size: the tutorial
	resizes this same button on mobile, and the two must not fight.
]]
local OK_TINT = Color3.fromRGB(120, 255, 130)
local NO_TINT = Color3.fromRGB(255, 110, 110)

local placeBtn: GuiButton? = nil
local placeScale: UIScale? = nil
local placeBaseImage: Color3? = nil
local placeBaseBg: Color3? = nil
local placeValid: boolean? = nil
local pulseConn: RBXScriptConnection? = nil
local barTween: Tween? = nil

local function ensureScale(btn: GuiObject): UIScale
	local s = btn:FindFirstChildOfClass("UIScale")
	if not s then
		s = Instance.new("UIScale")
		s.Parent = btn
	end
	return s :: UIScale
end

local function stopPulse()
	if pulseConn then
		pulseConn:Disconnect()
		pulseConn = nil
	end
end

-- Restore whatever the kit authored, so nothing we do here leaks past a placement.
local function resetPlaceButton()
	stopPulse()
	placeValid = nil
	-- The bar's pop-in can still be mid-tween when a placement is cancelled — cancel it
	-- first, or it keeps writing Scale after we have reset it.
	if barTween then
		barTween:Cancel()
		barTween = nil
	end
	if frame then
		local s = frame:FindFirstChildOfClass("UIScale")
		if s then s.Scale = 1 end
	end
	local btn = placeBtn
	if not btn then return end
	if placeBaseImage and btn:IsA("ImageButton") then btn.ImageColor3 = placeBaseImage end
	if placeBaseBg then btn.BackgroundColor3 = placeBaseBg end
	if placeScale then placeScale.Scale = 1 end
end

-- Top-down camera state.
local topView = false
local topConn: RBXScriptConnection? = nil

local function setTopView(on: boolean)
	local cam = Workspace.CurrentCamera
	if not cam then return end
	if on and not topView then
		topView = true
		cam.CameraType = Enum.CameraType.Scriptable
		topConn = RunService.RenderStepped:Connect(function()
			local char = LocalPlayer.Character
			local hrp = char and char:FindFirstChild("HumanoidRootPart")
			if hrp and hrp:IsA("BasePart") then
				local p = hrp.Position
				cam.CFrame = CFrame.lookAt(p + Vector3.new(0, 130, 0.01), p)
			end
		end)
	elseif (not on) and topView then
		topView = false
		if topConn then topConn:Disconnect(); topConn = nil end
		cam.CameraType = Enum.CameraType.Custom
	end
end

-- ── Public API (called by the placement controllers) ─────────────────────────

function PlacementHudController:Show(handlers: { confirm: (() -> ())?, rotate: (() -> ())? })
	current = handlers
	if frame then frame.Visible = true end
	setHudHidden(true) -- clear the screen: only Place/Rotate/TopView (+ hotbar) remain
	-- Pop the whole BAR in rather than snapping it on — it arrives at the same moment
	-- the rest of the HUD vanishes, and an instant swap reads as a glitch. The bar
	-- scales, not the Place button: the button has its own scale (see :SetValid), and
	-- two writers on one UIScale means whichever ran last wins.
	if frame then
		local s = ensureScale(frame :: GuiObject)
		s.Scale = 0.82
		barTween = TweenService:Create(s, TweenInfo.new(0.28, Enum.EasingStyle.Back, Enum.EasingDirection.Out), { Scale = 1 })
		;(barTween :: Tween):Play()
	end
	self:SetValid(true)
end

--[[
	Mirror the ghost's verdict onto the Place button: green + a slow breath when the
	spot is buildable, dim red and still when it isn't. Called every time the placement
	controllers re-run their validity check; a no-op when nothing changed.
]]
function PlacementHudController:SetValid(valid: boolean)
	local btn = placeBtn
	if not btn or placeValid == valid then return end
	placeValid = valid
	placeBaseImage = placeBaseImage or (btn:IsA("ImageButton") and btn.ImageColor3 or nil)
	placeBaseBg = placeBaseBg or btn.BackgroundColor3
	local tint = valid and OK_TINT or NO_TINT
	local info = TweenInfo.new(0.15, Enum.EasingStyle.Quad, Enum.EasingDirection.Out)
	if btn:IsA("ImageButton") then
		TweenService:Create(btn, info, { ImageColor3 = tint }):Play()
	else
		TweenService:Create(btn, info, { BackgroundColor3 = tint }):Play()
	end

	local s = ensureScale(btn)
	placeScale = s
	stopPulse()
	if valid then
		-- A tiny "punch, then breathe" — the punch is what catches the eye the instant
		-- the spot goes green; the breath keeps the button reading as the next action.
		s.Scale = 1.14
		local t0 = os.clock()
		pulseConn = RunService.RenderStepped:Connect(function()
			if not (btn.Parent and placeValid) then return end
			local age = os.clock() - t0
			local settle = math.min(age / 0.18, 1)
			local breathe = 1 + math.sin(os.clock() * 3.2) * 0.025
			s.Scale = (1.14 - 0.14 * settle) * breathe
		end)
	else
		TweenService:Create(s, TweenInfo.new(0.15), { Scale = 0.94 }):Play()
	end
end

function PlacementHudController:Hide()
	current = nil
	resetPlaceButton()
	if frame then frame.Visible = false end
	setHudHidden(false) -- bring the rest of the HUD back
	setTopView(false) -- always restore the camera when placement ends
end

-- Lets the tutorial grab a handle on the real Place button (to size it up on
-- mobile). Visibility stays owned by :Show/:Hide above.
function PlacementHudController:GetPlaceButton(): GuiButton?
	if not frame then return nil end
	local btn = frame:FindFirstChild("ButtonPlace") or frame:FindFirstChild("Place")
	return (btn and btn:IsA("GuiButton")) and btn or nil
end

-- ── Lifecycle ────────────────────────────────────────────────────────────────

function PlacementHudController:Init() end

function PlacementHudController:Start()
	local pg = LocalPlayer:WaitForChild("PlayerGui", 30)
	if not pg then return end
	local hud = pg:WaitForChild("HUD", 30)
	--[[
		THE PLACE / ROTATE / TOP VIEW BAR — resolved by SEARCH, not by one hard name.

		⚠️ THIS FEATURE WAS DEAD. The lookup was a single `hud:FindFirstChild(
		"BottonButtons")` (sic — an old kit's typo), and the comment under it claimed the
		"Center" folder "no longer exists". It does: the current kit authors the bar at
		**HUD.Center.PlacementButtons**, with children Place / Rotate / TopView. So the
		lookup missed every time, printed "[PlacementHud] HUD.BottonButtons not found"
		on every join (it is in the live logs), and returned — which means TOUCH PLAYERS
		HAD NO PLACE BUTTON AT ALL and could not put anything down.

		Both spellings and both locations are tried now, so re-importing the kit under
		either name keeps working. The button names below already had the same
		belt-and-braces treatment; only the frame lookup did not.
	]]
	local pb: Instance? = nil
	for _, name in ipairs({ "PlacementButtons", "BottonButtons", "BottomButtons" }) do
		local hit = hud and hud:FindFirstChild(name, true) -- recursive: it may sit under Center
		if hit and hit:IsA("GuiObject") then pb = hit break end
	end
	if not pb then
		warn("[PlacementHud] no placement button bar found (looked for PlacementButtons / BottonButtons / BottomButtons)")
		return
	end
	frame = pb :: any
	pb.Visible = false

	-- Wire by new name first, legacy name second.
	local function wire(names: { string }, fn: () -> ())
		for _, name in ipairs(names) do
			local btn = pb:FindFirstChild(name)
			if btn and btn:IsA("GuiButton") then
				btn.Activated:Connect(fn)
				return
			end
		end
	end

	-- Cache the Place button itself: :SetValid recolours and pulses it in step with
	-- the ghost, and :Hide puts the kit's own styling back.
	placeBtn = self:GetPlaceButton()

	wire({ "ButtonPlace", "Place" }, function()
		if current and current.confirm then current.confirm() end
	end)
	wire({ "ButtonRotate", "Rotate" }, function()
		if current and current.rotate then current.rotate() end
	end)
	wire({ "ButtonTopView", "TopView" }, function()
		setTopView(not topView)
	end)
end

return PlacementHudController
