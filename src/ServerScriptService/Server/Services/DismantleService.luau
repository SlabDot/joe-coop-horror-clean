--!strict
--[[
	DismantleService (server) — pick-up of placed items.

	Inert until the M1 PlacementService lands: the item-return helpers this service
	delegated to were removed with the old sell flow, and there is no catalog of
	placeable items yet, so the DismantleAttraction / DismantleDecor packets are no
	longer handled.

	PUBLIC API (Loader.DismantleService): none.
--]]

local DismantleService = {}

function DismantleService:Init() end

function DismantleService:Start() end

return DismantleService
