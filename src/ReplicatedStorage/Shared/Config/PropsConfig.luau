--!strict

local PropsConfig = {
	Tag = "JoePushable",
	CollisionGroup = "Pushable",

	-- Density applied to every part while a prop is live; heavier props are scaled down to MaxMass.
	Density = 0.3,
	Friction = 0.5,
	Elasticity = 0.1,
	MaxMass = 12,

	-- A player hitting a prop at this relative speed (studs/s) or faster is heard by Joe.
	BumpNoiseSpeed = 20,
	-- A prop whose own speed drops from at least this much in one step has landed hard (a chair tipped over).
	ImpactNoiseSpeed = 14,
	-- Seconds a landing is still blamed on the last player who touched the prop.
	BlameSeconds = 3,
	NoiseCooldown = 1.5,
	NoiseKind = "Drop",

	JoePushRadius = 3.5,
	JoeMinSpeed = 4,
	-- Velocity change (studs/s) given to a prop Joe walks into, plus a little lift so chairs tip.
	JoePushSpeed = 10,
	JoePushLift = 3,
	JoePushCooldown = 0.4,

	-- A prop resting inside a doorway this long is pushed out; twice this long, it goes home.
	DoorBlockSeconds = 4,
	DoorGapPadding = 1,
	DoorNudgeSpeed = 8,
	-- Below its authored height by this much, a prop has fallen through the floor and goes home.
	FallLimit = 12,

	ScanInterval = 0.1,
}

return PropsConfig
