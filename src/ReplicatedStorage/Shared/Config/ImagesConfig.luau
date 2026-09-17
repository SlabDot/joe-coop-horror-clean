--!strict
--[[
	ImagesConfig: the one registry of image asset ids, so a re-upload is a one-line change.

	Read through the helpers. They return "" for a missing entry, and an ImageLabel with
	Image = "" renders nothing; indexing the tables directly gives nil, which errors when it
	reaches a property.
--]]

local ImagesConfig = {}

local function url(id: number): string
	return "rbxassetid://" .. tostring(id)
end

ImagesConfig.Eggs = {} :: { [string]: string }
ImagesConfig.Decor = {} :: { [string]: string }
ImagesConfig.Attractions = {} :: { [string]: string }
-- A pass missing here falls back to its dashboard icon in StoreController.
ImagesConfig.GamePasses = {} :: { [string]: string }
ImagesConfig.LuckyBlocks = {} :: { [string]: string }

ImagesConfig.Ui = {
	Cash = url(99795059662384),
	People = url(117200541272313),
	-- The client's built-in Robux glyph, so it always matches the purchase prompt.
	Robux = "rbxasset://textures/ui/common/robux.png",
} :: { [string]: string }

function ImagesConfig.Egg(key: string): string
	return ImagesConfig.Eggs[key] or ""
end

function ImagesConfig.Icon(name: string): string
	return ImagesConfig.Ui[name] or ""
end

-- By catalog id, not assetName. "" makes ShopCard render the live model instead.
function ImagesConfig.Decoration(decorId: string): string
	return ImagesConfig.Decor[decorId] or ""
end

function ImagesConfig.Attraction(id: string): string
	return ImagesConfig.Attractions[id] or ""
end

function ImagesConfig.GamePass(passKey: string): string
	return ImagesConfig.GamePasses[passKey] or ""
end

function ImagesConfig.LuckyBlock(colour: string): string
	return ImagesConfig.LuckyBlocks[colour] or ""
end

return ImagesConfig
