class_name SignalUnit
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=traffic_signal_unit|deps=none|callers=traffic_light_system.gd|risk=2
#@ai:tags=traffic,signal,state,color
# @AI:INVARIANT lamps indexed by State: GREEN, YELLOW, RED
# @AI:INVARIANT state cache starts at -1 so the first frame applies colors

enum State {
	GREEN,
	YELLOW,
	RED,
}

const STATE_COUNT := 3

# @AI:VAR identity: junction node, source edge, phase group
var node_id := -1
var edge_id := -1
var phase := 0

# @AI:VAR scene nodes and state switches
var root: Node3D
var lamps: Array[StandardMaterial3D] = []
var top: StandardMaterial3D
var state := -1


# @AI:FN <=traffic_light_system._build_signal
func _init(p_node_id: int = -1, p_edge_id: int = -1, p_phase: int = 0) -> void:
	node_id = p_node_id
	edge_id = p_edge_id
	phase = p_phase


# @AI:FN <=traffic_light_system._apply_state ; pure lamp color per state
static func color_for(state_id: int) -> Color:
	match state_id:
		State.GREEN:
			return Color(0.2, 1.0, 0.4)
		State.YELLOW:
			return Color(1.0, 0.76, 0.12)
		State.RED:
			return Color(1.0, 0.16, 0.1)
	return Color.WHITE
