--!strict
--[[
	PreloadController (client) — DISABLED.
	-------------------------------------------------------------------------
	Preloading is OFF. We deliberately do NOT warm any asset caches up front — every
	asset loads on demand (shop first-open, first placement). This keeps
	the join frame light and, crucially, stops animation keyframe data from being pulled
	into the resident "Animation" memory pool at join (PreloadAsync on an Animation
	downloads its clip data). Minor first-show pop-in is the accepted trade.

	Kept as a no-op controller so ModuleLoader still resolves it (and so re-enabling later
	is a one-file change).
--]]

local PreloadController = {}

function PreloadController:Init() end
function PreloadController:Start() end

return PreloadController
