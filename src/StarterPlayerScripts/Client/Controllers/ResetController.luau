--!strict
--[[
	ResetController (client) — ModuleLoader framework (NOT Knit).
	-------------------------------------------------------------------------
	Disables the default Roblox reset/respawn button in the escape menu.
	SetCore may not be ready immediately, so we retry until it takes.
	Generic — carried over unchanged from the reference.
--]]

local StarterGui = game:GetService("StarterGui")

local ResetController = {}

function ResetController:Init() end

function ResetController:Start()
	local function disableReset(): boolean
		local ok = pcall(function()
			StarterGui:SetCore("ResetButtonCallback", false)
		end)
		return ok
	end

	task.spawn(function()
		while not disableReset() do
			task.wait(0.5)
		end
	end)
end

return ResetController
