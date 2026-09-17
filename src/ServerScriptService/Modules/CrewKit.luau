--!strict
-- Game-agnostic staff automation: each role works at a rate (jobs per minute per worker) by calling a job handler.
local Players = game:GetService("Players")

export type RoleRoster = {
	count: number,
	-- Jobs per minute for one worker.
	rate: number,
}

export type Options = {
	name: string,
	roster: (player: Player) -> { [string]: RoleRoster },
	-- Finds and does one job; returns true (and optionally a target id for visuals) when work was done.
	handlers: { [string]: (player: Player) -> (boolean, string?) },
	onWork: ((player: Player, role: string, target: string?) -> ())?,
}

type CrewData = {
	name: string,
	_options: Options,
	_budget: { [Player]: { [string]: number } },
}

local CrewClass = {}
CrewClass.__index = CrewClass

export type Crew = typeof(setmetatable({} :: CrewData, CrewClass))

local CrewKit = {}

function CrewKit.new(options: Options): Crew
	local self = setmetatable({ name = options.name, _options = options, _budget = {} } :: CrewData, CrewClass)
	Players.PlayerRemoving:Connect(function(player)
		self._budget[player] = nil
	end)
	return self
end

function CrewClass.Tick(self: Crew, player: Player, dt: number)
	local budget = self._budget[player] or {}
	self._budget[player] = budget
	for role, entry in pairs(self._options.roster(player)) do
		local handler = self._options.handlers[role]
		if handler and entry.count > 0 and entry.rate > 0 then
			-- Idle workers bank at most one job each, so a sudden backlog isn't cleared in a single burst.
			local available = math.min((budget[role] or 0) + entry.count * entry.rate / 60 * dt, entry.count)
			while available >= 1 do
				local ok, worked, target = pcall(handler, player)
				if not ok then
					warn(("[CrewKit] %s: %s handler errored: %s"):format(self.name, role, tostring(worked)))
					break
				end
				if not worked then
					break
				end
				available -= 1
				local onWork = self._options.onWork
				if onWork then
					task.spawn(onWork, player, role, target)
				end
			end
			budget[role] = available
		end
	end
end

return CrewKit
