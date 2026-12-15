class_name ArmHandleData
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=arm_gizmo_data|deps=arm_face.gd|callers=main_base.gd,arm_pick.gd,view/selection_presenter.gd|risk=3
#@ai:tags=junction,arm.handle,gizmo,state
# @AI:INVARIANT one record per visible gizmo; position mirrors the mesh instance

# @AI:VAR gizmo identity
var edge_id := -1
var at_b := false

# @AI:VAR gizmo world position + source face frame
var position := Vector3.ZERO
var face: ArmFace


# @AI:FN <=selection_presenter.gd:_rebuild_arm_handles
func _init(p_edge_id: int, p_at_b: bool, p_position: Vector3, p_face: ArmFace) -> void:
	edge_id = p_edge_id
	at_b = p_at_b
	position = p_position
	face = p_face
