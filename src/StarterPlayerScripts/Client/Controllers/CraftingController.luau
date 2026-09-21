--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local CraftingConfig = require(ReplicatedStorage.Shared.Config.CraftingConfig)
local HudKit = require(ReplicatedStorage.Shared.Util.HudKit)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local TimerKit = require(ReplicatedStorage.Shared.Util.TimerKit)

local CraftSnapshot = Packet("CraftSnapshot")
local RequestCrafting = Packet("RequestCrafting")
local CraftItem = Packet("CraftItem")
local CraftResult = Packet("CraftResult")

local CARD_NAME = "Next"
local ROW_NAME = "Material"

type Recipe = {
	id: string,
	name: string,
	icon: string,
	description: string,
	level: number,
	required: { [string]: number },
	requiredItems: { [string]: number }?,
	craftSeconds: number,
	craftable: boolean,
	missing: { [string]: number },
	missingItems: { [string]: number }?,
}

local CraftingController = {}

local log = Log.new("CraftingController")
local panel: Frame? = nil
local list: ScrollingFrame? = nil
local cardTemplate: Frame? = nil
local rowTemplate: Frame? = nil
local sidePanel: Frame? = nil
local craftLabel: TextLabel? = nil
local recipes: { Recipe } = {}
local selectedId: string? = nil
local active: { recipeId: string, timer: TimerKit.Timer }? = nil

-- A recipe can cost materials, carried items (food), or both, and the panel shows one list.
local function requirementRows(recipe: Recipe?): { HudKit.Row }
	local rows: { HudKit.Row } = {}
	if not recipe then
		return rows
	end

	for _, materialId in HudKit.SortedKeys(recipe.required) do
		local material = CraftingConfig.GetMaterial(materialId)
		table.insert(rows, {
			icon = if material then material.Icon else "",
			text = tostring(recipe.required[materialId]),
		})
	end

	local requiredItems = recipe.requiredItems or {}
	for _, itemId in HudKit.SortedKeys(requiredItems) do
		local item = CraftingConfig.GetRecipe(itemId)
		table.insert(rows, {
			icon = if item then item.Icon else "",
			text = tostring(requiredItems[itemId]),
		})
	end
	return rows
end

local function findRecipe(recipeId: string): Recipe?
	for _, recipe in recipes do
		if recipe.id == recipeId then
			return recipe
		end
	end
	return nil
end

local function renderSidePanel()
	local side = sidePanel
	if not side then
		return
	end

	local recipe = if selectedId then findRecipe(selectedId) else nil
	-- SidePanel holds two TextLabels both named "TextLabel": title first, description second.
	HudKit.LabelAt(side, 1, if recipe then recipe.name else "")
	HudKit.LabelAt(side, 2, if recipe then recipe.description else "")
	HudKit.SetIcon(side, "Icon", if recipe then recipe.icon else "")
	HudKit.FillRows(
		side:FindFirstChild("Materials"),
		rowTemplate,
		ROW_NAME,
		requirementRows(recipe)
	)

	if craftLabel and not active then
		craftLabel.Text = if recipe and not recipe.craftable then "Missing" else "Craft"
	end
end

local function renderCards()
	local scroller, template = list, cardTemplate
	if not scroller or not template then
		return
	end
	HudKit.ClearNamed(scroller, CARD_NAME)

	for order, recipe in recipes do
		local card = template:Clone()
		card.Name = CARD_NAME
		card.LayoutOrder = order
		HudKit.SetIcon(card, "Icon", recipe.icon)
		HudKit.SetLabel(card, "TextLabel", recipe.name)
		HudKit.FillRows(card:FindFirstChild("Materials"), rowTemplate, ROW_NAME, requirementRows(recipe))

		local id = recipe.id
		HudKit.Button(card, function()
			selectedId = id
			renderSidePanel()
		end)

		card.Parent = scroller
	end
end

function CraftingController:IsOpen(): boolean
	return HudKit.IsOpen(panel)
end

function CraftingController:SetOpen(open: boolean)
	HudKit.SetOpen(panel, open)
	if open then
		RequestCrafting:Fire({})
	end
end

function CraftingController:Toggle()
	self:SetOpen(not self:IsOpen())
end

function CraftingController:Craft()
	if not active and selectedId then
		CraftItem:Fire({ recipeId = selectedId })
	end
end

function CraftingController:Init() end

function CraftingController:Start()
	local crafting = HudKit.Panel("Crafting")
	if not crafting then
		log:Warn("Main.Crafting not found; controller idle")
		return
	end
	panel = crafting

	local scroller = crafting:FindFirstChild("ScrollingFrame")
	if not scroller or not scroller:IsA("ScrollingFrame") then
		log:Warn("Main.Crafting.ScrollingFrame not found; controller idle")
		return
	end
	list = scroller

	local side = crafting:FindFirstChild("SidePanel")
	if side and side:IsA("Frame") then
		sidePanel = side
		rowTemplate = HudKit.TakeTemplate(side:FindFirstChild("Materials"), ROW_NAME)

		local craft = side:FindFirstChild("Craft")
		if craft then
			craftLabel = craft:FindFirstChildWhichIsA("TextLabel")
			HudKit.Button(craft, function()
				self:Craft()
			end)
		end
	end
	if not rowTemplate then
		log:Warn("no '%s' row template under SidePanel.Materials; requirements will not render", ROW_NAME)
	end

	cardTemplate = HudKit.TakeTemplate(scroller, CARD_NAME)
	if not cardTemplate then
		log:Warn("no '%s' card template in Main.Crafting.ScrollingFrame; controller idle", CARD_NAME)
		return
	end

	HudKit.Button(crafting:FindFirstChild("Close"), function()
		self:SetOpen(false)
	end)

	CraftSnapshot.OnClientEvent:Connect(function(data: any)
		if type(data) ~= "table" or type(data.recipes) ~= "table" then
			return
		end
		recipes = data.recipes
		active = if type(data.active) == "table"
			then {
				recipeId = data.active.recipeId,
				timer = { startedAt = data.active.startedAt, duration = data.active.duration },
			}
			else nil

		renderCards()
		if not selectedId and recipes[1] then
			selectedId = recipes[1].id
		end
		renderSidePanel()
	end)

	CraftResult.OnClientEvent:Connect(function(data: any)
		if type(data) == "table" and data.ok ~= true and craftLabel then
			craftLabel.Text = tostring(data.reason or "Failed")
		end
	end)

	RunService.Heartbeat:Connect(function()
		local running = active
		if not running or not craftLabel then
			return
		end
		if TimerKit.IsDone(running.timer) then
			active = nil
			renderSidePanel()
			return
		end
		craftLabel.Text = string.format("%.1fs", TimerKit.Remaining(running.timer))
	end)

	RequestCrafting:Fire({})
end

return CraftingController
