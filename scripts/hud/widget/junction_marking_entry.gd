class_name JunctionMarkingEntry
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=junction_marking_entry|callers=main_ui.gd,hud_editor.gd|risk=1
#@ai:tags=hud,junction.marking,row,entry

# @AI:INVARIANT key is built by main_ui: "x:<edge>:<slot>" crosswalk, "c:<id>" custom link,
# "t:<node>:<edge_a>:<slot_a>:<edge_b>:<slot_b>" transition seam
var key := ""
var form := 0
var pattern := 0
var color := 0
# @AI:VAR resolved AUTO spec: x=form y=color z=pattern, -1 = unknown so the row shows plain 自动
var auto_spec := Vector3i(-1, -1, -1)


# @AI:FN <=main_ui.gd info rows ; positional record copy
func _init(p_key: String = "", p_form: int = 0, p_pattern: int = 0, p_color: int = 0, p_auto_spec := Vector3i(-1, -1, -1)) -> void:
	key = p_key
	form = p_form
	pattern = p_pattern
	color = p_color
	auto_spec = p_auto_spec
