--!strict
--[[
	InventoryService (server) — ModuleLoader.
	Swift-style inventory: bought-but-unplaced items live as **Backpack Tools**
	(shown by the Satchel backpack UI). EQUIPPING a tool starts placement on the
	client; placing CONSUMES one from the tool's Count. Items stack.

	Source of truth (persisted), mirrored into Tools:
	  * decor : profile.DecorCredits[id] = count

	Tool layout: a handle-less Tool with attributes
	  InvKind = "decor"
	  InvId   = <id>
	and a child IntValue "Count". The client ToolPlacementController reads these.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))

local InventoryService = {}

local TOOL_KINDS = { "decor", "item" }

-- Returns (tableRef, dottedSaveKey) for a kind, creating the table if needed.
local function store(profileData, kind: string): ({ [string]: number }?, string?)
	if kind == "decor" then
		if type(profileData.DecorCredits) ~= "table" then profileData.DecorCredits = {} end
		return profileData.DecorCredits, "DecorCredits"
	elseif kind == "item" then
		local data: any = profileData
		if type(data.Inventory) ~= "table" then data.Inventory = {} end
		if type(data.Inventory.Items) ~= "table" then data.Inventory.Items = {} end
		return data.Inventory.Items, "Inventory.Items"
	end
	return nil, nil
end

local function eachToolHost(player: Player): { Instance }
	local hosts = {}
	local bp = player:FindFirstChildOfClass("Backpack")
	if bp then table.insert(hosts, bp) end
	if player.Character then table.insert(hosts, player.Character) end
	return hosts
end

local function findTool(player: Player, kind: string, id: string): Tool?
	for _, host in ipairs(eachToolHost(player)) do
		for _, c in ipairs(host:GetChildren()) do
			if c:IsA("Tool") and c:GetAttribute("InvKind") == kind and c:GetAttribute("InvId") == id then
				return c
			end
		end
	end
	return nil
end

local function refreshTool(tool: Tool, id: string)
	local countVal = tool:FindFirstChild("Count")
	local n = (countVal and (countVal :: IntValue).Value) or 0
	tool.Name = (n > 1) and (id .. " x" .. n) or id
	tool.ToolTip = "Equip, then click to place " .. id .. " (x" .. n .. ")"
end

local function makeTool(kind: string, id: string, count: number): Tool
	local tool = Instance.new("Tool")
	tool.RequiresHandle = false
	tool.CanBeDropped = false
	tool.ManualActivationOnly = false
	tool:SetAttribute("InvKind", kind)
	tool:SetAttribute("InvId", id)
	local c = Instance.new("IntValue")
	c.Name = "Count"
	c.Value = count
	c.Parent = tool
	refreshTool(tool, id)
	return tool
end

function InventoryService:GetCount(player: Player, kind: string, id: string): number
	local DataManager = Loader.DataManager
	local profile = DataManager and DataManager:GetProfile(player)
	if not profile or not profile.Data then return 0 end
	local tbl = store(profile.Data, kind)
	return tbl and (tonumber(tbl[id]) or 0) or 0
end

-- Snapshot every unplaced inventory copy: a flat list of {kind, id, count}.
function InventoryService:GetAll(player: Player): { { kind: string, id: string, count: number } }
	local out = {}
	local DataManager = Loader.DataManager
	local profile = DataManager and DataManager:GetProfile(player)
	if not profile or not profile.Data then return out end
	for _, kind in ipairs(TOOL_KINDS) do
		local tbl = store(profile.Data, kind)
		if tbl then
			for id, count in pairs(tbl) do
				local n = tonumber(count) or 0
				if n > 0 then
					table.insert(out, { kind = kind, id = id, count = n })
				end
			end
		end
	end
	return out
end

-- Add one copy to the inventory (persist + Backpack Tool).
function InventoryService:Give(player: Player, kind: string, id: string): boolean
	local DataManager = Loader.DataManager
	local profile = DataManager and DataManager:GetProfile(player)
	if not profile or not profile.Data then return false end
	local tbl, key = store(profile.Data, kind)
	if not tbl or not key then return false end

	tbl[id] = (tonumber(tbl[id]) or 0) + 1
	DataManager:SetValue(player, key, tbl)

	local tool = findTool(player, kind, id)
	if tool then
		local c = tool:FindFirstChild("Count")
		if c then (c :: IntValue).Value = tbl[id] end
		refreshTool(tool, id)
	else
		local bp = player:FindFirstChildOfClass("Backpack")
		if bp then
			makeTool(kind, id, tbl[id]).Parent = bp
		end
	end
	return true
end

-- Remove one copy (persist + decrement/destroy Tool). Returns false if none.
function InventoryService:Consume(player: Player, kind: string, id: string): boolean
	local DataManager = Loader.DataManager
	local profile = DataManager and DataManager:GetProfile(player)
	if not profile or not profile.Data then return false end
	local tbl, key = store(profile.Data, kind)
	if not tbl or not key then return false end

	local n = tonumber(tbl[id]) or 0
	if n <= 0 then return false end
	n -= 1
	if n <= 0 then tbl[id] = nil else tbl[id] = n end
	DataManager:SetValue(player, key, tbl)

	local tool = findTool(player, kind, id)
	if tool then
		if n <= 0 then
			tool:Destroy()
		else
			local c = tool:FindFirstChild("Count")
			if c then (c :: IntValue).Value = n end
			refreshTool(tool, id)
		end
	end
	return true
end

-- Rebuild all inventory Tools from saved counts (call after Backpack exists).
function InventoryService:RestoreInventory(player: Player)
	local DataManager = Loader.DataManager
	local profile = DataManager and DataManager:GetProfile(player)
	if not profile or not profile.Data then return end
	local bp = player:FindFirstChildOfClass("Backpack")
	if not bp then return end

	-- Clear any existing inventory tools (avoid dupes on respawn).
	for _, host in ipairs(eachToolHost(player)) do
		for _, c in ipairs(host:GetChildren()) do
			if c:IsA("Tool") and c:GetAttribute("InvKind") then c:Destroy() end
		end
	end

	for _, kind in ipairs(TOOL_KINDS) do
		local tbl = store(profile.Data, kind)
		if tbl then
			for id, count in pairs(tbl) do
				local n = tonumber(count) or 0
				if n > 0 then
					makeTool(kind, id, n).Parent = bp
				end
			end
		end
	end
end

-- Backpack is wiped & rebuilt from StarterGear each spawn, so directly-added
-- inventory Tools are lost on respawn — rebuild them once data + Backpack exist.
local function restoreSoon(player: Player)
	task.spawn(function()
		for _ = 1, 50 do
			if player.Parent == nil then return end
			if player:GetAttribute("DataLoaded") and player:FindFirstChildOfClass("Backpack") then
				InventoryService:RestoreInventory(player)
				return
			end
			task.wait(0.1)
		end
	end)
end

local function hookCharacter(player: Player)
	player.CharacterAdded:Connect(function() restoreSoon(player) end)
	if player.Character then restoreSoon(player) end
end

function InventoryService:Init() end

function InventoryService:Start()
	Players.PlayerAdded:Connect(hookCharacter)
	for _, p in ipairs(Players:GetPlayers()) do hookCharacter(p) end
end

return InventoryService
