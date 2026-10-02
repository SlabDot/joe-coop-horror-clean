--!strict
local MusicConfig = {
	GroupName = "Music",
	GroupVolume = 0.55,
	SettingFadeSeconds = 0.5,
	TickSeconds = 0.2,

	PulseDistance = 40,
	JoeSnapshotStaleSeconds = 2,
	AwayBedScale = 0.45,

	Layers = {
		Lobby = { fadeIn = 2.0, fadeOut = 1.5 },
		Tension_Bed = { fadeIn = 3.0, fadeOut = 4.0 },
		Tension_Pulse = { fadeIn = 1.5, fadeOut = 4.0 },
		Tension_Chase = { fadeIn = 0.35, fadeOut = 2.5 },
	},

	PulseStates = { "investigating", "shocked", "checkingSpot" },
	ChaseStates = { "chasing", "jumpscare" },
	AwayStates = { "carEvent", "Away" },

	Stingers = {
		Alert = "Stinger_Alert",
		RoundStart = "Stinger_RoundStart",
		Escaped = "Stinger_Escape",
		Caught = "Stinger_RoundLose",
	},
}

return MusicConfig
