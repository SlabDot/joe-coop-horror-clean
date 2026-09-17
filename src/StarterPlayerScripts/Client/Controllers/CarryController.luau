--!strict
-- Shows what the local player is carrying (a plate or a dish stack) as a label above their character.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Recipes = require(ReplicatedStorage.Shared.Config.Recipes)

local CarryUpdate = Packet("CarryUpdate", Packet.Any)

local LABEL_NAME = "CarryLabel"
local HEAD_WAIT_SECONDS = 5

export type CarryKind = "Plate" | "Dishes"

export type Holding = {
	kind: CarryKind,
	recipeId: string?,
	count: number,
}

local CarryController = {}

local holding: Holding? = nil

local function labelFor(head: Instance): TextLabel
	local existing = head:FindFirstChild(LABEL_NAME)
	if existing and existing:IsA("BillboardGui") then
		local text = existing:FindFirstChildOfClass("TextLabel")
		if text then
			return text
		end
		existing:Destroy()
	end
	local billboard = Instance.new("BillboardGui")
	billboard.Name = LABEL_NAME
	billboard.Size = UDim2.fromOffset(180, 32)
	billboard.StudsOffset = Vector3.new(0, 2.5, 0)
	billboard.AlwaysOnTop = true
	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.Size = UDim2.fromScale(1, 1)
	label.TextScaled = true
	label.TextColor3 = Color3.new(1, 1, 1)
	label.TextStrokeTransparency = 0
	label.Parent = billboard
	billboard.Parent = head
	return label
end

local function render()
	local character = Players.LocalPlayer.Character
	local head = character and character:FindFirstChild("Head")
	if not head then
		return
	end
	local current = holding
	if not current then
		CarryController:ClearProp()
		return
	end
	local label = labelFor(head)
	if current.kind == "Plate" then
		local recipe = if current.recipeId then Recipes[current.recipeId] else nil
		label.Text = "Carrying " .. (if recipe then recipe.name else "a plate")
	else
		label.Text = ("Dirty dishes x%d"):format(current.count)
	end
end

function CarryController:SetHolding(nextHolding: Holding?)
	holding = nextHolding
	render()
end

function CarryController:GetHolding(): Holding?
	return holding
end

function CarryController:IsCarrying(): boolean
	return holding ~= nil
end

function CarryController:ClearProp()
	local character = Players.LocalPlayer.Character
	local head = character and character:FindFirstChild("Head")
	local label = head and head:FindFirstChild(LABEL_NAME)
	if label then
		label:Destroy()
	end
end

function CarryController:Init() end

function CarryController:Start()
	CarryUpdate.OnClientEvent:Connect(function(data)
		if type(data) ~= "table" then
			return
		end
		local raw = data.holding
		if type(raw) == "table" and (raw.kind == "Plate" or raw.kind == "Dishes") then
			self:SetHolding({
				kind = raw.kind,
				recipeId = if type(raw.recipeId) == "string" then raw.recipeId else nil,
				count = tonumber(raw.count) or 1,
			})
		else
			holding = nil
			render()
		end
	end)
	Players.LocalPlayer.CharacterAdded:Connect(function(character)
		character:WaitForChild("Head", HEAD_WAIT_SECONDS)
		render()
	end)
end

return CarryController
