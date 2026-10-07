--!strict
local Players = game:GetService("Players")
local ProximityPromptService = game:GetService("ProximityPromptService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local StarterGui = game:GetService("StarterGui")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Janitor = require(ReplicatedStorage.Packages.Janitor)
local ClientReady = require(ReplicatedStorage.Shared.Util.ClientReady)
local Format = require(ReplicatedStorage.Shared.Util.Format)
local HudKit = require(ReplicatedStorage.Shared.Util.HudKit)
local Maps = require(ReplicatedStorage.Shared.Util.Maps)
local Sfx = require(ReplicatedStorage.Shared.Util.Sfx)
local UIAnim = require(script.Parent:WaitForChild("UIAnim"))

local ClassSnapshot = Packet("ClassSnapshot")
local RequestClasses = Packet("RequestClasses")
local EquipClass = Packet("EquipClass")
local UnlockClass = Packet("UnlockClass")
local UnlockClassPerk = Packet("UpgradeClass")
local ClassResult = Packet("ClassResult")

local PANEL_NAME = "Classes"
local ROW_NAME = "Class"
local PERK_NAME = "Perk"
local EQUIPPED_COLOR = Color3.fromRGB(120, 235, 120)
local OWNED_COLOR = Color3.fromRGB(190, 190, 200)
local PRICE_COLOR = Color3.fromRGB(255, 208, 64)
local LOCKED_COLOR = Color3.fromRGB(235, 90, 90)
local SOON_COLOR = Color3.fromRGB(140, 140, 150)
local IDLE_TRANSPARENCY = 0.55
local DIM_TEXT_TRANSPARENCY = 0.45
local CARD_TRANSPARENCY = 0.2
local DIM_CARD_TRANSPARENCY = 0.55
local BADGE_COLOR = Color3.fromRGB(28, 52, 58)
local SELECTED_SCALE = 1.03
local STAMP_FROM = 1.15
local STAND_NAME = "Classes"
local HIDE_STEP = "ClassStageHideSelf"
local R6_LEG_HEIGHT = 2
-- Children left alone: purchase/equip feedback, this panel, and the button rails (HUDController's).
local KEEP_SHOWN = {
	HUD = { Notifications = true },
	Lobby = { [PANEL_NAME] = true, Buttons = true },
	Main = { Left = true },
}
local HIDDEN_CORE_GUIS = { Enum.CoreGuiType.PlayerList, Enum.CoreGuiType.Backpack, Enum.CoreGuiType.EmotesMenu }
local OUTFIT_CLASSES = {
	Accessory = true,
	Shirt = true,
	Pants = true,
	ShirtGraphic = true,
	BodyColors = true,
	CharacterMesh = true,
}
local PREVIEW_REFRESH_DELAY = 0.5
local STAGE_RETRY_GAP = 2
local STAGE_RETRIES = 30

local ClassesController = {}

local player = Players.LocalPlayer

local classData: { [string]: any }? = nil
local selectedId: string? = nil
local panel: Frame? = nil
local side: Instance? = nil
local list: Instance? = nil
local template: Frame? = nil
local perkList: Instance? = nil
local perkTemplate: Frame? = nil
local actionConnection: RBXScriptConnection? = nil
local upgradeConnection: RBXScriptConnection? = nil
local coins = 0
-- The perk card to stamp once the snapshot confirming its unlock arrives.
local stampPerk: { classId: string, index: number }? = nil
local stage: any = nil
local preview: Model? = nil
local previewQueued = false

local function classes(): { { [string]: any } }
	local rows = {}
	local data = classData
	if data and type(data.classes) == "table" then
		for _, class in data.classes do
			if type(class) == "table" and type(class.id) == "string" then
				table.insert(rows, class)
			end
		end
	end
	return rows
end

local function status(class: { [string]: any }): (string, Color3)
	local data = classData
	if class.comingSoon then
		return "Soon", SOON_COLOR
	elseif data and class.id == data.equipped then
		return "Equipped", EQUIPPED_COLOR
	elseif class.owned then
		return "Owned", OWNED_COLOR
	elseif class.locked then
		return "Locked", LOCKED_COLOR
	end
	return Format.Comma(tonumber(class.price) or 0), PRICE_COLOR
end

local function setLabel(parent: Instance?, name: string, text: string, color: Color3?)
	HudKit.SetLabel(parent, name, text)
	local label = parent and parent:FindFirstChild(name)
	if color and label and label:IsA("TextLabel") then
		label.TextColor3 = color
	end
end

local function perkCounts(class: { [string]: any }): (number, number)
	local owned, total = 0, 0
	if type(class.perks) == "table" then
		for _, perk in class.perks do
			if type(perk) == "table" then
				total += 1
				owned += if perk.owned then 1 else 0
			end
		end
	end
	return owned, total
end

local function perkState(class: { [string]: any }, perk: { [string]: any }, isNext: boolean): (string, Color3, boolean)
	local price = tonumber(perk.price) or 0
	if perk.owned then
		return "Owned", EQUIPPED_COLOR, false
	elseif price <= 0 then
		return "Included", OWNED_COLOR, false
	elseif isNext and class.owned then
		return Format.Comma(price), PRICE_COLOR, false
	end
	return Format.Comma(price), SOON_COLOR, true
end

local function renderPerks(class: { [string]: any })
	HudKit.ClearNamed(perkList, PERK_NAME)
	if not perkTemplate or type(class.perks) ~= "table" then
		return
	end
	local nextFound = false
	for index, perk in class.perks do
		if type(perk) ~= "table" then
			continue
		end
		local isNext = not perk.owned and not nextFound
		nextFound = nextFound or isNext
		local highlighted = isNext and class.owned == true
		local stateText, stateColor, dim = perkState(class, perk, isNext)

		local card = perkTemplate:Clone()
		card.Name = PERK_NAME
		card.LayoutOrder = index
		card.Visible = true
		card.BackgroundTransparency = if dim then DIM_CARD_TRANSPARENCY else CARD_TRANSPARENCY
		setLabel(card, "Name", tostring(perk.name))
		setLabel(card, "Text", tostring(perk.text or ""))
		setLabel(card, "State", stateText, stateColor)
		setLabel(card, "Badge", if perk.owned then "✓" else tostring(index))
		for _, child in card:GetChildren() do
			if child:IsA("TextLabel") and child.Name ~= "State" then
				child.TextTransparency = if dim then DIM_TEXT_TRANSPARENCY else 0
			end
		end
		local badge = card:FindFirstChild("Badge")
		if badge and badge:IsA("GuiObject") then
			badge.BackgroundColor3 = if perk.owned then EQUIPPED_COLOR:Lerp(BADGE_COLOR, 0.55) else BADGE_COLOR
		end
		local stroke = card:FindFirstChild("Stroke")
		if stroke and stroke:IsA("UIStroke") then
			stroke.Color = if highlighted then PRICE_COLOR else OWNED_COLOR
			stroke.Transparency = if highlighted then 0 else 0.7
		end
		card.Parent = perkList
		local pending = stampPerk
		if pending and pending.classId == class.id and pending.index == index and perk.owned then
			stampPerk = nil
			UIAnim.Stamp(card, STAMP_FROM)
		end
	end
end

local function renderPerkButton(detail: Instance, class: { [string]: any })
	local button = detail:FindFirstChild("Upgrade")
	if not button or not button:IsA("GuiObject") then
		return
	end
	if upgradeConnection then
		upgradeConnection:Disconnect()
		upgradeConnection = nil
	end
	button.Visible = class.owned == true and not class.comingSoon
	local price = tonumber(class.nextPerkPrice)
	if not price then
		HudKit.SetLabel(button, "TextLabel", "All perks")
		button.BackgroundTransparency = IDLE_TRANSPARENCY
		return
	end
	local affordable = coins >= price
	local textColor = if affordable then Color3.new(1, 1, 1) else LOCKED_COLOR
	setLabel(button, "TextLabel", `Unlock perk · {Format.Comma(price)}`, textColor)
	button.BackgroundTransparency = if affordable then 0 else IDLE_TRANSPARENCY
	local classId = class.id
	local owned = perkCounts(class)
	upgradeConnection = HudKit.Button(button, function()
		if coins < price then
			Sfx.Play("ErrorSound")
			UIAnim.Shake(button)
			return
		end
		stampPerk = { classId = classId, index = owned + 1 }
		UnlockClassPerk:Fire({ classId = classId })
	end)
end

local function renderDetail(class: { [string]: any }?)
	local detail = panel and panel:FindFirstChild("Detail")
	if not detail or not detail:IsA("GuiObject") then
		return
	end
	detail.Visible = class ~= nil
	if not class then
		return
	end

	local level = tonumber(class.level) or 1
	local nextXp = tonumber(class.nextXp)
	local levelXp = tonumber(class.levelXp) or 0
	setLabel(detail, "Icon", tostring(class.icon or ""))
	setLabel(detail, "Title", tostring(class.name))
	setLabel(detail, "Level", `Level {level}`)
	setLabel(detail, "Blurb", tostring(class.blurb or ""))
	local owned, total = perkCounts(class)
	setLabel(detail, "PerksHeader", `PERKS  {owned}/{total}`)
	renderPerks(class)
	local bar = detail:FindFirstChild("Bar")
	HudKit.SetFill(bar and bar:FindFirstChild("Fill"), if nextXp then levelXp / math.max(nextXp, 1) else 1)
	setLabel(bar, "Progress", if nextXp then `{Format.Comma(levelXp)}/{Format.Comma(nextXp)} XP` else "Max level")

	local data = classData
	local equipped = data ~= nil and class.id == data.equipped
	local actionText, requirementText, enabled, fire
	if class.comingSoon then
		actionText, requirementText, enabled = "Coming soon", "", false
	elseif equipped then
		actionText, requirementText, enabled = "Equipped", "", false
	elseif class.owned then
		actionText, requirementText, enabled, fire = "Equip", "", true, EquipClass
	elseif class.locked then
		actionText, requirementText, enabled = "Locked", tostring(class.requirement or ""), false
	else
		local price = tonumber(class.price) or 0
		actionText, enabled, fire = "Buy", coins >= price, UnlockClass
		requirementText = `{Format.Comma(price)} Coins`
	end
	setLabel(detail, "Requirement", requirementText)
	renderPerkButton(detail, class)

	local action = detail:FindFirstChild("Action")
	if action and action:IsA("GuiObject") then
		HudKit.SetLabel(action, "TextLabel", actionText)
		action.BackgroundTransparency = if enabled then 0 else IDLE_TRANSPARENCY
		if actionConnection then
			actionConnection:Disconnect()
			actionConnection = nil
		end
		if fire then
			local classId = class.id
			local canFire = enabled
			actionConnection = HudKit.Button(action, function()
				if not canFire then
					Sfx.Play("ErrorSound")
					UIAnim.Shake(action)
					return
				end
				fire:Fire({ classId = classId })
			end)
		end
	end
end

local function render()
	if not panel then
		return
	end
	HudKit.ClearNamed(list, ROW_NAME)
	local rows = classes()
	local selected: { [string]: any }? = nil
	for order, class in rows do
		if class.id == selectedId then
			selected = class
		end
		if not template then
			continue
		end
		local row = template:Clone()
		row.Name = ROW_NAME
		row.LayoutOrder = order
		row.Visible = true
		setLabel(row, "Icon", tostring(class.icon or ""))
		setLabel(row, "Title", tostring(class.name))
		local owned, total = perkCounts(class)
		setLabel(
			row,
			"Level",
			if class.comingSoon then "Coming soon" else `Lv {tonumber(class.level) or 1} · {owned}/{total} perks`
		)
		local text, color = status(class)
		setLabel(row, "Status", text, color)
		if class.comingSoon then
			row.BackgroundTransparency = DIM_CARD_TRANSPARENCY
			for _, child in row:GetChildren() do
				if child:IsA("TextLabel") and child.Name ~= "Status" then
					child.TextTransparency = DIM_TEXT_TRANSPARENCY
				end
			end
		end
		local highlight = row:FindFirstChild("Selected")
		if highlight and highlight:IsA("UIStroke") then
			highlight.Enabled = class.id == selectedId
		end
		local classId = class.id
		local hit = row:FindFirstChild("Select")
		if hit and hit:IsA("GuiButton") then
			hit.Activated:Connect(function()
				if selectedId ~= classId then
					Sfx.Play("UIClick")
				end
				selectedId = classId
				render()
			end)
		end
		row.Parent = list
		UIAnim.Hold(row, class.id == selectedId, SELECTED_SCALE)
	end
	renderDetail(selected)

	local empty = side and side:FindFirstChild("Empty")
	if empty and empty:IsA("TextLabel") then
		empty.Visible = #rows == 0
	end
end

local function onSnapshot(data: any)
	if type(data) ~= "table" then
		return
	end
	classData = data
	local known = false
	for _, class in classes() do
		known = known or class.id == selectedId
	end
	if not known then
		selectedId = if type(data.equipped) == "string" then data.equipped else nil
	end
	render()
end

local function bindCoins()
	local playerData = ClientReady.GetPlayerData() :: Instance?
	local balance = playerData and playerData:WaitForChild("Currency", 10)
	if not balance or not balance:IsA("NumberValue") then
		return
	end
	local function update()
		coins = balance.Value
		HudKit.SetLabel(side, "Info", `Coins: {Format.Comma(coins)}`)
		render()
	end
	balance.Changed:Connect(update)
	update()
end

local function onResult(data: any)
	if type(data) ~= "table" or not panel then
		return
	end
	local detail = panel:FindFirstChild("Detail")
	if not data.ok then
		stampPerk = nil
		Sfx.Play("ErrorSound")
		local button = detail and detail:FindFirstChild(if data.action == "Perk" then "Upgrade" else "Action")
		if button and button:IsA("GuiObject") then
			UIAnim.Shake(button)
		end
		return
	end
	Sfx.Play(if data.action == "Equip" then "Success" else "Purchase")
	local title = detail and detail:FindFirstChild("Title")
	if data.action ~= "Perk" and title and title:IsA("GuiObject") then
		UIAnim.Pulse(title)
	end
end

local function stageSpots(): (BasePart?, BasePart?)
	local stands = Maps.LobbyInteractible()
	local stand = stands and stands:FindFirstChild(STAND_NAME)
	local spot = stand and stand:FindFirstChild("CharacterSpot")
	local camera = stand and stand:FindFirstChild("CameraSpot")
	if spot and spot:IsA("BasePart") and camera and camera:IsA("BasePart") then
		return spot, camera
	end
	return nil, nil
end

local function playIdle(preview: Model, humanoid: Humanoid)
	local animate = preview:FindFirstChild("Animate")
	local idle = animate and animate:FindFirstChild("idle")
	local source = idle and idle:FindFirstChildWhichIsA("Animation")
	if not source then
		return
	end
	local animator = humanoid:FindFirstChildOfClass("Animator") or Instance.new("Animator")
	animator.Parent = humanoid
	local animation = Instance.new("Animation")
	animation.AnimationId = source.AnimationId
	pcall(function()
		local track = animator:LoadAnimation(animation)
		track.Looped = true
		track:Play()
	end)
end

local function makePreview(character: Model, floor: CFrame): Model?
	local wasArchivable = character.Archivable
	character.Archivable = true
	local preview = character:Clone()
	character.Archivable = wasArchivable
	local humanoid = preview and preview:FindFirstChildOfClass("Humanoid")
	local root = preview and preview:FindFirstChild("HumanoidRootPart")
	if not preview or not humanoid or not root or not root:IsA("BasePart") then
		return nil
	end

	humanoid.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
	humanoid.HealthDisplayType = Enum.HumanoidHealthDisplayType.AlwaysOff
	humanoid.EvaluateStateMachine = false
	for _, part in preview:GetDescendants() do
		if part:IsA("BasePart") then
			part.CanCollide = false
			part.CanQuery = false
			part.CanTouch = false
			-- The real body may be hidden by the stage view right now; the copy must not inherit that.
			part.LocalTransparencyModifier = 0
		elseif part:IsA("ForceField") or part:IsA("Sound") or part:IsA("Tool") then
			part:Destroy()
		end
	end
	root.Anchored = true

	local legs = if humanoid.RigType == Enum.HumanoidRigType.R6 then R6_LEG_HEIGHT else humanoid.HipHeight
	preview:PivotTo(floor * CFrame.new(0, legs + root.Size.Y / 2, 0))
	preview.Parent = workspace
	playIdle(preview, humanoid)
	-- Cloned scripts would run as this player's Animate and character scripts on a second body.
	for _, script in preview:GetDescendants() do
		if script:IsA("BaseScript") then
			script:Destroy()
		end
	end
	return preview
end

local function rebuildPreview()
	if preview then
		preview:Destroy()
		preview = nil
	end
	local spot = stageSpots()
	local character = player.Character
	if spot and character then
		preview = makePreview(character, spot.CFrame)
	end
end

local function queueRebuild()
	if previewQueued then
		return
	end
	previewQueued = true
	task.delay(PREVIEW_REFRESH_DELAY, function()
		previewQueued = false
		rebuildPreview()
	end)
end

local function watchCharacter(character: Model)
	local function onOutfitChanged(child: Instance)
		if OUTFIT_CLASSES[child.ClassName] then
			queueRebuild()
		end
	end
	character.ChildAdded:Connect(onOutfitChanged)
	character.ChildRemoved:Connect(onOutfitChanged)
	if not player:HasAppearanceLoaded() then
		player.CharacterAppearanceLoaded:Wait()
	end
	queueRebuild()
end

-- Under streaming the stage may arrive after the character does.
local function waitForStage()
	for _ = 1, STAGE_RETRIES do
		if preview then
			return
		end
		rebuildPreview()
		task.wait(STAGE_RETRY_GAP)
	end
end

local function hideOwnCharacter(janitor: any)
	local function setHidden(amount: number)
		local character = player.Character
		if not character then
			return
		end
		for _, part in character:GetDescendants() do
			if part:IsA("BasePart") or part:IsA("Decal") then
				part.LocalTransparencyModifier = amount
			end
		end
	end
	-- After the camera step, because the default camera rewrites the modifier every frame.
	RunService:BindToRenderStep(HIDE_STEP, Enum.RenderPriority.Camera.Value + 1, function()
		setHidden(1)
	end)
	janitor:Add(function()
		RunService:UnbindFromRenderStep(HIDE_STEP)
		setHidden(0)
	end, true)
end

local function hideHud(janitor: any)
	local playerGui = player:FindFirstChildOfClass("PlayerGui")
	if playerGui then
		for _, gui in playerGui:GetChildren() do
			if not gui:IsA("ScreenGui") or not gui.Enabled then
				continue
			end
			local keep = KEEP_SHOWN[gui.Name]
			if not keep then
				gui.Enabled = false
				janitor:Add(function()
					gui.Enabled = true
				end, true)
				continue
			end
			for _, child in gui:GetChildren() do
				if child:IsA("GuiObject") and child.Visible and not keep[child.Name] then
					child.Visible = false
					janitor:Add(function()
						child.Visible = true
					end, true)
				end
			end
		end
	end

	local hud = Loader.HUDController
	if hud and hud.SetRailsHidden then
		hud:SetRailsHidden(true)
		janitor:Add(function()
			hud:SetRailsHidden(false)
		end, true)
	end

	for _, coreGui in HIDDEN_CORE_GUIS do
		local ok, wasOn = pcall(StarterGui.GetCoreGuiEnabled, StarterGui, coreGui)
		if ok and wasOn then
			pcall(StarterGui.SetCoreGuiEnabled, StarterGui, coreGui, false)
			janitor:Add(function()
				pcall(StarterGui.SetCoreGuiEnabled, StarterGui, coreGui, true)
			end, true)
		end
	end

	-- Prompts draw outside the ScreenGuis, so the stage's own E prompt would float over the shot.
	if ProximityPromptService.Enabled then
		ProximityPromptService.Enabled = false
		janitor:Add(function()
			ProximityPromptService.Enabled = true
		end, true)
	end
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

local function leaveStage()
	if stage then
		stage:Destroy()
		stage = nil
	end
end

local function enterStage()
	local spot, cameraSpot = stageSpots()
	if stage or not spot or not cameraSpot then
		return
	end
	local janitor = Janitor.new()
	stage = janitor

	local camera = workspace.CurrentCamera
	camera.CameraType = Enum.CameraType.Scriptable
	camera.CFrame = cameraSpot.CFrame
	janitor:Add(function()
		local character = player.Character
		local humanoid = character and character:FindFirstChildOfClass("Humanoid")
		camera.CameraType = Enum.CameraType.Custom
		if humanoid then
			camera.CameraSubject = humanoid
		end
	end, true)

	if not preview then
		rebuildPreview()
	end
	hideOwnCharacter(janitor)
	hideHud(janitor)
	lockControls(janitor)
end

function ClassesController:Init() end

function ClassesController:Start()
	panel = HudKit.Panel(PANEL_NAME)
	if not panel then
		warn("[ClassesController] Main.Classes not found")
		return
	end
	side = panel:FindFirstChild("Left") or panel
	list = side and side:FindFirstChild("ScrollingFrame")
	template = HudKit.TakeTemplate(list, ROW_NAME)
	local detail = panel:FindFirstChild("Detail")
	perkList = detail and detail:FindFirstChild("Perks")
	perkTemplate = HudKit.TakeTemplate(perkList, PERK_NAME)
	panel:GetPropertyChangedSignal("Visible"):Connect(function()
		if panel and panel.Visible then
			RequestClasses:Fire({})
			enterStage()
		else
			leaveStage()
		end
	end)
	-- The panel stays Visible while it animates out; the view should not wait for that.
	panel:GetAttributeChangedSignal("UIAnimClosing"):Connect(function()
		if panel and panel:GetAttribute("UIAnimClosing") == true then
			leaveStage()
		end
	end)
	render()

	ClassSnapshot.OnClientEvent:Connect(onSnapshot)
	ClassResult.OnClientEvent:Connect(onResult)
	task.spawn(bindCoins)

	player.CharacterAdded:Connect(watchCharacter)
	if player.Character then
		task.spawn(watchCharacter, player.Character)
	end
	task.spawn(waitForStage)
end

return ClassesController
