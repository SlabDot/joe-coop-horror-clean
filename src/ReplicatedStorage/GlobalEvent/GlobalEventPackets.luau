--!strict
-- GlobalEventPackets
-- Server and client both require this so they receive the same Packet pair.
-- Following the project's packet-usage rule (Packet over raw RemoteEvent).

local Packet = require(game:GetService("ReplicatedStorage"):WaitForChild("Packages"):WaitForChild("Packet"))

return {
	-- Server fires once when the end sequence reaches the fade stage.
	-- Carries no useful arg — Packet requires a typed parameter, so a
	-- dummy boolean is fine.
	EventEnd = Packet("GlobalEventEnd", Packet.Boolean8),
}
