--!strict
--[[
	CommandService (server) — chat-driven TEST/ADMIN commands, ModuleLoader.
	Lets an authorised player type chat commands to set up test scenarios.
	Authorisation comes from GameConfig.Admins: anyone in Studio (AllowInStudio) or
	a listed UserId/Name in a live server.

	Commands (prefix "/"; self-targeted):
		/help                       list commands
		/currency <n>               add n currency
		/setcurrency <n>            set currency to exactly n
		/skipdaily                  clear the daily-reward cooldown (next day claimable)
		/resetdaily                 reset the daily-reward streak to Day 1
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
local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)

local NotifyPacket = Packet("Notify", Packet.Any)
-- Commands arrive over a packet because this game uses TextChatService, where
-- Player.Chatted does not fire server-side. A client controller relays "/" chat.
local AdminCommandPacket = Packet("AdminCommand", Packet.Any)

local ADMINS = GameConfig.Admins or {}

local CommandService = {}

local DataManager: any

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

local HELP = "Commands: /currency n, /setcurrency n, /skipdaily, /resetdaily, /resettutorial, /reset [name|all] (alias /wipe)"

local handlers: { [string]: (player: Player, args: { string }) -> () } = {}

handlers["help"] = function(player)
	reply(player, HELP)
end

handlers["currency"] = function(player, args)
	local n = tonumber(args[1])
	if not n then reply(player, "Usage: /currency <number>", "error") return end
	local Currency = Loader.CurrencyService
	if not Currency then reply(player, "CurrencyService unavailable", "error") return end
	Currency:Grant(player, "Currency", math.floor(n), "Admin")
	-- Economy analytics: admin-granted currency. Logged on PURPOSE — this is money entering
	-- the economy from nowhere, and if a dev account's /currency is invisible it silently
	-- pollutes every average built from this data. Its own sku so it can be excluded.
	do
		local Analytics = Loader.AnalyticsService
		if Analytics then
			pcall(function() Analytics:LogCurrencySource(player, math.floor(n), "Admin") end)
		end
	end
	reply(player, "Added " .. tostring(math.floor(n)), "success")
end

handlers["setcurrency"] = function(player, args)
	local n = tonumber(args[1])
	if not n then reply(player, "Usage: /setcurrency <number>", "error") return end
	DataManager = DataManager or Loader.DataManager
	if DataManager then DataManager:SetValue(player, "Currency", math.floor(n)) end
	reply(player, "Currency set to " .. tostring(math.floor(n)), "success")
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
	mirror, the HUD, cached snapshots). Rejoining re-runs the whole join path off
	the defaults, which is the state you actually want to test.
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
