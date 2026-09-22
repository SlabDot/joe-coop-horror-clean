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

-- A pass missing here falls back to its dashboard icon in StoreController.
ImagesConfig.GamePasses = {} :: { [string]: string }

ImagesConfig.Ui = {
	Currency = url(99795059662384),
	-- The client's built-in Robux glyph, so it always matches the purchase prompt.
	Robux = "rbxasset://textures/ui/common/robux.png",
	-- No art uploaded yet: the crafting opener falls back to its label until there is.
	Crafting = "",
} :: { [string]: string }

function ImagesConfig.Icon(name: string): string
	return ImagesConfig.Ui[name] or ""
end

function ImagesConfig.GamePass(passKey: string): string
	return ImagesConfig.GamePasses[passKey] or ""
end

return ImagesConfig
