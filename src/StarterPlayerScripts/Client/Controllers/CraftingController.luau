--!strict
--[[
	Drives StarterGui.Main.Crafting from CraftSnapshot and sends CraftItem intents.

	Authored shape this binds to:
	  ScrollingFrame > `Next` x3      recipe card template (Icon, TextLabel, TextButton, Materials)
	  Materials      > `Material`     requirement row template (MatIcon, TextLabel)
	  SidePanel      > Icon, two TextLabels (title, description), Craft > TextButton, Materials
	  Crafting.Materials              panel-level carried-materials strip, rows named `Frame`

	Two quirks the place file imposes, both handled by index rather than name:
	  * SidePanel holds two TextLabels BOTH named "TextLabel" — title first, description second.
	  * The panel-level strip names its rows `Frame`, while every other strip names them
	    `Material`.

	There is no progress bar authored anywhere in Crafting, so an in-flight craft counts down
	in the Craft button's own label.
--]]
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local CraftingConfig = require(ReplicatedStorage.Shared.Config.CraftingConfig)
local Log = require(ReplicatedStorage.Shared.Util.Log)
local TimerKit = require(ReplicatedStorage.Shared.Util.TimerKit)
local UIKit = require(ReplicatedStorage.Shared.Util.UIKit)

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
	craftSeconds: number,
	craftable: boolean,
	missing: { [string]: number },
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

local function textLabels(parent: Instance): { TextLabel }
	local found = {}
	for _, child in parent:GetChildren() do
		if child:IsA("TextLabel") then
			table.insert(found, child)
		end
	end
	return found
end

local function clearNamed(parent: Instance, name: string)
	for _, child in parent:GetChildren() do
		if child.Name == name and child:IsA("Frame") then
			child:Destroy()
		end
	end
end

local function fillRows(strip: Instance, required: { [string]: number }, rowName: string)
	clearNamed(strip, rowName)
	local template = rowTemplate
	if not template then
		return
	end

	local ids = {}
	for materialId in required do
		table.insert(ids, materialId)
	end
	table.sort(ids)

	for order, materialId in ids do
		local row = template:Clone()
		row.Name = rowName
		row.LayoutOrder = order

		local material = CraftingConfig.GetMaterial(materialId)
		local icon = row:FindFirstChild("MatIcon")
		if icon and icon:IsA("ImageLabel") then
			UIKit.SetIcon(icon, if material then material.Icon else "")
		end
		local count = row:FindFirstChild("TextLabel")
		if count and count:IsA("TextLabel") then
			UIKit.SetText(count, tostring(required[materialId]))
		end

		row.Parent = strip
	end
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
	local labels = textLabels(side)
	if labels[1] then
		UIKit.SetText(labels[1], if recipe then recipe.name else "")
	end
	if labels[2] then
		UIKit.SetText(labels[2], if recipe then recipe.description else "")
	end

	local icon = side:FindFirstChild("Icon")
	if icon and icon:IsA("ImageLabel") then
		UIKit.SetIcon(icon, if recipe then recipe.icon else "")
	end

	local strip = side:FindFirstChild("Materials")
	if strip then
		fillRows(strip, if recipe then recipe.required else {}, ROW_NAME)
	end

	if craftLabel and not active then
		UIKit.SetText(craftLabel, if recipe and not recipe.craftable then "Missing" else "Craft")
	end
end

local function selectRecipe(recipeId: string)
	selectedId = recipeId
	renderSidePanel()
end

local function renderCards()
	local scroller, template = list, cardTemplate
	if not scroller or not template then
		return
	end
	clearNamed(scroller, CARD_NAME)

	for order, recipe in recipes do
		local card = template:Clone()
		card.Name = CARD_NAME
		card.LayoutOrder = order

		local icon = card:FindFirstChild("Icon")
		if icon and icon:IsA("ImageLabel") then
			UIKit.SetIcon(icon, recipe.icon)
		end
		local nameLabel = card:FindFirstChild("TextLabel")
		if nameLabel and nameLabel:IsA("TextLabel") then
			UIKit.SetText(nameLabel, recipe.name)
		end
		local strip = card:FindFirstChild("Materials")
		if strip then
			fillRows(strip, recipe.required, ROW_NAME)
		end

		local button = card:FindFirstChildWhichIsA("GuiButton")
		if button then
			local id = recipe.id
			button.Activated:Connect(function()
				selectRecipe(id)
			end)
		end

		card.Parent = scroller
	end
end

function CraftingController:IsOpen(): boolean
	return panel ~= nil and panel.Visible
end

function CraftingController:SetOpen(open: boolean)
	if panel then
		panel.Visible = open
	end
	if open then
		RequestCrafting:Fire({})
	end
end

function CraftingController:Toggle()
	self:SetOpen(not self:IsOpen())
end

function CraftingController:Craft()
	if active or not selectedId then
		return
	end
	CraftItem:Fire({ recipeId = selectedId })
end

function CraftingController:Init() end

function CraftingController:Start()
	local player = Players.LocalPlayer
	local playerGui = player:WaitForChild("PlayerGui", 30)
	local main = playerGui and playerGui:WaitForChild("Main", 30)
	local crafting = main and main:FindFirstChild("Crafting")
	if not crafting or not crafting:IsA("Frame") then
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

	local card = scroller:FindFirstChild(CARD_NAME)
	if not card or not card:IsA("Frame") then
		log:Warn("no '%s' card template in Main.Crafting.ScrollingFrame; controller idle", CARD_NAME)
		return
	end
	cardTemplate = card:Clone()

	local side = crafting:FindFirstChild("SidePanel")
	if side and side:IsA("Frame") then
		sidePanel = side
		local strip = side:FindFirstChild("Materials")
		local row = strip and strip:FindFirstChild(ROW_NAME)
		if row and row:IsA("Frame") then
			rowTemplate = row:Clone()
		end

		local craft = side:FindFirstChild("Craft")
		if craft then
			craftLabel = craft:FindFirstChildWhichIsA("TextLabel")
			local button = craft:FindFirstChildWhichIsA("GuiButton")
			if button then
				button.Activated:Connect(function()
					self:Craft()
				end)
			end
		end
	end
	if not rowTemplate then
		log:Warn("no '%s' row template under SidePanel.Materials; requirements will not render", ROW_NAME)
	end

	clearNamed(scroller, CARD_NAME)

	local close = crafting:FindFirstChild("Close")
	local closeButton = close and close:FindFirstChildWhichIsA("GuiButton")
	if closeButton then
		closeButton.Activated:Connect(function()
			self:SetOpen(false)
		end)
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
		if type(data) ~= "table" then
			return
		end
		if data.ok ~= true and craftLabel then
			UIKit.SetText(craftLabel, tostring(data.reason or "Failed"))
		end
	end)

	-- The craft timer is server-authoritative start+duration, so the countdown is computed
	-- here rather than ticked over the network.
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
		UIKit.SetText(craftLabel, string.format("%.1fs", TimerKit.Remaining(running.timer)))
	end)

	RequestCrafting:Fire({})
end

return CraftingController
