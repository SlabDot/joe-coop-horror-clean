# Technology

What this repo uses, which problem each part solved, and where to look. The code excerpts are copied from this repo. `JoeAI/...` is in `src/ServerStorage/Modules`, names that end in `Service.luau` are in `src/ServerScriptService/Server/Services`.

## Senses: a meter instead of a flag

**Problem.** An enemy that knows "seen" or "not seen" is unfair. The player gets no time to react.

**Approach.** Joe has a confidence from 0 to 1 for every player. Three points of the body are tested with a [raycast](https://create.roblox.com/docs/reference/engine/classes/WorldRoot), so half a body behind a table counts less. Distance, stance, light and the player's class change how fast the meter fills. `Sight.UpdateSightRecord` in `JoeAI/Perception/Sight.luau`:

```lua
if fraction > 0 then
	local signal = fraction * getDistanceMultiplier(distance, self.profile.VisionRange)
	if not locked then
		signal *= TargetModifiers.Signal(snapshot.player) * TargetModifiers.Exposure(snapshot.player)
		if now < self.onEdgeUntil then
			signal *= Config.OnEdgeSightMul
		end
	end
	record.confidence = math.clamp(
		record.confidence + scanDelta / self.profile.SightConfirmationDuration * signal,
		0,
		1
	)
```

The server sends each player only their own value, and the client draws it (`JoeAwarenessController.luau`). A changed client therefore cannot read what Joe knows about the others.

**Hearing.** Every noise has a loudness, a reach and an age, and Joe goes to the one with the best score (`src/ReplicatedStorage/Shared/Util/StimulusKit.luau`). Walls are not traced with rays. `wallMul` in `JoeService.luau` counts the rooms between the noise and Joe in the room graph:

```lua
local noiseRoom = HouseService:RoomAt(position)
local joeRoom = HouseService:RoomAt(joeAt)
local hops = noiseRoom and joeRoom and RoomGraph.Hops(noiseRoom, joeRoom)
if not hops or hops <= 1 then
	return 1
end
return JoeConfig.HearingPerWallMul ^ (hops - 1)
```

**Limits.** Every room of the current map has the same light level, so hiding in the dark does not help yet.

## PathfindingService with an A* search behind it

**Problem.** [PathfindingService](https://create.roblox.com/docs/reference/engine/classes/PathfindingService) works on a simplified map. Thin fences can be missing in it, and points can lie inside a slope. Joe then walks against things in the middle of a chase.

**Approach.** `JoeAI/Navigation/PathPlanner.luau` moves every waypoint onto the real floor and tests each step with the size of Joe's body before he walks. If he gets stuck anyway, `JoeAI/Navigation/DetourPlanner.luau` puts rings of points around him and around the goal, links them into a graph and searches it with A*. A connection is only tested when the search reaches it, because the tests are the expensive part. The search also gives way to the rest of the server every few milliseconds:

```lua
if now - slice >= SLICE_DURATION then
	task.wait()
	slice = os.clock()
	if slice >= deadline then
		expired = true
		return false
	end
	return isActive(originalCheck)
end
```

If the goal cannot be reached, Joe gets the way to the nearest point that can.

**Limits.** The search stops after 96 points, 320 tests or half a second (`PathDetour...` in `JoeAI/Config.luau`).

## A Studio plugin that reads the house

**Problem.** Joe's routine, his hearing and the stages need to know the rooms and how they connect. Drawing 37 rooms by hand is slow, and wrong after every change of the map.

**Approach.** `src/ServerStorage/Tools/RoomGraphBuilder` is a [plugin](https://create.roblox.com/docs/reference/engine/classes/Plugin) with a window in Studio. `Corridors.luau` starts at doors and route points and floods the walkable floor in cells of 2 studs. `toRects` then joins the cells to as few boxes as possible, first to the right, then row by row:

```lua
for _, cell in cells do
	if free(cell.x, cell.z) then
		local x1 = cell.x
		while free(x1 + 1, cell.z) do
			x1 += 1
		end
		local z1 = cell.z
		while true do
			local fullRow = true
			for x = cell.x, x1 do
				if not free(x, z1 + 1) then
					fullRow = false
					break
				end
			end
```

`Doors.luau` links rooms through their doors, `Validate.luau` lists problems, and `Export.luau` writes the result as the module `src/ReplicatedStorage/Shared/Config/RoomGraph.luau`.

**Limits.** A region with more than 6,000 cells is dropped, because the flood has then run out of the building.

## Joe on the client: snapshots

**Problem.** Joe is moved by the server. Shown exactly as the packets arrive, he stutters.

**Approach.** The server sends 20 snapshots per second with the server time (`JoeAI/Replication.luau`). The client shows Joe 0.1 seconds in the past and blends between the two snapshots around that moment. `Sample` in `src/ReplicatedStorage/SharedModules/JoeSnapshotBuffer.luau`:

```lua
for index = 2, #snapshots do
	local to = snapshots[index]
	if renderTime <= to.serverTime then
		local from = snapshots[index - 1]
		local duration = to.serverTime - from.serverTime
		local alpha = duration > 0 and math.clamp((renderTime - from.serverTime) / duration, 0, 1) or 1
		return from.cframe:Lerp(to.cframe, alpha), from.velocity:Lerp(to.velocity, alpha)
	end
end
```

When packets are late, he keeps moving at his last speed for at most 0.1 seconds.

## Debug overlay

An AI that decides wrongly looks the same as one with a bug. `JoeAI/Overlay/init.luau` collects drawings from small layers: sight cone, path, last known position, scores of the next activity. An admin sees them through the walls. A layer is one function, and a layer with an error reports it instead of stopping the others:

```lua
local ok, failure = (pcall :: any)(layer.draw, controller, frame)
if not ok then
	local message = tostring(failure)
	frame:Text("layer failed: " .. message, ERROR_COLOR)
	-- Collect runs several times a second, so each distinct failure is printed once.
	if not reported[message] then
		reported[message] = true
		warn(string.format("[JoeAI.Overlay] %s layer failed: %s", layer.name, message))
	end
end
```

`src/ReplicatedStorage/Shared/Util/DebugDraw.luau` draws them on the client with [adornments](https://create.roblox.com/docs/reference/engine/classes/HandleAdornment) from a pool.

## Network: Packet and a rate limit

[Packet](https://devforum.roblox.com/t/packet-networking-library/3573907) packs messages into buffers. All messages are declared in one file, `src/ReplicatedStorage/Shared/PacketSync.luau`, with who sends them and what is inside.

**Problem.** A changed client can ask for the same data thousands of times and let the server do the work.

**Approach.** `src/ServerScriptService/Modules/PacketGuard.luau` keeps the time of the last accepted request for each player and each kind, and drops what comes too early:

```lua
local last = forPlayer[key]
if last ~= nil and now - last < minGap then
	return false
end
forPlayer[key] = now
return true
```

**Limits.** This only fits requests for data. Buying or crafting must be checked against the state of the game, because a dropped request would be a lost click.

## Saves: ProfileService

[ProfileService](https://github.com/MadStudioRoblox/ProfileService) loads a save and locks it to one server. `DataManager.luau` is the only module that uses it. It copies a few values into the player, so that the client can read them, and changes only what is different, because a rebuilt folder would be sent to every client again:

```lua
for k, v in pairs(tbl) do
	local name = tostring(k)
	keep[name] = true
	local className = classForValue(v)
	if className == "Folder" then
		syncFolder(ensureChild(folder, name, "Folder"), v)
	elseif className then
		local inst = ensureChild(folder, name, className);
		(inst :: any).Value = v
	end
end
```

## Tools around the code

[Argon](https://argon.wiki) syncs the files into Studio. [StyLua](https://github.com/JohnnyMorganz/StyLua) and [selene](https://github.com/Kampfkarren/selene) have their settings in `stylua.toml` and `selene.toml`. `scripts/check-clean.sh` runs before each commit (`.githooks/pre-commit`) and stops place files, backup copies and files over 1 MB.
