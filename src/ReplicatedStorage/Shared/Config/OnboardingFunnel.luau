--!strict
--[[
	OnboardingFunnel: the new-player funnel from docs/ROADMAP.md — joined, lobby shown,
	queue entered, match started, first material, first craft, first escape.

	A step can land in a later session, so AnalyticsService:LogOnboardingStep dedupes
	against the persisted profile field FunnelStep and keys the event by userId.

	The analytics dashboard keys history by step name: renumber freely, never rename a live step.
--]]

local OnboardingFunnel = {}

-- Numbers follow the order a player does the steps: FunnelStep is a high-water mark.
OnboardingFunnel.Started = 1
OnboardingFunnel.LobbyShown = 2
OnboardingFunnel.ClassPicked = 3
OnboardingFunnel.QueueEntered = 4
OnboardingFunnel.MatchStarted = 5
OnboardingFunnel.FirstMaterialPicked = 6
OnboardingFunnel.FirstCraft = 7
OnboardingFunnel.FirstEscape = 8

-- Reaching this step ends the funnel.
OnboardingFunnel.Final = OnboardingFunnel.FirstEscape

OnboardingFunnel.Names = {
	[0] = "NotStarted",
	[OnboardingFunnel.Started] = "Started",
	[OnboardingFunnel.LobbyShown] = "Lobby_Shown",
	[OnboardingFunnel.ClassPicked] = "Class_Picked",
	[OnboardingFunnel.QueueEntered] = "Queue_Entered",
	[OnboardingFunnel.MatchStarted] = "Match_Started",
	[OnboardingFunnel.FirstMaterialPicked] = "First_Material_Picked",
	[OnboardingFunnel.FirstCraft] = "First_Craft",
	[OnboardingFunnel.FirstEscape] = "First_Escape",
} :: { [number]: string }

function OnboardingFunnel.NameFor(step: number?): string
	local s = tonumber(step) or 0
	return OnboardingFunnel.Names[s] or ("Step" .. tostring(s))
end

return OnboardingFunnel
