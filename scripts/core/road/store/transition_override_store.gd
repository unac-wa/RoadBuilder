class_name TransitionOverrideStore
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=transition_override_store|deps=road_edge.gd|callers=road_graph.gd|risk=2
#@ai:tags=transition.override,seam.key,median,junction.marking,node.paint
# @AI:SCHEMA markings: nid:int -> (seam_key:String -> MarkingForm:int); seam key = "ea:sa|eb:sb" sorted
# @AI:SCHEMA colors: nid:int -> (seam_key:String -> MarkingColor:int)
# @AI:SCHEMA patterns: nid:int -> (seam_key:String -> MarkingPattern:int)
# @AI:SCHEMA medians: nid:int -> bool; a missing key means true (old save files)
# @AI:SCHEMA pairs: nid:int -> Array[PackedInt32Array [edge_a, lane_a, edge_b, lane_b]]; lane_b < 0 = keep unjoined
# @AI:INVARIANT an inner seam map is never stored empty: AUTO clears the key and then the node row
# @AI:INVARIANT the store never emits: road_graph owns the changed signal and the dirty set

# @AI:VAR seam form overrides: AUTO = follow both roads
var markings: Dictionary[int, Dictionary] = {}
# @AI:VAR seam colour overrides: AUTO = follow both roads
var colors: Dictionary[int, Dictionary] = {}
# @AI:VAR seam pattern overrides: AUTO = follow both roads
var patterns: Dictionary[int, Dictionary] = {}
# @AI:VAR per node switch: true = medians of both roads are joined across a deg-2 transition
var medians: Dictionary[int, bool] = {}
# @AI:VAR manual median pairing per node: overrides the nearest-centre auto pairing
var pairs: Dictionary[int, Array] = {}

# @AI:VAR manual median link modes: mirrored from RoadGraph.MedianLink, values must stay identical
# @AI:SYNC road_graph.gd:MedianLink
enum MedianLink {
	AUTO,
	NONE,
	PAIR,
}


# @AI:BLOCK tags=seam.key,transition.override
# @AI:FN <=road_graph.gd:transition_mark_key,_main,mesh_snapshot ; seam key joins both slot ends, order-independent
# @AI:WHY static: the mesh snapshot rebuilds the same key without a live graph instance
static func transition_mark_key(edge_a: int, slot_a: int, edge_b: int, slot_b: int) -> String:
	var key_a := "%d:%d" % [edge_a, slot_a]
	var key_b := "%d:%d" % [edge_b, slot_b]
	if key_a <= key_b:
		return "%s|%s" % [key_a, key_b]
	return "%s|%s" % [key_b, key_a]


# @AI:FN <=road_graph.gd:get_transition_form ; AUTO when no override
func form_of(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int) -> int:
	return _seam_get(markings, nid, transition_mark_key(edge_a, slot_a, edge_b, slot_b), RoadEdge.MarkingForm.AUTO)


# @AI:FN <=road_graph.gd:set_transition_form ; overrides one seam only, both roads keep their forms
# @AI:WHY false: an AUTO write on a node without any row must not mark or rebuild
func set_form(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int, form: int) -> bool:
	return _seam_set(markings, nid, transition_mark_key(edge_a, slot_a, edge_b, slot_b), form, RoadEdge.MarkingForm.AUTO)


# @AI:FN <=road_graph.gd:get_transition_color ; AUTO when no override
func color_of(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int) -> int:
	return _seam_get(colors, nid, transition_mark_key(edge_a, slot_a, edge_b, slot_b), RoadEdge.MarkingColor.AUTO)


# @AI:FN <=road_graph.gd:set_transition_color ; colour override of one seam, AUTO cleared
func set_color(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int, color: int) -> bool:
	return _seam_set(colors, nid, transition_mark_key(edge_a, slot_a, edge_b, slot_b), color, RoadEdge.MarkingColor.AUTO)


# @AI:FN <=road_graph.gd:get_transition_pattern ; AUTO when no override
func pattern_of(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int) -> int:
	return _seam_get(patterns, nid, transition_mark_key(edge_a, slot_a, edge_b, slot_b), RoadEdge.MarkingPattern.AUTO)


# @AI:FN <=road_graph.gd:set_transition_pattern ; pattern override of one seam, AUTO cleared
func set_pattern(nid: int, edge_a: int, slot_a: int, edge_b: int, slot_b: int, pattern: int) -> bool:
	return _seam_set(patterns, nid, transition_mark_key(edge_a, slot_a, edge_b, slot_b), pattern, RoadEdge.MarkingPattern.AUTO)


# @AI:BLOCK tags=median,pairing
# @AI:FN <=road_graph.gd:get_transition_median ; default on
func median_of(nid: int) -> bool:
	return bool(medians.get(nid, true))


# @AI:FN <=road_graph.gd:set_transition_median ; false when the switch already holds that value
func set_median(nid: int, on: bool) -> bool:
	if median_of(nid) == on:
		return false
	medians[nid] = on
	return true


# @AI:FN <=road_graph.gd:get_transition_median_pairs ; raw manual rows, empty = fully auto
func pairs_of(nid: int) -> Array:
	return pairs.get(nid, [])


# @AI:FN <=road_graph.gd:set_transition_median_link ; a rewrite drops every conflicting row
# @AI:INVARIANT mode: 0 = auto, 1 = keep unjoined, 2 = join peer
# @AI:WHY 同一对再次连接即删除: HUD 下拉重复选中同一项不会自己复位
func set_median_link(nid: int, edge: int, lane: int, mode: int, peer_edge: int, peer_lane: int) -> void:
	var toggle_off := mode == MedianLink.PAIR and _pair_exists(nid, edge, lane, peer_edge, peer_lane)
	var kept: Array = []
	for row in pairs.get(nid, []):
		if _median_link_touches(row, edge, lane):
			continue
		# @AI:WHY 配对与删除都要摘掉对方那一行: 否则同一对会留下两行
		if (mode == MedianLink.PAIR or toggle_off) and _median_link_touches(row, peer_edge, peer_lane):
			continue
		kept.append(row)
	if toggle_off or mode == MedianLink.NONE:
		kept.append(PackedInt32Array([edge, lane, -1, -1]))
	elif mode == MedianLink.PAIR:
		kept.append(PackedInt32Array([edge, lane, peer_edge, peer_lane]))
	if kept.is_empty():
		pairs.erase(nid)
	else:
		pairs[nid] = kept


# @AI:FN <=set_median_link ; true when this pair is already stored in either order
func _pair_exists(nid: int, edge: int, lane: int, peer_edge: int, peer_lane: int) -> bool:
	if peer_edge < 0 or peer_lane < 0:
		return false
	for row in pairs.get(nid, []):
		if not row is PackedInt32Array or row.size() < 4:
			continue
		if int(row[2]) < 0 or int(row[3]) < 0:
			continue
		var forward := int(row[0]) == edge and int(row[1]) == lane and int(row[2]) == peer_edge and int(row[3]) == peer_lane
		var backward := int(row[0]) == peer_edge and int(row[1]) == peer_lane and int(row[2]) == edge and int(row[3]) == lane
		if forward or backward:
			return true
	return false


# @AI:FN <=set_median_link ; true when the row references this edge-lane run
func _median_link_touches(row: Variant, edge: int, lane: int) -> bool:
	if not row is PackedInt32Array or row.size() < 4:
		return false
	return (int(row[0]) == edge and int(row[1]) == lane) or (int(row[2]) == edge and int(row[3]) == lane)


# @AI:BLOCK tags=junction.marking.clear,link.prune,node.forget
# @AI:FN <=road_graph.gd:clear_junction_markings ; true when at least one seam turned NONE
# @AI:INVARIANT crosswalk slots are never touched here: they can only be hidden, not deleted
func mark_seams_none(node_id: int, seam_keys: PackedStringArray) -> bool:
	var dirty := false
	# @AI:WHY explicit NONE: an AUTO seam keeps painting, so the row would survive the clear
	var forms: Dictionary = markings.get(node_id, {})
	for key in seam_keys:
		if forms.has(key) and int(forms[key]) == RoadEdge.MarkingForm.NONE:
			continue
		forms[key] = RoadEdge.MarkingForm.NONE
		dirty = true
	for key in forms.keys():
		if int(forms[key]) == RoadEdge.MarkingForm.NONE:
			continue
		forms[key] = RoadEdge.MarkingForm.NONE
		dirty = true
	if not forms.is_empty():
		markings[node_id] = forms
	return dirty


# @AI:FN <=road_graph.gd:_forget_node ; drops every seam and median row of one node
func forget_node(nid: int) -> void:
	markings.erase(nid)
	colors.erase(nid)
	patterns.erase(nid)
	medians.erase(nid)
	pairs.erase(nid)


# @AI:FN <=road_graph.gd:remove_edge ; forget every manual median row that referenced the removed edge
func prune_links(edge: int) -> void:
	if pairs.is_empty():
		return
	for nid in pairs.keys():
		var kept: Array = []
		for row in pairs[nid]:
			if not row is PackedInt32Array or row.size() < 4:
				continue
			if int(row[0]) == edge or (int(row[2]) >= 0 and int(row[2]) == edge):
				continue
			kept.append(row)
		if kept.is_empty():
			pairs.erase(nid)
		else:
			pairs[nid] = kept


# @AI:FN <=road_graph.gd:clear ; drops every override, the id allocation is owned elsewhere
func clear_all() -> void:
	markings.clear()
	colors.clear()
	patterns.clear()
	medians.clear()
	pairs.clear()


# @AI:FN <=form_of, color_of, pattern_of ; AUTO when the node or the seam has no row
func _seam_get(target: Dictionary[int, Dictionary], nid: int, key: String, auto_value: int) -> int:
	var inner: Dictionary = target.get(nid, {})
	if inner.is_empty():
		return auto_value
	return int(inner.get(key, auto_value))


# @AI:FN <=set_form, set_color, set_pattern ; AUTO erases the seam, an empty node row follows
# @AI:WHY false: an AUTO write on a node without any row leaves the store untouched
func _seam_set(target: Dictionary[int, Dictionary], nid: int, key: String, value: int, auto_value: int) -> bool:
	if value == auto_value:
		if not target.has(nid):
			return false
		var inner: Dictionary = target[nid]
		inner.erase(key)
		if inner.is_empty():
			target.erase(nid)
	else:
		if not target.has(nid):
			target[nid] = {}
		target[nid][key] = int(value)
	return true
