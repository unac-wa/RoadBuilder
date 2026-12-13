class_name RoadMeshCrosswalk
extends RoadMeshHighlight

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_paint_crosswalk|extends=road_mesh_highlight.gd|deps=node_info.gd,road_edge.gd,signal_spec.gd,traffic_light_system.gd,surface_builder.gd,geometry/mesh_ribbon.gd,paint/mesh_marking_rules.gd|next=road_mesh_custom_paint.gd|risk=4
#@ai:tags=crosswalk,zebra,stop.line,target.pad,traffic.light


# @AI:BLOCK tags=crosswalk,traffic,zebra
# @AI:FN <=rebuild ; zebra stripes per junction arm, form read from the edge's end slot
# @AI:WHY s0=trim+0.8 clears the hull edge; stripes 0.45m wide with an adaptive 0.6~0.8m gap
# @AI:WHY stop lines live on the road segment, not in this crosswalk block
# @AI:FN <=road_mesh_builder._task_node ; single node scope, worker thread
# @AI:INVARIANT pickup rows go to sink: the builder cache is written by the main thread only
func _build_crosswalks(info: Dictionary[int, NodeInfo], white: SurfaceBuilder, yellow: SurfaceBuilder, orange: SurfaceBuilder, sink: PaintSink) -> void:
	if not show_crosswalks:
		return
	var painters: Dictionary[String, SurfaceBuilder] = {"white": white, "yellow": yellow, "orange": orange}
	var yv := Vector3(0.0, MARK_Y, 0.0)
	for nid in info:
		var node: NodeInfo = info[nid]
		if not node.is_junction():
			continue
		for arm in node.arms:
			# @AI:WHY absorbed arms own no face: the hull bridges their mouth, a zebra there floats
			if arm.absorbed:
				continue
			var edge: RoadEdge = _snap_edge(arm.edge_id)
			if edge == null:
				continue
			# @AI:WHY arm.at_a, not edge.b == nid: a junction group arm leaves its own member node
			var slot := RoadEdge.SLOT_CROSSWALK_A if arm.at_a else RoadEdge.SLOT_CROSSWALK_B
			var form := edge.get_marking_form(slot)
			if form == RoadEdge.MarkingForm.NONE:
				continue
			var color := edge.get_marking_color(slot)
			if color == RoadEdge.MarkingColor.AUTO:
				color = RoadEdge.MarkingColor.WHITE
			var painter := _paint_builder(painters, color)
			var reach := arm.half_width - ZEBRA_EDGE_PAD
			if reach <= MIN_EDGE_OFFSET:
				continue
			var band := edge.get_crosswalk_length(not arm.at_a)
			var pad := node.get_trim(arm.edge_id) + ZEBRA_START_PAD
			var dir := arm.dir
			# @AI:WHY curve frame: tangent and elevation must both follow the ribbon under the paint
			var face_y := (arm.c_left.y + arm.c_right.y) * 0.5
			var near_y := face_y
			var far_y := face_y
			var curve: CurveSample = _edge_curves.get(arm.edge_id)
			if curve != null:
				var at_a := arm.at_a
				var face_s := curve.trim_a if at_a else curve.total - curve.trim_b
				var step := 1.0 if at_a else -1.0
				var s_mid := face_s + step * (ZEBRA_START_PAD + band * 0.5)
				dir = RoadCurveFrames.dir_at(curve, s_mid) * step
				# @AI:WHY station heights: a level band on a climb sinks under the asphalt and vanishes
				near_y = RoadGeometry.point_at_station(curve, face_s + step * ZEBRA_START_PAD).y
				far_y = RoadGeometry.point_at_station(curve, face_s + step * (ZEBRA_START_PAD + band)).y
			var lat := RoadGeometry.lateral(dir)
			var center := node.pos + dir * (pad + band * 0.5)
			center.y = (near_y + far_y) * 0.5
			var near_pos := center - dir * (band * 0.5)
			var far_pos := center + dir * (band * 0.5)
			near_pos.y = near_y
			far_pos.y = far_y
			sink.crosswalk_paints.append({
				"node": nid,
				"edge": arm.edge_id,
				"slot": slot,
				"center": center,
				"dir": dir,
				"lat": lat,
				"half": reach,
				"length": band,
			})
			if form != RoadEdge.MarkingForm.AUTO:
				_draw_crosswalk_form(center, dir, lat, reach, form, painters, color, yv, edge.get_marking_pattern(slot))
				continue
			# @AI:VAR adaptive pitch: stripe count from the span, then centre them with a 0.6~0.8m gap
			var span := (reach - ZEBRA_WIDTH) - (-arm.half_width + ZEBRA_SIDE_PAD)
			if span > 0.0:
				var count := maxi(1, int(span / ZEBRA_PITCH_TARGET) + 1)
				var pitch := ZEBRA_PITCH_MIN
				if count > 1:
					pitch = clampf(span / float(count - 1), ZEBRA_PITCH_MIN, ZEBRA_PITCH_MAX)
				var used := pitch * float(count - 1)
				var start := -arm.half_width + ZEBRA_SIDE_PAD + (span - used) * 0.5
				# @AI:WHY stripe depth is band-invariant: measure the arm span once, not per stripe
				var stripe_len := near_pos.distance_to(far_pos)
				for i in mini(count, ZEBRA_STRIPE_LIMIT):
					var stripe := start + pitch * float(i)
					painter.add_band_quad(
						near_pos + lat * stripe + yv,
						far_pos + lat * stripe + yv,
						far_pos + lat * (stripe + ZEBRA_WIDTH) + yv,
						near_pos + lat * (stripe + ZEBRA_WIDTH) + yv, UP,
						Vector2(0.0, 0.0), Vector2(0.0, stripe_len), Vector2(1.0, stripe_len), Vector2(1.0, 0.0))


# @AI:FN <=_build_crosswalks ; explicit form replaces zebra with line rows across the arm
func _draw_crosswalk_form(center: Vector3, dir: Vector3, lat: Vector3, reach: float, form: int, painters: Dictionary[String, SurfaceBuilder], color: int, yv: Vector3, pattern := RoadEdge.MarkingPattern.AUTO) -> void:
	for row in MeshMarkingRules.form_rows(form, 0.0, CROSSWALK_LINE_WIDTH, RoadEdge.MarkingForm.SOLID, color, pattern):
		var painter := _paint_builder(painters, row.color)
		var shift := row.offset
		# @AI:VAR row offset runs along the arm: strands stay parallel to the crossing line
		var a := center + dir * shift + lat * -reach + yv
		var b := center + dir * shift + lat * reach + yv
		var points: PackedVector3Array = [a, b]
		if row.dash_len > 0.0:
			MeshRibbon.draw_dashed_polyline(painter, points, row.width, row.dash_len, row.dash_period)
		else:
			MeshRibbon.draw_solid_polyline(painter, points, row.width)


# @AI:SYNC traffic_light_system.gd:rebuild
# @AI:FN <=rebuild ; builds the spec list, delegates node lifecycle to the signal system
# @AI:WHY phase=i%2: alternating arms get opposing green windows
func _build_traffic(info: Dictionary[int, NodeInfo]) -> void:
	if _traffic == null:
		return
	var specs: Array[SignalSpec] = []
	if show_traffic_lights:
		for nid in info:
			var node: NodeInfo = info[nid]
			if not node.is_junction():
				continue
			for i in node.arms.size():
				var arm := node.arms[i]
				# @AI:WHY absorbed arms: a signal pole would stand inside the bridged hull mouth
				if arm.absorbed:
					continue
				var spec := SignalSpec.new()
				spec.node_id = nid
				spec.edge_id = arm.edge_id
				spec.phase = i % 2
				spec.pos = node.pos
				spec.dir = arm.dir
				spec.half_width = arm.half_width
				spec.sidewalk = (arm.sidewalk_left + arm.sidewalk_right) * 0.5
				spec.trim = node.get_trim(arm.edge_id)
				specs.append(spec)
	_traffic.rebuild(specs)
