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
		/resettutorial              wipe tutorial progress & replay it from step 1
		/results [kind] [secs]      fake an end-of-round screen at yourself: caught (default),
		                            escaped, team, timeup, or "off" to close it early
		/spectate [off]             fake being caught mid-round, so the spectate camera and its
		                            strip come up over the other players in the server
		/hide [off]                 climb into the nearest hiding spot without being in a round
		/joedebug [on|off]          toggle Joe's debug overlay (also F7). Hidden in a live server
		                            while you are alive in a round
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
local RoundConfig = require(ReplicatedStorage.Shared.Config.RoundConfig)
local TimerKit = require(ReplicatedStorage.Shared.Util.TimerKit)

local NotifyPacket = Packet("Notify", Packet.Any)
-- Commands arrive over a packet because this game uses TextChatService, where
-- Player.Chatted does not fire server-side. A client controller relays "/" chat.
local AdminCommandPacket = Packet("AdminCommand", Packet.Any)
local RoundStatePacket = Packet("RoundState")
local RoundResultPacket = Packet("RoundResult")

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

local HELP = "Commands: /currency n, /setcurrency n, /resettutorial, /results [kind], /spectate [off], /joedebug [on|off], /reset [name|all] (alias /wipe)"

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

-- The end-of-round screen is fed by RoundResult plus the Ending phase of RoundState, so this
-- sends that pair to the CALLER only. A real round's next broadcast overwrites it, which is
-- what makes both of these safe to fire mid-match.
local RESULT_KINDS: { [string]: { outcome: string, status: string } } = {
	caught = { outcome = "Caught", status = "Caught" },
	escaped = { outcome = "Escaped", status = "Escaped" },
	team = { outcome = "Escaped", status = "Caught" },
	timeup = { outcome = "TimeUp", status = "Alive" },
}

local function sendPhase(player: Player, phase: string, duration: number, players: { any }?)
	RoundStatePacket:FireClient(player, {
		phase = phase,
		startedAt = TimerKit.Now(),
		duration = duration,
		matchId = -1,
		players = players or {},
	})
end

handlers["results"] = function(player, args)
	local kind = (args[1] or "caught"):lower()
	if kind == "off" then
		sendPhase(player, "Lobby", 0)
		reply(player, "Results screen closed", "success")
		return
	end

	local result = RESULT_KINDS[kind]
	if not result then
		reply(player, "Usage: /results [caught|escaped|team|timeup|off] [seconds]", "error")
		return
	end

	local seconds = tonumber(args[2]) or RoundConfig.Phases.Ending
	seconds = math.clamp(seconds, 1, 300)

	sendPhase(player, "Ending", seconds)
	RoundResultPacket:FireClient(player, {
		outcome = result.outcome,
		status = result.status,
		matchId = -1,
		secondsLeft = 0,
	})
	reply(player, ("Results: %s for %ds"):format(kind, seconds), "success")

	task.delay(seconds + 0.5, function()
		if player.Parent then
			sendPhase(player, "Lobby", 0)
		end
	end)
end

-- Previews the spectate flow without a round or a catch: tells one client it is dead while
-- everyone else is alive.
handlers["spectate"] = function(player, args)
	if (args[1] or ""):lower() == "off" then
		sendPhase(player, "Lobby", 0)
		reply(player, "Spectate off", "success")
		return
	end

	local players = { { userId = player.UserId, status = "Caught" } }
	for _, other in Players:GetPlayers() do
		if other ~= player then
			table.insert(players, { userId = other.UserId, status = "Alive" })
		end
	end
	if #players < 2 then
		reply(player, "Nobody else in this server to spectate", "error")
		return
	end

	sendPhase(player, "Active", RoundConfig.Phases.Active, players)
	reply(player, ("Spectating %d player(s) — /spectate off to stop"):format(#players - 1), "success")
end

handlers["joedebug"] = function(player, args)
	local JoeDebugService = Loader.JoeDebugService
	local mode = (args[1] or ""):lower()
	local enabled = if mode == "on" then true elseif mode == "off" then false else not JoeDebugService:IsViewing(player)
	JoeDebugService:SetEnabled(player, enabled)
	reply(player, if enabled then "Joe debug on" else "Joe debug off", "success")
end

-- Hiding is a round mechanic, and a round needs a house and a party; this reaches the same
-- service without one. Reach still applies: stand at the locker.
local HIDE_SEARCH_STUDS = 30

handlers["hide"] = function(player, args)
	local Hiding = Loader.HidingService
	if not Hiding then
		reply(player, "HidingService unavailable", "error")
		return
	end
	if (args[1] or ""):lower() == "off" then
		reply(player, if Hiding:Leave(player, "Command") then "Out" else "You are not hiding", "info")
		return
	end

	local character = player.Character
	local root = character and character:FindFirstChild("HumanoidRootPart")
	if not (root and root:IsA("BasePart")) then
		reply(player, "No character", "error")
		return
	end

	local spotId = Hiding:NearestSpot(root.Position, HIDE_SEARCH_STUDS)
	if not spotId then
		reply(player, "No hiding spot within " .. HIDE_SEARCH_STUDS .. " studs", "error")
		return
	end
	if Hiding:Enter(player, spotId, true) then
		reply(player, "Hidden in " .. spotId .. " — E to leave, Q to peek", "success")
	else
		reply(player, "Could not enter " .. spotId .. " (full, on cooldown, or out of reach)", "error")
	end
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

function CommandService:IsAdmin(player: Player): boolean
	return isAdmin(player)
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
