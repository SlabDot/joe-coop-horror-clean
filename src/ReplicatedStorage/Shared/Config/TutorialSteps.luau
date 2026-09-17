--!strict
--[[
	TutorialSteps: step numbers and names for the tutorial part of the onboarding funnel,
	shared by TutorialController, TutorialService and AnalyticsService.

	A step fires when the player completes its action. Started is the exception: it fires
	when the tutorial begins. The dashboard keys history by step name, so never rename a
	live step.
--]]

local TutorialSteps = {}

-- Numbers must follow the order the player does the steps: TutorialService persists
-- TutorialStep as a high-water mark, so a step logged out of order blocks every lower one.
TutorialSteps.Started = 1
TutorialSteps.OpenedShop = 2
TutorialSteps.BoughtEgg = 3
TutorialSteps.PlacedEgg = 4
TutorialSteps.PlacedRide = 5
TutorialSteps.CollectedMoney = 6

-- The one shop card the tutorial spotlights and TutorialService comps for free. Sharing the
-- key keeps the spotlight and the free buy on the same card. "" = no card.
TutorialSteps.StarterEgg = ""

-- Reaching this step completes the tutorial (a backstop; the client also fires an
-- explicit { Type = "Complete" }).
TutorialSteps.Final = TutorialSteps.CollectedMoney

-- 0 is not a funnel step; it exists for the drop-off log's label lookup.
local Names: { [number]: string } = {
	[0] = "NotStarted",
	[TutorialSteps.Started] = "Started",
	[TutorialSteps.OpenedShop] = "Opened_Shop",
	[TutorialSteps.BoughtEgg] = "Bought_Egg",
	[TutorialSteps.PlacedEgg] = "Placed_Egg",
	[TutorialSteps.PlacedRide] = "Placed_Ride",
	[TutorialSteps.CollectedMoney] = "Collected_Money",
}

TutorialSteps.Names = Names

return TutorialSteps
