--!nonstrict
--[[
	Assets — pure resolution over ReplicatedStorage.

	Answers "where does this attraction's model / animation folder / rig live?" and
	nothing else: no stage, no State, no UI. Every lookup is defensive (FindFirstChild,
	pcall'd require) because the plugin has to survive being opened in a place where
	the Assets tree isn't there yet.

	Layer 1: requires Const only.
--]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Const = require(script.Parent.Const)

local Assets = {}

------------------------------------------------------------------------
-- Roots
------------------------------------------------------------------------
function Assets.getConfig()
	local m = ReplicatedStorage:FindFirstChild("Config")
	m = m and m:FindFirstChild("AttractionsConfig")
	if not m then return nil end
	-- pcall: a config with a syntax error must degrade to "no attractions", not kill
	-- the plugin on load.
	local ok, cfg = pcall(require, m)
	return ok and cfg or nil
end

function Assets.assetsRoot()
	local a = ReplicatedStorage:FindFirstChild("Assets")
	return a and a:FindFirstChild("Attractions")
end

function Assets.animRoot()
	local a = ReplicatedStorage:FindFirstChild("Assets")
	return a and a:FindFirstChild("NpcAttractionAnimations")
end

function Assets.rigsRoot()
	local a = ReplicatedStorage:FindFirstChild("Assets")
	return a and a:FindFirstChild("AttractionRigs")
end

------------------------------------------------------------------------
-- Clip -> rig
------------------------------------------------------------------------
-- The AttractionRigs model name for a CLIP name, or nil if that clip has no rig.
--
-- Clip names do NOT equal rig names — measured against the live place: 0 of 54 clips
-- match a rig exactly. Rigs are "<AttractionName>_<ClipName>" (clip "TableFootball1" ->
-- rig "FootballTableRow_TableFootball1"), which resolves 46 of them by suffix. The
-- remaining 8 are alternate clips (TableFootball2, AnotherDance, …) that genuinely have
-- no rig of their own — nil is the correct answer there, not a failure.
--
-- The prefix is NOT reliably the clip's rarity folder ("Skeeball Alley1" -> rig
-- "SkeeballAlley_ThrowMachine"), so don't try to rebuild the name — only match on it.
function Assets.rigNameForClip(clipName)
	if not clipName or clipName == "" then return nil end
	local store = Assets.rigsRoot()
	if not store then return nil end
	local exact = store:FindFirstChild(clipName)
	if exact then return exact.Name end
	local tail = "_" .. clipName
	for _, r in ipairs(store:GetChildren()) do
		if #r.Name > #tail and r.Name:sub(-#tail) == tail then return r.Name end
	end
	return nil
end

-- Every rig the author can pick from, sorted for a stable picker order.
function Assets.rigNames()
	local out = {}
	local store = Assets.rigsRoot()
	if not store then return out end
	for _, c in ipairs(store:GetChildren()) do
		if c:IsA("Model") then table.insert(out, c.Name) end
	end
	table.sort(out)
	return out
end

------------------------------------------------------------------------
-- Config id -> instances
------------------------------------------------------------------------
-- Config ids and Assets model names drifted apart years ago, so this tries every name
-- the id could plausibly be under, exact matches first across ALL candidates before
-- falling back to substring matching in either direction. Models win over BaseParts:
-- a few attractions are a single part, but where both exist the Model is the one that
-- carries the points.
function Assets.findModel(cfg, id)
	local root = Assets.assetsRoot()
	if not root then return nil end
	local data = cfg.Attractions[id]
	local candidates = {}
	if Const.MODEL_OVERRIDES[id] then table.insert(candidates, Const.MODEL_OVERRIDES[id]) end
	if cfg.AnimationFolders and cfg.AnimationFolders[id] then table.insert(candidates, cfg.AnimationFolders[id]) end
	if data then
		table.insert(candidates, tostring(data.DisplayName))
		table.insert(candidates, tostring(data.RigName))
	end
	local descendants = root:GetDescendants()
	local function search(pred)
		for _, name in ipairs(candidates) do
			for _, d in ipairs(descendants) do
				if pred(d) and d.Name == name then return d end
			end
		end
		for _, name in ipairs(candidates) do
			local low = string.lower(name)
			for _, d in ipairs(descendants) do
				if pred(d) then
					local dl = string.lower(d.Name)
					if string.find(dl, low, 1, true) or string.find(low, dl, 1, true) then return d end
				end
			end
		end
		return nil
	end
	return search(function(d) return d:IsA("Model") end)
		or search(function(d) return d:IsA("BasePart") end)
end

-- Animation folders are nested one level under a rarity folder, and the folder name is
-- the DisplayName (or the explicit AnimationFolders override), never the id.
function Assets.findAnimFolder(cfg, id)
	local root = Assets.animRoot()
	if not root then return nil end
	local data = cfg.Attractions[id]
	local key = (cfg.AnimationFolders and cfg.AnimationFolders[id]) or (data and tostring(data.DisplayName))
	if not key then return nil end
	for _, r in ipairs(root:GetChildren()) do
		local f = r:FindFirstChild(key)
		if f then return f end
	end
	return nil
end

------------------------------------------------------------------------
-- Clips
------------------------------------------------------------------------
-- {name=, id=} clips in a folder.
function Assets.clipsIn(folder)
	local out = {}
	if not folder then return out end
	for _, c in ipairs(folder:GetDescendants()) do
		if c:IsA("Animation") and c.AnimationId ~= "" then
			table.insert(out, { name = c.Name, id = c.AnimationId })
		end
	end
	return out
end

-- Every clip across all folders: {label="Folder / Clip", name=, id=}.
function Assets.allClips()
	local out = {}
	local root = Assets.animRoot()
	if not root then return out end
	for _, rarity in ipairs(root:GetChildren()) do
		for _, folder in ipairs(rarity:GetChildren()) do
			for _, c in ipairs(folder:GetDescendants()) do
				if c:IsA("Animation") and c.AnimationId ~= "" then
					table.insert(out, { label = folder.Name .. " / " .. c.Name, name = c.Name, id = c.AnimationId })
				end
			end
		end
	end
	table.sort(out, function(a, b) return a.label < b.label end)
	return out
end

------------------------------------------------------------------------
-- Attraction ordering
------------------------------------------------------------------------
-- cfg.Attractions is a dictionary, so the list would otherwise shuffle between opens.
-- Sorted the way the shop shows them (rarity order, then tier, then id) so the plugin
-- list matches what the author sees in game.
function Assets.orderedList(cfg)
	local out = {}
	for id, data in pairs(cfg.Attractions) do table.insert(out, { id = id, data = data }) end
	table.sort(out, function(a, b)
		local ra = (cfg.Rarities[a.data.Rarity] and cfg.Rarities[a.data.Rarity].Order) or 99
		local rb = (cfg.Rarities[b.data.Rarity] and cfg.Rarities[b.data.Rarity].Order) or 99
		if ra ~= rb then return ra < rb end
		local ta, tb = a.data.TierIndex or 0, b.data.TierIndex or 0
		if ta ~= tb then return ta < tb end
		return a.id < b.id
	end)
	return out
end

------------------------------------------------------------------------
-- Cross-attraction performer index (for "Copy from…")
------------------------------------------------------------------------
-- Assets.Attractions is grouped by rarity ("Starter Attractions" etc.), so the model
-- an author would name is the one directly under the group, not the topmost.
function Assets.attractionNameFor(pt)
	local root = Assets.assetsRoot()
	local chain = {}
	local p = pt.Parent
	while p and p ~= root and p ~= game do
		if p:IsA("Model") then table.insert(chain, p) end
		p = p.Parent
	end
	if #chain == 0 then return pt.Parent and pt.Parent.Name or "?" end
	local m = (#chain >= 2) and chain[#chain - 1] or chain[#chain]
	return m.Name
end

-- Every authored performer in the place, so one can be pulled onto another attraction.
-- excludePid drops the point being edited from its own "copy from" list.
function Assets.authoredPerformers(excludePid)
	local out = {}
	local root = Assets.assetsRoot()
	if not root then return out end
	for _, d in ipairs(root:GetDescendants()) do
		if d:IsA("Attachment") and d.Name == Const.START_NAME and d:GetAttribute("AnimName") ~= nil then
			if not (excludePid and d:GetAttribute(Const.PTID_ATTR) == excludePid) then
				table.insert(out, { pt = d, label = Assets.attractionNameFor(d) .. " — " .. tostring(d:GetAttribute("AnimName")) })
			end
		end
	end
	table.sort(out, function(a, b) return a.label < b.label end)
	return out
end

return Assets
