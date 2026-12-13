class_name RoadMeshHighlight
extends RoadMeshAnchorStore

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_highlight|extends=road_mesh_anchor_store.gd|deps=road_mesh_anchor_store.gd,road_edge.gd,curve_sample.gd,surface_builder.gd,paint_mark.gd,road_geometry.gd,curve_frames.gd,geometry/mesh_ribbon.gd,paint/mesh_marking_rules.gd|next=road_mesh_crosswalk.gd|risk=4
#@ai:tags=hover,highlight,pick,marking,anchor,lane.tint,lane.hover
# @AI:INVARIANT hover state lives in road_mesh_base.gd: this layer only reads and rewrites it
# @AI:INVARIANT a hover change re-uploads the cyan layer only; no rebuild is triggered here


# @AI:BLOCK tags=hover,highlight,lane.hover
# @AI:FN <=main.gd lane hover ; highlight one lane band of the selected edge
func set_hover_lane(index: int) -> void:
	if _hover_lane == index:
		return
	_hover_lane = index
	_rebuild_highlight()


# @AI:FN <=main_base.gd:_sync_lane_highlight ; persistent band under the HUD-selected lane
func set_selected_lane(index: int) -> void:
	if _selected_lane_highlight == index:
		return
	_selected_lane_highlight = index
	_rebuild_highlight()


# @AI:FN <=main.gd marking hover ; highlight one painted slot of the selected edge
func set_hover_marking(slot: int) -> void:
	if _hover_marking == slot:
		return
	_hover_marking = slot
	_rebuild_highlight()


# @AI:FN <=main.gd line tool ; hovered vertex, empty dictionary clears
func set_hover_anchor(anchor: Dictionary) -> void:
	if _same_anchor(_hover_anchor_ref, anchor):
		return
	_hover_anchor_ref = anchor.duplicate()
	_rebuild_highlight()


# @AI:FN <=main.gd line tool ; first picked vertex stays lit until the second pick
func set_pending_anchor(anchor: Dictionary) -> void:
	if _same_anchor(_pending_anchor_ref, anchor):
		return
	_pending_anchor_ref = anchor.duplicate()
	_rebuild_highlight()


# @AI:FN <=selection_presenter.gd:_build_junction_markings ; AUTO colour of a custom link reads its anchors
func anchor_is_yellow(ref: Dictionary) -> bool:
	var anchor := _resolve_anchor(ref)
	return bool(anchor.get("yellow", false))


# @AI:FN <=main.gd tool switch ; line tool shows every exposed vertex
func set_show_anchors(on: bool) -> void:
	if _show_anchors == on:
		return
	_show_anchors = on
	_rebuild_highlight()



# @AI:BLOCK tags=pick,marking,spatial
# @AI:FN <=main.gd line tool ; nearest painted row under the cursor, null when none
# @AI:WHY slot centrelines only: dashed gaps still hover, the click only needs to graze the paint
func pick_marking(point: Vector3, max_dist: float) -> PaintMark:
	var best: PaintMark = null
	var best_distance := max_dist
	if graph == null:
		return best
	_ensure_spatial()
	for eid in _spatial.query_segment(point, point, max_dist):
		if not graph.edges.has(eid):
			continue
		var curve: CurveSample = _edge_curves.get(eid)
		if curve == null:
			continue
		var found := _pick_edge_marking(eid, graph.edges[eid], curve, point, best_distance)
		if found != null:
			best_distance = found.distance
			best = found
	for paint in _transition_paints:
		# @AI:WHY stale cache window: a just deleted seam must not hover before the rebuild lands
		if graph.get_transition_form(
			int(paint["node"]), int(paint["edge_a"]), int(paint["slot_a"]),
			int(paint["edge_b"]), int(paint["slot_b"])) == RoadEdge.MarkingForm.NONE:
			continue
		var points: PackedVector3Array = paint["points"]
		var distance := RoadCurveFrames.distance_to_polyline(point, points)
		if distance >= best_distance:
			continue
		best_distance = distance
		best = PaintMark.new()
		best.kind = PaintMark.Kind.TRANSITION
		best.node = int(paint["node"])
		best.edge_a = int(paint["edge_a"])
		best.slot_a = int(paint["slot_a"])
		best.edge_b = int(paint["edge_b"])
		best.slot_b = int(paint["slot_b"])
		best.distance = distance
	for paint in _crosswalk_paints:
		var distance := _crosswalk_distance(point, paint)
		if distance >= best_distance:
			continue
		best_distance = distance
		best = PaintMark.new()
		best.kind = PaintMark.Kind.CROSSWALK
		best.node = int(paint["node"])
		best.edge = int(paint["edge"])
		best.slot = int(paint["slot"])
		best.distance = distance
	for paint in _custom_paints:
		var points: PackedVector3Array = paint["points"]
		var distance := RoadCurveFrames.distance_to_polyline(point, points) - CUSTOM_PICK_BIAS
		if distance >= best_distance:
			continue
		best_distance = distance
		best = PaintMark.new()
		best.kind = PaintMark.Kind.CUSTOM
		best.id = int(paint["id"])
		best.distance = distance
	return best


# @AI:FN <=pick_marking ; flat distance to the crosswalk box, zero inside
func _crosswalk_distance(point: Vector3, paint: Dictionary) -> float:
	var center: Vector3 = paint["center"]
	var dir: Vector3 = paint["dir"]
	var lat: Vector3 = paint["lat"]
	var delta := point - center
	# @AI:WHY flattened: picking runs on the plan plane, so deck elevation must not bias the reach
	delta.y = 0.0
	var flat_dir := Vector3(dir.x, 0.0, dir.z)
	if flat_dir.length() > RoadGeometry.MIN_LENGTH:
		dir = flat_dir.normalized()
	var along := maxf(absf(delta.dot(dir)) - float(paint["length"]) * 0.5, 0.0)
	var across := maxf(absf(delta.dot(lat)) - float(paint["half"]), 0.0)
	return sqrt(along * along + across * across) + CROSSWALK_PICK_BIAS


# @AI:FN <=pick_marking ; closest paintable slot of one edge, stop line included
func _pick_edge_marking(eid: int, edge: RoadEdge, curve: CurveSample, point: Vector3, max_dist: float) -> PaintMark:
	var best: PaintMark = null
	var best_distance := max_dist
	var span := _marking_span(curve, edge)
	if span.y - span.x < MIN_MARKING_SEGMENT:
		return best
	var clipped := RoadGeometry.clip_curve(curve, span.x, span.y)
	if clipped.size() < 2:
		return best
	var slots: PackedInt32Array = []
	for i in range(1, edge.lane_group.lanes.size()):
		slots.append(i)
	slots.append(RoadEdge.SLOT_LANE_LEFT)
	slots.append(RoadEdge.SLOT_LANE_RIGHT)
	slots.append(RoadEdge.SLOT_CURB_LEFT)
	slots.append(RoadEdge.SLOT_CURB_RIGHT)
	# @AI:WHY every slot shares one clip: shifts depend on span.x only, cache them once
	var row_offsets := RoadCurveFrames.point_offsets(clipped, span.x, curve)
	for slot in slots:
		if edge.get_marking_form(slot) == RoadEdge.MarkingForm.NONE:
			continue
		var geometry := _slot_geometry(edge, slot, curve.half_width)
		if not geometry.valid:
			continue
		var points := MeshRibbon.offset_points(clipped, geometry.offset, Vector3.ZERO, Vector3.ZERO, curve, span.x, row_offsets)
		var distance := RoadCurveFrames.distance_to_polyline(point, points)
		if distance < best_distance:
			best_distance = distance
			best = PaintMark.new()
			best.kind = PaintMark.Kind.EDGE
			best.edge = eid
			best.slot = slot
			best.distance = distance
	if edge.get_marking_form(RoadEdge.SLOT_STOP_LINE) != RoadEdge.MarkingForm.NONE:
		var stop := _pick_stop_line(point, curve, edge, best_distance)
		if stop < best_distance:
			best = PaintMark.new()
			best.kind = PaintMark.Kind.EDGE
			best.edge = eid
			best.slot = RoadEdge.SLOT_STOP_LINE
			best.distance = stop
	return best


# @AI:FN <=_pick_edge_marking ; nearest of the two junction approach stop bands
func _pick_stop_line(point: Vector3, curve: CurveSample, edge: RoadEdge, max_dist: float) -> float:
	if curve.half_width - EDGE_LINE_INSET <= MIN_EDGE_OFFSET:
		return INF
	var best := INF
	if graph.degree(curve.a) >= 3:
		var reach_a := ZEBRA_START_PAD + edge.get_crosswalk_length(false) + STOP_LINE_GAP
		best = minf(best, _stop_band_distance(point, curve, curve.trim_a + reach_a))
	if graph.degree(curve.b) >= 3:
		var reach_b := ZEBRA_START_PAD + edge.get_crosswalk_length(true) + STOP_LINE_GAP
		best = minf(best, _stop_band_distance(point, curve, curve.total - curve.trim_b - reach_b - STOP_LINE_WIDTH))
	return best if best <= max_dist else INF


# @AI:FN <=_pick_stop_line ; flat distance from the point to the full-width stop band
func _stop_band_distance(point: Vector3, curve: CurveSample, station: float) -> float:
	var clipped := RoadGeometry.clip_curve(curve, station, station + STOP_LINE_WIDTH)
	if clipped.size() < 2:
		return INF
	var middle := (clipped[0] + clipped[clipped.size() - 1]) * 0.5
	# @AI:WHY drop the deck elevation: the pick point lives on the plan plane, not the deck
	middle.y = point.y
	var dir := clipped[clipped.size() - 1] - clipped[0]
	if dir.length() < RoadGeometry.MIN_LENGTH:
		return INF
	var curb := curve.half_width - EDGE_LINE_INSET
	var lat := RoadGeometry.lateral(dir.normalized())
	return RoadGeometry.distance_to_segment(point, middle + lat * curb, middle - lat * curb)


# @AI:FN <=main.gd line tool ; cyan overlay for the hovered paint, null clears it
func set_hover_paint(mark: PaintMark) -> void:
	if _same_paint(_hover_paint, mark):
		return
	_hover_paint = mark
	_rebuild_highlight()


# @AI:FN <=set_hover_paint ; identity compare: pick results carry a distance key
func _same_paint(a: PaintMark, b: PaintMark) -> bool:
	if a == null or b == null:
		return a == b
	if a.kind != b.kind:
		return false
	if a.kind == PaintMark.Kind.TRANSITION:
		return (
			a.node == b.node
			and a.edge_a == b.edge_a and a.slot_a == b.slot_a
			and a.edge_b == b.edge_b and a.slot_b == b.slot_b
		)
	if a.kind == PaintMark.Kind.CUSTOM:
		return a.id == b.id
	return a.edge == b.edge and a.slot == b.slot



# @AI:BLOCK tags=highlight,paint
# @AI:FN <=_rebuild_highlight ; highlight one hovered row, transition or crosswalk paint
func _build_paint_highlight(mark: PaintMark, builder: SurfaceBuilder) -> void:
	if mark == null:
		return
	if mark.kind == PaintMark.Kind.TRANSITION:
		var paint := _find_transition_paint(mark)
		if paint.is_empty():
			return
		_highlight_polyline(paint["points"], float(paint["width"]), builder)
		return
	if mark.kind == PaintMark.Kind.CROSSWALK:
		var crosswalk := _find_crosswalk_paint(mark.edge, mark.slot)
		if crosswalk.is_empty():
			return
		_highlight_crosswalk(crosswalk, builder)
		return
	if mark.kind == PaintMark.Kind.CUSTOM:
		var custom := _find_custom_paint(mark.id)
		if custom.is_empty():
			return
		_highlight_polyline(custom["points"], CUSTOM_LINE_WIDTH, builder)
		return
	var eid := mark.edge
	if not graph.edges.has(eid):
		return
	var curve: CurveSample = _edge_curves.get(eid)
	if curve == null:
		return
	_build_marking_highlight(graph.edges[eid], curve, mark.slot, builder)


# @AI:FN <=_build_paint_highlight ; cached transition paint by its two source slots
func _find_transition_paint(mark: PaintMark) -> Dictionary:
	for paint in _transition_paints:
		if (
			int(paint["node"]) == mark.node
			and int(paint["edge_a"]) == mark.edge_a
			and int(paint["slot_a"]) == mark.slot_a
			and int(paint["edge_b"]) == mark.edge_b
			and int(paint["slot_b"]) == mark.slot_b
		):
			return paint
	return {}


# @AI:FN <=_build_paint_highlight ; cached crosswalk box by edge + end slot
func _find_crosswalk_paint(edge: int, slot: int) -> Dictionary:
	for paint in _crosswalk_paints:
		if int(paint["edge"]) == edge and int(paint["slot"]) == slot:
			return paint
	return {}


# @AI:FN <=_build_paint_highlight ; one padded cyan quad over the whole crosswalk box
func _highlight_crosswalk(paint: Dictionary, builder: SurfaceBuilder) -> void:
	var center: Vector3 = paint["center"]
	var dir: Vector3 = paint["dir"]
	var lat: Vector3 = paint["lat"]
	var reach := float(paint["half"]) + HIGHLIGHT_WIDTH_PAD * 0.5
	var half := float(paint["length"]) * 0.5 + HIGHLIGHT_WIDTH_PAD * 0.5
	# @AI:WHY four explicit corners: the overlay must climb with the deck instead of floating flat
	var y := MARK_Y + HIGHLIGHT_LIFT
	builder.add_quad(
		RoadGeometry.at_height(center - dir * half - lat * reach, y),
		RoadGeometry.at_height(center + dir * half - lat * reach, y),
		RoadGeometry.at_height(center + dir * half + lat * reach, y),
		RoadGeometry.at_height(center - dir * half + lat * reach, y), UP)


# @AI:FN <=_build_paint_highlight ; cached custom link centreline by id
func _find_custom_paint(id: int) -> Dictionary:
	for paint in _custom_paints:
		if int(paint["id"]) == id:
			return paint
	return {}


# @AI:FN <=_build_paint_highlight ; padded cyan quads along a paint polyline
func _highlight_polyline(points: PackedVector3Array, width: float, builder: SurfaceBuilder) -> void:
	for i in range(points.size() - 1):
		_highlight_quad(builder, points[i], points[i + 1], width + HIGHLIGHT_WIDTH_PAD)


# @AI:FN <=rebuild, set_hover_* ; rebuilds only the cyan hover layer
# @AI:WHY separate from rebuild: HUD hover must not resample the whole network
func _rebuild_highlight() -> void:
	if _highlight == null:
		return
	var surface := SurfaceBuilder.new(SurfaceBuilder.MARKING_UV_SCALE)
	var edge := graph.edges.get(selected_edge) as RoadEdge
	var curve := _edge_curves.get(selected_edge) as CurveSample
	if edge != null and curve != null:
		if _selected_lane_highlight >= 0 and _selected_lane_highlight < edge.lane_group.lanes.size():
			_build_lane_highlight(edge, curve, _selected_lane_highlight, surface)
		# @AI:WHY dedupe: hover and selection paint the same band and would z-fight
		if _hover_lane >= 0 and _hover_lane != _selected_lane_highlight and _hover_lane < edge.lane_group.lanes.size():
			_build_lane_highlight(edge, curve, _hover_lane, surface)
		if _hover_marking != 0:
			if _hover_marking == RoadEdge.SLOT_CROSSWALK_A or _hover_marking == RoadEdge.SLOT_CROSSWALK_B:
				var crosswalk := _find_crosswalk_paint(selected_edge, _hover_marking)
				if not crosswalk.is_empty():
					_highlight_crosswalk(crosswalk, surface)
			else:
				_build_marking_highlight(edge, curve, _hover_marking, surface)
	if _show_anchors:
		for nid in _paint_anchors:
			var groups: Array = _paint_anchors[nid]
			for group in groups.size():
				var list: Array = groups[group]
				for entry in list:
					var pos: Vector3 = entry["pos"]
					_add_anchor_quad(pos, surface, ANCHOR_DOT_HALF)
	if not _hover_anchor_ref.is_empty():
		var hover := _resolve_anchor(_hover_anchor_ref)
		if not hover.is_empty():
			_add_anchor_quad(hover["pos"], surface, ANCHOR_DOT_HALF * 1.8)
	if not _pending_anchor_ref.is_empty():
		var pending := _resolve_anchor(_pending_anchor_ref)
		if not pending.is_empty():
			_add_anchor_quad(pending["pos"], surface, ANCHOR_DOT_HALF * 1.8)
	if _hover_paint != null:
		_build_paint_highlight(_hover_paint, surface)
	_highlight.upload(surface)



# @AI:BLOCK tags=highlight,lane
# @AI:FN <=_rebuild_highlight ; whole lane band, clamped to the curb like the tint
func _build_lane_highlight(edge: RoadEdge, curve: CurveSample, index: int, builder: SurfaceBuilder) -> void:
	var span := _marking_span(curve, edge)
	if span.y - span.x < MIN_MARKING_SPAN:
		return
	var half := curve.half_width
	var lane_group := edge.lane_group
	var cursor := -lane_group.total_width() * 0.5 + lane_group.offset
	for i in index:
		cursor += lane_group.lanes[i].width
	var lane_start := clampf(cursor, -half + LANE_TINT_CLAMP, half - LANE_TINT_CLAMP)
	var lane_end := clampf(cursor + lane_group.lanes[index].width, -half + LANE_TINT_CLAMP, half - LANE_TINT_CLAMP)
	if lane_end - lane_start < MIN_TINT_WIDTH:
		return
	_build_lane_tint(lane_start, lane_end, span.x, span.y, curve, builder, MARK_Y + HIGHLIGHT_LIFT)


# @AI:FN <=_rebuild_highlight ; highlight one slot by its painted rows, dashed or not
func _build_marking_highlight(edge: RoadEdge, curve: CurveSample, slot: int, builder: SurfaceBuilder) -> void:
	if slot == RoadEdge.SLOT_STOP_LINE:
		_build_stop_highlight(edge, curve, builder)
		return
	var span := _marking_span(curve, edge)
	if span.y - span.x < MIN_MARKING_SEGMENT:
		return
	var geometry := _slot_geometry(edge, slot, curve.half_width)
	if not geometry.valid:
		return
	var clipped := RoadGeometry.clip_curve(curve, span.x, span.y)
	if clipped.size() < 2:
		return
	var color := _slot_color(edge, slot, geometry.color)
	var rows := MeshMarkingRules.form_rows(edge.get_marking_form(slot), geometry.offset, geometry.width, geometry.form, color, edge.get_marking_pattern(slot), geometry.pattern)
	# @AI:WHY rows share one clip: shifts depend on span.x only, cache them once
	var row_offsets := RoadCurveFrames.point_offsets(clipped, span.x, curve)
	for row in rows:
		var points := MeshRibbon.offset_points(clipped, row.offset, Vector3.ZERO, Vector3.ZERO, curve, span.x, row_offsets)
		for i in range(points.size() - 1):
			_highlight_quad(builder, points[i], points[i + 1], row.width + HIGHLIGHT_WIDTH_PAD)


# @AI:FN <=_build_marking_highlight ; stop line row: one band across the carriageway per approach
func _build_stop_highlight(edge: RoadEdge, curve: CurveSample, builder: SurfaceBuilder) -> void:
	if edge.get_marking_form(RoadEdge.SLOT_STOP_LINE) == RoadEdge.MarkingForm.NONE:
		return
	var curb := curve.half_width - EDGE_LINE_INSET
	if curb <= MIN_EDGE_OFFSET:
		return
	var reach_a := ZEBRA_START_PAD + edge.get_crosswalk_length(false) + STOP_LINE_GAP
	var reach_b := ZEBRA_START_PAD + edge.get_crosswalk_length(true) + STOP_LINE_GAP
	if graph.degree(curve.a) >= 3:
		_highlight_stop_band(curve, curb, curve.trim_a + reach_a, builder)
	if graph.degree(curve.b) >= 3:
		_highlight_stop_band(curve, curb, curve.total - curve.trim_b - reach_b - STOP_LINE_WIDTH, builder)


# @AI:FN <=_build_stop_highlight ; full-width quad strip at one stop position
# @AI:WHY mirrors _build_lane_tint: same clip, shared shift table, same quad winding
func _highlight_stop_band(curve: CurveSample, curb: float, s0: float, builder: SurfaceBuilder) -> void:
	_build_lane_tint(curb, -curb, s0, s0 + STOP_LINE_WIDTH, curve, builder, MARK_Y + HIGHLIGHT_LIFT)


# @AI:FN <=_rebuild_highlight ; anchor dot
# @AI:WHY pos.y kept: the slot dot must sit on the deck edge of a graded junction, not on the ground
func _add_anchor_quad(pos: Vector3, builder: SurfaceBuilder, half: float) -> void:
	var y := MARK_Y + HIGHLIGHT_LIFT * 2.0
	builder.add_quad(
		RoadGeometry.at_height(Vector3(pos.x - half, pos.y, pos.z - half), y),
		RoadGeometry.at_height(Vector3(pos.x - half, pos.y, pos.z + half), y),
		RoadGeometry.at_height(Vector3(pos.x + half, pos.y, pos.z + half), y),
		RoadGeometry.at_height(Vector3(pos.x + half, pos.y, pos.z - half), y), UP)
