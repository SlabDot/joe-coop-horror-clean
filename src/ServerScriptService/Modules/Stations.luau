--!strict
-- The sim's view of placed items: uids and Items rows from the saved Placed list, their models, and reach checks.
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local Items = require(ReplicatedStorage.Shared.Config.Items)
local PlayerProfile = require(script.Parent.PlayerProfile)

export type Station = {
	uid: string,
	itemId: string,
	item: Items.Item,
}

local Stations = {}

function Stations.List(player: Player, kind: string?): { Station }
	local list = {}
	local data = PlayerProfile.Get(player)
	local placed = data and data.Placed
	if type(placed) ~= "table" then
		return list
	end
	for _, entry in ipairs(placed) do
		if type(entry) == "table" and type(entry.uid) == "string" and type(entry.id) == "string" then
			local item = Items[entry.id]
			if item and (kind == nil or item.kind == kind) then
				table.insert(list, { uid = entry.uid, itemId = entry.id, item = item })
			end
		end
	end
	return list
end

function Stations.Get(player: Player, uid: string): Station?
	for _, station in ipairs(Stations.List(player)) do
		if station.uid == uid then
			return station
		end
	end
	return nil
end

-- Returns the placed model and whether placement is live; it is not live while PlacementService is still a stub.
function Stations.Model(player: Player, uid: string): (Model?, boolean)
	local ok, model = pcall(function()
		return Loader.PlacementService:GetModel(player, uid)
	end)
	if not ok then
		return nil, false
	end
	return (if typeof(model) == "Instance" and model:IsA("Model") then model else nil), true
end

function Stations.InRange(player: Player, uid: string, attachmentName: string?): boolean
	local model, placementLive = Stations.Model(player, uid)
	if not placementLive then
		-- No placed models exist to measure against yet; callers have already checked the uid is the player's.
		return true
	end
	if not model then
		return false
	end
	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if not (root and root:IsA("BasePart")) then
		return false
	end
	local position = model:GetPivot().Position
	local primary = model.PrimaryPart
	local attachment = if primary and attachmentName then primary:FindFirstChild(attachmentName) else nil
	if attachment and attachment:IsA("Attachment") then
		position = attachment.WorldPosition
	end
	return (root.Position - position).Magnitude <= GameConfig.Kitchen.InteractDistance
end

return Stations
