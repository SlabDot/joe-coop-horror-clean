--!strict
-- Where an item sits in a character's fist. The fist frame points the way the arm extends (forward
-- while the hold animation raises the arm), up being the back of the hand. An authored Attachment
-- named "Grip" inside the item wins: its LookVector is the way the item points out of the hand,
-- its UpVector the item's up.
-- Without one, the grip comes from the item's shape: a long item is held near one end pointing
-- forward, anything else sits upright just in front of the fist.

local GRIP_NAME = "Grip"
local HAND_ATTACHMENT = "RightGripAttachment"
local HAND_NAMES = { "RightHand", "Right Arm" }
local R6_ARM = "Right Arm"
-- An R6 arm's grip attachment faces out of the palm, a quarter turn from R15's along the arm.
local R6_TO_FIST = CFrame.Angles(math.rad(-90), 0, 0)
-- A side this many times longer than the next counts as the item's length.
local LONG_RATIO = 1.6
-- How far from the near end of a long item the fist closes, as a share of its length.
local LONG_GRIP_SHARE = 0.18
-- How far a compact item sinks into the fist, in studs. Centring it on the fist buried half of it
-- inside the hand.
local COMPACT_INSET = 0.12
-- Longest side, in studs, an item may have in the hand; bigger ones are scaled down to it. Long
-- tools may reach further than a sandwich.
local MAX_HELD_LONG = 3
local MAX_HELD_COMPACT = 1.6

local ItemGrip = {}

function ItemGrip.Hand(character: Model): BasePart?
	for _, name in HAND_NAMES do
		local hand = character:FindFirstChild(name)
		if hand and hand:IsA("BasePart") then
			return hand
		end
	end
	return nil
end

-- The fist: the hand's own grip attachment (what Roblox tools use), or the bottom of the hand.
function ItemGrip.HandFrame(hand: BasePart): CFrame
	local attachment = hand:FindFirstChild(HAND_ATTACHMENT)
	local frame = if attachment and attachment:IsA("Attachment")
		then attachment.WorldCFrame
		else hand.CFrame * CFrame.new(0, -hand.Size.Y / 2, 0)
	return if hand.Name == R6_ARM then frame * R6_TO_FIST else frame
end

type Axis = { length: number, direction: Vector3 }

-- The item's longest flat axis in pivot space, and whether it is long enough to be held by one end.
local function lengthOf(model: Model): (Axis, boolean, CFrame, Vector3)
	local box, size = model:GetBoundingBox()
	local local_ = model:GetPivot():ToObjectSpace(box)
	local axes: { Axis } = {
		{ length = size.X, direction = local_.RightVector },
		{ length = size.Z, direction = -local_.LookVector },
	}
	table.sort(axes, function(a, b)
		return a.length > b.length
	end)
	local long = axes[1]
	return long, long.length >= LONG_RATIO * math.max(axes[2].length, size.Y, 0.05), local_, size
end

-- The grip in the model's pivot space.
function ItemGrip.Offset(model: Model): CFrame
	local authored = model:FindFirstChild(GRIP_NAME, true)
	if authored and authored:IsA("Attachment") then
		return model:GetPivot():ToObjectSpace(authored.WorldCFrame)
	end

	local long, isLong, local_, size = lengthOf(model)
	local centre = local_.Position
	local up = local_.UpVector
	if isLong then
		local grip = centre - long.direction * long.length * (0.5 - LONG_GRIP_SHARE)
		return CFrame.lookAt(grip, grip + long.direction, up)
	end
	local look = local_.LookVector
	local grip = centre - look * math.max(size.Z / 2 - COMPACT_INSET, 0)
	return CFrame.lookAt(grip, grip + look, up)
end

-- Scales the model down to what fits in a hand and puts its grip on `fist`: LookVector the way
-- the item points, UpVector the item's up.
function ItemGrip.PlaceAt(model: Model, fist: CFrame)
	local _, size = model:GetBoundingBox()
	local longest = math.max(size.X, size.Y, size.Z)
	local _, isLong = lengthOf(model)
	local limit = if isLong then MAX_HELD_LONG else MAX_HELD_COMPACT
	if longest > limit then
		pcall(function()
			model:ScaleTo(model:GetScale() * limit / longest)
		end)
	end
	model:PivotTo(fist * ItemGrip.Offset(model):Inverse())
end

-- Places a model in the character's fist. Returns false when the character has no hand.
function ItemGrip.PlaceInHand(model: Model, character: Model): boolean
	local hand = ItemGrip.Hand(character)
	if not hand then
		return false
	end
	ItemGrip.PlaceAt(model, ItemGrip.HandFrame(hand))
	return true
end

return ItemGrip
