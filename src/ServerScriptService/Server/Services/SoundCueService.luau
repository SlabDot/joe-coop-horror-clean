--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
local CraftingConfig = require(ReplicatedStorage.Shared.Config.CraftingConfig)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)

-- Gates whose completion is a lock coming open, and the hatch gates that can be the last one.
local UNLOCK_GATES = { RedPadlock = true, BluePadlock = true, YellowPadlock = true, Vault = true }
local HATCH_GATES = { HatchBoards = true, RedPadlock = true, BluePadlock = true, YellowPadlock = true }
local RARE = { Rare = true, Secret = true }

-- Game events become sounds here, so the systems that raise them stay free of audio calls.
local SoundCueService = {}

local function rootOf(player: Player): BasePart?
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	return if root and root:IsA("BasePart") then root else nil
end

local function playAt(effectId: string, player: Player?)
	local where = if player then rootOf(player) else nil
	Loader.EffectService:PlayAt(effectId, where)
end

function SoundCueService:Init() end

function SoundCueService:Start()
	GameEvents.MaterialCollected:Connect(function(player: Player, _materialId: string, rarity: string)
		playAt(if RARE[rarity] then "MaterialPickupRare" else "MaterialPickup", player)
	end)
	GameEvents.ObjectCrafted:Connect(function(player: Player, recipeId: string)
		local recipe = CraftingConfig.GetRecipe(recipeId)
		if recipe and not recipe.Found then
			playAt("CraftComplete", player)
		end
	end)
	GameEvents.ObjectiveCompleted:Connect(function(player: Player, objectiveId: string)
		if UNLOCK_GATES[objectiveId] then
			playAt("PadlockUnlock", player)
		end
		if HATCH_GATES[objectiveId] and Loader.HatchService:IsOpen() then
			playAt("HatchOpen", player)
		end
	end)
	GameEvents.PlayerGrabbed:Connect(function(player: Player)
		playAt("JoeGrab", player)
	end)
	GameEvents.PlayerCaught:Connect(function(player: Player)
		playAt("JoeGrab", player)
	end)
	GameEvents.PlayerEscaped:Connect(function(player: Player)
		Loader.EffectService:PlayFor(player, "EscapeSuccess", nil)
	end)
	GameEvents.JoeStunned:Connect(function()
		Loader.EffectService:PlayAt("JoeStun", Loader.JoeService:Position())
	end)
end

return SoundCueService
