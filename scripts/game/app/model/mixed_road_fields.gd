extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=model_mixed_road_fields|deps=none|callers=road_selection.gd,surface_bus.gd,surface_page.gd,lane_page.gd,lane_section.gd|risk=1
#@ai:tags=model,mixed,road.fields,batch,selection
# @AI:WHY snapshot: differences from the primary road in a batch selection

var width := false
var sidewalk_left := false
var sidewalk_right := false
var stop_solid := false
var height_a := false
var height_b := false
var ramp_a := false
var ramp_b := false
var lane_offset := false
var lane_widths := PackedByteArray()
var lane_kinds := PackedByteArray()


func is_lane_width_mixed(index: int) -> bool:
	return index >= 0 and index < lane_widths.size() and lane_widths[index] != 0


func is_lane_kind_mixed(index: int) -> bool:
	return index >= 0 and index < lane_kinds.size() and lane_kinds[index] != 0
