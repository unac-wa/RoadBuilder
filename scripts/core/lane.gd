class_name Lane
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=lane_model|deps=none|callers=road_edge.gd,road_graph.gd,hud.gd,road_mesh_builder.gd|risk=2
#@ai:tags=lane,kind,width,direction
# @AI:INVARIANT kind order is the HUD OptionButton order: MOTOR, BUS, BIKE then every median kind
# @AI:INVARIANT median kinds append after the road kinds: stored kind ints stay valid
# @AI:INVARIANT width is per-lane only; lane group layout and road width are independent

enum Kind {
	MOTOR,
	BUS,
	BIKE,
	MEDIAN_GREEN,
	MEDIAN_RAIL,
	MEDIAN_BLOCK,
}

const KIND_COUNT := 6
const DEFAULT_WIDTH := 3.5
const DEFAULT_MEDIAN_WIDTH := 1.5
const SETBACK_MAX := 15.0

# @AI:VAR kind stays int: enum assignment from stored ints must never fail
var width := DEFAULT_WIDTH
var kind: int = Kind.MOTOR
var forward := true
# @AI:VAR junction setback: manual stop-line retreat in metres, 0 = flush with the crosswalk
var setback := 0.0


# @AI:FN <=Lane.new call sites
func _init(p_width: float = DEFAULT_WIDTH, p_kind: int = Kind.MOTOR, p_forward: bool = true) -> void:
	width = p_width
	kind = p_kind
	forward = p_forward


# @AI:FN <=RoadGraph.add_edge, HUD lane mirror ; deep copy keeps per-edge lanes isolated
func copy() -> Lane:
	var result := Lane.new(width, kind, forward)
	result.setback = setback
	return result


# @AI:FN <=HUD lane buttons/option labels ; match keeps types static, labels are Chinese
static func kind_label(kind_id: int) -> String:
	match kind_id:
		Kind.BUS:
			return "公交专用道"
		Kind.BIKE:
			return "非机动车道"
		Kind.MEDIAN_GREEN:
			return "绿化带"
		Kind.MEDIAN_RAIL:
			return "护栏"
		Kind.MEDIAN_BLOCK:
			return "隔离墩"
	return "机动车道"


# @AI:FN <=HUD, mesh, graph ; true for every median kind
static func is_median(kind_id: int) -> bool:
	return kind_id >= Kind.MEDIAN_GREEN and kind_id < KIND_COUNT


# @AI:FN <=HUD, graph ; clamp raw indices to a valid kind
static func clamp_kind(kind_id: int) -> int:
	return clampi(kind_id, 0, KIND_COUNT - 1)
