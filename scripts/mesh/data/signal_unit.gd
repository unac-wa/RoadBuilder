class_name SignalUnit
extends RefCounted

enum State {
	OFF = -1,
	GREEN,
	YELLOW,
	RED,
	ENTER_WAIT_AREA,
}

const STATE_COUNT := 4

var root: Node3D
var lamps: Array[MeshInstance3D] = []
var top: MeshInstance3D
var state: int = State.OFF


static func color_for(state_id: int) -> Color:
	match state_id:
		State.GREEN:
			return Color(0.2, 1.0, 0.4)
		State.YELLOW:
			return Color(1.0, 0.76, 0.12)
		State.RED:
			return Color(1.0, 0.16, 0.1)
		State.ENTER_WAIT_AREA:
			return Color(0.12, 0.82, 1.0)
	return Color(0.07, 0.075, 0.08)
