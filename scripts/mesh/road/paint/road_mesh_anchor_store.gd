class_name RoadMeshAnchorStore
extends RoadMeshTransitionPaint

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_anchor_store|extends=road_mesh_transition_paint.gd|deps=seam_spec.gd,arm_info.gd,node_info.gd,paint_sink.gd,road_graph.gd|next=road_mesh_highlight.gd|risk=4
#@ai:tags=anchor,cache,face.fraction,junction.anchor,custom.link,pick


# @AI:FN <=_build_intersection_surface ; one vertex group per junction arm face
# @AI:INVARIANT frame mirrors _append_anchor_spec: band_sign 1 maps positive offsets to c_left
# @AI:WHY slot geometry not paint rows: deleting a paint keeps its vertex pickable
func _cache_junction_anchors(nid: int, node: NodeInfo, sink: PaintSink) -> void:
	var groups: Array = []
	for arm in node.arms:
		var group: Array = []
		for spec in _arm_anchor_specs(arm, 1.0):
			group.append(_anchor_from_spec(spec, arm.c_left, arm.c_right, -arm.tangent))
		groups.append(group)
	sink.anchors[nid] = groups


# @AI:FN <=_build_custom_lines, paint/road_mesh_highlight.gd:_rebuild_highlight ; anchor reference -> entry, empty when stale
# @AI:WHY empty dictionary: Vector3.ZERO is a legal road position near the origin
func _resolve_anchor(ref: Dictionary) -> Dictionary:
	var nid := int(ref.get("node", -1))
	if not _paint_anchors.has(nid):
		return {}
	var groups: Array = _paint_anchors[nid]
	var group := int(ref.get("group", -1))
	if group < 0 or group >= groups.size():
		return {}
	var list: Array = groups[group]
	var index := int(ref.get("index", -1))
	if index < 0 or index >= list.size():
		return {}
	var entry: Dictionary = list[index]
	return entry


# @AI:FN <=set_hover_anchor ; identity compare ignores the resolved position
func _same_anchor(a: Dictionary, b: Dictionary) -> bool:
	if a.is_empty() and b.is_empty():
		return true
	return (
		int(a.get("node", -1)) == int(b.get("node", -2))
		and int(a.get("group", -1)) == int(b.get("group", -2))
		and int(a.get("index", -1)) == int(b.get("index", -2))
	)


# @AI:FN <=main.gd line tool ; nearest face vertex under the cursor, empty when none
func pick_paint_anchor(point: Vector3, max_dist: float) -> Dictionary:
	var best: Dictionary = {}
	var best_distance := max_dist
	for nid in _paint_anchors:
		var groups: Array = _paint_anchors[nid]
		for group in groups.size():
			var list: Array = groups[group]
			for index in list.size():
				var pos: Vector3 = list[index]["pos"]
				var distance := RoadGeometry.flat_distance(point, pos)
				if distance < best_distance:
					best_distance = distance
					best = {"node": nid, "group": group, "index": index, "pos": pos}
	return best


# @AI:FN <=main.gd line tool ; two vertex picks become one painted link, repeat removes it
# @AI:INVARIANT links store anchor indices: road edits move the paint, deleted vertices drop it
func add_custom_line(a: Dictionary, b: Dictionary, form := RoadEdge.MarkingForm.SOLID, color := RoadEdge.MarkingColor.AUTO, pattern := RoadEdge.MarkingPattern.AUTO) -> bool:
	if graph == null or a.is_empty() or b.is_empty():
		return false
	# @AI:WHY toggle: linking an already linked vertex pair deletes that paint
	# @AI:WHY 循环删干净: 旧存档或重复写入会留下同一对的多行, 只删一行会让"再次点击即删除"失效
	var existing := graph.find_custom_marking(a, b)
	if existing != -1:
		while existing != -1:
			graph.remove_custom_marking(existing)
			existing = graph.find_custom_marking(a, b)
		return false
	graph.add_custom_marking(a, b, form, color, pattern, curve_percent_from_ratio(custom_line_curve_ratio))
	return true
