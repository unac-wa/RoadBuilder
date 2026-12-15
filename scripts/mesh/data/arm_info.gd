class_name ArmInfo
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=junction_arm_info|deps=none|callers=road_mesh_builder.gd|risk=4
#@ai:tags=junction,arm,node.info,trim
# @AI:INVARIANT dir is OUTWARD at this node; angle = atan2(dir.z, dir.x)
# @AI:INVARIANT sidewalk_left/right are mirrored at the b end (edge sides swap)

# @AI:VAR arm identity + frame
var edge_id := -1
var dir := Vector3.ZERO
var angle := 0.0

# @AI:VAR path tangent at the face, pointing outward along the edge
var tangent := Vector3.ZERO

# @AI:VAR true when this arm is the edge a end: lane frame == arm frame
var at_a := true

# @AI:VAR face widths in arm space
var half_width := 0.0
var sidewalk_left := 0.0
var sidewalk_right := 0.0

# @AI:VAR end-face corners; equal to the asphalt ribbon end face
var c_left := Vector3.ZERO
var c_right := Vector3.ZERO

# @AI:VAR true when the edge is too short for this face: hull bridges across the mouth
var absorbed := false

# @AI:VAR corner patch insets per arm side
var inset_left := 0.0
var inset_right := 0.0

# @AI:VAR junction group arm: member node position this arm leaves from, zero for a plain node
var origin := Vector3.ZERO

# @AI:VAR junction group arm: group centre -> this end face distance, mirrors the group trim
var face_reach := 0.0

# @AI:VAR sidewalk ribbon start cross-section (filled after hull pass)
var has_start_left := false
var has_start_right := false
var start_left_inner := Vector3.ZERO
var start_left_outer := Vector3.ZERO
var start_right_inner := Vector3.ZERO
var start_right_outer := Vector3.ZERO


# @AI:FN <=road_mesh_builder._collect_node_info ; one arm per incident edge end
func _init(p_edge_id: int, p_dir: Vector3) -> void:
	edge_id = p_edge_id
	dir = p_dir
	angle = atan2(dir.z, dir.x)


# @AI:FN <=corner metrics ; store left sidewalk ribbon start face
func set_start_left(inner: Vector3, outer: Vector3) -> void:
	has_start_left = true
	start_left_inner = inner
	start_left_outer = outer


# @AI:FN <=corner metrics ; store right sidewalk ribbon start face
func set_start_right(inner: Vector3, outer: Vector3) -> void:
	has_start_right = true
	start_right_inner = inner
	start_right_outer = outer
