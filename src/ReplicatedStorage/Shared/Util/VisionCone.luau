--!strict

local VisionCone = {}

function VisionCone.Angle(from: CFrame, to: Vector3): number
	local offset = to - from.Position
	local distance = offset.Magnitude
	if distance < 1e-3 then
		return 0
	end
	return math.deg(math.acos(math.clamp(from.LookVector:Dot(offset / distance), -1, 1)))
end

function VisionCone.InCone(from: CFrame, to: Vector3, fovDegrees: number, verticalDegrees: number?): boolean
	if VisionCone.Angle(from, to) > fovDegrees / 2 then
		return false
	end
	if not verticalDegrees then
		return true
	end
	local localOffset = from:PointToObjectSpace(to)
	local pitch = math.deg(math.atan2(localOffset.Y, Vector2.new(localOffset.X, localOffset.Z).Magnitude))
	return math.abs(pitch) <= verticalDegrees / 2
end

function VisionCone.AngleFactor(angle: number, halfFov: number, falloff: number): number
	if halfFov <= 0 or angle > halfFov then
		return 0
	end
	return math.clamp(1 - falloff * (angle / halfFov), 0, 1)
end

function VisionCone.DistanceFactor(distance: number, fullRange: number, sightRange: number): number
	if sightRange <= fullRange then
		return if distance <= fullRange then 1 else 0
	end
	return math.clamp((sightRange - distance) / (sightRange - fullRange), 0, 1)
end

return VisionCone
