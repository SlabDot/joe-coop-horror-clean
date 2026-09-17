--!strict
--[[
	GridController (client) — ModuleLoader framework (NOT Knit).
	-------------------------------------------------------------------------
	A toggle-able placement grid. When ON, the placement ghost's world X/Z are
	snapped to fixed steps (GameConfig.Placement.GridSize) so placed items line up
	cleanly instead of landing at arbitrary cursor positions. Y is left alone (the
	surface raycast already decides height).

	The placement controller (DecorController) calls
		GridController:Snap(worldPos) -> Vector3
	every frame before positioning the ghost. Snap is a no-op while the grid is
	disabled, so the same call site works in both modes.

	The player toggles the grid with the G key (GameConfig.Placement.ToggleKey) at
	any time, or via a HUD grid button (ButtonGrid / Grid under the placement button
	frame) if one exists. State persists for the session.

	PUBLIC API (Loader.GridController):
		:Snap(worldPos: Vector3) -> Vector3
		:IsEnabled() -> boolean
		:SetEnabled(on: boolean)
		:Toggle()
		:GetGridSize() -> number
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)

local LocalPlayer = Players.LocalPlayer

local CFG = GameConfig.Placement or {}
local DEFAULT_GRID = (typeof(CFG.GridSize) == "number" and CFG.GridSize > 0) and CFG.GridSize or 4
local TOGGLE_KEY = CFG.ToggleKey or Enum.KeyCode.G

local GridController = {}

local enabled: boolean = CFG.GridEnabledByDefault ~= false
local gridSize: number = DEFAULT_GRID

-- ── Helpers ──────────────────────────────────────────────────────────────────
local function snapAxis(v: number): number
	return math.round(v / gridSize) * gridSize
end

local function notify(text: string)
	local Notif = Loader.NotificationController
	if Notif and typeof(Notif.Show) == "function" then
		pcall(function() Notif:Show(text, "info") end)
	end
end

-- Reflect the toggle on a HUD grid button if the place has one (purely cosmetic).
local function refreshButtonLabel()
	local pg = LocalPlayer:FindFirstChild("PlayerGui")
	local hud = pg and pg:FindFirstChild("HUD")
	if not hud then return end
	local btn = hud:FindFirstChild("ButtonGrid", true) or hud:FindFirstChild("GridButton", true)
	if btn and (btn:IsA("TextButton") or btn:IsA("TextLabel")) then
		(btn :: any).Text = enabled and "Grid: ON" or "Grid: OFF"
	end
end

-- ── Public ───────────────────────────────────────────────────────────────────

-- Snap a world position to the grid (X/Z only). No-op when disabled.
function GridController:Snap(worldPos: Vector3): Vector3
	if not enabled then return worldPos end
	return Vector3.new(snapAxis(worldPos.X), worldPos.Y, snapAxis(worldPos.Z))
end

function GridController:IsEnabled(): boolean
	return enabled
end

function GridController:GetGridSize(): number
	return gridSize
end

function GridController:SetEnabled(on: boolean)
	on = on and true or false
	if on == enabled then return end
	enabled = on
	refreshButtonLabel()
	notify(enabled and "Placement grid ON" or "Placement grid OFF")
end

function GridController:Toggle()
	self:SetEnabled(not enabled)
end

-- ── Lifecycle ────────────────────────────────────────────────────────────────

function GridController:Init() end

function GridController:Start()
	-- Keyboard toggle (ignored while typing in a text box).
	UserInputService.InputBegan:Connect(function(input, gpe)
		if gpe then return end
		if input.KeyCode == TOGGLE_KEY then
			self:Toggle()
		end
	end)

	-- Wire an optional HUD grid button if the place authored one.
	task.spawn(function()
		local pg = LocalPlayer:WaitForChild("PlayerGui", 30)
		local hud = pg and pg:WaitForChild("HUD", 30)
		if not hud then return end
		local btn = hud:FindFirstChild("ButtonGrid", true) or hud:FindFirstChild("GridButton", true)
		if btn and btn:IsA("GuiButton") then
			btn.Activated:Connect(function()
				self:Toggle()
			end)
		end
		refreshButtonLabel()
	end)
end

return GridController
