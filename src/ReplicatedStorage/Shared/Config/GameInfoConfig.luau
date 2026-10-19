--!strict
export type Section = {
	heading: string,
	lines: { string },
}

export type Control = {
	action: string,
	keyboard: { string },
	gamepad: { Enum.KeyCode },
	gamepadText: string?,
	touch: string,
}

export type Update = {
	date: string,
	title: string,
	lines: { string },
}

local GameInfoConfig = {}

GameInfoConfig.Title = "Game Info"

GameInfoConfig.Tabs = {
	{ id = "HowToPlay", name = "How to play" },
	{ id = "Controls", name = "Controls" },
	{ id = "Updates", name = "Updates" },
}

GameInfoConfig.HowToPlay = {
	{
		heading = "The goal",
		lines = {
			"Sneak into Joe's house with your team, take the secret he hides in the basement, and carry it out "
				.. "through an exit before the clock runs out.",
		},
	},
	{
		heading = "A round",
		lines = {
			"1. You start in the front yard with empty hands.",
			"2. Search the open rooms for materials, food and a few ready-made tools.",
			"3. Craft the tool the next locked area needs. A locked area always says what it needs.",
			"4. Open that area. Inside is what the area after it needs.",
			"5. Take the boards and padlocks off the basement hatch. A Master Key opens any one padlock.",
			"6. Take Joe's secret from the basement. On The Whole House it is in a vault: a Keycard opens it "
				.. "quietly, Cutters open it loudly.",
			"7. Carry the secret to an open exit and stay in it for 5 seconds. Until the secret is out, only its "
				.. "carrier can escape; after that the rest of the team has 60 seconds to follow.",
		},
	},
	{
		heading = "Carrying and crafting",
		lines = {
			"You carry 5 tools or keys and up to 12 materials, so choose what to keep.",
			"The most important tools are always crafted, never found lying around.",
			"Crafting, forcing doors and alarms make noise. Many locked areas have a quiet way and a loud shortcut.",
		},
	},
	{
		heading = "Hunger",
		lines = {
			"Sprinting makes you hungry much faster than walking. Eat the food you find.",
			"When you are starving you cannot sprint until you eat again.",
		},
	},
	{
		heading = "Joe",
		lines = {
			"Joe lives here and keeps a routine: he walks around, watches TV, checks rooms and sometimes drives away.",
			"The eye at the top of the screen shows how close he is to noticing you. When it turns red he comes "
				.. "to check.",
			"Before he comes for something he glimpsed, he stops and stares. Get out of his view while he stares.",
			"If he sees you, he chases. Break his line of sight and turn a corner to lose him. Then he searches "
				.. "for a while and goes back to his routine, on edge.",
			"He hears footsteps, doors, crafting, forced locks and alarms. Crouching makes no footsteps and is "
				.. "harder to see.",
		},
	},
	{
		heading = "Hiding",
		lines = {
			"Hide in lockers and other hiding spots. If Joe saw you climb in, he will open it.",
			"Peek to look out, but peeking shows you.",
			"When Joe checks your spot, hold your breath: keep the marker inside the moving calm zone or he "
				.. "hears you.",
		},
	},
	{
		heading = "Fighting back",
		lines = {
			"Throw props or a Noise Maker to pull Joe somewhere else. A thrown distraction is the only noise "
				.. "that pulls him off a chase.",
			"A Taser stops him where he stands. Each stun in a round is shorter, and he wakes up angry.",
			"Sabotage: rig one of his furniture props with Cutters. It knocks him down when he reaches it.",
			"A Smoke Can breaks line of sight in a room. A Tracker shows which room Joe is in.",
		},
	},
	{
		heading = "The Power Plant trip",
		lines = {
			"Sometimes Joe drives off to the Power Plant for a minute or two. You are told when he leaves and "
				.. "when his car is coming back.",
			"He never leaves while he is chasing someone. While he is away, the garage is safe to search.",
		},
	},
	{
		heading = "Getting caught",
		lines = {
			"A catch sends you back to the yard and drops half your materials where Joe grabbed you. Anyone "
				.. "can pick them up. You keep your tools and keys.",
			"You survive 3 catches on the Ground Floor and 2 on the bigger stages. The next one ends your round, "
				.. "and you can spectate your team.",
			"A Medkit undoes one catch on a teammate nearby.",
			"From Upstairs on, Joe learns: after a catch he boards up your favourite ladder or traps your "
				.. "favourite door. It is always announced. A Crowbar removes boards and Cutters disarm traps.",
		},
	},
	{
		heading = "Stages and rewards",
		lines = {
			"Ground Floor lasts 8 minutes, Upstairs 12 and The Whole House 15. Escape a stage once to unlock "
				.. "the next for good.",
			"Every round pays Scrap, more on bigger stages. Nothing from inside the house is kept.",
			"In the lobby, spend Scrap on classes and cosmetics. Everyone starts as the Scavenger, and a class "
				.. "makes something cheaper or faster.",
			"Quests give extra rewards. The daily quests change every day.",
		},
	},
} :: { Section }

GameInfoConfig.ControlsNote = {
	Keyboard = "Keyboard and mouse",
	Gamepad = "Controller",
	Touch = "Touch screen",
}

GameInfoConfig.Controls = {
	{
		action = "Move",
		keyboard = { "W", "A", "S", "D" },
		gamepad = { Enum.KeyCode.Thumbstick1 },
		touch = "Left stick",
	},
	{ action = "Look", keyboard = { "Mouse" }, gamepad = { Enum.KeyCode.Thumbstick2 }, touch = "Drag the screen" },
	{ action = "Jump", keyboard = { "Space" }, gamepad = { Enum.KeyCode.ButtonA }, touch = "Jump button" },
	{
		action = "Sprint (hold)",
		keyboard = { "Shift" },
		gamepad = { Enum.KeyCode.ButtonL3 },
		touch = "Sprint button (toggle)",
	},
	{ action = "Crouch (toggle)", keyboard = { "Ctrl" }, gamepad = { Enum.KeyCode.ButtonR3 }, touch = "Crouch button" },
	{
		action = "Interact",
		keyboard = { "E", "F", "R", "T" },
		gamepad = { Enum.KeyCode.ButtonX, Enum.KeyCode.ButtonY, Enum.KeyCode.ButtonB, Enum.KeyCode.DPadRight },
		touch = "Tap the prompt",
	},
	{
		action = "Take an item in hand (same key puts it away)",
		keyboard = { "1", "2", "3", "4", "5", "Mouse wheel" },
		gamepad = { Enum.KeyCode.ButtonL1, Enum.KeyCode.ButtonR1 },
		touch = "Tap a hotbar slot",
	},
	{
		action = "Use or eat the held item",
		keyboard = { "Left click" },
		gamepad = { Enum.KeyCode.ButtonR2 },
		touch = "Use button",
	},
	{
		action = "Throw a Noise Maker or Smoke Can (hold to throw further)",
		keyboard = { "Hold left click" },
		gamepad = { Enum.KeyCode.ButtonR2 },
		touch = "Hold the Throw button",
	},
	{
		action = "Drop the held item",
		keyboard = { "Backspace" },
		gamepad = { Enum.KeyCode.DPadLeft },
		touch = "Long-press a slot",
	},
	{
		action = "Bag (materials and tools)",
		keyboard = { "B" },
		gamepad = {},
		gamepadText = "Inventory button",
		touch = "Inventory button",
	},
	{
		action = "Crafting",
		keyboard = { "C" },
		gamepad = {},
		gamepadText = "Crafting button",
		touch = "Crafting button",
	},
	{ action = "Aim a carried prop", keyboard = { "Q" }, gamepad = { Enum.KeyCode.ButtonL2 }, touch = "Aim button" },
	{ action = "Throw it", keyboard = { "Left click" }, gamepad = { Enum.KeyCode.ButtonR2 }, touch = "Throw button" },
	{
		action = "Drop it, or drop the secret",
		keyboard = { "G" },
		gamepad = { Enum.KeyCode.DPadDown },
		touch = "Drop button",
	},
	{ action = "Peek while hidden", keyboard = { "Q" }, gamepad = { Enum.KeyCode.ButtonL2 }, touch = "Peek button" },
	{ action = "Leave a hiding spot", keyboard = { "E" }, gamepad = { Enum.KeyCode.ButtonB }, touch = "Leave button" },
	{
		action = "Hold your breath",
		keyboard = { "Space" },
		gamepad = { Enum.KeyCode.ButtonA },
		touch = "Hold the HOLD button",
	},
	{
		action = "Move through menus, pick, back",
		keyboard = { "Mouse" },
		gamepad = { Enum.KeyCode.DPadUp, Enum.KeyCode.ButtonA, Enum.KeyCode.ButtonB },
		touch = "Tap",
	},
} :: { Control }

GameInfoConfig.Updates = {
	{
		date = "6 Oct 2026",
		title = "Joe's senses",
		lines = {
			"Joe stops and stares before he comes for something he glimpsed. Get out of view to avoid the chase.",
			"Crouch is in: silent, slower and harder to see.",
			"Turning a corner can now lose Joe in a chase, and he searches properly after losing you.",
			"Stuns wear off sooner each time, and Joe wakes up angry.",
			"A suspicion eye shows how close Joe is to noticing you, with a red edge while he hunts you.",
		},
	},
	{
		date = "3 Oct 2026",
		title = "Lobby",
		lines = {
			"New Shop and Classes panels in the lobby.",
			"The intro plays at the start of every round, with a Skip button.",
		},
	},
	{
		date = "1 Oct 2026",
		title = "The house",
		lines = {
			"Three house stages: Ground Floor, Upstairs and The Whole House.",
			"Locked areas open one after another, down to the basement hatch, the vault and Joe's secret.",
			"From Upstairs on, Joe learns from every catch.",
			"Quests: a main chain and three daily quests.",
			"Pushable furniture, throwable props, opening windows and hiding fixes.",
		},
	},
} :: { Update }

return GameInfoConfig
