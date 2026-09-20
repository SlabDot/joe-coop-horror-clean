--!strict
--!optimize 2

-- // Types

type Controller = {
	Destroy: (self: Controller) -> (),
}

-- // Variables

local controllers: {[Model]: Controller} = setmetatable({}, {__mode = "k"}) :: any

-- // Main

local ControllerRegistry = {}

-- // Public Methods

function ControllerRegistry.Register(model: Model, controller: Controller)
	local existing = controllers[model]
	if existing and existing ~= controller then
		existing:Destroy()
	end
	controllers[model] = controller
end

function ControllerRegistry.Destroy(model: Model)
	local controller = controllers[model]
	if not controller then
		return
	end
	controllers[model] = nil
	controller:Destroy()
end

return ControllerRegistry
