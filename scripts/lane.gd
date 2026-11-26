class_name Lane
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=lane_model|deps=none|callers=road_edge.gd,road_graph.gd,hud.gd,road_mesh_builder.gd|risk=2
#@ai:tags=lane,kind,width,direction
# @AI:INVARIANT kind order is the HUD OptionButton order: MOTOR, BUS, BIKE
# @AI:INVARIANT width is per-lane only; lane group layout and road width are independent

enum Kind {
	MOTOR,
	BUS,
	BIKE,
}

const KIND_COUNT := 3
const DEFAULT_WIDTH := 3.5

# @AI:VAR kind stays int: enum assignment from stored ints must never fail
var width := DEFAULT_WIDTH
var kind: int = Kind.MOTOR
var forward := true


# @AI:FN <=Lane.new call sites
func _init(p_width: float = DEFAULT_WIDTH, p_kind: int = Kind.MOTOR, p_forward: bool = true) -> void:
	width = p_width
	kind = p_kind
	forward = p_forward


# @AI:FN <=RoadGraph.add_edge, HUD lane mirror ; deep copy keeps per-edge lanes isolated
func copy() -> Lane:
	return Lane.new(width, kind, forward)


# @AI:FN <=HUD lane buttons/option labels ; match keeps types static, labels are Chinese
static func kind_label(kind_id: int) -> String:
	match kind_id:
		Kind.BUS:
			return "公交专用道"
		Kind.BIKE:
			return "非机动车道"
	return "机动车道"


# @AI:FN <=HUD, graph ; clamp raw indices to a valid kind
static func clamp_kind(kind_id: int) -> int:
	return clampi(kind_id, 0, KIND_COUNT - 1)
