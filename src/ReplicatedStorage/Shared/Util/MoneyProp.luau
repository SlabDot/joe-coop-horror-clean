--!strict
--[[
	MoneyProp — the little cash prop that appears IN THE WORLD, in currency yellow.
	═══════════════════════════════════════════════════════════════════════════════
	Two systems spawn this prop and both used to reach for the raw asset themselves:

	  MoneyDropController  the pile that stacks on the plot's MoneyCollect pad
	  NpcOverhead          the burst that pops off a customer when they tip

	They now share this module, so the currency cannot be yellow in one place and
	green in the other — which is exactly what happened the first time round.

	WHY THE ART IS STRIPPED RATHER THAN TINTED
	──────────────────────────────────────────
	`Assets["Money Prop"].Robux` is authored as a US dollar: an RGB(24,255,88) part
	whose faces are covered by four Textures and five Decals of dollar-bill and
	hologram art. In a game whose currency is yellow, that reads wrong.

	Three approaches were tried in the world and looked at before settling:

	  1. Tint the part only          — the art draws OVER the part colour, so every
	                                   visible face stayed green and only the thin
	                                   edges went yellow.
	  2. Tint the Textures/Decals    — `Color3` MULTIPLIES the image, and the dollar
	                                   art is already green. Green x yellow is green.
	                                   The stack stayed green with yellow edges.
	  3. Retexture with the cash     — tiled on a 0.4-stud edge the Ui.Cash icon reads
	     icon (Ui.Cash)                as a green blob; stretched across the 2x1 top
	                                   face it smears. Neither survives the geometry.

	The props stack FLAT, so what a player actually sees is a wall of edges. A clean
	yellow slab is the shape that reads as a pile of currency, so the art comes off
	and the part is painted.

	`Get()` returns a template that has already been stripped and painted ONCE per
	session; callers clone it. Doing the strip per spawned prop would run a
	GetDescendants pass for every bill of every tip of every customer.
]]

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local MoneyProp = {}

-- THE yellow. Same value TapToEarnController calls "THE yellow", itself matched to
-- the Ui.Cash art — one currency colour across the HUD, the icons and the plot.
MoneyProp.Banana = Color3.fromRGB(255, 205, 40)
-- For solid masses of it (the pile bar): deep enough that loose props resting on top
-- still separate from the stack underneath.
MoneyProp.BananaDeep = Color3.fromRGB(240, 170, 25)

--[[
	Turn a cloned dollar into a yellow note, in place. Exposed for callers that
	already hold a part; most should use `Get()` and clone.
]]
function MoneyProp.Paint(part: BasePart)
	for _, d in ipairs(part:GetDescendants()) do
		if d:IsA("Texture") or d:IsA("Decal") then
			d:Destroy()
		end
	end
	part.Color = MoneyProp.Banana
	-- SmoothPlastic: the authored Plastic sheen read as glossy paper, which is a
	-- dollar-bill cue rather than a fruit one.
	part.Material = Enum.Material.SmoothPlastic
end

local cached: BasePart? = nil

--[[
	The painted template. Nil when the asset is missing — callers must handle that
	(the prop is authored art, not built here, so a place edit can remove it).

	The returned part is PARENTED NOWHERE and must not be mutated: it is the shared
	master every caller clones from.
]]
function MoneyProp.Get(): BasePart?
	if cached and cached.Parent == nil then return cached end

	local assets = ReplicatedStorage:FindFirstChild("Assets")
	local folder = assets and assets:FindFirstChild("Money Prop")
	local source = folder and folder:FindFirstChild("Robux")
	if not (source and source:IsA("BasePart")) then
		warn("[MoneyProp] Assets['Money Prop'].Robux not found — no cash props will spawn")
		return nil
	end

	local template = (source :: BasePart):Clone()
	MoneyProp.Paint(template)
	template.Anchored = true
	template.CanCollide = false
	template.CanQuery = false
	template.CanTouch = false
	cached = template
	return template
end

return MoneyProp
