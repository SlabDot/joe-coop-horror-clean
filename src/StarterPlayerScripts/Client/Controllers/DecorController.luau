--!strict
--[[
	DecorController (client) — the placement experience for inventory items.

	ToolPlacementController calls :StartPlacement(id) when an item tool is equipped and
	:Cancel() when it is unequipped. The model is resolved with DecorTemplates.resolve(id)
	until Shared/Config/Items carries a model per item.

	A translucent ghost follows the mouse (or screen centre / last tap on touch and
	gamepad), snapped by GridController, tinted GREEN where the spot is valid and RED where
	it isn't — mirroring PlotService:ClassifyPlacement via the shared BuildZones util.
	R rotates 45deg yaw, LMB confirms (only when green), X/Q/Esc cancels. On confirm the
	CFrame is sent RELATIVE to the build root's pivot on Packet("PlaceDecor"), matching
	PlotService:GetBuildReference, so the server rebuild lands in the same spot.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local RunService = game:GetService("RunService")
local Workspace = game:GetService("Workspace")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local BuildZones = require(ReplicatedStorage.Shared.Util.BuildZones)
local DecorTemplates = require(ReplicatedStorage.Shared.Util.DecorTemplates)
local Maps = require(ReplicatedStorage.Shared.Util.Maps)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local PlacementGhost = require(script.Parent:WaitForChild("PlacementGhost"))

local PlaceDecorPacket = Packet("PlaceDecor")

local PLOT_CFG = GameConfig.Plots or {}
local ZONE_CFG = {
	CoveredClearance = PLOT_CFG.CoveredClearance,
	YBand = PLOT_CFG.ZoneYBand,
	EdgeSlack = PLOT_CFG.ZoneEdgeSlack,
}
local ROTATE_STEP = math.rad(45)
local VALID_TINT = Color3.fromRGB(120, 255, 130)
local INVALID_TINT = Color3.fromRGB(255, 110, 110)
local FOLLOW_BIND = "DecorGhostFollow"
local PLACED_FOLDER = "PlacedDecor"
local DEBUG = (GameConfig.Debug and GameConfig.Debug.Placement) == true

local LocalPlayer = Players.LocalPlayer

local DecorController = {}

type PlacementState = {
	decorId: string,
	ghost: Model,
	boat: Instance,
	yaw: number,
	valid: boolean,
	reason: string?,
	connections: { RBXScriptConnection },
	mover: PlacementGhost.Mover,
	lastPos: Vector3?,
	lastYaw: number?,
	touchAim: Vector2?,
}

local current: PlacementState? = nil

-- Carried between placements so a row of the same item doesn't need re-rotating each time.
local lastUsedYaw = 0

local function dlog(...)
	if DEBUG then print("[DecorPlace]", ...) end
end

-- GetMouseLocation returns the last touch, so tapping the Place/Rotate HUD buttons would
-- drag the ghost under the button. Touch aims at the last world tap instead.
local function isMobile(): boolean
	return UserInputService.TouchEnabled and not UserInputService.MouseEnabled
end

local function aimAtScreenCentre(): boolean
	if isMobile() then return true end
	return UserInputService:GetLastInputType().Name:sub(1, 7) == "Gamepad"
end

-- The same instance the server resolves via PlotService:GetBuildRoot; its pivot is the
-- shared reference frame for relative placement.
local function getBuildRoot(): Instance?
	return Maps.OwnedBuildRoot(LocalPlayer.UserId)
end

-- Footprint-aware so an item whose centre is over a zone but whose edges hang off it
-- still reads RED. The server stays authoritative.
local function isPlacementValid(
	root: Instance,
	worldPos: Vector3,
	height: number,
	sizeX: number,
	sizeZ: number,
	yaw: number
): (boolean, string?)
	if not BuildZones.HasZones(root) then
		return true, nil
	end
	local level = tonumber(root:GetAttribute("UnlockedLevel")) or 0
	return BuildZones.ClassifyFootprint(root, worldPos, yaw, sizeX, sizeZ, height, level, ZONE_CFG)
end

local function makeGhost(template: Model): (Model?, Vector3?, PlacementGhost.Mover?)
	return PlacementGhost.buildModel(template:Clone(), {
		validTint = VALID_TINT,
		invalidTint = INVALID_TINT,
		pivotMode = "center",
	})
end

local function endPlacement(destroyGhost: boolean)
	local state = current
	current = nil
	if not state then return end
	pcall(function() RunService:UnbindFromRenderStep(FOLLOW_BIND) end)
	for _, conn in ipairs(state.connections) do
		conn:Disconnect()
	end
	if state.boat then
		pcall(function() BuildZones.SetVisible(state.boat, false) end)
	end
	local Hud = Loader.PlacementHudController
	if Hud then pcall(function() Hud:Hide() end) end
	-- false = the ghost is mid-stamp; PlacementGhost.playPlace owns and destroys it.
	if destroyGhost then
		PlacementGhost.destroy(state.mover)
	end
end

local function ghostCFrameAt(hitPos: Vector3, yaw: number): CFrame
	return CFrame.new(hitPos) * CFrame.Angles(0, yaw, 0)
end

local function confirmPlacement()
	local state = current
	if not state then return end

	local root = state.boat
	if not root or not root.Parent then
		warn("[DecorController] build root lost during placement; cancelling")
		endPlacement(true)
		return
	end

	if not state.valid then
		local Notif = Loader.NotificationController
		if Notif and typeof(Notif.ShowBottom) == "function" then
			local msg = (state.reason == "too tall for covered area") and "Too big for indoors!"
				or "Build inside your lot!"
			pcall(function() Notif:ShowBottom(msg, "error") end)
		end
		dlog("confirm ignored: spot is invalid")
		return
	end

	-- The logical position the validity check judged; the rendered ghost can trail a frame.
	local hitPos = state.lastPos
	if not hitPos then return end
	local relCF = root:GetPivot():ToObjectSpace(CFrame.new(hitPos) * CFrame.Angles(0, state.yaw, 0))

	dlog(("CONFIRM %s at world %s"):format(state.decorId, tostring(hitPos)))
	PlaceDecorPacket:Fire({ decorId = state.decorId, cf = { relCF:GetComponents() } })
	local FX = Loader.BuildFXController
	if FX and typeof(FX.Expect) == "function" then
		pcall(function() FX:Expect(hitPos) end)
	end

	PlacementGhost.playPlace(state.mover, false)
	endPlacement(false)
end

function DecorController:Cancel()
	if current then endPlacement(true) end
end

function DecorController:StartPlacement(decorId: string)
	if current then
		endPlacement(true)
	end

	local root = getBuildRoot()
	if not root then
		warn("[DecorController] could not find the player's build root; placement aborted")
		return
	end

	local template = DecorTemplates.resolve(decorId)
	if not template then
		warn(("[DecorController] no model for item '%s'"):format(tostring(decorId)))
		return
	end

	local level = tonumber(root:GetAttribute("UnlockedLevel")) or 0
	if not BuildZones.HasZones(root) then
		warn("[DecorPlace] build root has NO tagged build zones; falling back to any surface.")
	end
	-- Zone overlays are a placement-debug aid only.
	if DEBUG then
		pcall(function() BuildZones.SetVisible(root, true, level) end)
	end

	local ghost, ghostSize, mover = makeGhost(template)
	if not ghost or not ghostSize or not mover then return end
	ghost.Name = "DecorGhost"
	ghost.Parent = Workspace

	local state: PlacementState = {
		decorId = decorId,
		ghost = ghost,
		boat = root,
		yaw = lastUsedYaw,
		valid = false,
		connections = {},
		mover = mover,
	}
	current = state

	local height = ghostSize.Y
	-- Fallback plane so the ghost stays visible when the cursor ray misses the ground.
	local planeY = root:GetPivot().Position.Y

	local rayParams = RaycastParams.new()
	rayParams.FilterType = Enum.RaycastFilterType.Exclude
	local lastFilterRefresh = 0
	local function refreshFilter()
		local ignore: { Instance } = { ghost }
		for _, plr in ipairs(Players:GetPlayers()) do
			if plr.Character then table.insert(ignore, plr.Character) end
		end
		local placed = root.Parent and root.Parent:FindFirstChild(PLACED_FOLDER)
		if placed then table.insert(ignore, placed) end
		rayParams.FilterDescendantsInstances = ignore
	end
	refreshFilter()

	-- A fresh ghost follows the character until the player starts aiming (mouse moves,
	-- a tap, or the camera swings), so it never spawns wherever the cursor happened to be.
	local charAnchored = true
	local function charAnchorPos(): Vector3?
		local char = LocalPlayer.Character
		local hrp = char and char:FindFirstChild("HumanoidRootPart")
		if hrp and hrp:IsA("BasePart") then
			return (hrp :: BasePart).Position
		end
		return nil
	end
	if not charAnchorPos() then charAnchored = false end
	local camera0 = Workspace.CurrentCamera
	local startMouse = UserInputService:GetMouseLocation()
	local startLook = camera0 and camera0.CFrame.LookVector or Vector3.zAxis

	-- Bound after the camera update: a RenderStepped follow chases last frame's camera and
	-- visibly trails while panning.
	RunService:BindToRenderStep(FOLLOW_BIND, Enum.RenderPriority.Camera.Value + 1, function()
		if current ~= state then return end
		if not root.Parent then
			endPlacement(true)
			return
		end
		local camera = Workspace.CurrentCamera
		if not camera then return end
		local now = os.clock()
		if now - lastFilterRefresh > 0.5 then
			lastFilterRefresh = now
			refreshFilter()
		end

		local mousePos: Vector2
		if isMobile() then
			mousePos = state.touchAim or (camera.ViewportSize / 2)
		elseif aimAtScreenCentre() then
			mousePos = camera.ViewportSize / 2
		else
			mousePos = UserInputService:GetMouseLocation()
		end
		local viewRay = camera:ViewportPointToRay(mousePos.X, mousePos.Y)

		if charAnchored then
			if state.touchAim
				or (UserInputService:GetMouseLocation() - startMouse).Magnitude > 8
				or camera.CFrame.LookVector:Dot(startLook) < 0.995 then
				charAnchored = false
			end
		end

		local result: RaycastResult?
		if charAnchored then
			local anchor = charAnchorPos()
			if anchor then
				result = Workspace:Raycast(anchor + Vector3.new(0, 5, 0), Vector3.new(0, -60, 0), rayParams)
			end
			if not result then charAnchored = false end
		end
		if not charAnchored then
			result = Workspace:Raycast(viewRay.Origin, viewRay.Direction * 5000, rayParams)
		end

		-- Only floor hits count, so the ghost doesn't climb walls the cursor brushes.
		local pos: Vector3?
		if result and result.Normal.Y >= 0.7 then
			pos = result.Position
			planeY = result.Position.Y
		else
			local dirY = viewRay.Direction.Y
			if math.abs(dirY) > 1e-4 then
				local t = (planeY - viewRay.Origin.Y) / dirY
				if t > 0 then pos = viewRay.Origin + viewRay.Direction * t end
			end
		end

		if pos then
			local Grid = Loader.GridController
			if Grid and typeof(Grid.Snap) == "function" then
				pos = Grid:Snap(pos)
			end
		end
		if not pos then return end

		-- Skip the move, classify and tint unless the ghost actually moved or rotated.
		local moved = (state.lastPos == nil)
			or state.yaw ~= state.lastYaw
			or (pos - (state.lastPos :: Vector3)).Magnitude > 0.05
		if not moved then return end

		state.lastPos = pos
		state.lastYaw = state.yaw
		PlacementGhost.move(state.mover, ghostCFrameAt(pos, state.yaw))
		state.valid, state.reason = isPlacementValid(root, pos, height, ghostSize.X, ghostSize.Z, state.yaw)
		PlacementGhost.setValid(state.mover, state.valid)
		local Hud = Loader.PlacementHudController
		if Hud and typeof(Hud.SetValid) == "function" then
			Hud:SetValid(state.valid)
		end
	end)

	local Hud = Loader.PlacementHudController
	if Hud then
		pcall(function()
			Hud:Show({
				confirm = function() confirmPlacement() end,
				rotate = function()
					if current == state then
						state.yaw += ROTATE_STEP
						lastUsedYaw = state.yaw
					end
				end,
			})
		end)
	end

	-- Taps on UI are filtered by processedByUI, and a camera pan is a drag, not a tap.
	table.insert(state.connections, UserInputService.TouchTapInWorld:Connect(function(tapPos: Vector2, processedByUI: boolean)
		if current ~= state or processedByUI then return end
		state.touchAim = tapPos
	end))

	-- Escape is only delivered in Studio; the live client reserves it for the Roblox menu.
	table.insert(state.connections, UserInputService.InputBegan:Connect(function(input, gpe)
		if current ~= state or gpe then return end
		if input.UserInputType == Enum.UserInputType.MouseButton1
			or input.KeyCode == Enum.KeyCode.ButtonX then
			confirmPlacement()
		elseif input.KeyCode == Enum.KeyCode.R or input.KeyCode == Enum.KeyCode.ButtonY then
			state.yaw += ROTATE_STEP
			lastUsedYaw = state.yaw
		elseif input.KeyCode == Enum.KeyCode.X
			or input.KeyCode == Enum.KeyCode.Q
			or input.KeyCode == Enum.KeyCode.Escape
			or input.KeyCode == Enum.KeyCode.ButtonB then
			endPlacement(true)
		end
	end))
end

function DecorController:Init() end

function DecorController:Start() end

return DecorController
