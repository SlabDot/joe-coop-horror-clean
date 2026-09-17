--!strict
--[[
	OnboardingFunnel: the new-player funnel. Steps 1-6 are the tutorial, re-exported from
	TutorialSteps so the two can't drift. Steps 7-11 are telemetry-only early-game milestones
	and show no UI.

	Steps 7-11 often land in a later session, so AnalyticsService:LogOnboardingStep dedupes
	against the persisted profile field FunnelStep and keys the event by userId.

	The analytics dashboard keys history by step name: renumber freely, never rename a live step.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TutorialSteps = require(ReplicatedStorage.Shared.Config.TutorialSteps)

local OnboardingFunnel = {}

OnboardingFunnel.Started            = TutorialSteps.Started            -- 1
OnboardingFunnel.OpenedShop         = TutorialSteps.OpenedShop         -- 2
OnboardingFunnel.BoughtEgg          = TutorialSteps.BoughtEgg          -- 3
OnboardingFunnel.PlacedEgg          = TutorialSteps.PlacedEgg          -- 4
OnboardingFunnel.PlacedRide         = TutorialSteps.PlacedRide         -- 5
OnboardingFunnel.CollectedMoney     = TutorialSteps.CollectedMoney     -- 6
OnboardingFunnel.FirstPaidBuy       = 7
OnboardingFunnel.FiveRides          = 8
OnboardingFunnel.ExpandedPark       = 9
OnboardingFunnel.RebirthReady       = 10
OnboardingFunnel.FirstRebirth       = 11

-- Reaching this step ends the funnel.
OnboardingFunnel.Final = OnboardingFunnel.FirstRebirth

-- Steps at or below this are driven by the tutorial overlay; above it, by gameplay services.
OnboardingFunnel.TutorialFinal = TutorialSteps.Final

local Names: { [number]: string } = {
	[0] = "NotStarted",
	[OnboardingFunnel.Started]            = "Started",
	[OnboardingFunnel.OpenedShop]         = "Opened_Shop",
	[OnboardingFunnel.BoughtEgg]          = "Bought_Egg",
	[OnboardingFunnel.PlacedEgg]          = "Placed_Egg",
	[OnboardingFunnel.PlacedRide]         = "Placed_Ride",
	[OnboardingFunnel.CollectedMoney]     = "Collected_Money",
	[OnboardingFunnel.FirstPaidBuy]       = "First_Paid_Buy",
	[OnboardingFunnel.FiveRides]          = "Five_Rides",
	[OnboardingFunnel.ExpandedPark]       = "Expanded_Park",
	[OnboardingFunnel.RebirthReady]       = "Rebirth_Ready",
	[OnboardingFunnel.FirstRebirth]       = "First_Rebirth",
}

OnboardingFunnel.Names = Names

-- Placed-item count that completes step 8.
OnboardingFunnel.RideMilestone = 5

function OnboardingFunnel.NameFor(step: number?): string
	local s = tonumber(step) or 0
	return Names[s] or ("Step" .. tostring(s))
end

return OnboardingFunnel
