--!strict
--[[
	ToolPlacementController (client) — bridges the Backpack/Satchel inventory to
	the placement ghost.

	Inventory items are handle-less Backpack Tools tagged with attributes InvKind
	and InvId. EQUIPPING such a tool starts the placement ghost for its kind;
	UNEQUIPPING cancels it. After a placement the server consumes one copy and the
	tool's Count drops — if copies remain we restart the ghost so the player can
	keep placing; when it hits 0 the tool is destroyed (auto-unequip) and we stop.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))

local LocalPlayer = Players.LocalPlayer

local ToolPlacementController = {}

local activeTool: Tool? = nil
local countConn: RBXScriptConnection? = nil

local function controllerFor(kind: string?)
	if kind == "decor" then
		return Loader.DecorController
	elseif kind == "item" then
		return Loader.PlacementController
	end
	return nil
end

-- `cancelAll` walks this, so a kind missing from it would leave its ghost on screen
-- after an unequip.
local KINDS = { "decor", "item" }

local function startFor(tool: Tool)
	local kind = tool:GetAttribute("InvKind")
	local id = tool:GetAttribute("InvId")
	if typeof(kind) ~= "string" or typeof(id) ~= "string" then return end
	local ctrl = controllerFor(kind)
	if ctrl and typeof(ctrl.StartPlacement) == "function" then
		ctrl:StartPlacement(id)
	end
end

local function cancelAll()
	for _, kind in ipairs(KINDS) do
		local ctrl = controllerFor(kind)
		if ctrl and typeof(ctrl.Cancel) == "function" then
			ctrl:Cancel()
		end
	end
end

local function onEquip(tool: Instance)
	if not (tool:IsA("Tool") and tool:GetAttribute("InvKind")) then return end
	activeTool = tool
	startFor(tool)

	-- Keep placing while copies remain: each placement consumes one, the Count
	-- replicates down, and we re-arm the ghost.
	if countConn then countConn:Disconnect() end
	local count = tool:FindFirstChild("Count")
	if count and count:IsA("IntValue") then
		countConn = count.Changed:Connect(function(v)
			if activeTool == tool and v > 0 then
				startFor(tool)
			end
		end)
	end
end

local function onUnequip(tool: Instance)
	if tool ~= activeTool then return end
	if countConn then countConn:Disconnect(); countConn = nil end
	activeTool = nil
	cancelAll()
end

function ToolPlacementController:Init() end

function ToolPlacementController:Start()
	local function hookCharacter(char: Model)
		-- A tool is "equipped" when it parents into the character, "unequipped"
		-- when it leaves (back to Backpack) or is destroyed.
		char.ChildAdded:Connect(onEquip)
		char.ChildRemoved:Connect(onUnequip)
	end
	if LocalPlayer.Character then hookCharacter(LocalPlayer.Character) end
	LocalPlayer.CharacterAdded:Connect(hookCharacter)
end

return ToolPlacementController
