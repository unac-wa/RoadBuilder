class_name RoadMeshCustomPaint
extends RoadMeshCrosswalk

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_paint_custom_line|extends=road_mesh_crosswalk.gd|deps=road_graph.gd,road_edge.gd,curve_sample.gd,surface_builder.gd,geometry/mesh_ribbon.gd,paint/mesh_marking_rules.gd|next=road_mesh_junction.gd|risk=4
#@ai:tags=custom.line,bezier,bulge,tool,paint.cache


# @AI:BLOCK tags=custom.line,bezier,tool
# @AI:FN <=rebuild, set_custom_line_curve_ratio ; repaint links only
# @AI:WHY one bucket map per colour: every quad lands in the sector cell that owns it
func _rebuild_custom_layer() -> void:
	if _custom_white == null:
		return
	var white: Dictionary[Vector2i, SurfaceBuilder] = {}
	var yellow: Dictionary[Vector2i, SurfaceBuilder] = {}
	var orange: Dictionary[Vector2i, SurfaceBuilder] = {}
	_build_custom_lines(white, yellow, orange)
	_commit_overlay(OVERLAY_CUSTOM_WHITE, white)
	_commit_overlay(OVERLAY_CUSTOM_YELLOW, yellow)
	_commit_overlay(OVERLAY_CUSTOM_ORANGE, orange)


# @AI:FN <=main.gd line curve slider ; handle length as a chord fraction, 0 = straight
func set_custom_line_curve_ratio(ratio: float) -> void:
	var clamped := clampf(ratio, 0.0, CUSTOM_LINE_CURVE_RATIO_MAX)
	if is_equal_approx(custom_line_curve_ratio, clamped):
		return
	custom_line_curve_ratio = clamped
	_rebuild_custom_layer()


# @AI:FN <=_rebuild_custom_layer ; draw every stored link, dropping those whose vertices vanished
# @AI:INVARIANT graph.clear reuses node ids: dead links must not rebind to the new network
func _build_custom_lines(white: Dictionary, yellow: Dictionary, orange: Dictionary) -> void:
	_custom_paints.clear()
	var painters: Dictionary[String, Dictionary] = {"white": white, "yellow": yellow, "orange": orange}
	var kept: Array[Dictionary] = []
	for link in graph.custom_markings:
		var a := _resolve_anchor(link["a"])
		var b := _resolve_anchor(link["b"])
		if a.is_empty() or b.is_empty():
			continue
		kept.append(link)
		# @AI:WHY per-link curve: editing one junction link must not bulge its siblings
		var ratio := custom_line_curve_ratio
		if link.has("curve"):
			ratio = curve_ratio_from_percent(float(link["curve"]))
		var points := _custom_line_points(a["pos"], b["pos"], a["dir"], b["dir"], ratio)
		if points.size() < 2:
			continue
		_custom_paints.append({"id": int(link["id"]), "points": points})
		var form := int(link.get("form", RoadEdge.MarkingForm.SOLID))
		if form == RoadEdge.MarkingForm.AUTO:
			form = RoadEdge.MarkingForm.SOLID
		var color := int(link.get("color", RoadEdge.MarkingColor.AUTO))
		if color == RoadEdge.MarkingColor.AUTO:
			color = RoadEdge.MarkingColor.YELLOW if (bool(a["yellow"]) or bool(b["yellow"])) else RoadEdge.MarkingColor.WHITE
		for row in MeshMarkingRules.form_rows(form, 0.0, CUSTOM_LINE_WIDTH, RoadEdge.MarkingForm.SOLID, color, int(link.get("pattern", RoadEdge.MarkingPattern.AUTO))):
			var target := _paint_buckets(painters, row.color)
			var row_points := MeshRibbon.offset_polyline(points, row.offset)
			if row_points.size() < 2:
				continue
			if row.dash_len > 0.0:
				_draw_dashed_polyline_cells(target, row_points, row.width, row.dash_len, row.dash_period, MARK_Y + CUSTOM_LINE_LIFT)
			else:
				_draw_solid_polyline_cells(target, row_points, row.width, MARK_Y + CUSTOM_LINE_LIFT)
	# @AI:WHY silent filter: rebuild is already running, emitting changed would recurse
	if kept.size() != graph.custom_markings.size():
		graph.custom_markings = kept


# @AI:FN <=_build_custom_lines ; colour -> cell bucket map of that colour
# @AI:SYNC road_mesh_base.gd:_paint_builder ; same colour routing, bucket map instead of a builder
func _paint_buckets(painters: Dictionary, color: int) -> Dictionary:
	match color:
		RoadEdge.MarkingColor.YELLOW:
			return painters["yellow"]
		RoadEdge.MarkingColor.ORANGE:
			return painters["orange"]
	return painters["white"]


# @AI:FN <=_build_custom_lines ; cubic bezier leaving each face along its inward dir
# @AI:WHY handles scale with the chord: short connectors stay tight, long ones arc gently
func _custom_line_points(a: Vector3, b: Vector3, dir_a: Vector3, dir_b: Vector3, ratio: float) -> PackedVector3Array:
	var points: PackedVector3Array = []
	var chord := a.distance_to(b)
	if chord < MIN_MARKING_SEGMENT:
		return points
	var chord_dir := (b - a) / chord
	var reach := minf(chord * maxf(ratio, 0.0), CUSTOM_LINE_CURVE_MAX)
	var tan_a := dir_a if dir_a.length() > RoadGeometry.EPS else chord_dir
	var tan_b := dir_b if dir_b.length() > RoadGeometry.EPS else -chord_dir
	var c1 := a + tan_a.normalized() * reach
	var c2 := b + tan_b.normalized() * reach
	var steps := clampi(int(ceil(chord / CURVE_STEP_LENGTH)), 6, 64)
	for i in range(steps + 1):
		points.append(RoadGeometry.bezier_point(a, c1, c2, b, float(i) / float(steps)))
	return points
