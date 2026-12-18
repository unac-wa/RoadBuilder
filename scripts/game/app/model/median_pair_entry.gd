class_name MedianPairEntry
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=model_median_pair_entry|deps=road_graph.gd|callers=view/selection_presenter.gd,hud.gd,junction_page.gd|risk=1
#@ai:tags=model,median.pair,transition.median,pairing,row,entry

# @AI:INVARIANT one entry per median lane run of the two transition arms
# @AI:INVARIANT mode uses RoadGraph.MedianLink; peer_edge < 0 means the run stays unjoined
var edge := -1
var lane := -1
var kind := 0
var label := ""

# @AI:VAR current manual state read back from the graph
var mode := 0
var peer_edge := -1
var peer_lane := -1

# @AI:VAR candidate partners of the other arm: same kind only, labels stay parallel
var peers: Array[Vector2i] = []
var peer_labels: PackedStringArray = PackedStringArray()


# @AI:FN <=view/selection_presenter.gd:_build_median_pair_entries ; positional record copy
func _init(p_edge: int = -1, p_lane: int = -1, p_kind: int = 0, p_label: String = "") -> void:
	edge = p_edge
	lane = p_lane
	kind = p_kind
	label = p_label
