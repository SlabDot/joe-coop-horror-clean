--!strict
--[[
	Lets the player walk over low steps instead of stopping dead against them.

	A Roblox humanoid only clears what fits under its root part, so a kerb, a doorway sill
	or a low ledge holds the player in place with nothing on screen to say why. The step
	geometry lives in Shared/Util/StepAssist so NPCs can share it.

	Stuck is: input held (MoveDirection non-zero) but barely moving, on the ground, for two
	samples in a row. It then probes along the direction the player is PUSHING (not facing —
	sliding along a wall is the common case) and lifts the root onto the ledge if there is
	room to stand.

	Deliberately not a HipHeight change: raising HipHeight clears the same kerbs but floats
	the character for the whole session and changes how every animation sits on the ground.
--]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local GameConfig = require(ReplicatedStorage.Shared.Config.GameConfig)
local StepAssist = require(ReplicatedStorage.Shared.Util.StepAssist)

local StepAssistController = {}

local MOVE = GameConfig.Movement or {}
local STEP_MAX = tonumber(MOVE.PlayerStepHeight) or 4

local SAMPLE = 0.12         -- how often the wedge test runs (s) — it is only rays
local STALL_SPEED = 3.5     -- horizontal studs/s below which "holding W" counts as stuck
local STALL_SAMPLES = 2     -- consecutive stalled samples before a step (kills false hits
                            -- at the start of a walk, and while turning on the spot)
local COOLDOWN = 0.2        -- min seconds between two steps, so a staircase is climbed a
                            -- step at a time rather than in one teleport up the flight

-- States where a step makes sense. Jumping/freefalling into a ledge is the physics
-- engine's business, and stepping mid-air would read as a glitch.
local GROUNDED = {
	[Enum.HumanoidStateType.Running] = true,
	[Enum.HumanoidStateType.RunningNoPhysics] = true,
	[Enum.HumanoidStateType.Landed] = true,
}

local player = Players.LocalPlayer

function StepAssistController:Init() end

function StepAssistController:Start()
	local stalled = 0
	local lastStep = 0
	local acc = 0

	RunService.Heartbeat:Connect(function(dt)
		acc += dt
		if acc < SAMPLE then return end
		acc = 0

		local character = player.Character
		if not character or not character.Parent then stalled = 0 return end
		local humanoid = character:FindFirstChildOfClass("Humanoid")
		local root = humanoid and humanoid.RootPart
		if not (humanoid and root) then stalled = 0 return end
		if humanoid.Health <= 0 or humanoid.Sit then stalled = 0 return end
		if not GROUNDED[humanoid:GetState()] then stalled = 0 return end

		local push = humanoid.MoveDirection
		if push.Magnitude < 0.1 then stalled = 0 return end -- not trying to go anywhere

		local v = root.AssemblyLinearVelocity
		local speed = math.sqrt(v.X * v.X + v.Z * v.Z)
		if speed >= STALL_SPEED then stalled = 0 return end

		stalled += 1
		if stalled < STALL_SAMPLES then return end
		if os.clock() - lastStep < COOLDOWN then return end

		-- The character MUST be excluded: unlike an NPC rig (all CanQuery=false), the
		-- player's own legs are solid to a raycast and would be read as the ledge.
		local offset = StepAssist.solve(root, humanoid.HipHeight, push, STEP_MAX, { character })
		if not offset then return end
		root.CFrame = root.CFrame + offset
		-- Keep the horizontal run, drop the vertical: carrying the upward shove into the
		-- next frame launches the player off the top of the step.
		root.AssemblyLinearVelocity = Vector3.new(v.X, 0, v.Z)
		lastStep = os.clock()
		stalled = 0
	end)
end

return StepAssistController
