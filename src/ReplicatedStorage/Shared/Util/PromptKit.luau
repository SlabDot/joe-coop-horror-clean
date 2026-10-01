--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)

export type Options = {
	name: string,
	action: string,
	object: string?,
	hold: number?,
	distance: number?,
	slot: number?,
	parent: Instance?,
}

type Slot = {
	keyboard: Enum.KeyCode,
	gamepad: Enum.KeyCode,
}

type OpenLook = {
	action: string,
	object: string,
	hold: number,
}

local LOCKED_ACTION = "Locked"
local SLOT_SPACING = 72

local PromptKit = {}

-- Prompts in reach of each other on one key hide each other (OnePerButton), and AlwaysShow on one
-- key fires only one of them, so prompts that share a spot each take their own slot.
PromptKit.Slots = {
	{ keyboard = Enum.KeyCode.E, gamepad = Enum.KeyCode.ButtonX },
	{ keyboard = Enum.KeyCode.F, gamepad = Enum.KeyCode.ButtonY },
	{ keyboard = Enum.KeyCode.R, gamepad = Enum.KeyCode.ButtonB },
	{ keyboard = Enum.KeyCode.T, gamepad = Enum.KeyCode.DPadRight },
} :: { Slot }

local openLooks: { [ProximityPrompt]: OpenLook } = {}

function PromptKit.Needs(what: string): string
	return `Needs {what}`
end

function PromptKit.new(options: Options): ProximityPrompt
	local index = math.clamp(options.slot or 1, 1, #PromptKit.Slots)
	local slot = PromptKit.Slots[index]
	local prompt = Instance.new("ProximityPrompt")
	prompt.Name = options.name
	prompt.Style = Enum.ProximityPromptStyle.Default
	prompt.ActionText = options.action
	prompt.ObjectText = options.object or ""
	prompt.HoldDuration = options.hold or 0
	prompt.MaxActivationDistance = options.distance or GameConfig.Interaction.Reach
	-- Prompts sit on parts inside their own props, which would block their own line of sight.
	prompt.RequiresLineOfSight = false
	prompt.ClickablePrompt = true
	prompt.Exclusivity = Enum.ProximityPromptExclusivity.OnePerButton
	prompt.KeyboardKeyCode = slot.keyboard
	prompt.GamepadKeyCode = slot.gamepad
	prompt.UIOffset = Vector2.new(0, (index - 1) * SLOT_SPACING)
	prompt.Parent = options.parent
	return prompt
end

-- A locked prompt stays visible and says what opens it; a tap gets the owner's "locked" reply.
function PromptKit.SetLocked(prompt: ProximityPrompt, locked: boolean, needs: string?)
	local look = openLooks[prompt]
	if not locked then
		if look then
			openLooks[prompt] = nil
			prompt.ActionText = look.action
			prompt.ObjectText = look.object
			prompt.HoldDuration = look.hold
		end
		return
	end
	if not look then
		openLooks[prompt] = { action = prompt.ActionText, object = prompt.ObjectText, hold = prompt.HoldDuration }
		prompt.Destroying:Once(function()
			openLooks[prompt] = nil
		end)
	end
	prompt.ActionText = LOCKED_ACTION
	prompt.ObjectText = if needs then PromptKit.Needs(needs) else ""
	prompt.HoldDuration = 0
end

return PromptKit
