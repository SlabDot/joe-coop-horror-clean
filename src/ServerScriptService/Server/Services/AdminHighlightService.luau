--!strict
--[[
	AdminHighlightService (server) — ModuleLoader framework (NOT Knit).
	Puts a permanent glowing Highlight on the characters of the players listed in
	GameConfig.HighlightedUserIds, so staff/VIPs stand out in-world. Applied
	server-side so EVERY client sees the glow (a Highlight parented to the character
	replicates like any instance).

	Re-applied on every CharacterAdded (respawn destroys the old character + its
	Highlight), and cleaned up nowhere — it dies with the character.

	No public API; it just wires itself up in Start().
--]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)

local HIGHLIGHT_NAME = "AdminGlow"
local FILL_COLOR = Color3.fromRGB(255, 215, 0)     -- gold
local OUTLINE_COLOR = Color3.fromRGB(255, 245, 180) -- pale gold rim
local FILL_TRANSPARENCY = 0.7                        -- subtle body glow, not a solid blob

local AdminHighlightService = {}

local function isHighlighted(player: Player): boolean
	local ids = GameConfig.HighlightedUserIds
	if type(ids) ~= "table" then return false end
	for _, id in ipairs(ids) do
		if id == player.UserId then return true end
	end
	return false
end

local function applyHighlight(character: Model)
	if character:FindFirstChild(HIGHLIGHT_NAME) then return end
	local hl = Instance.new("Highlight")
	hl.Name = HIGHLIGHT_NAME
	hl.FillColor = FILL_COLOR
	hl.OutlineColor = OUTLINE_COLOR
	hl.FillTransparency = FILL_TRANSPARENCY
	hl.OutlineTransparency = 0
	hl.DepthMode = Enum.HighlightDepthMode.Occluded -- normal glow (not visible through walls)
	hl.Adornee = character
	hl.Parent = character
end

local function hookPlayer(player: Player)
	if not isHighlighted(player) then return end
	if player.Character then applyHighlight(player.Character) end
	player.CharacterAdded:Connect(function(character)
		-- Wait a beat so the body parts exist before the Highlight adorns them.
		task.defer(applyHighlight, character)
	end)
end

function AdminHighlightService:Init() end

function AdminHighlightService:Start()
	Players.PlayerAdded:Connect(hookPlayer)
	for _, player in ipairs(Players:GetPlayers()) do
		hookPlayer(player)
	end
end

return AdminHighlightService
