--!strict
-- How held items look: their size and grip in the hand, the first-person view's motion, and the throw
-- swing. Vectors are studs in camera space (X right, Y up, -Z forward); angles are degrees.

export type GripOverride = {
	Offset: Vector3?,
	Rotation: Vector3?,
	Scale: number?,
}

local HoldingConfig = {
	ThirdPerson = {
		MaxLongStuds = 2.2,
		MaxCompactStuds = 1.2,
	},

	FirstPerson = {
		MaxLongStuds = 2,
		MaxCompactStuds = 1.1,
		-- Turns the item in the fist so flat things (keys, cards) show their face instead of an edge.
		ItemTilt = Vector3.new(-12, 0, -18),

		Hand = Vector3.new(1.35, -1.3, -3.2),
		Reach = Vector3.new(0.28, -0.32, 0.9),
		RollDegrees = -30,
		NearClearance = 0.6,

		ReferenceAspect = 16 / 9,
		MinAspectScale = 0.8,
		MaxAspectScale = 1.3,

		SwayGain = 0.02,
		SwayMaxDegrees = 6,
		SwaySmoothing = 10,
		SwayShift = 1.5,

		BreathStuds = 0.03,
		BreathSpeed = 1.6,

		BobXStuds = 0.08,
		BobYStuds = 0.05,
		BobSpeed = 4,
		BobReferenceSpeed = 16,
		BobSmoothing = 9,
		SprintBobScale = 1.5,

		SprintDrop = 0.35,
		SprintPitch = -12,
		SprintSmoothing = 8,

		CrouchDrop = 0.2,
		CrouchPitch = -4,
		CrouchSmoothing = 8,

		FallSmoothing = 6,
		FallOffsetScale = 0.012,
		FallTiltScale = 0.15,
		MaxFallVelocity = 60,

		LowerSeconds = 0.12,
		RaiseSeconds = 0.22,
		LowerDrop = 1.2,
		LowerPitch = -40,

		ReducedMotionScale = 0.25,
	},

	Throw = {
		-- The arm about its shoulder at full charge; a partial charge pulls back proportionally.
		WindupOffset = Vector3.new(0.45, 0.4, 0.3),
		WindupRotation = Vector3.new(40, -18, -8),
		WindupSmoothing = 14,
		ReleaseOffset = Vector3.new(-0.6, 0.15, -0.6),
		ReleaseRotation = Vector3.new(-6, 34, 10),
		ReleaseSeconds = 0.12,
		RecoverSeconds = 0.35,
		-- A carried prop reaches full power after this long; a tap still throws this share of it.
		PropChargeSeconds = 0.9,
		PropMinChargeShare = 0.35,
	},

	-- Per item id, applied after the automatic grip: Offset and Rotation in fist space (X right,
	-- Y back of the hand, -Z out of the fist), Scale on top of the size limit.
	Grips = {
		Medkit = { Scale = 0.7, Offset = Vector3.new(0, 0, -0.4) },
		RedKey = { Scale = 0.75 },
		BlueKey = { Scale = 0.75 },
		YellowKey = { Scale = 0.75 },
		MasterKey = { Scale = 0.75 },
		Ladder = { Scale = 0.8 },
	} :: { [string]: GripOverride },
}

return HoldingConfig
