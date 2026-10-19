--!strict
local Players = game:GetService("Players")
local ProximityPromptService = game:GetService("ProximityPromptService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerStorage = game:GetService("ServerStorage")
local Workspace = game:GetService("Workspace")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Janitor = require(ReplicatedStorage.Packages.Janitor)
local CraftingConfig = require(ReplicatedStorage.Shared.Config.CraftingConfig)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local Steps = require(ReplicatedStorage.Shared.Config.TutorialSteps)

local Tutorial = Packet("Tutorial")
local Notify = Packet("Notify")
local SuspicionUpdate = Packet("SuspicionUpdate")

-- ServerStorage.Tutorial holds the practice house template and, optionally, a Joe rig for it.
-- The template's parts are found by name, not by tag, so a cloned house never feeds the round's
-- tag-driven systems. Names: Spawn, Materials (parts with MaterialId), BackBoards, Laser, Locker,
-- LockerInside, JoeSeat, JoeCheck, Key, FrontDoor, Exit, and each step's `restart` marker.
local TEMPLATE_FOLDER = "Tutorial"
local TEMPLATE_NAME = "PracticeHouse"
local JOE_NAME = "Joe"
local LIVE_FOLDER = "TutorialHouses"
local PROMPT_NAME = "TutorialPrompt"
local TICK_SECONDS = 0.1
local STREAM_TIMEOUT = 5
local SPAWN_LIFT = 3
local START_DELAY = 2
-- Studs either side of the beam that count as walking through it.
local LASER_RADIUS = 1.5
local REACH = GameConfig.Interaction.Reach + GameConfig.Interaction.ReachSlack
local LOBBY_PAD_GAP = 6
local ARRIVE_RADIUS = 2.5
local MOVING_SPEED = 1
-- After a catch Joe sits back down next to where he grabbed the player; this keeps him from
-- grabbing them again before the teleport lands.
local CATCH_GRACE_SECONDS = 1.5
local REPLAY_COOLDOWN = 3
local BODY_PARTS: { [string]: boolean } = { HumanoidRootPart = true, Torso = true }
local SHOWN_HEAD = "NORMAL"
local HEAD_ROOT = "root"
local SUSPICION_STEP = 0.02
local EYE_HEIGHT = 2
local CAUGHT_TEXT = "Joe caught you! Try that step again."
local SEEN_TEXT = "Joe saw you! Crouch and keep out of his sight."

type JoeMode = "Seated" | "Walking" | "Searching" | "Distracted"

type Session = {
	player: Player,
	slot: number,
	house: Model,
	joe: Model?,
	joeTracks: { [string]: AnimationTrack },
	joeTrack: string?,
	lockerPrompt: ProximityPrompt?,
	janitor: any,
	step: number,
	token: number,
	joeMode: JoeMode,
	joeToken: number,
	hidden: boolean,
	frontOpen: boolean,
	exitHeld: number,
	rewarded: boolean,
	graceUntil: number,
	suspicion: number,
	sentSuspicion: number,
}

local TutorialService = {}

local log = Log.new("TutorialService")
local sessions: { [Player]: Session } = {}
local slotsInUse: { [number]: boolean } = {}
local lastReplay: { [Player]: number } = {}
local prompts: { [ProximityPrompt]: { session: Session, role: string } } = {}

local function stepIndex(id: string): number
	for index, step in Steps.Steps do
		if step.id == id then
			return index
		end
	end
	error(`unknown tutorial step '{id}'`)
end

local STEP = {
	PickUp = stepIndex("PickUp"),
	Craft = stepIndex("Craft"),
	BreakIn = stepIndex("BreakIn"),
	Trap = stepIndex("Trap"),
	Hide = stepIndex("Hide"),
	Crouch = stepIndex("Crouch"),
	Sneak = stepIndex("Sneak"),
	Escape = stepIndex("Escape"),
	Done = stepIndex("Done"),
}

local function find(session: Session, name: string): BasePart?
	local found = session.house:FindFirstChild(name, true)
	if found and found:IsA("BasePart") then
		return found
	end
	if found and found:IsA("Model") then
		return found.PrimaryPart or found:FindFirstChildWhichIsA("BasePart", true)
	end
	return nil
end

local function restartPart(session: Session): BasePart?
	local marker = Steps.Steps[session.step].restart
	return (marker and find(session, marker)) or find(session, "Spawn")
end

local function rootOf(player: Player): BasePart?
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	return if root and root:IsA("BasePart") then root else nil
end

local function setShown(instance: Instance, shown: boolean)
	local parts: { BasePart } = if instance:IsA("BasePart") then { instance } else {}
	for _, descendant in instance:GetDescendants() do
		if descendant:IsA("BasePart") then
			table.insert(parts, descendant)
		end
	end
	for _, part in parts do
		part.Transparency = if shown then 0 else 1
		part.CanCollide = shown
	end
end

local function seat(player: Player, part: BasePart)
	local target = part.CFrame + Vector3.new(0, SPAWN_LIFT, 0)
	pcall(function()
		player:RequestStreamAroundAsync(target.Position, STREAM_TIMEOUT)
	end)
	local character = player.Character
	if character and character.Parent then
		local root = rootOf(player)
		if root then
			root.Anchored = false
		end
		character:PivotTo(target)
	end
end

local function itemName(itemId: string): string
	local recipe = CraftingConfig.GetRecipe(itemId)
	return if recipe then recipe.Name else itemId
end

local function liveFolder(): Folder
	local existing = Workspace:FindFirstChild(LIVE_FOLDER)
	if existing and existing:IsA("Folder") then
		return existing
	end
	local folder = Instance.new("Folder")
	folder.Name = LIVE_FOLDER
	folder.Parent = Workspace
	return folder
end

local function template(name: string): Instance?
	local folder = ServerStorage:FindFirstChild(TEMPLATE_FOLDER)
	return folder and folder:FindFirstChild(name)
end

local function joeAssets(): Instance?
	local assets = ReplicatedStorage:FindFirstChild("Assets")
	return assets and assets:FindFirstChild("Joe")
end

-- Workspace.JoeNPC is invisible (clients draw Joe from Assets.Joe.Visual), so the tutorial's
-- puppet is built from the visual rig itself and animated on the server.
local function joeSource(): Model?
	local custom = template(JOE_NAME)
	if custom and custom:IsA("Model") then
		return custom
	end
	local folder = joeAssets()
	local visual = folder and folder:FindFirstChild("Visual")
	return if visual and visual:IsA("Model") then visual else nil
end

local function prepareJoeParts(joe: Model)
	local heads = joe:FindFirstChild("HEADS")
	for _, descendant in joe:GetDescendants() do
		if descendant:IsA("BasePart") then
			descendant.Anchored = false
			if BODY_PARTS[descendant.Name] and descendant.Parent == joe then
				descendant.CanCollide = true
			else
				descendant.CanCollide = false
				descendant.CanTouch = false
				descendant.CanQuery = false
				descendant.Massless = true
			end
			if heads and descendant:IsDescendantOf(heads) then
				local head = descendant:FindFirstAncestorOfClass("Model")
				local shown = head ~= nil and head.Name == SHOWN_HEAD and descendant.Name ~= HEAD_ROOT
				descendant.Transparency = if shown then 0 else 1
			end
		end
	end
end

local function joeHumanoid(joe: Model): Humanoid
	local existing = joe:FindFirstChildOfClass("Humanoid")
	if existing then
		return existing
	end
	local humanoid = Instance.new("Humanoid")
	humanoid.RigType = Enum.HumanoidRigType.R6
	humanoid.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
	humanoid.HealthDisplayType = Enum.HumanoidHealthDisplayType.AlwaysOff
	humanoid.Parent = joe
	return humanoid
end

local function joeAnimator(joe: Model, humanoid: Humanoid): Animator
	local body = joe:FindFirstChild("JOE")
	local controller = body and body:FindFirstChildOfClass("AnimationController")
	local owner: Instance = controller or humanoid
	local existing = owner:FindFirstChildOfClass("Animator")
	if existing then
		return existing
	end
	local animator = Instance.new("Animator")
	animator.Parent = owner
	return animator
end

local function loadJoeTracks(animator: Animator): { [string]: AnimationTrack }
	local folder = joeAssets()
	local animations = folder and folder:FindFirstChild("Animations")
	local tracks: { [string]: AnimationTrack } = {}
	for _, name in { "Idle", "Walk" } do
		local animation = animations and animations:FindFirstChild(name)
		if animation and animation:IsA("Animation") then
			local ok, track = pcall(animator.LoadAnimation, animator, animation)
			if ok then
				track.Looped = true
				tracks[name] = track
			else
				log:Warn("Joe's %s animation failed to load: %s", name, tostring(track))
			end
		end
	end
	return tracks
end

-- The tutorial's Joe is a puppet: Joe's look without his AI, walked by Humanoid:MoveTo.
local function newJoe(): Model?
	local source = joeSource()
	if not source then
		return nil
	end
	local joe = source:Clone()
	joe.Name = "TutorialJoe"
	for _, descendant in joe:GetDescendants() do
		if descendant:IsA("LuaSourceContainer") then
			descendant:Destroy()
		end
	end
	for name in joe:GetAttributes() do
		joe:SetAttribute(name, nil)
	end
	local camera = joe:FindFirstChild("Cam")
	if camera then
		camera:Destroy()
	end
	prepareJoeParts(joe)
	if not joe.PrimaryPart then
		local root = joe:FindFirstChild("HumanoidRootPart")
		joe.PrimaryPart = if root and root:IsA("BasePart") then root else nil
	end
	joeHumanoid(joe).WalkSpeed = Steps.Joe.WalkSpeed
	return joe
end

local function joeRoot(session: Session): BasePart?
	local joe = session.joe
	local root = joe and joe:FindFirstChild("HumanoidRootPart")
	return if root and root:IsA("BasePart") then root else nil
end

local function placeJoe(session: Session, part: BasePart)
	local joe = session.joe
	if not joe then
		return
	end
	joe:PivotTo(part.CFrame + Vector3.new(0, SPAWN_LIFT, 0))
	local humanoid = joe:FindFirstChildOfClass("Humanoid")
	if humanoid then
		humanoid:MoveTo(part.Position)
	end
end

-- Walks Joe to a point, or puts him there if the walk takes too long. Returns false if the
-- session moved on meanwhile.
local function walkJoe(session: Session, to: Vector3, token: number): boolean
	local joe = session.joe
	local humanoid = joe and joe:FindFirstChildOfClass("Humanoid")
	if not joe or not humanoid then
		return false
	end
	local deadline = os.clock() + Steps.Joe.WalkTimeout
	while os.clock() < deadline do
		if session.joeToken ~= token then
			return false
		end
		local root = joeRoot(session)
		if root and (Vector3.new(root.Position.X, to.Y, root.Position.Z) - to).Magnitude < ARRIVE_RADIUS then
			return true
		end
		-- MoveTo gives up on its own after 8 seconds, so it is renewed until the deadline.
		humanoid:MoveTo(to)
		task.wait(TICK_SECONDS)
	end
	if session.joeToken ~= token then
		return false
	end
	joe:PivotTo(CFrame.new(to + Vector3.new(0, SPAWN_LIFT, 0)))
	return true
end

local function animateJoe(session: Session)
	local root = joeRoot(session)
	if not root then
		return
	end
	local velocity = root.AssemblyLinearVelocity
	local wanted = if Vector3.new(velocity.X, 0, velocity.Z).Magnitude > MOVING_SPEED then "Walk" else "Idle"
	local track = session.joeTracks[wanted]
	if session.joeTrack == wanted or not track then
		return
	end
	local current = session.joeTrack and session.joeTracks[session.joeTrack]
	if current then
		current:Stop()
	end
	track:Play()
	session.joeTrack = wanted
end

function TutorialService:IsActive(player: Player): boolean
	return sessions[player] ~= nil
end

function TutorialService:IsTutorialCompleted(player: Player): boolean
	-- The feature's off switch. It never writes the profile, so re-enabling resumes saved progress.
	if GameConfig.TutorialEnabled == false then
		return true
	end
	return Loader.DataManager:GetValue(player, "Tutorial.Completed") == true
end

function TutorialService:_send(session: Session, target: BasePart?)
	local step = Steps.Steps[session.step]
	Tutorial:FireClient(session.player, {
		Type = "State",
		active = true,
		step = session.step,
		total = #Steps.Steps,
		text = step.text,
		target = if target then target.Position else nil,
	})
end

function TutorialService:_sendInactive(player: Player)
	Tutorial:FireClient(player, { Type = "State", active = false })
end

function TutorialService:_targetFor(session: Session): BasePart?
	local step = session.step
	if step == STEP.PickUp then
		local folder = session.house:FindFirstChild("Materials", true)
		local first = folder and folder:FindFirstChildWhichIsA("BasePart")
		return first
	elseif step == STEP.BreakIn then
		return find(session, "BackBoards")
	elseif step == STEP.Trap then
		return find(session, "Laser")
	elseif step == STEP.Hide then
		return find(session, "Locker")
	elseif step == STEP.Sneak then
		return find(session, "Key")
	elseif step == STEP.Escape then
		return find(session, if session.frontOpen then "Exit" else "FrontDoor")
	end
	return nil
end

local function sendSuspicion(session: Session, value: number)
	local rounded = math.floor(value / SUSPICION_STEP + 0.5) * SUSPICION_STEP
	if rounded == session.sentSuspicion or not session.player.Parent then
		return
	end
	session.sentSuspicion = rounded
	SuspicionUpdate:FireClient(session.player, { value = rounded })
end

local function canSee(session: Session, from: Vector3, root: BasePart): boolean
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	local ignore: { Instance } = {}
	local joe, character, laser = session.joe, session.player.Character, find(session, "Laser")
	if joe then
		table.insert(ignore, joe)
	end
	if character then
		table.insert(ignore, character)
	end
	if laser then
		table.insert(ignore, laser)
	end
	params.FilterDescendantsInstances = ignore
	return Workspace:Raycast(from, root.Position - from, params) == nil
end

-- A stand-in for Joe's real sight, simple enough to always teach the same thing: crouching keeps
-- the meter low, walking in the open fills it.
function TutorialService:_watch(session: Session, root: BasePart, delta: number): number
	local joe = joeRoot(session)
	local tuning = Steps.Joe
	if not joe or session.joeMode == "Distracted" or session.hidden then
		return math.max(0, session.suspicion - tuning.SuspicionDecay * delta)
	end
	local eye = joe.Position + Vector3.new(0, EYE_HEIGHT, 0)
	local distance = (root.Position - eye).Magnitude
	if distance > tuning.SightRadius or not canSee(session, eye, root) then
		return math.max(0, session.suspicion - tuning.SuspicionDecay * delta)
	end
	local stance = Loader.SprintService:StanceOf(session.player)
	local closeness = 2 - distance / tuning.SightRadius
	return math.min(1, session.suspicion + tuning.SuspicionGain * (tuning.StanceMul[stance] or 1) * closeness * delta)
end

function TutorialService:_enter(session: Session, step: number, restarting: boolean?)
	session.step = step
	session.token += 1
	session.exitHeld = 0
	session.suspicion = 0
	sendSuspicion(session, 0)
	if not restarting then
		Loader.DataManager:SetValue(session.player, "Tutorial.Step", step)
		local Analytics = Loader.AnalyticsService
		if Analytics then
			Analytics:LogTutorialStep(session.player, Steps.Steps[step].id)
		end
	end
	self:_send(session, self:_targetFor(session))

	if step == STEP.Hide then
		self:_joeHunt(session)
	elseif step == STEP.Sneak then
		local InventoryService = Loader.InventoryService
		local distraction = Steps.Distraction
		if not InventoryService:FindItem(session.player, distraction) then
			local recipe = CraftingConfig.GetRecipe(distraction)
			if InventoryService:AddItem(session.player, distraction, if recipe then recipe.Charges else 1) then
				Notify:FireClient(session.player, { text = `You got a {itemName(distraction)}.`, kind = "info" })
			end
		end
	elseif step == STEP.Done then
		self:_finish(session)
	end
end

function TutorialService:_advance(session: Session)
	self:_enter(session, session.step + 1)
end

-- Caught: back to the start of the step, Joe back in his chair, nothing lost.
function TutorialService:_caught(session: Session, message: string)
	Notify:FireClient(session.player, { text = message, kind = "error" })
	self:_unhide(session)
	session.graceUntil = math.huge
	session.joeToken += 1
	session.joeMode = "Seated"
	local chair = find(session, "JoeSeat")
	if chair then
		placeJoe(session, chair)
	end
	local restart = restartPart(session)
	local token = session.token
	-- seat() can yield while the area streams in; the shared tick loop must not wait on it.
	task.spawn(function()
		if restart then
			seat(session.player, restart)
		end
		session.graceUntil = os.clock() + CATCH_GRACE_SECONDS
		if sessions[session.player] == session and session.token == token then
			self:_enter(session, session.step, true)
		end
	end)
end

function TutorialService:_joeHunt(session: Session)
	session.joeToken += 1
	local token = session.joeToken
	local check = find(session, "JoeCheck")
	local chair = find(session, "JoeSeat")
	if not check or not chair then
		return
	end
	session.joeMode = "Walking"
	task.spawn(function()
		if not walkJoe(session, check.Position, token) then
			return
		end
		session.joeMode = "Searching"
		local root = rootOf(session.player)
		local joe = joeRoot(session)
		if root and joe and not session.hidden and (root.Position - joe.Position).Magnitude <= Steps.Joe.SpotRadius then
			self:_caught(session, CAUGHT_TEXT)
			return
		end
		task.wait(Steps.Joe.SearchSeconds)
		if session.joeToken ~= token then
			return
		end
		session.joeMode = "Walking"
		if walkJoe(session, chair.Position, token) then
			session.joeMode = "Seated"
			if session.step == STEP.Hide then
				Notify:FireClient(session.player, { text = "He's gone back to the TV. Get out quietly.", kind = "info" })
				self:_advance(session)
			end
		end
	end)
end

function TutorialService:_joeDistracted(session: Session, at: Vector3)
	session.joeToken += 1
	local token = session.joeToken
	local chair = find(session, "JoeSeat")
	if not chair then
		return
	end
	session.joeMode = "Distracted"
	task.spawn(function()
		if not walkJoe(session, at, token) then
			return
		end
		task.wait(Steps.Joe.DistractedSeconds)
		if session.joeToken ~= token then
			return
		end
		session.joeMode = "Walking"
		if walkJoe(session, chair.Position, token) then
			session.joeMode = "Seated"
		end
	end)
end

local function setHidden(session: Session, hidden: boolean)
	session.hidden = hidden
	local prompt = session.lockerPrompt
	if prompt then
		prompt.ActionText = if hidden then "Get out" else "Hide"
	end
end

function TutorialService:_unhide(session: Session)
	if not session.hidden then
		return
	end
	setHidden(session, false)
	local root = rootOf(session.player)
	local locker = find(session, "Locker")
	if root then
		root.Anchored = false
	end
	if locker then
		local character = session.player.Character
		if character then
			character:PivotTo(locker.CFrame * CFrame.new(0, SPAWN_LIFT, -4))
		end
	end
end

function TutorialService:_hide(session: Session)
	local inside = find(session, "LockerInside")
	local character = session.player.Character
	local root = rootOf(session.player)
	if not inside or not character or not root then
		return
	end
	setHidden(session, true)
	character:PivotTo(inside.CFrame)
	root.Anchored = true
	if session.step == STEP.Hide then
		self:_send(session, nil)
	end
end

function TutorialService:_onPrompt(player: Player, prompt: ProximityPrompt)
	local entry = prompts[prompt]
	if not entry or entry.session.player ~= player then
		return
	end
	local session = entry.session
	local part = prompt.Parent
	local root = rootOf(player)
	if not root or not part or not part:IsA("BasePart") then
		return
	end
	if (root.Position - part.Position).Magnitude > REACH then
		return
	end

	local role = entry.role
	local InventoryService = Loader.InventoryService
	if role == "Material" then
		local materialId = part:GetAttribute("MaterialId")
		if type(materialId) == "string" and InventoryService:AddMaterial(player, materialId, 1) > 0 then
			prompts[prompt] = nil
			part:Destroy()
		end
	elseif role == "Boards" and session.step == STEP.BreakIn then
		if not InventoryService:ConsumeCharge(player, Steps.Craft) then
			Notify:FireClient(player, { text = `You need the {itemName(Steps.Craft)}.`, kind = "error" })
			return
		end
		prompt.Enabled = false
		local boards = session.house:FindFirstChild("BackBoards", true)
		if boards then
			setShown(boards, false)
		end
		self:_advance(session)
	elseif role == "Locker" then
		if session.hidden then
			self:_unhide(session)
			if session.step == STEP.Hide then
				self:_send(session, self:_targetFor(session))
			end
		else
			self:_hide(session)
		end
	elseif role == "Key" and session.step == STEP.Sneak then
		prompt.Enabled = false
		setShown(part, false)
		self:_advance(session)
	elseif role == "FrontDoor" and session.step == STEP.Escape then
		prompt.Enabled = false
		setShown(part, false)
		session.frontOpen = true
		self:_send(session, self:_targetFor(session))
	end
end

function TutorialService:_tick(session: Session)
	animateJoe(session)
	local root = rootOf(session.player)
	if not root then
		return
	end
	local step = session.step
	if step == STEP.PickUp then
		local InventoryService = Loader.InventoryService
		for materialId, amount in Steps.Materials do
			if InventoryService:MaterialCount(session.player, materialId) < amount then
				return
			end
		end
		self:_advance(session)
	elseif step == STEP.Trap then
		local laser = find(session, "Laser")
		local offset = if laser then laser.CFrame:PointToObjectSpace(root.Position) else nil
		if laser and offset and math.abs(offset.X) <= LASER_RADIUS and math.abs(offset.Z) <= laser.Size.Z / 2 then
			Notify:FireClient(session.player, { text = "You tripped the laser alarm!", kind = "error" })
			self:_advance(session)
		end
	elseif step == STEP.Crouch then
		if not session.hidden and Loader.SprintService:IsCrouching(session.player) then
			self:_advance(session)
		end
	elseif step == STEP.Hide or step == STEP.Sneak then
		local joe = joeRoot(session)
		if os.clock() < session.graceUntil then
			return
		end
		if joe and not session.hidden and session.joeMode ~= "Distracted" then
			if (root.Position - joe.Position).Magnitude <= Steps.Joe.CatchRadius then
				self:_caught(session, CAUGHT_TEXT)
				return
			end
		end
		if step == STEP.Sneak then
			session.suspicion = self:_watch(session, root, TICK_SECONDS)
			sendSuspicion(session, session.suspicion)
			if session.suspicion >= 1 then
				self:_caught(session, SEEN_TEXT)
			end
		end
	elseif step == STEP.Escape then
		local exit = find(session, "Exit")
		if exit and session.frontOpen and (root.Position - exit.Position).Magnitude <= Steps.ExitRadius then
			session.exitHeld += TICK_SECONDS
			if session.exitHeld >= Steps.ExitHoldSeconds then
				self:_advance(session)
			end
		else
			session.exitHeld = 0
		end
	end
end

function TutorialService:_addPrompt(
	session: Session,
	part: BasePart,
	role: string,
	action: string,
	hold: number
): ProximityPrompt
	local prompt = Instance.new("ProximityPrompt")
	prompt.Name = PROMPT_NAME
	prompt.ActionText = action
	prompt.HoldDuration = hold
	prompt.MaxActivationDistance = GameConfig.Interaction.Reach
	prompt.RequiresLineOfSight = false
	prompt.Parent = part
	prompts[prompt] = { session = session, role = role }
	session.janitor:Add(function()
		prompts[prompt] = nil
	end, true)
	return prompt
end

function TutorialService:_build(session: Session): boolean
	local house = session.house
	local folder = house:FindFirstChild("Materials", true)
	if folder then
		for _, part in folder:GetChildren() do
			if part:IsA("BasePart") then
				local materialId = part:GetAttribute("MaterialId")
				self:_addPrompt(session, part, "Material", `Pick up {tostring(materialId)}`, 0)
			end
		end
	end
	local boards = find(session, "BackBoards")
	local locker = find(session, "Locker")
	local key = find(session, "Key")
	local door = find(session, "FrontDoor")
	local chair = find(session, "JoeSeat")
	if not boards or not locker or not key or not door or not chair or not find(session, "Spawn") then
		log:Warn("the practice house template is missing a named part; the tutorial is skipped")
		return false
	end
	self:_addPrompt(session, boards, "Boards", "Pry off boards", 2)
	session.lockerPrompt = self:_addPrompt(session, locker, "Locker", "Hide", 0)
	self:_addPrompt(session, key, "Key", "Take the key", 1)
	self:_addPrompt(session, door, "FrontDoor", "Unlock with the key", 1)

	local joe = newJoe()
	if not joe then
		log:Warn("no Joe rig (ServerStorage.%s.%s or ReplicatedStorage.Assets.Joe.Visual); the tutorial is skipped",
			TEMPLATE_FOLDER, JOE_NAME)
		return false
	end
	joe.Parent = house
	session.joe = joe
	local root = joeRoot(session)
	if root then
		pcall(function()
			root:SetNetworkOwner(nil)
		end)
	end
	local humanoid = joeHumanoid(joe)
	session.joeTracks = loadJoeTracks(joeAnimator(joe, humanoid))
	placeJoe(session, chair)
	return true
end

function TutorialService:Begin(player: Player): boolean
	if GameConfig.TutorialEnabled == false then
		return false
	end
	if sessions[player] or not player:GetAttribute("DataLoaded") or Loader.RoundService:GetStatus(player) ~= nil then
		return false
	end
	local source = template(TEMPLATE_NAME)
	if not source or not source:IsA("Model") then
		log:Warn("ServerStorage.%s.%s is missing; the tutorial cannot run", TEMPLATE_FOLDER, TEMPLATE_NAME)
		return false
	end
	Loader.MatchmakingService:Remove(player)

	local slot = 1
	while slotsInUse[slot] do
		slot += 1
	end
	slotsInUse[slot] = true

	local house = source:Clone()
	house.Name = `PracticeHouse_{player.UserId}`
	house:PivotTo(source:GetPivot() + Vector3.new(slot * Steps.HouseSpacing, 0, 0))
	house.Parent = liveFolder()

	local janitor = Janitor.new()
	janitor:Add(house, "Destroy")
	local session: Session = {
		player = player,
		slot = slot,
		house = house,
		joe = nil,
		joeTracks = {},
		joeTrack = nil,
		lockerPrompt = nil,
		janitor = janitor,
		step = STEP.PickUp,
		token = 0,
		joeMode = "Seated",
		joeToken = 0,
		hidden = false,
		frontOpen = false,
		exitHeld = 0,
		rewarded = self:IsTutorialCompleted(player),
		graceUntil = 0,
		suspicion = 0,
		sentSuspicion = 0,
	}
	sessions[player] = session
	if not self:_build(session) then
		self:_end(player)
		return false
	end

	Loader.InventoryService:Clear(player)
	player:SetAttribute("LobbyReady", false)
	local spawn = find(session, "Spawn")
	if spawn then
		seat(player, spawn)
	end
	if sessions[player] ~= session then
		return false
	end
	log:Info("%s started the tutorial in slot %d", player.Name, slot)
	self:_enter(session, STEP.PickUp)
	return true
end

function TutorialService:_end(player: Player)
	local session = sessions[player]
	if not session then
		return
	end
	sessions[player] = nil
	session.joeToken += 1
	session.token += 1
	slotsInUse[session.slot] = nil
	local root = rootOf(player)
	if root then
		root.Anchored = false
	end
	session.janitor:Destroy()
	sendSuspicion(session, 0)
	if player.Parent then
		Loader.InventoryService:Clear(player)
		self:_sendInactive(player)
	end
end

function TutorialService:CompleteTutorial(player: Player)
	if Loader.DataManager:GetValue(player, "Tutorial.Completed") == true then
		player:SetAttribute("TutorialCompleted", true)
		return
	end
	Loader.DataManager:SetValue(player, "Tutorial.Completed", true)
	player:SetAttribute("TutorialCompleted", true)
	local Analytics = Loader.AnalyticsService
	if Analytics then
		Analytics:LogTutorialCompleted(player)
	end
end

-- Lands the player in the lobby beside the Stage 1 pad, ready to queue with others.
function TutorialService:_toLobby(player: Player)
	local pad: BasePart? = nil
	for _, zone in Loader.MatchmakingService:QueueZones() do
		local stage = zone:GetAttribute("Stage")
		if stage == 1 or stage == nil then
			pad = zone
			break
		end
	end
	if pad then
		-- In front of the pad, not on it: standing inside a queue pad would queue them at once.
		local target = pad.Position + Vector3.new(0, SPAWN_LIFT - pad.Size.Y / 2, -(pad.Size.Z / 2 + LOBBY_PAD_GAP))
		pcall(function()
			player:RequestStreamAroundAsync(target, STREAM_TIMEOUT)
		end)
		local character = player.Character
		if character then
			character:PivotTo(CFrame.lookAt(target, Vector3.new(pad.Position.X, target.Y, pad.Position.Z)))
		end
		player:SetAttribute("LobbyReady", true)
	else
		Loader.RoundService:SendToLobby(player)
	end
end

function TutorialService:_finish(session: Session)
	local player = session.player
	local pay = not session.rewarded
	self:CompleteTutorial(player)
	if pay then
		Loader.CurrencyService:Grant(player, "Currency", Steps.Reward, "Tutorial")
		Notify:FireClient(player, { text = `+{Steps.Reward} Scrap for finishing the tutorial!`, kind = "success" })
	end
	task.delay(Steps.DoneSeconds, function()
		if sessions[player] == session then
			self:_end(player)
			self:_toLobby(player)
		end
	end)
end

function TutorialService:Skip(player: Player)
	if not sessions[player] then
		return
	end
	self:CompleteTutorial(player)
	self:_end(player)
	self:_toLobby(player)
end

function TutorialService:ResetForPlayer(player: Player)
	Loader.DataManager:SetValue(player, "Tutorial.Completed", false)
	Loader.DataManager:SetValue(player, "Tutorial.Step", 0)
	player:SetAttribute("TutorialCompleted", false)
	self:_end(player)
	self:Begin(player)
end

function TutorialService:_bootstrap(player: Player)
	task.spawn(function()
		while player.Parent and not player:GetAttribute("DataLoaded") do
			task.wait(0.2)
		end
		if not player.Parent then
			return
		end
		local completed = self:IsTutorialCompleted(player)
		player:SetAttribute("TutorialCompleted", completed)
		if completed then
			return
		end
		if not player.Character then
			player.CharacterAdded:Wait()
		end
		-- RoundService seats new characters in the lobby on a deferred call; start after it.
		task.wait(START_DELAY)
		if player.Parent and not self:IsTutorialCompleted(player) then
			self:Begin(player)
		end
	end)
end

function TutorialService:Init() end

function TutorialService:Start()
	Tutorial.OnServerEvent:Connect(function(player: Player, data: any)
		if type(data) ~= "table" then
			return
		end
		if data.Type == "Skip" then
			self:Skip(player)
		elseif data.Type == "Replay" then
			local now = os.clock()
			if now - (lastReplay[player] or -math.huge) < REPLAY_COOLDOWN then
				return
			end
			lastReplay[player] = now
			self:Begin(player)
		end
	end)

	ProximityPromptService.PromptTriggered:Connect(function(prompt: ProximityPrompt, player: Player)
		if prompt.Name == PROMPT_NAME then
			self:_onPrompt(player, prompt)
		end
	end)

	GameEvents.ObjectCrafted:Connect(function(player: Player, recipeId: string)
		local session = sessions[player]
		if session and session.step == STEP.Craft and recipeId == Steps.Craft then
			self:_advance(session)
		end
	end)

	GameEvents.NoiseEmitted:Connect(function(player: Player?, kind: string, position: Vector3)
		local session = if player then sessions[player] else nil
		if session and session.step == STEP.Sneak and kind == "Throw" then
			self:_joeDistracted(session, position)
		end
	end)

	local function bindRespawn(player: Player)
		player.CharacterAdded:Connect(function()
			local session = sessions[player]
			if not session then
				return
			end
			setHidden(session, false)
			session.graceUntil = math.huge
			local restart = restartPart(session)
			task.defer(function()
				if restart then
					seat(player, restart)
				end
				session.graceUntil = os.clock() + CATCH_GRACE_SECONDS
			end)
		end)
	end

	Players.PlayerAdded:Connect(function(player)
		bindRespawn(player)
		self:_bootstrap(player)
	end)
	for _, player in Players:GetPlayers() do
		bindRespawn(player)
		self:_bootstrap(player)
	end
	Players.PlayerRemoving:Connect(function(player)
		lastReplay[player] = nil
		self:_end(player)
	end)

	task.spawn(function()
		while true do
			task.wait(TICK_SECONDS)
			for _, session in sessions do
				local ok, err = pcall(function()
					self:_tick(session)
				end)
				if not ok then
					log:Error("tick failed for %s: %s", session.player.Name, tostring(err))
				end
			end
		end
	end)
end

return TutorialService
