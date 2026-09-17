--!strict
--[[
	GroupRewardController (client) — ModuleLoader framework (NOT Knit).
	-------------------------------------------------------------------------
	Three pieces:
	  (A) Avatar billboard above the local player's plot nameplate (guarded: no-op
	      if the "PlayerAvatar" attachment under Nameplace.PlayerName isn't there).
	  (B) The Store's Group Rewards section: polls for its claim button — SCOPED to
	      that section, see the ⚠️ note in Start — fills the reward slots from the
	      cash rows of GameConfig.Social.GroupReward.Rewards, and on click fires
	      GroupRewardCheck → server verifies group membership + grants once →
	      GroupRewardResult flips the button to CLAIMED.
	  (C) The plot's Group Rewards pack ProximityPrompt ("LikeReward") opens the
	      Store scrolled to that section (HUDController:OpenStoreSection).

	GroupRewardCheck / GroupRewardResult packets are registered in PacketSync.
--]]

local Players               = game:GetService("Players")
local ReplicatedStorage     = game:GetService("ReplicatedStorage")
local ProximityPromptService = game:GetService("ProximityPromptService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))
require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local Format = require(ReplicatedStorage.Shared.Util.Format)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local Images = require(ReplicatedStorage.Shared.Config.ImagesConfig)
local UIKit = require(ReplicatedStorage.Shared.Util.UIKit)
local Maps = require(ReplicatedStorage.Shared.Util.Maps)

local player = Players.LocalPlayer

-- Reward rows to show in the 3 RewardTemplate slots (same list the server grants).
local GROUP_CFG = (GameConfig.Social and GameConfig.Social.GroupReward) or {}
local GROUP_REWARDS = GROUP_CFG.Rewards or {}
local CASH_ICON = Images.Icon("Cash")


local GroupRewardController = {}

local SFXController: any = nil
local avatarBillboard: Instance? = nil
local checkButton: GuiButton? = nil
local isChecking = false

local CheckPacket: any = nil
local ResultPacket: any = nil

-- ── Plot resolution (by owner, across all maps) ──────────────────────────────
local function findMyPlot(): Instance?
	return Maps.FindOwnedPlot(player.UserId)
end

-- ── (A) Avatar billboard ─────────────────────────────────────────────────────
local function createAvatarBillboard(attachment: Instance)
	if avatarBillboard then avatarBillboard:Destroy() end

	local ok, content = pcall(function()
		return Players:GetUserThumbnailAsync(player.UserId, Enum.ThumbnailType.HeadShot, Enum.ThumbnailSize.Size420x420)
	end)
	if not ok then return end

	local bg = Instance.new("BillboardGui")
	bg.Name = "PlayerAvatarBillboard"
	bg.Size = UDim2.fromOffset(75, 75)
	bg.MaxDistance = math.huge
	bg.LightInfluence = 0
	bg.Adornee = attachment :: any

	local img = Instance.new("ImageLabel")
	img.Image = content
	img.Size = UDim2.fromScale(1, 1)
	img.Position = UDim2.fromScale(0.5, 0.5)
	img.AnchorPoint = Vector2.new(0.5, 0.5)
	img.BackgroundColor3 = Color3.fromRGB(40, 40, 40)

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(1, 0)
	corner.Parent = img

	local stroke = Instance.new("UIStroke")
	stroke.Thickness = 3
	stroke.Color = Color3.fromRGB(255, 255, 255)
	stroke.Parent = img

	img.Parent = bg
	bg.Parent = attachment
	avatarBillboard = bg
end

local function trySetupAvatar()
	if avatarBillboard then avatarBillboard:Destroy(); avatarBillboard = nil end
	local plot = findMyPlot()
	if not plot then return end
	-- Nameplace lives one level deep (Main Stuffs/Signs/Nameplace) — search recursively.
	local nameplace = plot:FindFirstChild("Nameplace", true) or plot:FindFirstChild("Nameplate", true)
	local namePart = nameplace and (nameplace:FindFirstChild("PlayerName") or nameplace)
	local attach = namePart and namePart:FindFirstChild("PlayerAvatar")
	if attach then createAvatarBillboard(attach) end
end

-- ── (B) CHECK button ─────────────────────────────────────────────────────────
local function setLabels(text: string)
	if not checkButton then return end
	-- The button has a text label + a drop-shadow copy; set them all.
	for _, l in ipairs(checkButton:GetDescendants()) do
		if l:IsA("TextLabel") then l.Text = text end
	end
end

local function setButtonState(state: string)
	if not checkButton then return end
	if state == "checking" then
		checkButton.Active = false
		setLabels("CHECKING...")
	elseif state == "claimed" then
		checkButton.Active = false
		setLabels("CLAIMED")
	else
		checkButton.Active = true
		-- "CLAIM" matches the word the kit authors on the card.
		setLabels("CLAIM")
	end
end

--[[
	Fill the card's three reward slots from GROUP_REWARDS.

	The kit authors them as named frames — Cash / ArcadeMachine / GearTemplate —
	interleaved with "+" separators, so they are matched STRUCTURALLY (a frame with
	both a `Name` label and an `ItemImage`) rather than by name: renaming a slot in
	Studio must not silently drop a reward.

	Each slot: Name (two-layer)  ItemImage (ImageLabel)  ItemRender (ViewportFrame)
	           Cash (two-layer)  — the amount line.
]]
local function populateRewards(card: Instance)
	local rewardsFrame = card:FindFirstChild("Rewards", true)
	if not rewardsFrame then return end

	local slots: { Frame } = {}
	local separators: { GuiObject } = {}
	for _, c in ipairs(rewardsFrame:GetChildren()) do
		if c:IsA("Frame") then
			if c:FindFirstChild("Name") and c:FindFirstChild("ItemImage") then
				table.insert(slots, c)
			elseif c:FindFirstChildWhichIsA("TextLabel") then
				table.insert(separators, c)
			end
		end
	end
	-- Authored order is the display order (the layout sorts by LayoutOrder, and the
	-- two "+" frames ship with the SAME LayoutOrder, which leaves their position
	-- undefined). Restate it: slot, +, slot, +, slot.
	table.sort(slots, function(a, b) return a.LayoutOrder < b.LayoutOrder end)
	for i, slot in ipairs(slots) do
		slot.LayoutOrder = i * 2 - 1
	end
	for i, sep in ipairs(separators) do
		sep.LayoutOrder = i * 2
	end

	for i, slot in ipairs(slots) do
		local r = GROUP_REWARDS[i]
		local nameLabel = slot:FindFirstChild("Name")
		local amountLabel = slot:FindFirstChild("Cash")
		local img = slot:FindFirstChild("ItemImage")
		local viewport = slot:FindFirstChild("ItemRender")

		if r and r.kind == "cash" then
			slot.Visible = true
			UIKit.SetText(nameLabel, "Cash")
			UIKit.SetText(amountLabel, "+" .. Format.Money(r.amount or 0))
			UIKit.SetIcon(img, CASH_ICON)
			if viewport and viewport:IsA("GuiObject") then viewport.Visible = false end
		else
			if r then
				warn(("[GroupRewardController] group reward #%d has unsupported kind '%s'; slot hidden")
					:format(i, tostring(r.kind)))
			end
			-- Hide the slot AND the separator that would otherwise leave a dangling "+".
			slot.Visible = false
			local sep = separators[i - 1]
			if sep then sep.Visible = false end
		end
	end
end

function GroupRewardController:Init()
	SFXController = Loader.SFXController
end

function GroupRewardController:Start()
	-- Guarded packets.
	local okC, pC = pcall(function() return Packet("GroupRewardCheck") end)
	CheckPacket = (okC and pC) or nil
	local okR, pR = pcall(function() return Packet("GroupRewardResult") end)
	ResultPacket = (okR and pR) or nil

	-- (A) avatar billboard
	player:GetAttributeChangedSignal("PlotIndex"):Connect(function()
		task.spawn(trySetupAvatar)
	end)
	task.delay(2, trySetupAvatar)

	-- (B) Group-reward CHECK button + reward rows.
	--
	-- ⚠️ SCOPED, deliberately. This used to be playerGui:FindFirstChild("ButtonClaim",
	-- true) — a whole-PlayerGui recursive search. "ButtonClaim" also names the six
	-- DailyRewards day buttons, and DailyRewards sorts BEFORE Store, so the search
	-- bound the group-reward flow to Day 1's claim button: clicking a daily reward
	-- fired GroupRewardCheck and rewrote that button's label to CHECKING…/REWARDED,
	-- while the real Store card sat dead. Resolve through the curated Store section
	-- list instead (the imported leftover scroller ALSO has a GroupRewards frame).
	task.spawn(function()
		local playerGui = player:WaitForChild("PlayerGui", 30)
		if not playerGui then return end

		local card: Instance? = nil
		local btn: Instance? = nil
		for _ = 1, 60 do
			local sections = UIKit.StoreSections(playerGui, 5)
			local section = sections and sections:FindFirstChild("GroupRewards")
			-- The section frame holds a header ("Frame") and the card, which repeats
			-- the section name. Take whichever child actually owns a claim button.
			if section then
				for _, child in ipairs(section:GetChildren()) do
					local candidate = child:FindFirstChild("ButtonClaim", true)
						or child:FindFirstChild("ButtonCheck", true)
						or child:FindFirstChild("CHECK", true)
					if candidate and candidate:IsA("GuiButton") then
						card, btn = child, candidate
						break
					end
				end
			end
			if btn then break end
			task.wait(0.5)
		end
		if not (btn and btn:IsA("GuiButton")) then
			warn("[GroupRewardController] no claim button under the Store's GroupRewards section")
			return
		end
		checkButton = btn
		pcall(function() populateRewards(card or btn) end)
		btn.Activated:Connect(function()
			if isChecking or not CheckPacket then return end
			isChecking = true
			-- click sound owned globally by SFXController's button auto-bind
			setButtonState("checking")
			pcall(function() CheckPacket:Fire() end)
			task.delay(5, function()
				isChecking = false
				if checkButton and not checkButton.Active then
					local l = checkButton:FindFirstChildWhichIsA("TextLabel", true)
					if l and l.Text == "CHECKING..." then setButtonState("ready") end
				end
			end)
		end)
	end)

	if ResultPacket then
		ResultPacket.OnClientEvent:Connect(function(data)
			isChecking = false
			if type(data) ~= "table" then return end
			if data.Status == "granted" or data.Status == "already_claimed" then
				setButtonState("claimed")
				if data.Status == "granted" and SFXController then
					pcall(function() SFXController:Play("Purchase") end)
				end
			else
				setButtonState("ready")
			end
		end)
	else
		warn("[GroupRewardController] GroupReward packets unavailable; check button idle")
	end

	-- (C) The plot's Group Rewards pack has a ProximityPrompt named "LikeReward"
	-- ("Claim Reward"). Triggering it opens the Store scrolled to the Group Rewards
	-- section so the player can hit CHECK. Guard by ancestor so we don't react to
	-- any other prompt that happens to share the name.
	ProximityPromptService.PromptTriggered:Connect(function(prompt, plr)
		if plr ~= player then return end
		if prompt.Name ~= "LikeReward" then return end
		if not prompt:FindFirstAncestor("GroupRewards") then return end
		local hud = Loader.HUDController
		if hud and typeof(hud.OpenStoreSection) == "function" then
			hud:OpenStoreSection("GroupReward")
		end
	end)
end

return GroupRewardController
