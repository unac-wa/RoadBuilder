class_name MarkingRow
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=marking_row|deps=none|callers=paint/mesh_marking_rules.gd,paint/mesh_edge_paint.gd|risk=2
#@ai:tags=mesh,data,marking,row,dash,solid,record
# @AI:INVARIANT dash_len > 0 means dashed; dash_period = segment + gap

var offset := 0.0
var width := 0.0
var color := 0
var dash_len := 0.0
var dash_period := 0.0
var zoned := false


# @AI:FN <=paint/mesh_marking_rules.gd:marking_row ; positional field copy
func _init(p_offset: float = 0.0, p_width: float = 0.0, p_color: int = 0, p_dash_len: float = 0.0, p_dash_period: float = 0.0, p_zoned: bool = false) -> void:
	offset = p_offset
	width = p_width
	color = p_color
	dash_len = p_dash_len
	dash_period = p_dash_period
	zoned = p_zoned


# @AI:SPARE no caller ; dash test inlined at paint sites
func is_dashed() -> bool:
	return dash_len > 0.0
