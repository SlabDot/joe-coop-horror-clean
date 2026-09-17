--!nonstrict
--[[
	Sfx — the authored use-sounds that live UNDER a StartingAnimationPoint.

	The Sound instances here ARE the shipped data (AttractionSfx reads them straight off
	the point), so everything in this module is either a read of that contract or a
	create/normalise that has to match it exactly. The only preview-only thing it owns is
	State.sfxSound: the single Studio playback used by the inspector's ▶ button.

	Layer 2: requires Const + State (+ Bus for status, which is layer 0).
--]]

local Const = require(script.Parent.Const)
local State = require(script.Parent.State)

local Sfx = {}

------------------------------------------------------------------------
-- Reading the point
------------------------------------------------------------------------
-- The primary sound, i.e. the one named exactly "UseSfx". nil when the name is free or
-- squatted on by a non-Sound.
function Sfx.of(pt)
	local s = pt and pt:FindFirstChild(Const.SFX_NAME)
	return (s and s:IsA("Sound")) and s or nil
end

-- A ride can carry SEVERAL use-sounds: UseSfx, UseSfx2, UseSfx3… (name starts with SFX_NAME).
-- The point's "SfxMode" attribute picks how AttractionSfx plays them: "Random" (default, one
-- at random per performer — karaoke variety) or "Sequence" (all in order, each at its Sound's
-- "SeqDelay" seconds — e.g. bowling rolling@0 then boom@2.5). Kept in sync with AttractionSfx.
function Sfx.listOf(pt)
	local out = {}
	if not pt then return out end
	for _, c in ipairs(pt:GetChildren()) do
		if c:IsA("Sound") and string.find(c.Name, Const.SFX_NAME, 1, true) == 1 then
			table.insert(out, c)
		end
	end
	table.sort(out, function(a, b) return a.Name < b.Name end)
	return out
end

function Sfx.modeOf(pt)
	local m = pt and pt:GetAttribute("SfxMode")
	return (m == "Sequence") and "Sequence" or "Random"
end

------------------------------------------------------------------------
-- Writing the point
------------------------------------------------------------------------
function Sfx.ensure(pt)
	local s = Sfx.of(pt)
	if s then return s end
	local old = pt:FindFirstChild(Const.SFX_NAME)
	if old then old:Destroy() end -- a non-Sound squatting on the name
	s = Instance.new("Sound")
	s.Name = Const.SFX_NAME
	s.Volume = Const.DEFAULT_VOLUME
	s.Looped = Const.DEFAULT_LOOPED
	s.Parent = pt
	return s
end

-- Create the next free-named use-sound (UseSfx, then UseSfx2, UseSfx3…) under the point.
function Sfx.add(pt)
	if not pt:FindFirstChild(Const.SFX_NAME) then return Sfx.ensure(pt) end
	local i = 2
	while pt:FindFirstChild(Const.SFX_NAME .. tostring(i)) do i += 1 end
	local s = Instance.new("Sound")
	s.Name = Const.SFX_NAME .. tostring(i)
	s.Volume = Const.DEFAULT_VOLUME
	s.Looped = Const.DEFAULT_LOOPED
	s.Parent = pt
	return s
end

-- Accept a bare number, rbxassetid://N, or a catalog URL.
function Sfx.normalizeId(text)
	local n = tostring(text or ""):match("(%d+)")
	if not n then return nil end
	return "rbxassetid://" .. n
end

------------------------------------------------------------------------
-- Studio preview playback
--
-- Exactly one sound previews at a time, and State.sfxSound is the handle to it. Never
-- leave a Sound playing: unstage, save and deactivate all route through stopPreview.
------------------------------------------------------------------------
function Sfx.stopPreview()
	if State.sfxSound then
		pcall(function() State.sfxSound:Stop() end)
		State.sfxSound = nil
	end
end

function Sfx.isPreviewing(snd)
	return snd ~= nil and State.sfxSound == snd
end

-- Starts `snd` as THE preview, stopping whatever was playing. false = no id set, or the
-- asset refused to play (bad id / not loaded).
function Sfx.play(snd)
	if not (snd and snd:IsA("Sound")) then return false end
	if snd.SoundId == "" then return false end
	Sfx.stopPreview()
	local ok = pcall(function() snd:Play() end)
	if not ok then return false end
	State.sfxSound = snd
	return true
end

-- Clip length in seconds, or nil while the asset is still loading. Studio only fills
-- TimeLength once the sound has actually streamed in, and 0 there means "unknown", not
-- "instant" — so the sequence view can tell "no answer yet" from a real duration instead
-- of drawing every unloaded sound as a zero-width bar.
function Sfx.duration(snd)
	if not (snd and snd:IsA("Sound")) then return nil end
	local ok, len = pcall(function() return snd.TimeLength end)
	if not ok or type(len) ~= "number" or len <= 0 then return nil end
	return len
end

return Sfx
