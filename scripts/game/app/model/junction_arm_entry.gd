class_name JunctionArmEntry
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=model_junction_arm_entry|deps=none|callers=view/selection_presenter.gd,hud.gd,junction_page.gd|risk=2
#@ai:tags=model,junction.arm,arm,row,entry
# @AI:INVARIANT edge_id + at_b identify one node end; label is display only

# @AI:VAR arm identity
var edge_id := -1
var at_b := false

# @AI:VAR localised row text; UI strings stay Chinese
var label := ""

# @AI:VAR current face shifts shown by the row spinboxes
var lateral := 0.0
var slide := 0.0


# @AI:FN <=view/selection_presenter.gd:_build_junction_arms
func _init(p_edge_id: int = -1, p_at_b: bool = false) -> void:
	edge_id = p_edge_id
	at_b = p_at_b
