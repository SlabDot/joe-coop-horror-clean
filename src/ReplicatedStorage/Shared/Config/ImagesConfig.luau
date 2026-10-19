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
} :: { [string]: string }

-- Crafting art keyed by what it DEPICTS, not by recipe: every wooden thing points at one id, so
-- a re-upload is still one line however many planks, ladders and crates end up using it.
ImagesConfig.Crafting = {
	Wood = url(119027498434020),
	Apple = url(132699114454685),
	BlueKey = url(100706474997659),
	Bottle = url(128435294358594),
	Bread = url(105985653901346),
	ChocolateCake = url(102667079134199),
	Clock = url(70813074872133),
	Crowbar = url(118488806376178),
	Cutters = url(123099020097088),
	Fries = url(109639392671311),
	Fuse = url(94657378174733),
	HotDog = url(115400398051929),
	Jam = url(125906569520515),
	Keycard = url(111597364379598),
	Ladder = url(90482757679737),
	Lockpick = url(92247624529140),
	Milk = url(120663901216130),
	RedKey = url(95010276091079),
	Sandwich = url(140173805511843),
	Smoke = url(109890852895896),
	Soup = url(105430340208480),
	StrawberryCake = url(84569472969973),
	StrawberryPie = url(77171557474660),
	Taser = url(93931173073351),
	Tracker = url(91278751984154),
	UniversalKey = url(79665171531948),
	VeggieBurger = url(139835233024611),
	Waffles = url(108422972073615),
	YellowKey = url(109808172230849),
} :: { [string]: string }

function ImagesConfig.Craft(name: string): string
	return ImagesConfig.Crafting[name] or ""
end

function ImagesConfig.Icon(name: string): string
	return ImagesConfig.Ui[name] or ""
end

function ImagesConfig.GamePass(passKey: string): string
	return ImagesConfig.GamePasses[passKey] or ""
end

return ImagesConfig
