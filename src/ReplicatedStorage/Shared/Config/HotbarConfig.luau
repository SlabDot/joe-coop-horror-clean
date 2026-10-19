--!strict
local HotbarConfig = {}

HotbarConfig.SwitchCooldown = 0.12
HotbarConfig.NameShowSeconds = 1.4
HotbarConfig.LongPressDropSeconds = 0.6

-- Items whose use is a throw: press starts the charge, release throws with power 0..1.
HotbarConfig.Throw = {
	Uses = { Distract = true } :: { [string]: boolean },
	ChargeSeconds = 1.2,
	MinDistance = 8,
	MaxDistance = 30,
}

return HotbarConfig
