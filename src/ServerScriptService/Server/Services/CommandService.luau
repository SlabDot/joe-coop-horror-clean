--!strict
--[[
	CommandService (server) — chat-driven TEST/ADMIN commands, ModuleLoader.
	Lets an authorised player type chat commands to set up test scenarios.
	Authorisation comes from GameConfig.Admins: anyone in Studio (AllowInStudio) or
	a listed UserId/Name in a live server.

	Commands (prefix "/"; self-targeted):
		/help                       list commands
		/cash <n>                   add n Cash
		/setcash <n>                set Cash to exactly n
		/offline [hrs]              simulate hrs offline & show the popup (default 1)
		/skipdaily                  clear the daily-reward cooldown (next day claimable)
		/resetdaily                 reset the daily-reward streak to Day 1
		/resetquests                wipe quest progress
		/quest n                    jump to quest n of the main chain
		/questdone                  finish the active quest's objective
		/xp <skill> <n>             add skill XP (Cooking, Service, Cleaning, Farming, Ranching)
		/day                        skip to the next in-game day
		/give <itemId> [n]          add items to your unplaced inventory
		/restock                    reroll your shop stock now
		/starterlot                 place a starter restaurant in a row at the plot pivot
		/resettutorial              wipe tutorial progress & replay it from step 1
		/reset [name|all]           WIPE data to defaults + kick (rejoin = fresh).
		                            No args = you; a name = that player; "all confirm"
		                            = everyone in the server. Alias: /wipe

	Also driven by the on-screen Admin Panel (AdminPanelController) which just
	fires these same command strings over the AdminCommand packet.

	Everything is pcall-guarded; unknown/!admin chat is ignored silently.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")

local Loader = require(ReplicatedStorage:WaitForChild("ModuleLoader"))

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local GameEvents = require(ReplicatedStorage.Shared.GameEvents)
local Items = require(ReplicatedStorage.Shared.Config.Items)
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)

local NotifyPacket = Packet("Notify", Packet.Any)
-- Commands arrive over a packet because this game uses TextChatService, where
-- Player.Chatted does not fire server-side. A client controller relays "/" chat.
local AdminCommandPacket = Packet("AdminCommand", Packet.Any)

local ADMINS = GameConfig.Admins or {}

local CommandService = {}

local DataManager: any
local CashService: any

local function reply(player: Player, text: string, kind: string?)
	pcall(function()
		NotifyPacket:FireClient(player, { text = text, kind = kind or "info" })
	end)
	print("[CommandService] " .. player.Name .. ": " .. text)
end

-- This is the ONLY gate that matters — the client panel mirrors it to decide what to
-- SHOW, but every command is re-checked here before it runs.
--
-- In Studio: anyone, while AllowInStudio is on (that's the whole point of Studio).
-- In a LIVE server: only an explicitly listed UserId/Name. This used to be a blanket
-- `if not IsStudio() then return false end`, which made GameConfig.Admins.UserIds dead
-- code in production; it now honours the list, so that list IS production access.
local function isAdmin(player: Player): boolean
	if RunService:IsStudio() and ADMINS.AllowInStudio then return true end
	for _, id in ipairs(ADMINS.UserIds or {}) do
		if player.UserId == id then return true end
	end
	for _, name in ipairs(ADMINS.Names or {}) do
		if player.Name == name then return true end
	end
	return false
end

local HELP = "Commands: /cash n, /setcash n, /offline [hrs], /skipdaily, /resetdaily, /resetquests, /quest n, /questdone, /xp skill n, /day, /give item n, /restock, /starterlot, /resettutorial, /reset [name|all] (alias /wipe)"

local handlers: { [string]: (player: Player, args: { string }) -> () } = {}

handlers["help"] = function(player)
	reply(player, HELP)
end

handlers["cash"] = function(player, args)
	local n = tonumber(args[1])
	if not n then reply(player, "Usage: /cash <number>", "error") return end
	CashService = CashService or Loader.CashService
	if CashService then CashService:AddCash(player, n, false, true) end
	-- Economy analytics: admin-granted cash. Logged on PURPOSE — this is money entering
	-- the economy from nowhere, and if a dev account's /cash is invisible it silently
	-- pollutes every average built from this data. Its own sku so it can be excluded.
	do
		local Analytics = Loader.AnalyticsService
		if Analytics then
			pcall(function() Analytics:LogCashSource(player, math.floor(n), "Admin") end)
		end
	end
	reply(player, "Added $" .. tostring(math.floor(n)), "success")
end

handlers["setcash"] = function(player, args)
	local n = tonumber(args[1])
	if not n then reply(player, "Usage: /setcash <number>", "error") return end
	DataManager = DataManager or Loader.DataManager
	if DataManager then DataManager:SetValue(player, "Cash", math.floor(n)) end
	reply(player, "Cash set to $" .. tostring(math.floor(n)), "success")
end

--[[
	/reset  (alias /wipe) — WIPE a save back to ProfileTemplate defaults.

		/reset               your own save
		/reset <name>        another player in this server (partial name is fine)
		/reset all confirm   EVERY player in this server

	`all` demands the literal word `confirm` because one typo in a live server is
	not recoverable — ProfileService writes the fresh defaults on release, over the
	real save.

	The target is always KICKED afterwards, and that is not politeness: the wiped
	Data only reaches the datastore on profile:Release(), and every service and
	controller is still holding state built from the OLD save (the PlayerData
	mirror, the built plot, the HUD, cached inventories). Rejoining re-runs the
	whole join path off the defaults, which is the state you actually want to test.
]]
local function resolvePlayer(token: string): Player?
	local low = token:lower()
	for _, p in ipairs(Players:GetPlayers()) do
		if p.Name:lower() == low or p.DisplayName:lower() == low then return p end
	end
	-- Prefix match, so "/reset cat" finds Catalinz9.
	for _, p in ipairs(Players:GetPlayers()) do
		if p.Name:lower():sub(1, #low) == low then return p end
	end
	return nil
end

-- Wipe one profile and kick its owner. Returns false (with a reason) when there is
-- no loaded profile to wipe — a player still on the loading screen, typically.
local function wipeOne(target: Player): (boolean, string?)
	if not target.Parent then return false, "left the server" end
	local ok = DataManager:ResetData(target)
	if not ok then return false, "no profile loaded" end
	target:Kick("Data reset. Rejoin to start fresh!")
	return true
end

local function doReset(player: Player, args: { string })
	DataManager = DataManager or Loader.DataManager
	if not DataManager or typeof(DataManager.ResetData) ~= "function" then
		reply(player, "DataManager:ResetData unavailable", "error")
		return
	end

	local mode = (args and args[1] or ""):lower()

	if mode == "all" then
		if (args[2] or ""):lower() ~= "confirm" then
			reply(player, "This wipes EVERY player in this server. Type: /reset all confirm", "error")
			return
		end
		local targets = Players:GetPlayers()
		reply(player, ("Wiping %d player(s) — everyone gets kicked."):format(#targets), "info")
		task.delay(1, function()
			local done, failed = 0, 0
			for _, t in ipairs(targets) do
				local ok = wipeOne(t)
				if ok then done += 1 else failed += 1 end
			end
			print(("[CommandService] /reset all → %d wiped, %d skipped"):format(done, failed))
		end)
		return
	end

	if mode ~= "" then
		local target = resolvePlayer(mode)
		if not target then
			reply(player, "No player here matching '" .. tostring(args[1]) .. "'", "error")
			return
		end
		reply(player, ("Resetting %s — they'll be kicked."):format(target.Name), "info")
		task.delay(1, function()
			local ok, why = wipeOne(target)
			if not ok then reply(player, ("Reset failed for %s (%s)"):format(target.Name, tostring(why)), "error") end
		end)
		return
	end

	-- Small delay so the Notify reaches the client before the kick.
	reply(player, "Resetting your data — you'll be kicked. Rejoin (or re-Play) for a fresh save.", "info")
	task.delay(1, function()
		local ok, why = wipeOne(player)
		if not ok and player.Parent then
			reply(player, "Reset failed (" .. tostring(why) .. ")", "error")
		end
	end)
end

handlers["reset"] = doReset
-- Same command, the other word for it. Muscle memory says "wipe" at least as often
-- as "reset", and a dev command you cannot remember the name of is a dead command.
handlers["wipe"] = doReset

handlers["offline"] = function(player, args)
	DataManager = DataManager or Loader.DataManager
	if not DataManager then reply(player, "DataManager unavailable", "error") return end
	local hours = tonumber(args[1]) or 1
	-- Pretend the player left `hours` ago, then re-run the offline computation so it
	-- accrues PendingCash and fires OfflineData → the popup appears.
	DataManager:SetValue(player, "LastTimeLeaved", os.time() - math.floor(hours * 3600))
	local OGS = Loader.OfflineGainsService
	if OGS and typeof(OGS._compute) == "function" then
		pcall(function() OGS:_compute(player) end)
		reply(player, ("Simulated %sh offline — check the popup"):format(tostring(hours)), "success")
	else
		reply(player, "OfflineGainsService unavailable", "error")
	end
end

handlers["skipdaily"] = function(player)
	DataManager = DataManager or Loader.DataManager
	if not DataManager then reply(player, "DataManager unavailable", "error") return end
	-- LastClaimed = 0 makes the next day immediately claimable (and skips expiry).
	DataManager:SetValue(player, "DailyRewards.LastClaimed", 0)
	local DRS = Loader.DailyRewardService
	if DRS and typeof(DRS.SendUpdate) == "function" then pcall(function() DRS:SendUpdate(player) end) end
	reply(player, "Daily cooldown skipped — next day is claimable!", "success")
end

handlers["resetdaily"] = function(player)
	DataManager = DataManager or Loader.DataManager
	if not DataManager then reply(player, "DataManager unavailable", "error") return end
	DataManager:SetValue(player, "DailyRewards.Streak", 0)
	DataManager:SetValue(player, "DailyRewards.LastClaimed", 0)
	local DRS = Loader.DailyRewardService
	if DRS and typeof(DRS.SendUpdate) == "function" then pcall(function() DRS:SendUpdate(player) end) end
	reply(player, "Daily streak reset to Day 1", "success")
end

handlers["resetquests"] = function(player)
	local QS = Loader.QuestService
	if QS and typeof(QS.ResetForPlayer) == "function" then
		QS:ResetForPlayer(player)
		reply(player, "Quests reset", "success")
	else
		reply(player, "QuestService unavailable", "error")
	end
end

handlers["quest"] = function(player, args)
	local index = tonumber(args[1])
	if not index then reply(player, "Usage: /quest <number>", "error") return end
	local QS = Loader.QuestService
	if QS and QS:SetQuest(player, index) then
		reply(player, "Jumped to quest " .. tostring(math.floor(index)), "success")
	else
		reply(player, "QuestService unavailable", "error")
	end
end

handlers["questdone"] = function(player)
	local QS = Loader.QuestService
	if QS and QS:CompleteActive(player) then
		reply(player, "Active quest completed", "success")
	else
		reply(player, "No active quest to complete", "error")
	end
end

handlers["xp"] = function(player, args)
	local raw, amount = args[1], tonumber(args[2])
	if not raw or not amount then reply(player, "Usage: /xp <skill> <amount>", "error") return end
	local skill = raw:sub(1, 1):upper() .. raw:sub(2):lower()
	local SS = Loader.SkillService
	if SS and SS:AddXP(player, skill, amount) then
		reply(player, ("Added %d %s XP"):format(math.floor(amount), skill), "success")
	else
		reply(player, "Unknown skill or data not loaded", "error")
	end
end

handlers["day"] = function(player)
	local DS = Loader.DayService
	if DS then
		reply(player, "Now on day " .. tostring(DS:AdvanceDay(player)), "success")
	else
		reply(player, "DayService unavailable", "error")
	end
end

handlers["give"] = function(player, args)
	local itemId, count = args[1], tonumber(args[2] or "1")
	if not itemId or not Items[itemId] or not count then reply(player, "Usage: /give <itemId> [count]", "error") return end
	local Shop = Loader.ShopService
	if Shop and Shop:GiveItem(player, itemId, count) then
		reply(player, ("Gave %d %s"):format(math.floor(count), itemId), "success")
	else
		reply(player, "Couldn't give that", "error")
	end
end

handlers["restock"] = function(player)
	local Shop = Loader.ShopService
	if Shop then
		Shop:Restock(player)
		reply(player, "Shop restocked", "success")
	else
		reply(player, "ShopService unavailable", "error")
	end
end

-- Seeds the sim with logical stations so orders, cooking and dishes can be tested before placement exists.
local STARTER_LOT = { "CashRegister", "OrderStand", "RustyStove", "RustyFridge", "RustySink", "WoodenTable", "WoodenChair", "WoodenChair", "WoodenChair", "WoodenChair" }
local STARTER_LOT_SPACING = 8

handlers["starterlot"] = function(player)
	DataManager = DataManager or Loader.DataManager
	local profile = DataManager and DataManager:GetProfile(player)
	local data = profile and profile.Data
	if not data or type(data.Placed) ~= "table" then reply(player, "Data not loaded", "error") return end
	local existing = {}
	for _, entry in ipairs(data.Placed) do
		if type(entry) == "table" and type(entry.uid) == "string" then existing[entry.uid] = true end
	end
	local added = 0
	for index, itemId in ipairs(STARTER_LOT) do
		local uid = ("starter-%d"):format(index)
		if not existing[uid] then
			local x = (index - (#STARTER_LOT + 1) / 2) * STARTER_LOT_SPACING
			table.insert(data.Placed, { id = itemId, cf = { x, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1 }, uid = uid })
			GameEvents.ItemPlaced:Fire(player, itemId)
			added += 1
		end
	end
	local Placement = Loader.PlacementService
	if Placement then
		Placement:RestorePlaced(player)
	end
	reply(player, ("Starter lot: added %d stations in a row at the plot pivot"):format(added), "success")
end

handlers["resettutorial"] = function(player)
	local TS = Loader.TutorialService
	if TS and typeof(TS.ResetForPlayer) == "function" then
		TS:ResetForPlayer(player)
		reply(player, "Tutorial reset — replaying from step 1", "success")
	else
		reply(player, "TutorialService unavailable", "error")
	end
end

local function onChat(player: Player, message: string)
	if type(message) ~= "string" or message:sub(1, 1) ~= "/" then return end
	if not isAdmin(player) then return end

	local parts = {}
	for token in message:gmatch("%S+") do
		table.insert(parts, token)
	end
	local cmd = parts[1]:sub(2):lower()
	local args = {}
	for i = 2, #parts do
		table.insert(args, parts[i])
	end

	local handler = handlers[cmd]
	if handler then
		local ok, err = pcall(handler, player, args)
		if not ok then reply(player, "Command error: " .. tostring(err), "error") end
	end
end

function CommandService:Init()
	DataManager = Loader.DataManager
end

function CommandService:Start()
	-- Primary path: the client relays "/" chat over this packet (TextChatService).
	AdminCommandPacket.OnServerEvent:Connect(function(player, data)
		if typeof(data) == "table" and type(data.text) == "string" then
			onChat(player, data.text)
		end
	end)

	-- Fallback for legacy chat setups where Player.Chatted still fires.
	local function hook(player: Player)
		player.Chatted:Connect(function(message)
			onChat(player, message)
		end)
	end
	Players.PlayerAdded:Connect(hook)
	for _, player in ipairs(Players:GetPlayers()) do
		hook(player)
	end
end

return CommandService
