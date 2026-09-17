--!nonstrict
--[[
	Const — every magic string / number the plugin bakes into the place.

	These values are NOT free to retune. The attribute names below are read back by
	shipped runtime code (AttractionService, AttractionUseController, NpcUse,
	AttractionSfx) and by attractions that were authored with the previous version of
	this plugin, so renaming one silently orphans authored data. Layer 0: requires
	nothing.
--]]

local Const = {}

-- Where the preview scaffolding lives. Nothing under here is ever saved back.
Const.STAGE_NAME = "__AttractionPreview"

-- THE performer record: an Attachment on the source model carrying AnimName/AnimId/
-- RigScale/StandRel/FinishRel/Cam*/SfxMode plus its UseSfx Sounds.
Const.START_NAME = "StartingAnimationPoint"

Const.SFX_NAME = "UseSfx" -- keep in sync with AttractionSfx.SoundName

-- Link attributes. LOAD stamps PTID_ATTR onto the SOURCE point so SAVE can pair
-- staged<->source by identity rather than by name or descendant order (attachment
-- names all collide). The rest live on staged-only scaffolding.
Const.PTID_ATTR     = "__PreviewPtId"     -- staged StartingAnimationPoint <-> source
Const.RIGPAIR_ATTR  = "__PreviewRigPair"  -- staged preview rig -> its point's PTID
Const.PREVIEW_TAG   = "__PreviewRig"      -- staged-only scaffolding, never saved
Const.FINID_ATTR    = "__PreviewFinId"    -- staged finish marker -> its point's PTID
Const.CAMID_ATTR    = "__PreviewCamId"    -- staged camera-position marker -> its point's PTID
Const.PROMPTMARK    = "__PreviewPrompt"   -- staged use-prompt marker (per attraction)
Const.PROMPTID_ATTR = "__PreviewPromptId" -- staged prompt marker <-> source UsePromptPoint
Const.BOUNDPT_ATTR  = "__PreviewBoundPt"  -- staged prompt marker -> the point PTID it launches (nil = shared)

-- Defaults applied to a freshly created UseSfx Sound.
Const.DEFAULT_VOLUME = 0.5
Const.DEFAULT_LOOPED = true

-- Seconds of hold at the end of a clip before the preview re-loops, so the author can
-- actually read the final pose instead of it snapping away.
Const.END_HOLD = 0.9

-- Foot-clearance verdict thresholds, in studs, measured from the performer's feet to
-- the point they're authored against.
Const.FLOOR_TOL = 0.08 -- within this of the point reads as "on the deck"
Const.HIGH_TOL  = 1.5  -- feet this far above the point reads as "too high / floating"

-- Config id -> model name, for the attractions whose Assets model name matches neither
-- the DisplayName nor the RigName. Only the ones fuzzy matching gets wrong belong here.
Const.MODEL_OVERRIDES = {
	ClawMachine         = "Claw Machine Corner",
	WhackAMole          = "Whack-A-Mole Machine1",
	PizzaAndBurgerStand = "Pizza Stand",
	BungeeJump          = "Sky Deck Bungee Jump",
	AbyssDropWaterslide = "Abyss Drop WaterSlide",
	BowlingAlley        = "Bowling Alley",
}

-- New in the rewrite: context scaffolding, so the attraction can be previewed sitting
-- on something instead of floating in a void. Both live under the stage folder.
Const.GROUND_NAME = "__PreviewGround"
Const.GIZMO_NAME  = "__Gizmos"

-- Where Stage.load parks the staged clone, and therefore the ZERO POINT for the whole-model
-- transform: how far the author has moved the model this session is measured against this,
-- so Stage and ModelTransform must agree on it exactly. Its rotation is identity on purpose
-- — that is what lets the staged pivot's rotation BE the author's rotation delta with no
-- separate baseline to store.
Const.STAGE_ORIGIN = CFrame.new(0, 12, -200)

return Const
