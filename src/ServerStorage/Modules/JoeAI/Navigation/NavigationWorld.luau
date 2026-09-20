--!strict
--!optimize 2

--[[
	Shared spatial knowledge for every navigation agent: parts the navmesh
	ignores (PathfindingModifier.PassThrough), parts that are forbidden (labels
	with an infinite cost) and characters that physical probes must skip.

	Filters are rebuilt lazily whenever the world revision changes instead of
	being reconstructed for every single probe.
]]

-- Roblox Services

local Players = game:GetService("Players")
local Workspace = game:GetService("Workspace")

-- Imports

local Config = require(script.Parent.Parent.Config)

-- Types

export type ProbeContext = {
	Raycast: RaycastParams,
	Overlap: OverlapParams,
	Forbidden: OverlapParams?,
	Revision: number,
}

export type Agent = {
	_character: Model,
	_collisionGroup: string,
	_context: ProbeContext?,
	_destroyed: boolean,
	GetContext: (self: Agent) -> ProbeContext,
	Destroy: (self: Agent) -> (),
}

type ModifierRecord = {
	Part: BasePart?,
	PassThrough: boolean,
	Forbidden: boolean,
	Connections: {RBXScriptConnection},
}

-- Constants

local MODIFIER_CLASS = "PathfindingModifier"

-- Main

local NavigationWorld = {}

local Agent = {}
Agent.__index = Agent

local _records: {[PathfindingModifier]: ModifierRecord} = {}
local _passThrough: {[BasePart]: number} = {}
local _forbidden: {[BasePart]: number} = {}
local _characters: {Instance} = {}
local _charactersDirty = true
local _revision = 1
local _started = false

-- Private Methods

local function _bump()
	_revision += 1
end

local function _isForbiddenLabel(_label: string): boolean
	return Config.AgentParameters.Costs[_label] == math.huge
end

local function _resolvePart(_modifier: PathfindingModifier): BasePart?
	local _ancestor = _modifier.Parent

	while _ancestor and _ancestor ~= Workspace do
		if _ancestor:IsA("BasePart") then
			return _ancestor
		end

		_ancestor = _ancestor.Parent
	end

	return nil
end

local function _adjust(_set: {[BasePart]: number}, _part: BasePart, _delta: number): boolean
	local _count = (_set[_part] or 0) + _delta

	if _count <= 0 then
		local _existed = _set[_part] ~= nil
		_set[_part] = nil
		return _existed
	end

	_set[_part] = _count
	return _count == _delta
end

local function _untrack(_record: ModifierRecord)
	local _part = _record.Part

	if not _part then
		return
	end

	local _changed = false

	if _record.PassThrough then
		_changed = _adjust(_passThrough, _part, -1) or _changed
	end

	if _record.Forbidden then
		_changed = _adjust(_forbidden, _part, -1) or _changed
	end

	_record.Part = nil

	if _changed then
		_bump()
	end
end

local function _track(_modifier: PathfindingModifier, _record: ModifierRecord)
	local _part = _modifier:IsDescendantOf(Workspace) and _resolvePart(_modifier) or nil
	_record.Part = _part
	_record.PassThrough = _modifier.PassThrough
	_record.Forbidden = _isForbiddenLabel(_modifier.Label)

	if not _part then
		return
	end

	local _changed = false

	if _record.PassThrough then
		_changed = _adjust(_passThrough, _part, 1) or _changed
	end

	if _record.Forbidden then
		_changed = _adjust(_forbidden, _part, 1) or _changed
	end

	if _changed then
		_bump()
	end
end

local function _refresh(_modifier: PathfindingModifier)
	local _record = _records[_modifier]

	if not _record then
		return
	end

	_untrack(_record)
	_track(_modifier, _record)
end

local function _unregister(_modifier: PathfindingModifier)
	local _record = _records[_modifier]

	if not _record then
		return
	end

	_records[_modifier] = nil
	_untrack(_record)

	for _, _connection in _record.Connections do
		_connection:Disconnect()
	end
end

local function _register(_modifier: PathfindingModifier)
	if _records[_modifier] then
		return
	end

	local _record: ModifierRecord = {
		Part = nil,
		PassThrough = false,
		Forbidden = false,
		Connections = {},
	}
	_records[_modifier] = _record

	local function _changed()
		_refresh(_modifier)
	end

	local function _ancestryChanged()
		if _modifier:IsDescendantOf(Workspace) then
			_refresh(_modifier)
		else
			_unregister(_modifier)
		end
	end

	table.insert(_record.Connections, _modifier:GetPropertyChangedSignal("PassThrough"):Connect(_changed))
	table.insert(_record.Connections, _modifier:GetPropertyChangedSignal("Label"):Connect(_changed))
	table.insert(_record.Connections, _modifier.AncestryChanged:Connect(_ancestryChanged))
	_track(_modifier, _record)
end

local function _markCharactersDirty()
	_charactersDirty = true
	_bump()
end

local function _watchPlayer(_player: Player)
	_player.CharacterAdded:Connect(_markCharactersDirty)
	_player.CharacterRemoving:Connect(_markCharactersDirty)
	_markCharactersDirty()
end

local function _getCharacters(): {Instance}
	if _charactersDirty then
		table.clear(_characters)

		for _, _player in Players:GetPlayers() do
			local _character = _player.Character

			if _character then
				table.insert(_characters, _character)
			end
		end

		_charactersDirty = false
	end

	return _characters
end

local function _start()
	if _started then
		return
	end

	_started = true

	local function _descendantAdded(_instance: Instance)
		if _instance:IsA(MODIFIER_CLASS) then
			_register(_instance)
		end
	end

	Workspace.DescendantAdded:Connect(_descendantAdded)
	Players.PlayerAdded:Connect(_watchPlayer)
	Players.PlayerRemoving:Connect(_markCharactersDirty)

	for _, _player in Players:GetPlayers() do
		_watchPlayer(_player)
	end

	for _, _instance in Workspace:GetDescendants() do
		if _instance:IsA(MODIFIER_CLASS) then
			_register(_instance)
		end
	end
end

local function _buildContext(_agent: Agent): ProbeContext
	local _exclusions: {Instance} = { _agent._character }

	for _, _character in _getCharacters() do
		if _character ~= _agent._character then
			table.insert(_exclusions, _character)
		end
	end

	for _part in _passThrough do
		table.insert(_exclusions, _part)
	end

	local _raycast = RaycastParams.new()
	_raycast.FilterType = Enum.RaycastFilterType.Exclude
	_raycast.FilterDescendantsInstances = _exclusions
	_raycast.RespectCanCollide = true
	_raycast.IgnoreWater = true
	_raycast.CollisionGroup = _agent._collisionGroup

	local _overlap = OverlapParams.new()
	_overlap.FilterType = Enum.RaycastFilterType.Exclude
	_overlap.FilterDescendantsInstances = _exclusions
	_overlap.RespectCanCollide = true
	_overlap.CollisionGroup = _agent._collisionGroup

	local _forbiddenParams: OverlapParams? = nil

	if next(_forbidden) then
		local _parts: {Instance} = {}

		for _part in _forbidden do
			table.insert(_parts, _part)
		end

		local _params = OverlapParams.new()
		_params.FilterType = Enum.RaycastFilterType.Include
		_params.FilterDescendantsInstances = _parts
		_params.RespectCanCollide = false
		_forbiddenParams = _params
	end

	return {
		Raycast = _raycast,
		Overlap = _overlap,
		Forbidden = _forbiddenParams,
		Revision = _revision,
	}
end

-- Agent Methods

function Agent.GetContext(self: Agent): ProbeContext
	local _context = self._context

	if not _context or _context.Revision ~= _revision then
		_context = _buildContext(self)
		self._context = _context
	end

	return _context
end

function Agent.Destroy(self: Agent)
	self._destroyed = true
	self._context = nil
end

-- Public Methods

function NavigationWorld.CreateAgent(_character: Model, _collisionGroup: string?): Agent
	_start()

	return setmetatable({
		_character = _character,
		_collisionGroup = _collisionGroup or "Default",
		_context = nil,
		_destroyed = false,
	}, Agent) :: any
end

function NavigationWorld.GetRevision(): number
	_start()
	return _revision
end

function NavigationWorld.IsPassThrough(_part: BasePart): boolean
	return _passThrough[_part] ~= nil
end

function NavigationWorld.IsForbidden(_part: BasePart): boolean
	return _forbidden[_part] ~= nil
end

function NavigationWorld.HasForbiddenParts(): boolean
	return next(_forbidden) ~= nil
end

return table.freeze(NavigationWorld)
