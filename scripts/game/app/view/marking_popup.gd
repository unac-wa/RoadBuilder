class_name MarkingPopup
extends SelectionPresenter

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=scene_part4_paint_popup|extends=selection_presenter.gd|deps=selection_presenter.gd,paint_mark.gd,road_edge.gd,road_mesh_builder.gd,road_geometry.gd,road_graph.gd|callers=main_ui.gd,main_input.gd,main.gd|risk=4
#@ai:split=part4/7|prev=view/selection_presenter.gd|next=main_ui.gd
#@ai:tags=popup,marking.paint,selection.paint,junction.marking,crosswalk,transition,paint.owner,hover.row,junction.rep,junction.degree
# @AI:INVARIANT junction-owned paint selects the node so the junction panel and rows follow
# @AI:INVARIANT transition/custom/crosswalk paint is always junction owned


# @AI:BLOCK tags=selection,paint.owner
# @AI:FN <=_open_marking_popup, _select_click ; junction owning a paint, -1 = plain road paint
func _paint_owner_node(paint: PaintMark, point: Vector3) -> int:
	if paint == null:
		return -1
	if paint.kind == PaintMark.Kind.TRANSITION:
		return paint.node
	if paint.kind == PaintMark.Kind.CUSTOM:
		return _custom_marking_node(paint.id)
	if paint.kind == PaintMark.Kind.CROSSWALK:
		var cw_edge := paint.edge
		if not graph.edges.has(cw_edge):
			return -1
		var cw := graph.edges[cw_edge]
		# @AI:WHY rep: junction designs and every node row are keyed by the group rep
		var cw_node := cw.b if paint.slot == RoadEdge.SLOT_CROSSWALK_B else cw.a
		return graph.junction_rep(cw_node)
	var edge_id := paint.edge
	if not graph.edges.has(edge_id) or not point.is_finite():
		return -1
	var edge := graph.edges[edge_id]
	var reach := edge.width * 0.5 + JUNCTION_PAINT_MARGIN
	if graph.junction_degree(edge.a) >= 3 and RoadGeometry.flat_distance(point, graph.nodes[edge.a]) <= reach:
		return graph.junction_rep(edge.a)
	if graph.junction_degree(edge.b) >= 3 and RoadGeometry.flat_distance(point, graph.nodes[edge.b]) <= reach:
		return graph.junction_rep(edge.b)
	return -1


# @AI:FN <=_open_marking_popup, _select_click ; switch selection to a node, no drag session
func _select_node_for_paint(nid: int) -> void:
	_selected_node = nid
	_selected_edge = -1
	_selected_lane = -1
	_dragging = false
	_drag_grab = Vector3.ZERO
	_update_markers()
	_update_info()


# @AI:FN <=main.gd:_process ; 3D -> HUD hover; junction rows follow their paint key
func _sync_marking_hover_visual(paint: PaintMark) -> void:
	var mark := paint
	if mark == null:
		mark = _popup_mark
	if _selected_node != -1:
		hud.highlight_junction_marking_row(_junction_marking_key_for(mark))
		return
	hud.highlight_marking_row(_marking_slot_for_row(mark))


# @AI:FN <=_sync_marking_hover_visual ; paint -> junction row key, "" when not owned
func _junction_marking_key_for(mark: PaintMark) -> String:
	if mark == null:
		return ""
	if mark.kind == PaintMark.Kind.CUSTOM:
		var id := mark.id
		for link in graph.custom_markings:
			if int(link["id"]) != id:
				continue
			if _link_touches_node(link, _selected_node):
				return _junction_custom_key(id)
			return ""
		return ""
	if mark.kind == PaintMark.Kind.TRANSITION:
		if mark.node != _selected_node:
			return ""
		return _junction_transition_key(mark.node, mark.edge_a, mark.slot_a, mark.edge_b, mark.slot_b)
	# @AI:WHY crosswalk key ignores the selection: the arm node is fixed by the slot end
	if mark.kind != PaintMark.Kind.CROSSWALK or not graph.edges.has(mark.edge):
		return ""
	var arm_node := graph.edges[mark.edge].b if mark.slot == RoadEdge.SLOT_CROSSWALK_B else graph.edges[mark.edge].a
	if graph.junction_degree(arm_node) < 3:
		return ""
	return _junction_crosswalk_key(mark.edge, mark.slot)


# @AI:BLOCK tags=popup,inspector
# @AI:FN <=main_input.gd:_line_click, _process ; select the paint owner and show the quick editor
func _open_marking_popup(paint: PaintMark, point: Vector3 = Vector3.INF) -> void:
	if builder == null or paint == null:
		return
	_popup_mark = paint
	var owner := _paint_owner_node(_popup_mark, point)
	if owner != -1:
		_select_node_for_paint(owner)
	else:
		var edge := _popup_mark.edge if _popup_mark.kind != PaintMark.Kind.TRANSITION else _popup_mark.edge_a
		_selected_node = -1
		_selected_edge = edge if graph.edges.has(edge) else -1
		_selected_lane = 0
		_dragging = false
		_drag_grab = Vector3.ZERO
		_update_markers()
		_update_info()
	var slot := _popup_mark.slot if _popup_mark.kind != PaintMark.Kind.TRANSITION else _popup_mark.slot_a
	var title := hud.marking_label(slot)
	var form := RoadEdge.MarkingForm.SOLID
	var pattern := RoadEdge.MarkingPattern.AUTO
	var color := RoadEdge.MarkingColor.AUTO
	if _popup_mark.kind == PaintMark.Kind.CUSTOM:
		title = "自定义标线"
		form = graph.get_custom_marking_form(paint.id)
		pattern = graph.get_custom_marking_pattern(paint.id)
		color = graph.get_custom_marking_color(paint.id)
	elif _popup_mark.kind == PaintMark.Kind.TRANSITION:
		title = "过渡段 · " + title
		form = graph.get_transition_form(
			paint.node,
			paint.edge_a, paint.slot_a,
			paint.edge_b, paint.slot_b)
		pattern = graph.get_transition_pattern(
			paint.node,
			paint.edge_a, paint.slot_a,
			paint.edge_b, paint.slot_b)
		color = graph.get_transition_color(
			paint.node,
			paint.edge_a, paint.slot_a,
			paint.edge_b, paint.slot_b)
	elif _selected_edge != -1:
		form = graph.edges[_selected_edge].get_marking_form(slot)
		pattern = graph.edges[_selected_edge].get_marking_pattern(slot)
		color = graph.edges[_selected_edge].get_marking_color(slot)
	# @AI:WHY road slot paint has no delete button: only junction/transition paint is removable
	var can_delete := _popup_mark.kind == PaintMark.Kind.CUSTOM or _popup_mark.kind == PaintMark.Kind.TRANSITION or _popup_mark.kind == PaintMark.Kind.CROSSWALK
	# @AI:WHY per-link curve: the popup must show this link's own bulge, not the tool default
	var curve_percent := RoadMeshBuilder.curve_percent_from_ratio(builder.custom_line_curve_ratio)
	if _popup_mark.kind == PaintMark.Kind.CUSTOM:
		curve_percent = graph.get_custom_marking_curve(paint.id)
	# @AI:WHY zebra mode: a crosswalk only owns colour + band length on its arm end
	var is_crosswalk := _popup_mark.kind == PaintMark.Kind.CROSSWALK
	var crosswalk_length := RoadEdge.DEFAULT_CROSSWALK_LENGTH
	if is_crosswalk and graph.edges.has(_popup_mark.edge):
		crosswalk_length = graph.edges[_popup_mark.edge].get_crosswalk_length(_popup_mark.slot == RoadEdge.SLOT_CROSSWALK_B)
	hud.open_marking_popup(
		get_viewport().get_mouse_position(), title, form, pattern, color, curve_percent, can_delete, is_crosswalk, crosswalk_length)
	_sync_marking_hover_visual(_popup_mark)


# @AI:FN <=hud.marking_popup_form_changed ; transition writes both source slots
func _on_popup_form_changed(form: int) -> void:
	_history.begin(graph)
	if _popup_mark == null:
		_history.commit(graph, "popup.form")
		return
	if _popup_mark.kind == PaintMark.Kind.CUSTOM:
		graph.set_custom_marking_form(_popup_mark.id, form)
		_history.commit(graph, "popup.form")
		return
	if _popup_mark.kind == PaintMark.Kind.TRANSITION:
		# @AI:WHY node override: editing one seam must leave both road markings untouched
		graph.set_transition_form(
			_popup_mark.node,
			_popup_mark.edge_a, _popup_mark.slot_a,
			_popup_mark.edge_b, _popup_mark.slot_b, form)
		_history.commit(graph, "popup.form")
		return
	graph.set_marking_form(_popup_mark.edge, _popup_mark.slot, form)
	_history.commit(graph, "popup.form")
	_update_info(false)
	hud.highlight_marking_row(_marking_slot_for_row(_popup_mark))


# @AI:FN <=hud.marking_popup_pattern_changed ; custom link, seam override, or road slot
func _on_popup_pattern_changed(pattern: int) -> void:
	_history.begin(graph)
	if _popup_mark == null:
		_history.commit(graph, "popup.pattern")
		return
	var kind := _popup_mark.kind
	if kind == PaintMark.Kind.CUSTOM:
		graph.set_custom_marking_pattern(_popup_mark.id, pattern)
		_history.commit(graph, "popup.pattern")
		return
	if kind == PaintMark.Kind.TRANSITION:
		graph.set_transition_pattern(
			_popup_mark.node,
			_popup_mark.edge_a, _popup_mark.slot_a,
			_popup_mark.edge_b, _popup_mark.slot_b, pattern)
		_history.commit(graph, "popup.pattern")
		return
	graph.set_marking_pattern(_popup_mark.edge, _popup_mark.slot, pattern)
	_history.commit(graph, "popup.pattern")
	_update_info(false)
	hud.highlight_marking_row(_marking_slot_for_row(_popup_mark))


# @AI:FN <=hud.marking_popup_color_changed ; custom link, seam override, or road slot
func _on_popup_color_changed(color: int) -> void:
	_history.begin(graph)
	if _popup_mark == null:
		_history.commit(graph, "popup.color")
		return
	var kind := _popup_mark.kind
	if kind == PaintMark.Kind.CUSTOM:
		graph.set_custom_marking_color(_popup_mark.id, color)
		_history.commit(graph, "popup.color")
		return
	if kind == PaintMark.Kind.TRANSITION:
		graph.set_transition_color(
			_popup_mark.node,
			_popup_mark.edge_a, _popup_mark.slot_a,
			_popup_mark.edge_b, _popup_mark.slot_b, color)
		_history.commit(graph, "popup.color")
		return
	graph.set_marking_color(_popup_mark.edge, _popup_mark.slot, color)
	_history.commit(graph, "popup.color")
	_update_info(false)
	if kind == PaintMark.Kind.CROSSWALK:
		hud.highlight_junction_marking_row(_junction_crosswalk_key(_popup_mark.edge, _popup_mark.slot))
		return
	hud.highlight_marking_row(_marking_slot_for_row(_popup_mark))


# @AI:FN <=hud.marking_popup_length_changed ; zebra band length of this arm end
func _on_popup_length_changed(value: float) -> void:
	_history.begin(graph)
	if _popup_mark == null or _popup_mark.kind != PaintMark.Kind.CROSSWALK:
		_history.commit(graph, "popup.length")
		return
	if not graph.edges.has(_popup_mark.edge):
		_history.commit(graph, "popup.length")
		return
	graph.set_crosswalk_length(_popup_mark.edge, _popup_mark.slot == RoadEdge.SLOT_CROSSWALK_B, value)
	_history.commit(graph, "popup.length")
	_update_info(false)
	hud.highlight_junction_marking_row(_junction_crosswalk_key(_popup_mark.edge, _popup_mark.slot))


# @AI:FN <=hud.marking_popup_curve_changed ; custom link keeps its own curve, others drive the tool default
func _on_popup_curve_changed(percent: float) -> void:
	_history.begin(graph)
	if _popup_mark != null and _popup_mark.kind == PaintMark.Kind.CUSTOM:
		graph.set_custom_marking_curve(_popup_mark.id, percent)
		_history.commit(graph, "popup.curve")
		return
	_on_line_curve_changed(percent)
	_history.commit(graph, "popup.curve")


# @AI:FN <=hud.marking_popup_delete_requested ; removes junction/transition paint only
func _on_popup_delete_requested() -> void:
	_history.begin(graph)
	if _popup_mark == null:
		_history.commit(graph, "popup.delete")
		return
	var kind := _popup_mark.kind
	# @AI:WHY road slot paint is not removable: ignore a stale click on a hidden button
	if kind != PaintMark.Kind.CUSTOM and kind != PaintMark.Kind.TRANSITION and kind != PaintMark.Kind.CROSSWALK:
		_history.commit(graph, "popup.delete")
		return
	if kind == PaintMark.Kind.CUSTOM:
		graph.remove_custom_marking(_popup_mark.id)
	elif kind == PaintMark.Kind.TRANSITION:
		# @AI:WHY override NONE: hide this seam only, both roads keep their markings
		graph.set_transition_form(
			_popup_mark.node,
			_popup_mark.edge_a, _popup_mark.slot_a,
			_popup_mark.edge_b, _popup_mark.slot_b, RoadEdge.MarkingForm.NONE)
	else:
		graph.set_marking_form(_popup_mark.edge, _popup_mark.slot, RoadEdge.MarkingForm.NONE)
	_history.commit(graph, "popup.delete")
	_popup_mark = null
	hud.close_marking_popup()
	hud.highlight_marking_row(0)
	hud.highlight_junction_marking_row("")
	if _selected_edge != -1 or _selected_node != -1:
		_update_info(false)


# @AI:BLOCK tags=junction.marking,key
# @AI:FN <=hud.junction_marking_form_changed ; "c:" custom link, "x:" crosswalk, "t:" transition seam
func _on_junction_marking_form_changed(key: String, form: int) -> void:
	_history.begin(graph)
	if key.begins_with(MarkingRowKey.CUSTOM_PREFIX):
		graph.set_custom_marking_form(int(key.substr(2)), form)
	elif key.begins_with(MarkingRowKey.CROSSWALK_PREFIX):
		var parts := _parse_crosswalk_key(key)
		if parts.size() == 2:
			graph.set_marking_form(parts[0], parts[1], form)
	elif key.begins_with(MarkingRowKey.TRANSITION_PREFIX):
		var ids := _parse_transition_key(key)
		if ids.size() == 5:
			graph.set_transition_form(ids[0], ids[1], ids[2], ids[3], ids[4], form)
	_history.commit(graph, "junction.marking.form")
	_update_info(false)


# @AI:FN <=hud.junction_marking_pattern_changed ; same key scheme as the form rows
func _on_junction_marking_pattern_changed(key: String, pattern: int) -> void:
	_history.begin(graph)
	if key.begins_with(MarkingRowKey.CUSTOM_PREFIX):
		graph.set_custom_marking_pattern(int(key.substr(2)), pattern)
	elif key.begins_with(MarkingRowKey.CROSSWALK_PREFIX):
		var parts := _parse_crosswalk_key(key)
		if parts.size() == 2:
			graph.set_marking_pattern(parts[0], parts[1], pattern)
	elif key.begins_with(MarkingRowKey.TRANSITION_PREFIX):
		var ids := _parse_transition_key(key)
		if ids.size() == 5:
			graph.set_transition_pattern(ids[0], ids[1], ids[2], ids[3], ids[4], pattern)
	_history.commit(graph, "junction.marking.pattern")
	_update_info(false)


# @AI:FN <=hud.junction_marking_color_changed ; same key scheme as the form rows
func _on_junction_marking_color_changed(key: String, color: int) -> void:
	_history.begin(graph)
	if key.begins_with(MarkingRowKey.CUSTOM_PREFIX):
		graph.set_custom_marking_color(int(key.substr(2)), color)
	elif key.begins_with(MarkingRowKey.CROSSWALK_PREFIX):
		var parts := _parse_crosswalk_key(key)
		if parts.size() == 2:
			graph.set_marking_color(parts[0], parts[1], color)
	elif key.begins_with(MarkingRowKey.TRANSITION_PREFIX):
		var ids := _parse_transition_key(key)
		if ids.size() == 5:
			graph.set_transition_color(ids[0], ids[1], ids[2], ids[3], ids[4], color)
	_history.commit(graph, "junction.marking.color")
	_update_info(false)


# @AI:FN <=hud.junction_marking_remove_requested ; custom link dropped, other rows reset to NONE
func _on_junction_marking_remove_requested(key: String) -> void:
	_history.begin(graph)
	if key.begins_with(MarkingRowKey.CUSTOM_PREFIX):
		graph.remove_custom_marking(int(key.substr(2)))
	elif key.begins_with(MarkingRowKey.CROSSWALK_PREFIX):
		var parts := _parse_crosswalk_key(key)
		if parts.size() == 2:
			graph.set_marking_form(parts[0], parts[1], RoadEdge.MarkingForm.NONE)
	elif key.begins_with(MarkingRowKey.TRANSITION_PREFIX):
		var ids := _parse_transition_key(key)
		if ids.size() == 5:
			graph.set_transition_form(ids[0], ids[1], ids[2], ids[3], ids[4], RoadEdge.MarkingForm.NONE)
	_history.commit(graph, "junction.marking.remove")
	_update_info(false)


# @AI:FN <=hud.junction_markings_clear_requested ; one undo step wipes every seam + custom link
# @AI:INVARIANT crosswalk paint stays: it can only be hidden, never deleted from a junction
func _on_junction_markings_clear_requested() -> void:
	_history.begin(graph)
	if _selected_node == -1 or not graph.nodes.has(_selected_node):
		_history.commit(graph, "marking.clear.all")
		return
	var seam_keys := PackedStringArray()
	if builder != null:
		for seam in builder.get_transition_seams(_selected_node):
			seam_keys.append(RoadGraph.transition_mark_key(
				int(seam["edge_a"]), int(seam["slot_a"]), int(seam["edge_b"]), int(seam["slot_b"])))
	graph.clear_junction_markings(_selected_node, seam_keys)
	_update_info(false)
	_history.commit(graph, "marking.clear.all")


# @AI:FN <=hud.crosswalk_length_changed ; "x:<edge>:<slot>" -> per-end band length
func _on_crosswalk_length_changed(key: String, value: float) -> void:
	_history.begin(graph)
	var parts := _parse_crosswalk_key(key)
	if parts.size() != 2:
		_history.commit(graph, "crosswalk.length")
		return
	graph.set_crosswalk_length(parts[0], parts[1] == RoadEdge.SLOT_CROSSWALK_B, value)
	_history.commit(graph, "crosswalk.length")
	_update_info(false)


# @AI:FN <=hud.crosswalk_color_changed ; crosswalk colour stays on the edge slot
func _on_crosswalk_color_changed(key: String, color: int) -> void:
	_history.begin(graph)
	var parts := _parse_crosswalk_key(key)
	if parts.size() != 2:
		_history.commit(graph, "crosswalk.color")
		return
	graph.set_marking_color(parts[0], parts[1], color)
	_history.commit(graph, "crosswalk.color")
	_update_info(false)


# @AI:FN <=hud.junction_marking_hovered ; HUD row -> 3D paint, "" clears
func _on_junction_marking_hovered(key: String) -> void:
	if builder == null:
		return
	if key.begins_with(MarkingRowKey.CUSTOM_PREFIX):
		var mark := PaintMark.new()
		mark.kind = PaintMark.Kind.CUSTOM
		mark.id = int(key.substr(2))
		builder.set_hover_paint(mark)
		return
	if key.begins_with(MarkingRowKey.CROSSWALK_PREFIX):
		var parts := _parse_crosswalk_key(key)
		if parts.size() == 2:
			var crosswalk_mark := PaintMark.new()
			crosswalk_mark.kind = PaintMark.Kind.CROSSWALK
			crosswalk_mark.edge = parts[0]
			crosswalk_mark.slot = parts[1]
			builder.set_hover_paint(crosswalk_mark)
			return
	if key.begins_with(MarkingRowKey.TRANSITION_PREFIX):
		var ids := _parse_transition_key(key)
		if ids.size() == 5:
			var seam_mark := PaintMark.new()
			seam_mark.kind = PaintMark.Kind.TRANSITION
			seam_mark.node = ids[0]
			seam_mark.edge_a = ids[1]
			seam_mark.slot_a = ids[2]
			seam_mark.edge_b = ids[3]
			seam_mark.slot_b = ids[4]
			builder.set_hover_paint(seam_mark)
			return
	builder.set_hover_paint(null)
