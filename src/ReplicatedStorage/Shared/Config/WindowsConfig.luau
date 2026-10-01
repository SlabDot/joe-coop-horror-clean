--!strict

local WindowsConfig = {
	Tag = "JoeWindow",

	PromptDistance = 7,
	-- Studs above the bottom of the opening where the prompts float.
	PromptHeight = 3,
	OpenHoldSeconds = 0.3,
	CloseHoldSeconds = 0.2,
	ClimbHoldSeconds = 0.5,
	-- Extra reach the server allows over PromptDistance for lag.
	ReachSlack = 4,

	-- The glass slides up by this share of its height, like a sash window.
	SlideFraction = 0.5,
	SlideSeconds = 0.5,
	ToggleCooldown = 0.6,
	ClimbCooldown = 1.5,
	ArrivalLift = 3,

	-- Opening is heard as this JoeConfig.Hearing kind, scaled by NoiseScale.
	NoiseKind = "Door",
	NoiseScale = 1,
}

return WindowsConfig
