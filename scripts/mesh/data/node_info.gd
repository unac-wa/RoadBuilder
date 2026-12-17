class_name NodeInfo
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=junction_node_info|deps=arm_info.gd|callers=road_mesh_builder.gd|risk=4
#@ai:tags=junction,node.info,trim,corner
# @AI:INVARIANT arms are sorted by angle; loop end faces ARE arm end-face corners
# @AI:INVARIANT trim maps are keyed by edge id at this node

# @AI:VAR node position + sorted incident arms
var pos := Vector3.ZERO

# @AI:VAR node elevation in metres: junction panels and paint sit on this level
var elev := 0.0
var arms: Array[ArmInfo] = []

# @AI:VAR CCW panel loop for deg>=3(end faces + fillet arcs); empty otherwise
var hull := PackedVector2Array()

# @AI:VAR per-vertex absolute elevation of hull; same length, lets a graded junction tilt
var hull_y: PackedFloat32Array = []

# @AI:VAR panel fallback or rejection reason; empty means the preferred loop was accepted
var degradation_reason := ""

# @AI:VAR false when the panel has no finite, simple, triangulatable boundary
var geometry_valid := true

# @AI:VAR corner curb bands: inner points ARE loop arc points; paired by index
var corner_inner: Array[PackedVector3Array] = []
var corner_outer: Array[PackedVector3Array] = []

# @AI:VAR deg-2 seam: metres of split-vertex transition, 0 = faces meet directly
var transition_length := 0.0

# @AI:VAR per-edge junction trim + legacy sidewalk ribbon insets at this node
var trim: Dictionary[int, float] = {}
var inset_left: Dictionary[int, float] = {}
var inset_right: Dictionary[int, float] = {}

# @AI:VAR junction group key: rep node id of the owning JunctionGroup, -1 for a plain node
var group := -1

# @AI:VAR true when this entry is the synthetic panel of a junction group
var junction := false

# @AI:VAR true when this entry is the synthetic ramp node: planar grid paint instead of hull
var ramp := false
# @AI:VAR frozen collect-time ramp plan; null = fallback, no patch and no trims
var ramp_plan: RampPlan = null


# @AI:FN <=road_mesh_builder._collect_node_info
func _init(p_pos: Vector3, p_elev := 0.0) -> void:
	pos = p_pos
	elev = p_elev


# @AI:FN <=marking pads, arm faces ; 0 when the edge has no trim yet
func get_trim(edge_id: int) -> float:
	return trim.get(edge_id, 0.0)


# @AI:FN <=curve sampling ; ribbon inset on the plus-lateral side
func get_inset_left(edge_id: int) -> float:
	return inset_left.get(edge_id, 0.0)


# @AI:FN <=curve sampling ; ribbon inset on the minus-lateral side
func get_inset_right(edge_id: int) -> float:
	return inset_right.get(edge_id, 0.0)


# @AI:FN <=all callers ; degree<3 nodes never own a panel loop
func is_junction() -> bool:
	return arms.size() >= 3


# @AI:FN <=paint/mesh_node_paint.gd ; ramp synthetic node uses the ramp patch, not hull paths
func is_ramp() -> bool:
	return ramp
