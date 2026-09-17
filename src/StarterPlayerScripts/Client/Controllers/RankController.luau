--!strict
-- Client mirror of the restaurant rank: optional HUD rank bar, rank-up toast, and a Changed signal for panels.
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Signal = require(ReplicatedStorage.Packages.Signal)
local Format = require(ReplicatedStorage.Shared.Util.Format)
local PullRetry = require(ReplicatedStorage.Shared.Util.PullRetry)

local RankSnapshot = Packet("RankSnapshot", Packet.Any)
local RequestProgressionData = Packet("RequestProgressionData", Packet.Any)

-- Optional HUD frame built in Studio, holding a "Fill" Frame and a "Label" TextLabel.
local BAR_NAME = "RankBar"

export type RankView = {
	rank: number,
	id: string,
	name: string,
	points: number,
	floorPoints: number,
	nextPoints: number?,
	customersPerHour: number,
	maxCustomers: number,
}

local RankController = {}
RankController.Changed = Signal.new()

local current: RankView? = nil

local function toView(raw: any): RankView?
	if type(raw) ~= "table" or type(raw.name) ~= "string" then
		return nil
	end
	local rank, points = tonumber(raw.rank), tonumber(raw.points)
	if not rank or not points then
		return nil
	end
	return {
		rank = rank,
		id = tostring(raw.id),
		name = raw.name,
		points = points,
		floorPoints = tonumber(raw.floorPoints) or 0,
		nextPoints = tonumber(raw.nextPoints),
		customersPerHour = tonumber(raw.customersPerHour) or 0,
		maxCustomers = tonumber(raw.maxCustomers) or 0,
	}
end

local function findBar(): (Frame?, TextLabel?)
	local playerGui = Players.LocalPlayer:FindFirstChild("PlayerGui")
	local hud = playerGui and playerGui:FindFirstChild("HUD")
	local bar = hud and hud:FindFirstChild(BAR_NAME, true)
	if not bar then
		return nil, nil
	end
	local fill = bar:FindFirstChild("Fill")
	local label = bar:FindFirstChild("Label")
	return (if fill and fill:IsA("Frame") then fill else nil), (if label and label:IsA("TextLabel") then label else nil)
end

function RankController:Render(view: RankView)
	local fill, label = findBar()
	local nextPoints = view.nextPoints
	local points = math.floor(view.points)
	if fill then
		local span = if nextPoints then nextPoints - view.floorPoints else 0
		local fraction = if span > 0 then (view.points - view.floorPoints) / span else 1
		fill.Size = UDim2.new(math.clamp(fraction, 0, 1), 0, fill.Size.Y.Scale, fill.Size.Y.Offset)
	end
	if label then
		label.Text = if nextPoints
			then ("%s  %s / %s"):format(view.name, Format.Comma(points), Format.Comma(nextPoints))
			else ("%s  %s"):format(view.name, Format.Comma(points))
	end
end

function RankController:ShowRankUp(_oldRank: number, newRank: number)
	local Notifications = Loader.NotificationController
	if not Notifications then
		return
	end
	local name = if current and current.rank == newRank then current.name else ("rank %d"):format(newRank)
	Notifications:Show(("Rank up! Your truck is now %s"):format(name), "success")
end

function RankController:GetRank(): number
	return if current then current.rank else 1
end

function RankController:GetView(): RankView?
	return current
end

function RankController:Init() end

function RankController:Start()
	RankSnapshot.OnClientEvent:Connect(function(data)
		local view = toView(data)
		if not view then
			return
		end
		local previous = current
		current = view
		self:Render(view)
		if previous and view.rank > previous.rank then
			self:ShowRankUp(previous.rank, view.rank)
		end
		self.Changed:Fire(view)
	end)
	PullRetry.Run(RequestProgressionData, function()
		return current ~= nil
	end, "RankController")
end

return RankController
