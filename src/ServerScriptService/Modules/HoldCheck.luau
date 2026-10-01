--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))

-- The client finishes a hold a frame or two before the server hears about it.
local SLACK = 0.35
local MIN_SPEED = 0.1

local HoldCheck = {}

-- Seconds of holding the server accepts for a prompt authored at `seconds`. The hold-speed perk
-- shortens it by the same scale InteractPerkController applies to the prompt on the client.
function HoldCheck.Required(player: Player, seconds: number): number
	local speed = Loader.ClassService:Perk(player, "InteractSpeedMul")
	return seconds / math.max(speed, MIN_SPEED) - SLACK
end

return HoldCheck
