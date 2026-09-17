--!nonstrict
--[[
	State — the single shared mutable table.

	A singleton, not a class: there is exactly one dock widget, one staged attraction and
	one playback head, so passing a context object around every layer would be ceremony.
	Every field is declared here (even the nil ones) so the shape is readable in one
	place and nobody has to grep for the moment a field springs into existence.

	Layer 1. Deliberately holds no constants — those live in Const — so this module has
	no requires of its own.
--]]

local State = {}

------------------------------------------------------------------------
-- Config / attraction selection
------------------------------------------------------------------------
State.cfg   = nil -- the required AttractionsConfig, or nil if it couldn't be resolved
State.list  = {}  -- Assets.orderedList(cfg) -> {{id=, data=}}
State.index = 1   -- 1-based cursor into State.list

------------------------------------------------------------------------
-- The stage
------------------------------------------------------------------------
State.stagedModel = nil -- the working clone under Workspace.__AttractionPreview
State.sourceModel = nil -- the model in ReplicatedStorage that SAVE writes back to

------------------------------------------------------------------------
-- Playback
------------------------------------------------------------------------
State.tracks     = {}   -- AnimationTracks currently being hand-stepped
State.performers = {}   -- the staged points those tracks belong to
State.stepConn   = nil  -- the Heartbeat connection doing StepAnimations
State.loop       = false
State.speed      = 1    -- 0.1 .. 3
State.scrub      = nil  -- 0..1 seek position while scrubbing; nil = not scrubbing
State.soloPt     = nil  -- when set, only this performer plays

------------------------------------------------------------------------
-- Gizmos (facing arrows)
------------------------------------------------------------------------
State.gizmos    = true
State.gizmoConn = nil
State.gizmoList = {}

------------------------------------------------------------------------
-- Sound preview
------------------------------------------------------------------------
State.sfxSound = nil -- the Studio preview playback, if any

------------------------------------------------------------------------
-- Clipboard
------------------------------------------------------------------------
-- Cross-attraction performer clipboard: rig/anim/scale/sfx grabbed by "Copy", pasted
-- as a NEW performer onto any attraction. Deliberately survives attraction switches
-- and stage clears (it's the whole point — copy on one ride, paste on another), so
-- nothing but an explicit Copy ever writes it. Pose is never copied.
State.clipboard = nil

------------------------------------------------------------------------
-- Numeric editing
------------------------------------------------------------------------
State.step    = 0.25 -- nudge step, studs
State.rotStep = 15   -- rotate step, degrees

------------------------------------------------------------------------
-- Placement / context scaffolding
------------------------------------------------------------------------
State.ground    = nil -- the deck plane under the model, if enabled
State.backdrop  = nil -- "Deck" | "Grid" (nil = none) — author's INTENT, survives Stage.load
State.orbitConn = nil -- the auto-orbit camera connection

-- Intent flags for the rest of the scaffolding, same contract as backdrop: the PIECES die
-- with every Stage.load/clear, but these survive it, and Placement.reapply() rebuilds the
-- pieces from them — so ground/footprint/scale-ref follow the author from ride to ride.
State.previewGround    = nil
State.previewFootprint = nil
State.previewScaleRef  = nil

return State
