class_name CrosswalkEntry
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=model_crosswalk_entry|deps=road_edge.gd|callers=view/selection_presenter.gd,hud.gd,junction_markings.gd|risk=1
#@ai:tags=model,crosswalk,row,entry

# @AI:INVARIANT key is "x:<edge>:<slot>" with slot = RoadEdge.SLOT_CROSSWALK_A/B
var key := ""
var length := RoadEdge.DEFAULT_CROSSWALK_LENGTH
var color := RoadEdge.MarkingColor.AUTO


# @AI:FN <=view/selection_presenter.gd:_build_crosswalk_rows ; positional record copy
func _init(p_key: String = "", p_length: float = RoadEdge.DEFAULT_CROSSWALK_LENGTH, p_color: int = RoadEdge.MarkingColor.AUTO) -> void:
	key = p_key
	length = p_length
	color = p_color
