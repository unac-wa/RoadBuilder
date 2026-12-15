class_name JunctionArm
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=junction_arm_row_model|deps=none|callers=main.gd,hud.gd|risk=2
#@ai:tags=hud,junction.arm,panel.data
# @AI:INVARIANT edge_id + at_b identify one node end; label is display only

# @AI:VAR arm identity
var edge_id := -1
var at_b := false

# @AI:VAR localised row text; UI strings stay Chinese
var label := ""

# @AI:VAR current face shifts shown by the row spinboxes
var lateral := 0.0
var slide := 0.0


# @AI:FN <=selection_presenter.gd:_build_junction_arms
func _init(p_edge_id: int = -1, p_at_b: bool = false) -> void:
	edge_id = p_edge_id
	at_b = p_at_b
