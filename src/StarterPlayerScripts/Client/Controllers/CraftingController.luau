--!strict
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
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
local PANEL_NAME = "Crafting"

type Recipe = {
	id: string,
	name: string,
	icon: string,
	description: string,
	level: number,
	required: { [string]: number },
	craftSeconds: number,
	craftable: boolean,
	missing: { [string]: number },
}

local CraftingController = {}

local log = Log.new("CraftingController")
local list: ScrollingFrame? = nil
local cardTemplate: Frame? = nil
local rowTemplate: Frame? = nil
local sidePanel: Frame? = nil
local craftLabel: TextLabel? = nil
local recipes: { Recipe } = {}
local selectedId: string? = nil
local active: { recipeId: string, timer: TimerKit.Timer }? = nil

local function requirementRows(required: { [string]: number }): { HudKit.Row }
	local rows: { HudKit.Row } = {}
	for _, materialId in HudKit.SortedKeys(required) do
		local material = CraftingConfig.GetMaterial(materialId)
		table.insert(rows, {
			icon = if material then material.Icon else "",
			text = tostring(required[materialId]),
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
		if recipe then requirementRows(recipe.required) else {}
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
		HudKit.FillRows(card:FindFirstChild("Materials"), rowTemplate, ROW_NAME, requirementRows(recipe.required))

		local id = recipe.id
		HudKit.Button(card, function()
			selectedId = id
			renderSidePanel()
		end)

		card.Parent = scroller
	end
end

-- HUDController owns panel visibility; see InventoryController for the same delegation.
function CraftingController:IsOpen(): boolean
	return Loader.HUDController:IsPanelOpen(PANEL_NAME)
end

function CraftingController:SetOpen(open: boolean)
	if not open then
		Loader.HUDController:ClosePanel(PANEL_NAME)
		return
	end
	if Loader.HUDController:OpenPanel(PANEL_NAME) then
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
