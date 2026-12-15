class_name SideFace
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=side_face|callers=paint/mesh_node_paint.gd|risk=2
#@ai:tags=transition,band,face,sidewalk

# @AI:INVARIANT inner = asphalt boundary point; outer = curb outer point
var inner := Vector3.ZERO
var outer := Vector3.ZERO


# @AI:FN <=paint/mesh_node_paint.gd:_transition_sides, _side_face ; positional record init
func _init(p_inner: Vector3 = Vector3.ZERO, p_outer: Vector3 = Vector3.ZERO) -> void:
	inner = p_inner
	outer = p_outer
