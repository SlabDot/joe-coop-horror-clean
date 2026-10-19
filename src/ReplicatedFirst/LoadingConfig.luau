--!strict
-- Lives in ReplicatedFirst because the loading screen runs before ReplicatedStorage is guaranteed to exist.

local LoadingConfig = {}

LoadingConfig.Style = {
	Font = Enum.Font.SpecialElite,
	Background = Color3.fromRGB(8, 6, 7),
	Cream = Color3.fromRGB(226, 216, 196),
	Red = Color3.fromRGB(205, 35, 35),
	SafeMargin = 0.05,
}

LoadingConfig.Title = "JOE"

LoadingConfig.Stages = {
	Replicating = "Unlocking the door...",
	Server = "Joe is waking up...",
	Save = "Loading your save...",
	Character = "Finding you a way in...",
	Done = "Ready.",
}

LoadingConfig.Stalls = {
	Server = "Waking the server up. Hang tight...",
	Save = "Still loading your save. Hang tight...",
	SaveFailed = "Couldn't load your save. Please rejoin.",
	Character = "Almost in. Finding you a spot...",
}

LoadingConfig.Tips = {
	"Crouch to stay unseen. Joe spots you far sooner when you sprint.",
	"Noise draws Joe. Crafting, forcing doors and alarms all carry.",
	"Hide in a locker until he walks away.",
	"When Joe drives off to the Power Plant, the garage is safe to search.",
	"A Taser stops Joe where he stands. It only works once.",
	"A Lockpick opens a door quietly. A Crowbar does it loudly.",
	"Sprinting makes you hungry. Eat what you find in the house.",
	"Get caught and you're thrown back into the yard with half your materials.",
	"The important tools are never lying around. Craft them.",
	"Throw a Noise Maker. Joe goes where it lands, not to you.",
	"From Stage 2, Joe learns. Watch for what he boards up after a catch.",
	"Escape a stage once to unlock the next floor for good.",
}

LoadingConfig.TipSeconds = 4

return LoadingConfig
