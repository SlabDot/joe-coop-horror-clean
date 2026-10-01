--!strict
-- The solo tutorial in the practice house, played once before the first match. TutorialService
-- runs the steps in this order; TutorialController shows `text` and points at the step's target
-- when the player stands still for IdleArrowSeconds. Step ids are analytics keys: never rename one.

export type Step = {
	id: string,
	text: string,
}

local TutorialSteps = {}

TutorialSteps.Steps = {
	{ id = "PickUp", text = "Pick up 3 Scrap and 1 Tape in the yard" },
	{ id = "Craft", text = "Open crafting and make a Crowbar" },
	{ id = "BreakIn", text = "Pry the boards off the back door with your Crowbar" },
	{ id = "Trap", text = "Walk down the hall" },
	{ id = "Hide", text = "The alarm called Joe! Hide in the locker until he leaves" },
	{ id = "Sneak", text = "Take the key behind Joe. Sneak, or throw the Noise Maker to pull him away" },
	{ id = "Escape", text = "Unlock the front door with the key and stand in the exit" },
	{ id = "Done", text = "You escaped! Now go play with others" },
} :: { Step }

-- Seconds without moving before an arrow points at the next thing.
TutorialSteps.IdleArrowSeconds = 20
-- Scrap paid for finishing the first time. Skipping or replaying pays nothing.
TutorialSteps.Reward = 100
-- Seconds the "You escaped" step shows before the player lands in the lobby.
TutorialSteps.DoneSeconds = 4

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
}

TutorialSteps.ExitHoldSeconds = 3
TutorialSteps.ExitRadius = 7
-- Studs between practice houses, one per player, along X from the template's position.
TutorialSteps.HouseSpacing = 400

return TutorialSteps
