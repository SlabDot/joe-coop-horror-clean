--!strict
--[[
	EventController (client) — ModuleLoader framework (NOT Knit).
	-------------------------------------------------------------------------
	Listens for a server signal (ReplicatedStorage.Remotes.PromptEventRsvp,
	a RemoteEvent that EXISTS in our place) to show the Roblox Event RSVP popup.
	SocialService:PromptRsvpToEventAsync MUST run on the client.

	Skips the popup if the player has already RSVP'd "Going". Every Social call
	is pcall'd so a service failure never errors. Generic — only re-styled.

	Expects: ReplicatedStorage.Remotes.PromptEventRsvp (RemoteEvent).
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SocialService     = game:GetService("SocialService")

local EventController = {}

function EventController:Init()
	local remotes = ReplicatedStorage:FindFirstChild("Remotes")
	self.Remote = remotes and remotes:FindFirstChild("PromptEventRsvp")
	if not self.Remote then
		warn("[EventController] Remotes.PromptEventRsvp not found; controller idle")
	end
end

function EventController:_promptRsvp(eventId: string)
	if type(eventId) ~= "string" or eventId == "" then return end

	local okStatus, currentStatus = pcall(function()
		return SocialService:GetEventRsvpStatusAsync(eventId)
	end)
	if okStatus and currentStatus == Enum.RsvpStatus.Going then
		return
	end

	pcall(function()
		SocialService:PromptRsvpToEventAsync(eventId)
	end)
end

function EventController:Start()
	if not self.Remote then return end
	self.Remote.OnClientEvent:Connect(function(eventId)
		self:_promptRsvp(eventId)
	end)
end

return EventController
