--!strict
-- The solo tutorial in the practice house, played once before the first match. TutorialService
-- runs the steps in this order; TutorialController shows `text` and points at the step's target
-- when the player stands still for IdleArrowSeconds. Step ids are analytics keys: never rename one.

export type Step = {
	id: string,
	text: string,
	-- Shown once as a notification when the step starts.
	tip: string?,
	-- Marker in the practice house where a caught or respawned player restarts this step.
	restart: string?,
}

export type InputMode = "Keyboard" | "Gamepad" | "Touch"

local TutorialSteps = {}

-- `{name}` in a step's text or tip becomes Inputs[name] for the player's current controls.
TutorialSteps.Steps = {
	{ id = "PickUp", text = "Pick up 3 Scrap and 1 Tape in the yard" },
	{ id = "Craft", text = "Open crafting ({craft}) and make a Crowbar" },
	{ id = "BreakIn", text = "Pry the boards off the back door with your Crowbar" },
	{ id = "Trap", text = "Walk down the hall" },
	{ id = "Hide", text = "The alarm called Joe! Hide in the locker until he leaves", restart = "Restart5" },
	{
		id = "Crouch",
		text = "Get out and crouch ({crouch}). Crouching is silent and harder to see",
		restart = "Restart6",
	},
	{
		id = "Sneak",
		text = "Take the key behind Joe. Stay crouched and keep the eye at the top from filling",
		tip = "Or hold the Noise Maker ({select}) and throw it ({use}) to pull Joe away",
		restart = "Restart6",
	},
	{
		id = "Escape",
		text = "Unlock the front door with the key and stand in the exit",
		tip = "{sprint} to sprint. In a match sprinting makes you hungry, so eat the food you find",
		restart = "Restart7",
	},
	{ id = "Done", text = "You escaped! Press the i icon at the top any time for help" },
} :: { Step }

TutorialSteps.Inputs = {
	craft = { Keyboard = "press C", Gamepad = "the Crafting button", Touch = "tap the Crafting button" },
	crouch = { Keyboard = "Ctrl", Gamepad = "R3", Touch = "the Crouch button" },
	select = { Keyboard = "press its number", Gamepad = "L1 / R1", Touch = "tap its slot" },
	use = { Keyboard = "left click", Gamepad = "R2", Touch = "the Use button" },
	sprint = { Keyboard = "Hold Shift", Gamepad = "Press L3", Touch = "Tap the Sprint button" },
} :: { [string]: { [InputMode]: string } }

-- Seconds without moving before an arrow points at the next thing.
TutorialSteps.IdleArrowSeconds = 20
-- Scrap paid for finishing the first time. Skipping or replaying pays nothing.
TutorialSteps.Reward = 100
-- Seconds the "You escaped" step shows before the player lands in the lobby.
TutorialSteps.DoneSeconds = 6

TutorialSteps.Materials = { Scrap = 3, Tape = 1 }
TutorialSteps.Craft = "Crowbar"
TutorialSteps.Distraction = "NoiseMaker"

-- The scripted Joe. He does the same thing every time so the lesson cannot go wrong.
TutorialSteps.Joe = {
	WalkSpeed = 11,
	-- Seconds he looks around the laser before going back to the TV.
	SearchSeconds = 4,
	-- Seconds he stands at a thrown Noise Maker before going back.
	DistractedSeconds = 7,
	-- Studs at which he grabs a player who is not hidden.
	CatchRadius = 5,
	-- Studs at which he notices a player in plain sight when he arrives at the laser.
	SpotRadius = 30,
	-- Seconds a MoveTo may take before he is placed at the target, so he never gets stuck.
	WalkTimeout = 12,
	-- During Sneak: studs he can see from his chair, with a clear line of sight.
	SightRadius = 30,
	-- Suspicion per second for a walking player at the edge of his sight; twice that right beside him.
	SuspicionGain = 0.6,
	SuspicionDecay = 0.35,
	StanceMul = { Sprinting = 1.5, Walking = 1, Still = 0.6, Crouched = 0.1 } :: { [string]: number },
}

TutorialSteps.ExitHoldSeconds = 3
TutorialSteps.ExitRadius = 7
-- Studs between practice houses, one per player, along X from the template's position.
TutorialSteps.HouseSpacing = 400

return TutorialSteps
