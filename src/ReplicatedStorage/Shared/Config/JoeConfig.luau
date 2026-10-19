--!strict

export type StateSpeeds = {
	Idle: number,
	Routine: number,
	Suspicious: number,
	Chase: number,
	Search: number,
}

export type NoiseProfile = {
	radius: number,
	loudness: number,
}

export type RoutineActivity = {
	id: string,
	weight: number,
	minSeconds: number,
	maxSeconds: number,
	animation: string?,
}

local JoeConfig = {}

-- Studs per second on Joe's Humanoid. Chase is deliberately one stud above the player's sprint
-- speed (GameConfig.Movement.PlayerSprintSpeed = 24): a straight footrace always loses, so the
-- player's outs are corners, doors, hiding spots and stamina. See docs/BALANCE.md.
JoeConfig.Speeds = {
	Idle = 0,
	Routine = 10,
	Suspicious = 13,
	Chase = 25,
	Search = 12,
} :: StateSpeeds

JoeConfig.Perception = {
	FovDegrees = 110,
	-- Beyond SightRange a player contributes no suspicion at all, whatever the lighting.
	SightRange = 70,
	-- Inside this range a player in the cone is confirmed in one tick regardless of distance falloff.
	InstantRange = 12,
	-- Suspicion contribution scales linearly from 1.0 at InstantRange to this at SightRange.
	FalloffAtMaxRange = 0.35,
	-- WorldRoot:Raycast from Joe's head to the target's HRP and Head; a hit on neither means blocked.
	LineOfSightSamples = 2,
	-- Seconds between perception passes. 10 Hz; below 8 Hz players clip through the cone unseen.
	TickSeconds = 0.1,
	-- Multiplier on a crouching target's suspicion contribution.
	CrouchFactor = 0.45,
	-- Multiplier while the target is standing still.
	StillFactor = 0.6,
	-- Multiplier while the target is sprinting.
	SprintFactor = 1.5,
	-- Multiplier while the target is inside a hiding spot Joe did not see them enter.
	HiddenFactor = 0.0,
	-- A player who moves inside a hiding spot leaks this much; camping is not free.
	HiddenMovingFactor = 0.2,
	-- Below this flat speed (studs/s) a player counts as standing still.
	StillSpeed = 1.5,
	-- Light level 0..1 where the player stands: a room part's `LightLevel` attribute, raised to 1 inside
	-- the Radius of a Lit JoeLight and dropped to UnlitLevel when the only lights in reach are off.
	DefaultLight = 1,
	UnlitLevel = 0.25,
	-- Multiplier at light level 0; it rises linearly to 1 at full light.
	DarkFactor = 0.3,
}

JoeConfig.Suspicion = {
	-- Suspicion is 0..1 per player. It rises by RisePerSecond * contribution while seen.
	RisePerSecond = 0.6,
	DecayPerSecond = 0.12,
	-- Suspicion holds flat this long after sight is lost, so one frame behind a pillar is not a reset.
	DecayGraceSeconds = 1.5,
	-- Crossing this sends Joe to check where he glimpsed the player; the client meter marks it too.
	SuspiciousAt = 0.5,
	-- Crossing this confirms the player and enters Chase.
	ChaseAt = 1.0,
	-- Chase drops back to Search below this, so a brief break in line of sight does not reset Joe.
	ChaseDropAt = 0.5,
	-- Seconds Joe stares at a Suspicious contact before committing or shrugging it off.
	InvestigateSeconds = 6,
	-- Before walking over to something he glimpsed, Joe stops and stares at it this long: the
	-- player's fair warning to break line of sight. Facing them, his sight fills fast.
	StareSeconds = 1.2,
}

JoeConfig.Chase = {
	-- Seconds between path recomputes while chasing; lower feels psychic, higher feels stupid.
	RepathSeconds = 0.45,
	-- Studs from the target's HRP at which a grab is attempted.
	GrabReach = 4.5,
	-- Seconds between grab attempts, so one whiff is survivable.
	GrabCooldown = 1.5,
	-- Joe keeps chasing this long after losing line of sight before dropping to Search.
	LostSightGraceSeconds = 3,
	-- Joe gives up a chase that has run this long with no grab and no sight.
	MaxChaseSeconds = 45,
	-- After giving up, Joe will not re-enter Chase on the same player for this long below ChaseAt.
	GiveUpCooldownSeconds = 12,
}

JoeConfig.Search = {
	-- Positions checked after losing the player: last known position first, then hiding spots,
	-- then room exits, then adjacent rooms.
	Waypoints = 5,
	-- Studs around the last known position that hiding spots and exits are gathered from.
	Radius = 30,
	-- Seconds Joe pauses and looks around at each waypoint.
	DwellSeconds = 1.6,
	-- Hard cap on any difficulty's search budget; when it expires Joe returns to Routine.
	MaxSeconds = 22,
	-- After a search fails Joe stays on edge this long: his sight gain is multiplied by OnEdgeSightMul
	-- and every noise's loudness by OnEdgeHearingMul.
	OnEdgeSeconds = 25,
	OnEdgeSightMul = 1.5,
	OnEdgeHearingMul = 1.5,
	-- Chance Joe opens a closet or looks under furniture at a waypoint instead of just scanning.
	CheckHidingSpotChance = 0.6,
}

-- Radius (studs) at which a noise is loud enough for Joe to register, and its 0..1 weight.
-- StimulusKit applies a linear falloff to zero at `radius`; the weight decides whether the
-- result crosses Suspicion.SuspiciousAt on its own.
JoeConfig.Hearing = {
	Footstep = { radius = 18, loudness = 0.06 },
	Sprint = { radius = 40, loudness = 0.18 },
	Door = { radius = 30, loudness = 0.15 },
	Drop = { radius = 25, loudness = 0.20 },
	Throw = { radius = 60, loudness = 0.55 },
	Break = { radius = 80, loudness = 1.00 },
	Craft = { radius = 20, loudness = 0.12 },
	Scripted = { radius = 250, loudness = 1.00 },
} :: { [string]: NoiseProfile }

-- Joe's hardest difficulty hears this far; a Hearing radius is scaled against it.
JoeConfig.HearingReferenceRange = 60

-- A noise from a room not adjacent to Joe's (in RoomGraph) is multiplied by this once per extra room between.
JoeConfig.HearingPerWallMul = 0.5

-- Joe's noise queue. A noise scores loudness * StimulusKit.Falloff(distance, reach) * recency, and he only
-- ever weighs the single best entry.
JoeConfig.Stimulus = {
	-- Loudness for a noise reported without a kind (the TV, the legacy door script).
	UnknownLoudness = 0.5,
	HearingFloor = 0.02,
	-- Score a noise needs to pull Joe off his routine, and to re-aim him while he is already checking one.
	InterruptIdle = 0.03,
	InterruptAlert = 0.1,
	-- While investigating, a new noise must also beat the one he is walking to by this factor.
	OutrankFactor = 1.25,
	TtlSeconds = 8,
	QueueSize = 16,
	-- Minimum time between two accepted re-aims.
	ReactCooldown = 4,
	-- The same source (kind + position, snapped to SourceGrid studs) raises once per this window.
	SourceCooldown = 10,
	SourceGrid = 4,
	-- Per causing player, per kind. Stops a held key or a footstep loop flooding the queue.
	PlayerCooldown = 2.5,
	-- Joe must cover this many studs, or spend MinSecondsBeforeSwitch, before he re-aims.
	MinTravelBeforeSwitch = 6,
	MinSecondsBeforeSwitch = 1.5,
	-- Seconds between footstep noises from a walking or sprinting player. Crouching is silent.
	StepSeconds = 0.5,
}

JoeConfig.Routine = {
	-- Weighted-random activity pick each time the current one ends.
	Activities = {
		{ id = "WalkRoom", weight = 30, minSeconds = 6, maxSeconds = 14 },
		{ id = "DwellRoom", weight = 20, minSeconds = 8, maxSeconds = 25, animation = "Idle" },
		{ id = "UseFurniture", weight = 14, minSeconds = 10, maxSeconds = 22, animation = "Sit" },
		{ id = "InspectObject", weight = 12, minSeconds = 4, maxSeconds = 9, animation = "Inspect" },
		{ id = "PatrolFloor", weight = 10, minSeconds = 20, maxSeconds = 40 },
		{ id = "WalkOutside", weight = 9, minSeconds = 25, maxSeconds = 50 },
		{ id = "Linger", weight = 5, minSeconds = 3, maxSeconds = 6 },
	} :: { RoutineActivity },
	-- A room's pick weight is multiplied by this immediately after Joe visits it, and recovers
	-- by RecencyRecoveryPerVisit toward 1 on every later pick. This is what stops a fixed patrol loop.
	RecencyPenalty = 0.15,
	RecencyRecoveryPerVisit = 0.25,
	-- Chance Joe abandons the current activity early on any given second, so dwell times are not readable.
	-- Also applies to the walk there: he can give up on a destination halfway and pick another.
	AbandonChancePerSecond = 0.015,
	-- A room's pick weight is divided by (1 + distance / this), so nearby rooms are likelier without
	-- the far side of the house ever being ruled out.
	RoomDistanceFalloff = 140,
	-- The longest-neglected eligible room is picked outright once it has gone this long without a visit.
	MaxRoomUnvisitedSeconds = 150,
	-- Chance per second that Joe closes a door he walks through behind him.
	CloseDoorChance = 0.35,
}

JoeConfig.Stun = {
	-- Seconds Joe is out of action per cause. He is immune to further stuns while stunned.
	Sabotage = 12,
	Trap = 5,
	Item = 8,
	-- Seconds after a stun ends before Joe can be stunned again by anything.
	ImmunitySeconds = 10,
	-- Each stun this round lasts DiminishFactor^n of its base, never below DiminishFloor of it.
	DiminishFactor = 0.85,
	DiminishFloor = 0.4,
	-- After recovering Joe heads for where the stunner was and stays on edge (sight ×OnEdgeSightMul) this long.
	RageSeconds = 15,
	-- Hard per-round cap across the whole team; Joe can never be permanently disabled.
	MaxPerRound = 6,
	-- Per-player cap in one round.
	MaxPerPlayer = 2,
	-- Suspicion Joe gains on the stunning player, so sabotage is not consequence-free.
	SuspicionOnStun = 0.7,
	-- A distract redirects Joe to a position without disabling him.
	DistractSeconds = 6,
	DistractCooldown = 45,
	-- Rigging furniture Joe uses: the item it takes, the hold, and how close Joe must come to set it off.
	SabotageItem = "Cutters",
	SabotageHoldSeconds = 3,
	SabotageTriggerRadius = 5,
	-- A sprung point can't be rigged again for this long; a player can't rig again for SabotagePlayerCooldown.
	SabotagePointCooldown = 60,
	SabotagePlayerCooldown = 20,
	-- Total seconds Joe can spend stunned in one round across every cause; later stuns are cut to what is left.
	MaxDisabledSecondsPerRound = 35,
}

-- Joe drives to the Power Plant, leaving the house safe for a bounded window.
JoeConfig.Trip = {
	-- Chance evaluated once per CheckSeconds while Joe is in Routine.
	ChancePerCheck = 0.18,
	CheckSeconds = 90,
	-- No trip before this many seconds into a round, so the opening is never trivially safe.
	EarliestSeconds = 120,
	-- No trip starts after this, so the endgame is never trivially safe either.
	LatestSeconds = 480,
	MinAwaySeconds = 70,
	MaxAwaySeconds = 130,
	-- Seconds of the walk-to-car, enter and drive-off sequence; players can see it coming.
	DepartureSeconds = 15,
	-- Trips per round.
	MaxPerRound = 2,
	-- Joe never leaves while any player is Chased or Suspicious above this.
	SuspicionVeto = 0.3,
}

JoeConfig.Locomotion = {
	-- PathfindingService agent parameters sized to Joe's rig.
	AgentRadius = 3,
	AgentHeight = 6,
	AgentCanJump = true,
	AgentCanClimb = true,
	WaypointSpacing = 4,
	-- Seconds without progress along the current waypoint before the path is treated as blocked.
	StuckSeconds = 1.2,
	-- Studs of forward progress that counts as unstuck.
	StuckThreshold = 1.5,
	-- Consecutive failed paths before Joe teleports to the nearest node on the room graph.
	FailuresBeforeRecover = 3,
	-- Studs at which a waypoint counts as reached.
	WaypointReached = 3,
}

JoeConfig.Hiding = {
	-- Studs from the spot, with line of sight, for Joe to have SEEN a player climb in. A seen
	-- entry leaves them targetable, so he walks over and opens it.
	SeenRadius = 45,
	-- Leaning out to look trades cover for information.
	PeekExposes = true,
	-- Seconds before the same player may enter a spot again, so it cannot be flicked on and off
	-- in front of him.
	ReEnterCooldown = 1.5,
	-- Studs from a spot at which a hunting Joe opens it when he saw someone climb in. Wider than
	-- his catch range, since he cannot reach a player inside a closed locker.
	RevealRadius = 6,
	-- Client feel only: camera blend in and out, the look cone while hidden, the peek lean, a
	-- wider lens so the gap shows more of the room, and a slow breath so the view is never still.
	CameraBlendSeconds = 0.35,
	LookYawDegrees = 80,
	LookPitchDegrees = 40,
	LookDegreesPerPixel = 0.25,
	PeekLeanStuds = 1.75,
	PeekBlendSeconds = 0.2,
	HiddenFieldOfView = 85,
	-- Getting in and out: the camera curves through the doorway (DoorwayStuds out in front of the
	-- spot) on the way in. On the way out it pushes ExitLeanStuds toward the doors while they swing
	-- open, then glides past the player's head to its usual place over ExitBlendSeconds, dipping
	-- ExitDipStuds like a step down.
	DoorwayStuds = 2,
	ExitLeanStuds = 1.6,
	ExitBlendSeconds = 0.75,
	ExitDipStuds = 0.3,
	BreathStuds = 0.04,
	BreathSeconds = 4,
	-- A spot's Door* children stand open while it is empty. With someone inside they pull to,
	-- leaving a gap wide enough to see out of.
	DoorOpenDegrees = 100,
	DoorAjarDegrees = 40,
	DoorOpenSeconds = 0.3,
	DoorCloseSeconds = 0.45,
	DoorPeekDegrees = 70,
	DoorPeekSeconds = 0.2,
	-- Client feel only: while hidden the HUD is put away and the screen darkens toward the edges.
	DarkFadeSeconds = 0.4,
	DarkBrightness = -0.06,
	DarkContrast = 0.1,
	DarkSaturation = -0.3,
	DarkTint = Color3.fromRGB(215, 220, 235),
	VignetteDepth = 0.22,
	VignetteTransparency = 0.2,
}

-- Joe checking a hiding spot during a search, and the hold-your-breath minigame for whoever is
-- inside. Holding pushes the breath marker up, letting go lets it sink; the calm zone drifts on
-- its own. Time spent outside the zone adds up, and past ExposureSeconds he hears you.
JoeConfig.Breath = {
	CheckSeconds = 4.5,
	ReadySeconds = 0.8,
	ZoneSize = 0.3,
	RiseSpeed = 0.85,
	FallSpeed = 0.7,
	ExposureSeconds = 0.9,
	-- The zone's drift: two sine waves, as a share of the bar's height and radians per second.
	DriftSlow = { amplitude = 0.26, speed = 1.1 },
	DriftFast = { amplitude = 0.1, speed = 2.9 },
	-- Joe stands this far out from a spot's ExitPoint while he checks it.
	StandOffStuds = 3.5,
	-- When Joe is sent to a spot from further than BringBeyondStuds (or has no path), he is placed
	-- at the approach point, this far out from the spot, and walks the last stretch to it.
	ApproachStuds = 12,
	BringBeyondStuds = 70,
	-- Most inputs a client may send per second during a check.
	MaxInputsPerSecond = 30,
}

JoeConfig.Interaction = {
	-- Seconds Joe spends opening a door before he can walk through it.
	DoorOpenSeconds = 0.8,
	-- Studs at which Joe starts opening a door in his path.
	DoorReach = 8,
	-- Seconds to break a door a player locked or barricaded.
	ForceDoorSeconds = 4,
	-- Joe only forces doors while chasing.
	ForceDoorRequiresChase = true,
}

-- Joe learns: after each catch he changes one thing in the house, always something players can
-- see and undo. Only in stages whose `joeLearns` is set.
JoeConfig.Learning = {
	MaxChangesPerRound = 3,
	-- Seconds after the catch before the change appears, so it is not made in front of the victim.
	DelaySeconds = 4,
	-- A door or shortcut needs this many uses before Joe considers it worth answering.
	MinUses = 2,
	-- Chance he boards the most-used shortcut rather than trapping the most-used door, when
	-- both are possible.
	BoardChance = 0.5,
	Trap = {
		-- Stepping in it holds the player in place and makes a noise Joe always hears.
		HoldSeconds = 2.5,
		Noise = "Scripted",
		DisarmItem = "Cutters",
		DisarmHoldSeconds = 2,
		-- Studs from the trap centre that count as stepping in it.
		Radius = 2.5,
	},
}

-- Joe notices his house changing, but only what he sees: a door he left shut now open, a window
-- opened, a light switched, a prop moved or knocked over. Never during a chase or a pressure plan.
JoeConfig.Noticing = {
	ScanInterval = 0.4,
	-- Seconds between any two reactions, and before the same object can draw him again.
	Cooldown = 25,
	ObjectCooldown = 60,
	-- Chance he goes to look when he sees each kind of change.
	Chance = {
		Door = 0.8,
		Window = 0.7,
		Light = 0.6,
		Prop = 0.6,
	},
	-- Chance he walks to a prop that is out of place and puts it back, when the prop system can.
	PutBackChance = 0.35,
	-- Chance he shuts a noticed door once he is through it.
	DoorCloseChance = 0.7,
	-- Studs past the doorway he walks to look into the room behind it.
	RoomDepth = 8,
	-- He closes the door only from within this many studs, and not on a player this close to it.
	CloseReach = 12,
	CloseClearance = 4,
	ResetReach = 6,
	-- Seconds a close or put-back stays planned before he gives up on it.
	FollowUpSeconds = 25,
	CueSeconds = 3,
	-- A prop counts as moved past this many studs, or tilted past this many degrees.
	MoveStuds = 3,
	TiltDegrees = 35,
	-- A prop still moving faster than this is not looked at yet.
	RestSpeed = 2,
	-- A prop Joe shoved himself within this many seconds is not a change he investigates.
	SelfMoveSeconds = 3,
}

return JoeConfig
