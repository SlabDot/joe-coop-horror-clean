--!strict
-- Places, moves and removes Items on the player's lot: a grid-snapped ghost checked against the shared placement rules.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local UserInputService = game:GetService("UserInputService")
local Workspace = game:GetService("Workspace")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Maps = require(ReplicatedStorage.Shared.Util.Maps)
local PlacementKit = require(ReplicatedStorage.Shared.Util.PlacementKit)
local ItemTemplates = require(ReplicatedStorage.Shared.Util.ItemTemplates)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local Items = require(ReplicatedStorage.Shared.Config.Items)
local PlacementGhost = require(script.Parent:WaitForChild("PlacementGhost"))

local PlaceItem = Packet("PlaceItem", Packet.Any)
local MoveItem = Packet("MoveItem", Packet.Any)
local RemoveItem = Packet("RemoveItem", Packet.Any)
local PlacementResult = Packet("PlacementResult", Packet.Any)

local PLACED_FOLDER = "Placed"
local CUSTOMER_FOLDER = "LocalCustomers"
local FOLLOW_BIND = "ItemGhostFollow"
local VALID_TINT = Color3.fromRGB(120, 255, 130)
local INVALID_TINT = Color3.fromRGB(255, 110, 110)
local FILTER_REFRESH_SECONDS = 0.5
local RAY_LENGTH = 5000
local FLOOR_NORMAL_Y = 0.7
local AIM_DRAG_PIXELS = 8
local AIM_LOOK_DOT = 0.995
local MOVE_EPSILON = 0.05
local ROTATE_STEP = math.rad(GameConfig.Placement.RotateStepDegrees)

local ZONE_OPTIONS: PlacementKit.Options = {
	ZoneYBand = GameConfig.Placement.ZoneYBand,
	ZoneEdgeSlack = GameConfig.Placement.ZoneEdgeSlack,
}

local FAILURES: { [string]: string } = {
	OffZone = "Place it inside your lot.",
	WrongZone = "That doesn't go there.",
	Locked = "Unlock that area first.",
	TooTall = "Too tall to fit there.",
	Blocked = "Something is already there.",
	NotOwned = "You don't have one of those.",
	InUse = "That's being used right now.",
	LotFull = "Your lot is full.",
	NoZones = "This lot has no build zones yet.",
	NotFound = "That item is gone.",
}

export type PlacementAction = "Place" | "Move" | "Remove"

export type PlacementResult = {
	action: string,
	ok: boolean,
	uid: string?,
	reason: string?,
	itemId: string?,
}

type State = {
	itemId: string,
	moveUid: string?,
	plot: Model,
	template: Model,
	yaw: number,
	valid: boolean,
	reason: string?,
	placement: CFrame?,
	placedYaw: number?,
	mover: PlacementGhost.Mover,
	connections: { RBXScriptConnection },
	touchAim: Vector2?,
}

local LocalPlayer = Players.LocalPlayer

local PlacementController = {}

local current: State? = nil
local lastYaw = 0

local function notify(text: string, kind: string)
	local Notifications = Loader.NotificationController
	if Notifications then
		Notifications:Show(text, kind)
	end
end

local function isMobile(): boolean
	return UserInputService.TouchEnabled and not UserInputService.MouseEnabled
end

local function aimsAtScreenCentre(): boolean
	return isMobile() or UserInputService:GetLastInputType().Name:sub(1, 7) == "Gamepad"
end

local function ownPlot(): Model?
	return Maps.FindOwnedPlot(LocalPlayer.UserId)
end

local function findPlaced(plot: Model, uid: string): Model?
	local folder = plot:FindFirstChild(PLACED_FOLDER)
	if not folder then
		return nil
	end
	for _, child in ipairs(folder:GetChildren()) do
		if child:IsA("Model") and child:GetAttribute("Uid") == uid then
			return child
		end
	end
	return nil
end

local function check(state: State, placement: CFrame): (boolean, string?)
	local item = Items[state.itemId]
	if not item then
		return false, "NotFound"
	end
	local footprint = PlacementKit.FootprintAt(placement, state.template)
	local zones = PlacementKit.CollectZones(state.plot)
	if #zones == 0 then
		if not PlacementKit.InsideBounds(state.plot, footprint) then
			return false, "OffZone"
		end
	else
		local ok, reason = PlacementKit.CheckZones(zones, footprint, item.zone, ZONE_OPTIONS)
		if not ok then
			return false, reason
		end
	end
	local ignore = if state.moveUid then findPlaced(state.plot, state.moveUid) else nil
	if PlacementKit.Overlaps(state.plot:FindFirstChild(PLACED_FOLDER), footprint, ignore) then
		return false, "Blocked"
	end
	return true
end

local function endPlacement(destroyGhost: boolean)
	local state = current
	current = nil
	if not state then
		return
	end
	pcall(function()
		RunService:UnbindFromRenderStep(FOLLOW_BIND)
	end)
	for _, connection in ipairs(state.connections) do
		connection:Disconnect()
	end
	local Hud = Loader.PlacementHudController
	if Hud then
		pcall(function()
			Hud:Hide()
		end)
	end
	if destroyGhost then
		PlacementGhost.destroy(state.mover)
	end
end

local function confirm()
	local state = current
	if not state then
		return
	end
	if not state.plot.Parent then
		endPlacement(true)
		return
	end
	local placement = state.placement
	if not state.valid or not placement then
		notify(FAILURES[tostring(state.reason)] or "You can't place that here.", "error")
		return
	end
	local relative = state.plot:GetPivot():ToObjectSpace(placement)
	if state.moveUid then
		MoveItem:Fire({ uid = state.moveUid, cf = PlacementKit.Encode(relative) })
	else
		PlaceItem:Fire({ itemId = state.itemId, cf = PlacementKit.Encode(relative) })
	end
	local FX = Loader.BuildFXController
	if FX and typeof(FX.Expect) == "function" then
		pcall(function()
			FX:Expect(placement.Position)
		end)
	end
	PlacementGhost.playPlace(state.mover, false)
	endPlacement(false)
end

local function begin(itemId: string, moveUid: string?, startYaw: number)
	if current then
		endPlacement(true)
	end
	local plot = ownPlot()
	local template = ItemTemplates.Resolve(itemId)
	if not plot or not template then
		warn(("[PlacementController] can't place %s: %s"):format(itemId, if plot then "no template" else "no plot"))
		return
	end

	local ghost, _, mover = PlacementGhost.buildModel(template:Clone(), {
		validTint = VALID_TINT,
		invalidTint = INVALID_TINT,
		pivotMode = "center",
	})
	ghost.Name = "ItemGhost"
	ghost.Parent = Workspace

	local state: State = {
		itemId = itemId,
		moveUid = moveUid,
		plot = plot,
		template = template,
		yaw = startYaw,
		valid = false,
		mover = mover,
		connections = {},
	}
	current = state

	local rayParams = RaycastParams.new()
	rayParams.FilterType = Enum.RaycastFilterType.Exclude
	local lastFilterRefresh = 0
	local function refreshFilter()
		local ignore: { Instance } = { ghost }
		for _, other in ipairs(Players:GetPlayers()) do
			if other.Character then
				table.insert(ignore, other.Character)
			end
		end
		for _, holder in ipairs({ plot:FindFirstChild(PLACED_FOLDER), Workspace:FindFirstChild(CUSTOMER_FOLDER) }) do
			if holder then
				table.insert(ignore, holder)
			end
		end
		rayParams.FilterDescendantsInstances = ignore
	end
	refreshFilter()

	local planeY = plot:GetPivot().Position.Y
	local camera0 = Workspace.CurrentCamera
	local startMouse = UserInputService:GetMouseLocation()
	local startLook = if camera0 then camera0.CFrame.LookVector else Vector3.zAxis
	local followCharacter = true

	-- Bound after the camera update so the ghost doesn't trail a frame behind while panning.
	RunService:BindToRenderStep(FOLLOW_BIND, Enum.RenderPriority.Camera.Value + 1, function()
		if current ~= state then
			return
		end
		if not plot.Parent then
			endPlacement(true)
			return
		end
		local camera = Workspace.CurrentCamera
		if not camera then
			return
		end
		local now = os.clock()
		if now - lastFilterRefresh > FILTER_REFRESH_SECONDS then
			lastFilterRefresh = now
			refreshFilter()
		end

		local aim = if isMobile()
			then state.touchAim or camera.ViewportSize / 2
			elseif aimsAtScreenCentre() then camera.ViewportSize / 2
			else UserInputService:GetMouseLocation()
		local viewRay = camera:ViewportPointToRay(aim.X, aim.Y)
		if followCharacter
			and (
				state.touchAim
				or (UserInputService:GetMouseLocation() - startMouse).Magnitude > AIM_DRAG_PIXELS
				or camera.CFrame.LookVector:Dot(startLook) < AIM_LOOK_DOT
			)
		then
			followCharacter = false
		end

		local result: RaycastResult? = nil
		local root = LocalPlayer.Character and LocalPlayer.Character:FindFirstChild("HumanoidRootPart")
		if followCharacter and root and root:IsA("BasePart") then
			result = Workspace:Raycast(root.Position + Vector3.new(0, 5, 0), Vector3.new(0, -60, 0), rayParams)
		end
		if not result then
			followCharacter = false
			result = Workspace:Raycast(viewRay.Origin, viewRay.Direction * RAY_LENGTH, rayParams)
		end

		local position: Vector3? = nil
		if result and result.Normal.Y >= FLOOR_NORMAL_Y then
			position = result.Position
			planeY = result.Position.Y
		elseif math.abs(viewRay.Direction.Y) > 1e-4 then
			local t = (planeY - viewRay.Origin.Y) / viewRay.Direction.Y
			if t > 0 then
				position = viewRay.Origin + viewRay.Direction * t
			end
		end
		if not position then
			return
		end
		local Grid = Loader.GridController
		if Grid and typeof(Grid.Snap) == "function" then
			position = Grid:Snap(position)
		end
		local snapped = position :: Vector3
		local previous = state.placement
		if previous and state.placedYaw == state.yaw and (snapped - previous.Position).Magnitude <= MOVE_EPSILON then
			return
		end

		local placement = CFrame.new(snapped) * CFrame.Angles(0, state.yaw, 0)
		state.placement = placement
		state.placedYaw = state.yaw
		PlacementGhost.move(state.mover, PlacementKit.ModelPivot(placement, template))
		state.valid, state.reason = check(state, placement)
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
				confirm = confirm,
				rotate = function()
					PlacementController:Rotate()
				end,
			})
		end)
	end

	table.insert(state.connections, UserInputService.TouchTapInWorld:Connect(function(tapPosition: Vector2, processedByUI: boolean)
		if current == state and not processedByUI then
			state.touchAim = tapPosition
		end
	end))
	-- Escape only reaches the game in Studio; live clients keep it for the Roblox menu.
	table.insert(state.connections, UserInputService.InputBegan:Connect(function(input, gameProcessed)
		if current ~= state or gameProcessed then
			return
		end
		local key = input.KeyCode
		if input.UserInputType == Enum.UserInputType.MouseButton1 or key == Enum.KeyCode.ButtonX then
			confirm()
		elseif key == Enum.KeyCode.R or key == Enum.KeyCode.ButtonY then
			PlacementController:Rotate()
		elseif key == Enum.KeyCode.X or key == Enum.KeyCode.Q or key == Enum.KeyCode.Escape or key == Enum.KeyCode.ButtonB then
			endPlacement(true)
		end
	end))
end

function PlacementController:StartPlacement(itemId: string)
	begin(itemId, nil, lastYaw)
end

function PlacementController:StartMove(uid: string)
	local plot = ownPlot()
	local model = plot and findPlaced(plot, uid)
	local itemId = model and model:GetAttribute("ItemId")
	if not model or type(itemId) ~= "string" then
		notify(FAILURES.NotFound, "error")
		return
	end
	local _, yaw = model:GetPivot():ToOrientation()
	begin(itemId, uid, yaw)
end

function PlacementController:Remove(uid: string)
	RemoveItem:Fire({ uid = uid })
end

function PlacementController:Rotate()
	local state = current
	if state then
		state.yaw += ROTATE_STEP
		lastYaw = state.yaw
	end
end

function PlacementController:Cancel()
	endPlacement(true)
end

function PlacementController:IsPlacing(): boolean
	return current ~= nil
end

function PlacementController:ShowResult(result: PlacementResult)
	if not result.ok then
		notify(FAILURES[tostring(result.reason)] or "Couldn't do that.", "error")
	end
end

function PlacementController:Init() end

function PlacementController:Start()
	PlacementResult.OnClientEvent:Connect(function(data)
		if type(data) == "table" and type(data.action) == "string" then
			self:ShowResult({
				action = data.action,
				ok = data.ok == true,
				uid = if type(data.uid) == "string" then data.uid else nil,
				reason = if type(data.reason) == "string" then data.reason else nil,
				itemId = if type(data.itemId) == "string" then data.itemId else nil,
			})
		end
	end)
end

return PlacementController
