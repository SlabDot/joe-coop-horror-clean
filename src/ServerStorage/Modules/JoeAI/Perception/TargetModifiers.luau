--!strict

export type Scale = (player: Player) -> number

-- Never zero: a hook may make a player harder to notice, never invisible to Joe.
local MIN_SCALE = 0.2
local MAX_SCALE = 2

local TargetModifiers = {}

local rangeScale: Scale? = nil
local signalScale: Scale? = nil
local exposureScale: Scale? = nil

local function read(scale: Scale?, player: Player): number
	if not scale then
		return 1
	end
	local ok, value = pcall(scale, player)
	if not ok or type(value) ~= "number" or value ~= value then
		return 1
	end
	return math.clamp(value, MIN_SCALE, MAX_SCALE)
end

function TargetModifiers.SetRangeScale(scale: Scale?)
	rangeScale = scale
end

function TargetModifiers.SetSignalScale(scale: Scale?)
	signalScale = scale
end

-- How visible the player's situation makes them (stance, light), kept apart from the class perk
-- in Signal so the two systems never overwrite each other's hook.
function TargetModifiers.SetExposure(scale: Scale?)
	exposureScale = scale
end

function TargetModifiers.Exposure(player: Player): number
	return read(exposureScale, player)
end

function TargetModifiers.Range(player: Player): number
	return read(rangeScale, player)
end

function TargetModifiers.Signal(player: Player): number
	return read(signalScale, player)
end

return TargetModifiers
