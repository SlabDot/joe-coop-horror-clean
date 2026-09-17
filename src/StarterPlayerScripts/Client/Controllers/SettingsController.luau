--!strict
--[[
	SettingsController (client) — ported onto the ModuleLoader framework (NOT Knit).
	-------------------------------------------------------------------------
	Drives PlayerGui.Settings.Frame.Content.ScrollingFrame, which holds one row per
	setting:
		MUSIC / SFX   each a Frame with "ON" and "OFF" GuiButtons

	The panel is OPTIONAL by design: the state is applied locally first, so a place
	without the panel still honours the player's saved settings and simply offers
	no toggle UI.

	State source of truth is the replicated PlayerData.Settings.* BoolValues:
		* TRUE  -> ON visible, OFF hidden
		* FALSE -> OFF visible, ON hidden
	Clicking either button fires "ToggleSetting" { setting, value } to the server,
	which flips the value and mirrors it back (updating the UI via the listeners).

	Best-effort local application: when Music is OFF we mute SoundService
	(RespectFilteringEnabled aside, this just sets SoundService.Volume / a
	muted group fallback) so the setting has an immediate audible effect even if
	the BGMusic controller isn't reading it.
--]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local SoundService = game:GetService("SoundService")

require(ReplicatedStorage.Shared.PacketSync)
local Packet = require(ReplicatedStorage.Packages.Packet)
local ClientReady = require(ReplicatedStorage.Shared.Util.ClientReady)
local UIKit = require(ReplicatedStorage.Shared.Util.UIKit)
local UIAnim = require(script.Parent:WaitForChild("UIAnim"))
local ToggleSettingPacket = Packet("ToggleSetting", Packet.Any)

local player = Players.LocalPlayer

local SettingsController = {}

-- ── Helpers ──────────────────────────────────────────────────────────────────

local function rfind(root: Instance?, name: string): Instance?
	if not root then return nil end
	return root:FindFirstChild(name, true)
end

--[[
	Show the ON or the OFF face of a settings row.

	The incoming face POPS in rather than simply appearing. A toggle is the one
	control whose entire job is to confirm that the tap registered, and an instant
	`.Visible` swap between two same-sized buttons gives the eye nothing to catch —
	players tap settings twice because they can't tell the first one landed.

	`initial` suppresses the pop for the first paint (wiring the row up to saved data
	is not a state CHANGE, and animating it would make the panel flinch on open).
]]
local function updateRowVisibility(row: Instance?, value: boolean, initial: boolean?)
	if not row then return end
	local onBtn = row:FindFirstChild("ON")
	local offBtn = row:FindFirstChild("OFF")

	local function face(btn: Instance?, shown: boolean)
		if not (btn and btn:IsA("GuiObject")) then return end
		local was = btn.Visible
		btn.Visible = shown
		if shown and not was and not initial then
			UIAnim.Pulse(btn, 1.18)
		end
	end

	face(onBtn, value)
	face(offBtn, not value)
end

-- Best-effort local application of a setting (purely cosmetic / UX).
local function applyLocal(key: string, value: boolean)
	if key == "Music" then
		-- Mute/unmute the default Music sound group if present, else fall back
		-- to a global volume nudge. This is best-effort only.
		local ok = pcall(function()
			local group = SoundService:FindFirstChild("Music")
			if group and group:IsA("SoundGroup") then
				group.Volume = value and 1 or 0
			end
		end)
		if not ok then
			-- ignore; nothing else safe to do generically
		end
	end
	-- SFX is consumed by SFXController/EffectController reading PlayerData; no
	-- generic local mute is safe to apply here.
end

-- ── Lifecycle ────────────────────────────────────────────────────────────────

function SettingsController:Init() end

function SettingsController:Start()
	local playerGui = player:WaitForChild("PlayerGui", 30)
	if not playerGui then
		warn("[SettingsController] PlayerGui not found")
		return
	end

	-- Wait for the replicated data tree so we can reflect / apply state even
	-- when there's no panel. Event-driven, no 30s give-up (slow loads bind late).
	local playerData = ClientReady.GetPlayerData()
	local settingsData = playerData and playerData:FindFirstChild("Settings")
	local musicValue = settingsData and settingsData:FindFirstChild("Music")
	local sfxValue = settingsData and settingsData:FindFirstChild("SFX")

	-- Apply current state locally (best-effort) regardless of UI.
	if musicValue and musicValue:IsA("BoolValue") then
		applyLocal("Music", musicValue.Value)
		musicValue:GetPropertyChangedSignal("Value"):Connect(function()
			applyLocal("Music", musicValue.Value)
		end)
	end
	if sfxValue and sfxValue:IsA("BoolValue") then
		applyLocal("SFX", sfxValue.Value)
		sfxValue:GetPropertyChangedSignal("Value"):Connect(function()
			applyLocal("SFX", sfxValue.Value)
		end)
	end

	-- The Settings panel is its own ScreenGui with the standard kit shell. It is
	-- still OPTIONAL: everything above already applied the state locally, so a
	-- place without the panel runs headless rather than erroring.
	local panel = UIKit.Panel(playerGui, "Settings", 30)
	local settingsFrame = panel and panel.Content
	if not settingsFrame then
		warn("[SettingsController] No Settings panel in this UI — running headless (state applied locally, no toggle UI).")
		return
	end

	local musicRow = rfind(settingsFrame, "MUSIC") or rfind(settingsFrame, "Music")
	local sfxRow = rfind(settingsFrame, "SFX") or rfind(settingsFrame, "Sfx")
	if not musicRow and not sfxRow then
		warn("[SettingsController] Settings panel found but no MUSIC/SFX rows — nothing to wire.")
		return
	end

	-- Reflect current state in the panel.
	if musicRow and musicValue and musicValue:IsA("BoolValue") then
		updateRowVisibility(musicRow, musicValue.Value, true)
		musicValue:GetPropertyChangedSignal("Value"):Connect(function()
			updateRowVisibility(musicRow, musicValue.Value)
		end)
	end
	if sfxRow and sfxValue and sfxValue:IsA("BoolValue") then
		updateRowVisibility(sfxRow, sfxValue.Value, true)
		sfxValue:GetPropertyChangedSignal("Value"):Connect(function()
			updateRowVisibility(sfxRow, sfxValue.Value)
		end)
	end

	-- Wire ON/OFF buttons. In this UI the ON and OFF buttons are STACKED (same
	-- position/size) and only one is shown at a time via updateRowVisibility:
	-- ON is visible while the setting is ON, OFF while it's OFF. So whichever
	-- button the player can actually click is the *current* state, and clicking
	-- it must FLIP to the opposite. We therefore fire a plain toggle (no explicit
	-- value) and let the server flip the current boolean. Sending value=true from
	-- the (already-ON) ON button was a no-op the server rejected — that's why the
	-- toggles appeared dead.
	local function wireRow(row: Instance?, key: string, valueObj: Instance?)
		if not row then return end
		local onBtn = row:FindFirstChild("ON")
		local offBtn = row:FindFirstChild("OFF")
		local function toggle()
			ToggleSettingPacket:Fire({ setting = key })
		end
		if onBtn and onBtn:IsA("GuiButton") then
			onBtn.Activated:Connect(toggle)
		end
		if offBtn and offBtn:IsA("GuiButton") then
			offBtn.Activated:Connect(toggle)
		end
	end

	wireRow(musicRow, "Music", musicValue)
	wireRow(sfxRow, "SFX", sfxValue)
end

return SettingsController
