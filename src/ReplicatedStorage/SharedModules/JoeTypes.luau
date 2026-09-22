--!strict
--!optimize 2

-- // Types

export type JoeState =
	"idle"
	| "roaming"
	| "investigating"
	| "shocked"
	| "chasing"
	| "jumpscare"
	| "tvEvent"
	| "carEvent"
	| "dormant"
	| "activity"

export type JoeEmotion = "normal" | "angry" | "tired" | "shocked"

export type JoeSnapshot = {
	sequence: number,
	serverTime: number,
	cframe: CFrame,
	velocity: Vector3,
}

export type JoeCue = {
	id: number,
	serverTime: number,
	name: string,
	playbackSpeed: number?,
	looped: boolean?,
}

export type JoeEventState = {
	id: number,
	eventType: "TV" | "CAR" | "ACTIVITY",
	phase: string,
	startedAt: number,
	duration: number?,
	data: any?,
}

export type JoeBootstrap = JoeSnapshot & {
	state: JoeState,
	emotion: JoeEmotion,
	event: JoeEventState?,
}

return table.freeze({})
