class_name JunctionArmRow
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_arm_row|deps=none|callers=hud.gd|risk=2
#@ai:tags=hud,junction.arm,widgets,row
# @AI:INVARIANT widgets are created once per edge set; values refresh in place

# @AI:VAR row widgets
var check: CheckBox
var lateral: SpinBox
var slide: SpinBox

# @AI:VAR row face side
var at_b := false


# @AI:FN <=hud_junction_panel.gd:_make_arm_row
func _init(p_check: CheckBox, p_lateral: SpinBox, p_slide: SpinBox, p_at_b: bool) -> void:
	check = p_check
	lateral = p_lateral
	slide = p_slide
	at_b = p_at_b
