--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local JoeConfig = require(ReplicatedStorage.Shared.Config.JoeConfig)

-- The hold-your-breath minigame's rules. The server runs them to decide the check, and the client
-- runs the same rules to draw it, so both agree on where the zone is at every moment.
local BreathGame = {}

export type State = {
	seed: number,
	elapsed: number,
	marker: number,
	exposure: number,
}

local Breath = JoeConfig.Breath

function BreathGame.new(seed: number): State
	return { seed = seed, elapsed = 0, marker = 0.5, exposure = 0 }
end

function BreathGame.ZoneCentre(state: State): number
	local t = state.elapsed
	local half = Breath.ZoneSize / 2
	local drift = Breath.DriftSlow.amplitude * math.sin(t * Breath.DriftSlow.speed + state.seed)
		+ Breath.DriftFast.amplitude * math.sin(t * Breath.DriftFast.speed + state.seed * 2.3)
	return math.clamp(0.5 + drift, half, 1 - half)
end

function BreathGame.InZone(state: State): boolean
	return math.abs(state.marker - BreathGame.ZoneCentre(state)) <= Breath.ZoneSize / 2
end

function BreathGame.Step(state: State, holding: boolean, dt: number)
	state.elapsed += dt
	local speed = if holding then Breath.RiseSpeed else -Breath.FallSpeed
	state.marker = math.clamp(state.marker + speed * dt, 0, 1)
	if state.elapsed > Breath.ReadySeconds and not BreathGame.InZone(state) then
		state.exposure += dt
	end
end

function BreathGame.Heard(state: State): boolean
	return state.exposure >= Breath.ExposureSeconds
end

function BreathGame.Finished(state: State): boolean
	return state.elapsed >= Breath.CheckSeconds
end

return BreathGame
