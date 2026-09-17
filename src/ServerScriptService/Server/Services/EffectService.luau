--!strict
--[[
	EffectService (server) — the server half of the VFX/SFX system.
	The client EffectController owns the actual rendering (sound / particle
	burst / confetti / camera shake) and reads ReplicatedStorage.Shared.
	EffectRegistry to know WHAT to play. This service is the server-side
	trigger: it fires the "PlayEffect" packet with an effect id + world
	position so the client(s) render it.

	This mirrors how PlotUnlockEffectController is driven (server fires a
	packet, the client controller renders) — just generalised over the whole
	EffectRegistry instead of one bespoke packet per effect.

	PUBLIC API (Loader.EffectService):
		:PlayAt(effectId, where)          -> broadcast to ALL clients
		:PlayFor(player, effectId, where) -> just that player

	`where` may be a Vector3, CFrame, BasePart or Model (pivot is used).
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local EffectRegistry = require(ReplicatedStorage.Shared.EffectRegistry)

local PlayEffectPacket = Packet("PlayEffect", Packet.Any)

local EffectService = {}

local function resolvePosition(where: any): Vector3?
	if typeof(where) == "Vector3" then
		return where
	elseif typeof(where) == "CFrame" then
		return where.Position
	elseif typeof(where) == "Instance" then
		if where:IsA("BasePart") then
			return where.Position
		elseif where:IsA("Model") then
			local ok, pivot = pcall(function() return where:GetPivot() end)
			if ok then return pivot.Position end
		end
	end
	return nil
end

-- Fire a one-shot effect at a world location for EVERY client to render.
function EffectService:PlayAt(effectId: string, where: any?)
	if type(effectId) ~= "string" then return end
	if not EffectRegistry.Effects[effectId] then
		warn(("[EffectService] Unknown effect '%s'"):format(tostring(effectId)))
		return
	end
	local payload = { id = effectId, pos = resolvePosition(where) }
	pcall(function() PlayEffectPacket:Fire(payload) end)
end

-- Fire a one-shot effect for a SINGLE player (e.g. private economy/UI feedback).
function EffectService:PlayFor(player: Player, effectId: string, where: any?)
	if not player or type(effectId) ~= "string" then return end
	if not EffectRegistry.Effects[effectId] then return end
	local payload = { id = effectId, pos = resolvePosition(where) }
	pcall(function() PlayEffectPacket:FireClient(player, payload) end)
end

function EffectService:Init() end
function EffectService:Start() end

return EffectService
