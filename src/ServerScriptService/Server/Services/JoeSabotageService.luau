--!strict
local Players = game:GetService("Players")
local ProximityPromptService = game:GetService("ProximityPromptService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local ServerScriptService = game:GetService("ServerScriptService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Janitor = require(ReplicatedStorage.Packages.Janitor)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local JoeConfig = require(ReplicatedStorage.Shared.Config.JoeConfig)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local Maps = require(ReplicatedStorage.Shared.Util.Maps)
local PromptKit = require(ReplicatedStorage.Shared.Util.PromptKit)
local HoldCheck = require(ServerScriptService.Modules.HoldCheck)

local SabotageResult = Packet("SabotageResult")
local Notify = Packet("Notify")

local PROP_TAG = "JoeSabotage"
local ID_ATTRIBUTE = "SabotageId"
local RIGGED_ATTRIBUTE = "Rigged"
local PROMPT_NAME = "SabotagePrompt"
local TICK_SECONDS = 0.25
local REACH_SLACK = GameConfig.Interaction.ReachSlack

type Hold = {
	prompt: ProximityPrompt,
	startedAt: number,
}

local JoeSabotageService = {}

local log = Log.new("JoeSabotageService")
local janitor = Janitor.new()
local rigged: { [Instance]: Player } = {}
local prompts: { [ProximityPrompt]: Instance } = {}
local holds: { [Player]: Hold } = {}
local pointReadyAt: { [Instance]: number } = {}
local playerReadyAt: { [Player]: number } = {}
local roundToken = 0

local function propPart(prop: Instance): BasePart?
	if prop:IsA("BasePart") then
		return prop
	end
	if prop:IsA("Model") then
		return prop.PrimaryPart or prop:FindFirstChildWhichIsA("BasePart", true)
	end
	return nil
end

local function setPromptsEnabled(prop: Instance, enabled: boolean)
	for prompt, owner in prompts do
		if owner == prop then
			prompt.Enabled = enabled
		end
	end
end

function JoeSabotageService:IsRigged(prop: Instance): boolean
	local owner: Player? = rigged[prop]
	return owner ~= nil
end

-- The effect only. Whoever calls this has already checked reach and spent the item.
function JoeSabotageService:Rig(player: Player, prop: Instance): (boolean, string?)
	if not Loader.RoundService:IsInRound(player) then
		return false, "NotInRound"
	end
	if not prop:HasTag(PROP_TAG) then
		return false, "NotSabotageable"
	end
	if rigged[prop] then
		return false, "AlreadyRigged"
	end
	local now = os.clock()
	if now < (pointReadyAt[prop] or 0) then
		return false, "PointCooldown"
	end
	if now < (playerReadyAt[player] or 0) then
		return false, "PlayerCooldown"
	end

	playerReadyAt[player] = now + JoeConfig.Stun.SabotagePlayerCooldown
	rigged[prop] = player
	prop:SetAttribute(RIGGED_ATTRIBUTE, true)
	setPromptsEnabled(prop, false)
	local id = tostring(prop:GetAttribute(ID_ATTRIBUTE) or prop.Name)
	SabotageResult:FireClient(player, { uid = id, ok = true })
	Notify:FireClient(player, { text = "Rigged. Now lure Joe to it.", kind = "success" })
	log:Info("%s rigged '%s'", player.Name, id)
	return true, nil
end

function JoeSabotageService:_unrig(prop: Instance)
	rigged[prop] = nil
	prop:SetAttribute(RIGGED_ATTRIBUTE, nil)
	local cooldown = JoeConfig.Stun.SabotagePointCooldown
	pointReadyAt[prop] = os.clock() + cooldown
	local token = roundToken
	task.delay(cooldown, function()
		if token == roundToken and not rigged[prop] then
			setPromptsEnabled(prop, true)
		end
	end)
end

function JoeSabotageService:_spring(prop: Instance, part: BasePart)
	local player = rigged[prop]
	local ok = Loader.JoeService:Stun(player, "Sabotage", nil)
	if not ok then
		return
	end
	self:_unrig(prop)
	local profile = JoeConfig.Hearing.Break
	GameEvents.NoiseEmitted:Fire(player, "Break", part.Position, profile.loudness)
	for _, member in Loader.RoundService:GetPlayers() do
		if member.Parent then
			Notify:FireClient(member, { text = "Joe got knocked down! Go!", kind = "success" })
		end
	end
end

function JoeSabotageService:_tick()
	if next(rigged) == nil then
		return
	end
	local joePosition = Loader.JoeService:Position()
	if not joePosition then
		return
	end
	for prop in rigged do
		local part = propPart(prop)
		if part and (part.Position - joePosition).Magnitude <= JoeConfig.Stun.SabotageTriggerRadius then
			self:_spring(prop, part)
		end
	end
end

function JoeSabotageService:_onTriggered(player: Player, prompt: ProximityPrompt)
	local prop = prompts[prompt]
	local hold = holds[player]
	holds[player] = nil
	if not prop then
		return
	end
	local id = tostring(prop:GetAttribute(ID_ATTRIBUTE) or prop.Name)
	if not hold or hold.prompt ~= prompt or os.clock() - hold.startedAt < HoldCheck.Required(player, JoeConfig.Stun.SabotageHoldSeconds) then
		return
	end

	local part = propPart(prop)
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if not part or not root or not root:IsA("BasePart") then
		return
	end
	if (root.Position - part.Position).Magnitude > GameConfig.Interaction.Reach + REACH_SLACK then
		SabotageResult:FireClient(player, { uid = id, ok = false, reason = "OutOfReach" })
		return
	end

	local item = JoeConfig.Stun.SabotageItem
	if not Loader.InventoryService:FindItem(player, item) then
		SabotageResult:FireClient(player, { uid = id, ok = false, reason = "MissingItem" })
		Notify:FireClient(player, { text = `You need {item} to rig this.`, kind = "error" })
		return
	end
	local ok, reason = self:Rig(player, prop)
	if ok then
		Loader.InventoryService:ConsumeCharge(player, item)
		return
	end
	SabotageResult:FireClient(player, { uid = id, ok = false, reason = reason })
	if reason == "PointCooldown" or reason == "PlayerCooldown" then
		Notify:FireClient(player, { text = "Not yet. Wait a bit before rigging again.", kind = "error" })
	end
end

function JoeSabotageService:_setup()
	self:_teardown()
	for _, prop in Maps.Tagged(PROP_TAG) do
		local part = propPart(prop)
		if not part then
			log:Warn("sabotage prop %s has no BasePart", prop:GetFullName())
			continue
		end
		local prompt = PromptKit.new({
			name = PROMPT_NAME,
			action = "Rig it",
			object = PromptKit.Needs(JoeConfig.Stun.SabotageItem),
			hold = JoeConfig.Stun.SabotageHoldSeconds,
			parent = part,
		})
		janitor:Add(prompt, "Destroy")
		prompts[prompt] = prop
	end
end

function JoeSabotageService:_teardown()
	for prop in rigged do
		prop:SetAttribute(RIGGED_ATTRIBUTE, nil)
	end
	table.clear(rigged)
	table.clear(prompts)
	table.clear(holds)
	table.clear(pointReadyAt)
	table.clear(playerReadyAt)
	roundToken += 1
	janitor:Cleanup()
end

function JoeSabotageService:Init() end

function JoeSabotageService:Start()
	ProximityPromptService.PromptButtonHoldBegan:Connect(function(prompt: ProximityPrompt, player: Player)
		if prompt.Name == PROMPT_NAME then
			holds[player] = { prompt = prompt, startedAt = os.clock() }
		end
	end)
	ProximityPromptService.PromptTriggered:Connect(function(prompt: ProximityPrompt, player: Player)
		if prompt.Name == PROMPT_NAME then
			self:_onTriggered(player, prompt)
		end
	end)

	GameEvents.RoundStarted:Connect(function()
		self:_setup()
	end)
	GameEvents.RoundEnded:Connect(function()
		self:_teardown()
	end)
	Players.PlayerRemoving:Connect(function(player)
		holds[player] = nil
		playerReadyAt[player] = nil
	end)

	task.spawn(function()
		while true do
			task.wait(TICK_SECONDS)
			local ok, err = pcall(function()
				self:_tick()
			end)
			if not ok then
				log:Error("tick failed: %s", tostring(err))
			end
		end
	end)
end

return JoeSabotageService
