--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
local Format = require(ReplicatedStorage.Shared.Util.Format)
local ClientReady = require(ReplicatedStorage.Shared.Util.ClientReady)

local CurrencyController = {}

-- Per session. Thresholds already met at join are seeded as done so returning players aren't
-- congratulated for what they already had.
local MILESTONES = { 1e3, 5e3, 15e3, 40e3, 100e3 }
local milestoneDone: { [number]: boolean } = {}

local function seedMilestones(balance: number)
	for _, milestone in ipairs(MILESTONES) do
		if balance >= milestone then milestoneDone[milestone] = true end
	end
end

local function checkMilestones(balance: number)
	local best: number? = nil
	for _, milestone in ipairs(MILESTONES) do
		if balance >= milestone and not milestoneDone[milestone] then
			milestoneDone[milestone] = true
			best = milestone
		end
	end
	if not best then return end

	local SFXController = Loader.SFXController
	if SFXController and typeof(SFXController.Play) == "function" then
		pcall(function() SFXController:Play("Success") end)
	end
	local Notif = Loader.NotificationController
	if Notif and typeof(Notif.Show) == "function" then
		pcall(function() Notif:Show("New record! " .. Format.Short(best :: number), "success") end)
	end
end

function CurrencyController:Init() end

function CurrencyController:Start()
	local playerData = ClientReady.GetPlayerData() :: Instance?
	if not playerData then
		return
	end

	local currencyValue = playerData:WaitForChild("Currency", 10)
	if not (currencyValue and currencyValue:IsA("NumberValue")) then
		warn("[CurrencyController] PlayerData.Currency NumberValue not found")
		return
	end

	local lastValue = currencyValue.Value
	seedMilestones(lastValue)

	currencyValue.Changed:Connect(function()
		local value = currencyValue.Value
		if value > lastValue then checkMilestones(value) end
		lastValue = value
	end)
end

return CurrencyController
