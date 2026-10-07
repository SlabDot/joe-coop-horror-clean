--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local JoeConfig = require(ReplicatedStorage.Shared.Config.JoeConfig)

local StimulusKit = {}

StimulusKit.FALLOFF_EXPONENT = 1.5

function StimulusKit.Falloff(distance: number, radius: number): number
	if radius <= 0 or distance >= radius then
		return 0
	end
	return (1 - distance / radius) ^ StimulusKit.FALLOFF_EXPONENT
end

function StimulusKit.Score(loudness: number, distance: number, radius: number, age: number, ttl: number): number
	local recency = if ttl > 0 then math.clamp(1 - age / ttl, 0, 1) else 0
	return loudness * StimulusKit.Falloff(distance, radius) * recency
end

-- A kind's reach as a fraction of the longest range any difficulty hears at. A caller may pass
-- a quieter loudness than the kind's own to shrink it, never a louder one: callers disagree on
-- what "loud" means, so capping keeps one odd caller from carrying a noise across the house.
function StimulusKit.Strength(kind: string, loudness: number): number
	local profile = JoeConfig.Hearing[kind]
	if not profile then
		return math.clamp(loudness, 0, 1)
	end
	local scale = if profile.loudness > 0 then math.clamp(loudness / profile.loudness, 0, 1) else 1
	return math.clamp(profile.radius / JoeConfig.HearingReferenceRange, 0, 1) * scale
end

return StimulusKit
