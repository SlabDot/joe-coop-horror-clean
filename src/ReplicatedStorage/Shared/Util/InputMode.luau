--!strict
local UserInputService = game:GetService("UserInputService")

-- Which kind of controls the player is using right now, for drawing the right button hints.
local InputMode = {}

export type Mode = "Keyboard" | "Gamepad" | "Touch"

function InputMode.Current(): Mode
	local preferred = UserInputService.PreferredInput
	if preferred == Enum.PreferredInput.Gamepad then
		return "Gamepad"
	elseif preferred == Enum.PreferredInput.Touch then
		return "Touch"
	end
	return "Keyboard"
end

function InputMode.Changed(callback: (Mode) -> ()): RBXScriptConnection
	return UserInputService:GetPropertyChangedSignal("PreferredInput"):Connect(function()
		callback(InputMode.Current())
	end)
end

return InputMode
