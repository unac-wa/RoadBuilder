class_name JunctionMarkingEntry
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=junction_marking_entry|callers=main_ui.gd,hud_editor.gd|risk=1
#@ai:tags=hud,junction.marking,row,entry

# @AI:INVARIANT key is built by main_ui: "x:<edge>:<slot>" crosswalk, "c:<id>" custom link,
# "t:<node>:<edge_a>:<slot_a>:<edge_b>:<slot_b>" transition seam
var key := ""
var label := ""
var form := 0
var pattern := 0
var color := 0


# @AI:FN <=main_ui.gd info rows ; positional record copy
func _init(p_key: String = "", p_label: String = "", p_form: int = 0, p_pattern: int = 0, p_color: int = 0) -> void:
	key = p_key
	label = p_label
	form = p_form
	pattern = p_pattern
	color = p_color
