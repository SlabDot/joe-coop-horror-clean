--!strict
--[[
	UiCurtain — hide the whole interface for a cutscene, and put it back exactly.
	-------------------------------------------------------------------------------
	A cutscene that plays behind the HUD is not a cutscene, so the drop is here rather
	than copied into each one that needs the screen to itself.

	IT SNAPSHOTS WHAT WAS ACTUALLY ON. Blanket re-enabling at the end is the bug this
	exists to avoid: an unopened shop, a core widget the game deliberately disables, a
	panel the player had closed — all of them would come back ON, and the player ends
	the cutscene looking at a screen they never opened. Only what this turned OFF is
	turned back on, and only if it still exists.

	Four layers, because they hide in four different ways:
	    ScreenGuis            in the PlayerGui — `Enabled`
	    CoreGui               backpack, chat, leaderboard — StarterGui:SetCoreGuiEnabled
	    ProximityPrompts      rendered by their own service, so they float OVER a
	                          ScreenGui-only hide. Global and client-side.
	    The modal backdrop    UIAnim's blur is a LIGHTING effect, so disabling every
	                          ScreenGui in the place does not touch it. A cutscene started
	                          from an open panel therefore played through an 18-stud
	                          blur — and the blanket restore could
	                          bring UIAnim's dim back over a game with no panel behind
	                          it. UIAnim.SuspendBackdrop owns both and re-derives them.

	    local restore = UiCurtain.hide()
	    ...
	    restore()   -- safe to call twice; a no-op the second time

	`hide()` NEVER throws: every call it makes is wrapped, because it runs at the top
	of a cutscene and a failure to hide must not stop the cutscene. The same goes for
	`restore` — it is reached from teardown paths, timers and watchdogs alike, and one
	stage failing must not strand the rest of the interface off-screen.
--]]

local Players = game:GetService("Players")
local StarterGui = game:GetService("StarterGui")
local ProximityPromptService = game:GetService("ProximityPromptService")

local UIAnim = require(script.Parent:WaitForChild("UIAnim"))

local LocalPlayer = Players.LocalPlayer

local UiCurtain = {}

export type Restore = () -> ()

function UiCurtain.hide(): Restore
	local restores: { () -> () } = {}
	local done = false

	local pg = LocalPlayer:FindFirstChildOfClass("PlayerGui")
	if pg then
		for _, gui in ipairs(pg:GetDescendants()) do
			if gui:IsA("ScreenGui") and gui.Enabled then
				gui.Enabled = false
				table.insert(restores, function()
					-- Parent check: a GUI destroyed during the cutscene is gone for good.
					if gui.Parent then gui.Enabled = true end
				end)
			end
		end
	end

	for _, ct in ipairs(Enum.CoreGuiType:GetEnumItems()) do
		if ct ~= Enum.CoreGuiType.All then
			local ok, was = pcall(function() return StarterGui:GetCoreGuiEnabled(ct) end)
			if ok and was then
				pcall(function() StarterGui:SetCoreGuiEnabled(ct, false) end)
				table.insert(restores, function()
					pcall(function() StarterGui:SetCoreGuiEnabled(ct, true) end)
				end)
			end
		end
	end

	if ProximityPromptService.Enabled then
		ProximityPromptService.Enabled = false
		table.insert(restores, function() ProximityPromptService.Enabled = true end)
	end

	-- Last, so the blur is already gone by the time the first cutscene frame renders.
	-- Its restore re-derives from what is open THEN, not now, so a panel closed during
	-- the cutscene doesn't leave the world blurred afterwards.
	do
		local ok, undo = pcall(function() return UIAnim.SuspendBackdrop() end)
		if ok and typeof(undo) == "function" then
			table.insert(restores, undo)
		end
	end

	return function()
		if done then return end
		done = true
		for _, undo in ipairs(restores) do
			pcall(undo)
		end
	end
end

return UiCurtain
