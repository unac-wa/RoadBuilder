class_name RoadBuilderInputBuild
extends RoadBuilderInputDelete

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=input_build|extends=input/input_delete.gd|deps=main_base.gd,road_topology.gd,build_mode.gd,road_geometry.gd,road_graph.gd,curve_util.gd,junction_config.gd,ramp_probe.gd,ramp_port.gd|next=input/input_topology.gd|risk=5
#@ai:tags=build,curve.build,curve.arc,transition,junction.capture,height.gate,chain,ramp,ramp.probe


func _setup_build_assist() -> void:
	_readout = hud.get_node("HUDRoot/HUDStack/BuildReadout")
	_readout.edit_key = _build_key
	_preview.material_override = _preview.material_override.duplicate()
	HudBuildBus.continuous_toggled.connect(_set_continuous_build)
	HudBuildBus.tangent_toggled.connect(_set_tangent_enabled)


func _set_continuous_build(on: bool) -> void:
	_continuous_build = on
	_hover_dirty = true


func _set_tangent_enabled(on: bool) -> void:
	_tangent_enabled = on
	_hover_dirty = true


func _build_step_caption(point: Vector3, snapped: bool) -> String:
	var step := "选择起点"
	if _build_mode == BuildMode.Kind.TRANSITION:
		step = "选择第一条路" if _transition_first.is_empty() else "选择第二条路"
	elif _is_curve_mode():
		step = _curve_step_label(_curve_points.size() + 1, BuildMode.CLICKS[_build_mode])
	elif _chain_origin().is_finite():
		step = "选择终点"
	var display := "%s · %s" % [BuildMode.LABELS[_build_mode], step]
	var constraints := _build_constraint_caption(point, snapped)
	if not constraints.is_empty():
		display += " · " + constraints
	return display


func _build_guides(camera: Camera3D, origin: Vector3, end: Vector3) -> PackedVector2Array:
	var guides := PackedVector2Array()
	if not origin.is_finite():
		return guides
	origin.y = _preview_height_a
	var axis := _build_baseline()
	var span := clampf(origin.distance_to(end) * 1.2, 16.0, 150.0)
	var side := Vector3.UP.cross(axis)
	for anchor in [origin, end]:
		_add_guide(guides, camera, anchor - axis * span, anchor + axis * span)
	_add_guide(guides, camera, origin - side * span, origin + side * span)
	return guides


func _add_guide(guides: PackedVector2Array, camera: Camera3D, a: Vector3, b: Vector3) -> void:
	if not camera.is_position_behind(a) and not camera.is_position_behind(b):
		var viewport := get_viewport().get_visible_rect().grow(24.0)
		var start := camera.unproject_position(a)
		var end := camera.unproject_position(b)
		if start.distance_to(end) < viewport.size.length() * 4.0:
			guides.append(start)
			guides.append(end)


func _build_key(event: InputEventKey) -> bool:
	if _tool != RoadHUD.Tool.BUILD or not _preview_origin().is_finite():
		return false
	if get_viewport().gui_get_focus_owner() is LineEdit or _radial_shown:
		return false
	if _dimensions.active >= 0 and event.keycode == KEY_ESCAPE:
		_dimensions.clear()
		_hover_dirty = true
		return true
	if event.keycode in [KEY_ENTER, KEY_KP_ENTER]:
		var viewport := get_viewport()
		if viewport.gui_get_hovered_control() != null and not _dimensions.is_position_fixed():
			return true
		var hit := _build_hit_at(viewport.get_mouse_position())
		if hit.is_hit():
			_begin_edit()
			_confirm_build(hit.point)
			_end_edit("build")
		return true
	if _build_mode != BuildMode.Kind.TRANSITION and _dimensions.input(event):
		_hover_dirty = true
		return true
	return false


func _back_build_step() -> bool:
	if _tool != RoadHUD.Tool.BUILD or not _has_build_draft():
		return false
	if _dimensions.active >= 0:
		_dimensions.clear()
	elif _curve_points.size() > 1:
		_curve_points.resize(_curve_points.size() - 1)
	else:
		_reset_build_draft()
	_hover_dirty = true
	_update_info()
	return true


func _resolve_build_point(point: Vector3) -> BuildPlacement:
	var placement := BuildPlacement.new()
	if _build_mode == BuildMode.Kind.TRANSITION:
		placement.arm = ArmPick.pick_road_arm(graph, builder, point, node_pick, edge_pick)
		if placement.arm.get("free", false):
			var split := _topology.junction_split_point(int(placement.arm["edge"]), placement.arm["point"])
			if split.is_hit():
				placement.arm["point"] = split.point
			else:
				placement.arm.clear()
		placement.requested = point
		placement.position = placement.arm.get("point", point)
		return placement
	var height := _build_step_height()
	placement.requested = _settle_build_point(point)
	placement.requested.y = height
	placement.position = placement.requested
	if _is_curve_control_step():
		return placement
	var numeric_position := not is_nan(_dimensions.entered_distance()) or not is_nan(_dimensions.entered_bearing())
	if not numeric_position:
		placement.node = _snap_build_node(point, height)
	if placement.node < 0 and (numeric_position or not _snap_point(point).is_equal_approx(_snap_point(placement.requested))):
		placement.node = _snap_build_node(placement.requested, height)
	var origin := _preview_origin()
	if placement.node >= 0:
		placement.position = graph.nodes[placement.node]
		placement.position.y = graph.get_node_height(placement.node)
		var junction := graph.junction_of(placement.node)
		if junction >= 0 and origin.is_finite():
			_resolve_junction_endpoint(placement, junction, _snap_point(placement.position), origin, true)
	elif auto_junction and builder != null and origin.is_finite():
		_resolve_road_endpoint(placement)
	if origin.is_finite() and graph.junction_group(_draft_start_junction) != null:
		var start := _staged_start_placement(origin)
		_resolve_junction_endpoint(start, _draft_start_junction, _snap_point(start.requested), _snap_point(placement.position), true)
		placement.start = start
	return placement


func _snap_build_node(point: Vector3, height: float) -> int:
	var node := _snap_target(point, height)
	var group := graph.junction_group(graph.junction_of(node))
	if group != null and absf(graph.get_node_height(group.rep) - height) > RoadGraph.JUNCTION_HEIGHT_THRESHOLD:
		return -1
	return node


func _resolve_road_endpoint(placement: BuildPlacement) -> void:
	var point := _snap_point(placement.requested)
	var height := placement.requested.y
	var edge := builder.pick_edge_at(point, edge_pick, height)
	if edge >= 0 and not _edge_height_allows(edge, point, height):
		return
	var junction := _topology.junction_at_point(point, height)
	if junction >= 0:
		_resolve_junction_endpoint(placement, junction, point, _preview_origin(), edge >= 0)
		return
	if edge < 0:
		return
	placement.ramp_checked = true
	var control := _curve_points[-1] if _is_curve_mode() else _constraint_origin()
	var tangent := _curve_tangent(point - control, _preview_origin(), point)
	if not tangent.is_zero_approx():
		var port := _ramp_probe_point(point, Vector3.ZERO, height, tangent, RampPort.Kind.MERGE, false)
		if port != null and _topology.junction_split_point(port.main_edge, port.split_point).is_hit():
			placement.edge = port.main_edge
			placement.position = port.port_point
			placement.ramp = port
			return
	var split := _topology.junction_split_point(edge, point)
	if split.is_hit():
		placement.edge = edge
		placement.position = split.point


func _resolve_junction_endpoint(placement: BuildPlacement, junction: int, point: Vector3, other_end: Vector3, required: bool) -> void:
	var capture := _topology.junction_try_capture(point, junction, other_end - point, _build_width() * 0.5, false)
	placement.capture = capture
	if not required and not capture["ok"]:
		return
	placement.junction = junction
	if capture["ok"]:
		placement.position = capture["point"]
		placement.position.y = graph.get_node_height(int(capture["node"]))


func _junction_capture_error(placement: BuildPlacement) -> String:
	if placement.junction < 0 or placement.capture.get("ok", false):
		return ""
	match placement.capture.get("reason", ""):
		"angle":
			return "接入角度不足"
		"gap":
			return "与交口既有道路的间距不足"
		"stub", "reach":
			return "落点与交口端面的距离不符合接入要求"
		"ramp":
			return "匝道连接处无法接入普通道路"
	return "无法接入交口"


func _build_error(placement: BuildPlacement) -> String:
	var origin := _preview_origin()
	var point := placement.position
	if _build_mode == BuildMode.Kind.TRANSITION:
		var candidate := placement.arm
		if candidate.is_empty():
			return "请选择已有路段或端点"
		if _transition_first.is_empty():
			return ""
		if _transition_first["edge"] == candidate["edge"] and (_transition_first["free"] or candidate["free"]):
			return "请选择另一条道路"
		var first_node := int(_transition_first["node"])
		var second_node := int(candidate["node"])
		if first_node >= 0 and second_node >= 0:
			if first_node == second_node:
				return "起点与终点重合"
			var first_junction := graph.junction_of(first_node)
			if first_junction >= 0 and first_junction == graph.junction_of(second_node):
				return "两端位于同一路口内"
			if graph.edge_between(first_node, second_node) >= 0:
				return "这两个端点之间已有道路"
		if RoadGeometry.flat_distance(origin, point) < RoadGeometry.EPS:
			return "起点与终点重合"
		return ""
	var endpoint := origin.is_finite() and not _is_curve_control_step()
	var input_error := _dimensions.error(placement.requested.y, endpoint)
	if not input_error.is_empty():
		return input_error
	if not origin.is_finite():
		return ""
	if _is_curve_control_step():
		return ""
	if placement.start != null:
		var start_error := _junction_capture_error(placement.start)
		if not start_error.is_empty():
			return "起点 · " + start_error
		origin = placement.start.position
	var capture_error := _junction_capture_error(placement)
	if not capture_error.is_empty():
		return capture_error
	if RoadGeometry.flat_distance(origin, point) < RoadGeometry.EPS:
		return "起点与终点重合"
	var start_id := _chain_anchor if _chain_anchor >= 0 else _draft_start_node
	var start_junction := placement.start.junction if placement.start != null else graph.junction_of(start_id)
	var end_junction := placement.junction if placement.junction >= 0 else graph.junction_of(placement.node)
	if end_junction >= 0 and start_junction == end_junction:
		return "两端位于同一路口内"
	if placement.node >= 0 and start_id >= 0 and graph.edge_between(start_id, placement.node) >= 0:
		return "端点之间已有道路"
	return ""


func _finish_segment(end_id: int, tangent: Vector3) -> void:
	_reset_build_draft()
	if not _continuous_build or not graph.nodes.has(end_id):
		return
	_build_height_a = graph.get_node_height(end_id)
	HudBuildBus.heights_updated.emit(_build_height_a, _build_height_b)
	_stage_start(graph.nodes[end_id], end_id, tangent)


# @AI:BLOCK tags=build,extend.chain
# @AI:INVARIANT the staged start, controls and dimensions stay available until a segment is accepted
func _confirm_build(point: Vector3) -> void:
	_hover_dirty = true
	var placement := _resolve_build_point(point)
	var reason := _build_error(placement)
	if not reason.is_empty():
		hud.set_info(reason)
		return
	var position := _snap_point(placement.position)
	Log.debug("build click point=(%.1f, %.1f) anchor=%d pending_edge=%d mode=%d" % [position.x, position.z, _chain_anchor, _chain_pending_edge, _build_mode], "main", "_confirm_build")
	if _build_mode == BuildMode.Kind.TRANSITION and _transition_first.is_empty():
		_transition_first = placement.arm
		_update_info()
		return
	if not _preview_origin().is_finite():
		_dimensions.clear()
		_begin_anchor(placement)
		_update_info()
		return
	if _is_curve_control_step():
		_dimensions.clear_planar_dimensions()
		_curve_points.append(position)
		_update_info()
		return
	# Topology changes can remove the road or node the draft references.
	var original_anchor := _chain_anchor
	var original_pending_edge := _chain_pending_edge
	var original_ids := graph.id_counters()
	if _build_mode == BuildMode.Kind.TRANSITION:
		reason = _build_transition(placement.arm, original_ids)
	elif _is_curve_mode():
		reason = _build_curve(placement, original_ids)
	else:
		reason = _build_straight(placement, original_ids)
	if reason.is_empty():
		return
	_history.rollback(graph)
	_chain_anchor = original_anchor
	_chain_pending_edge = original_pending_edge
	_update_markers()
	_update_info()
	hud.set_info(reason + "\n已保留草稿，可调整落点后重试")


func _validate_segment(original_ids: PackedInt32Array) -> String:
	_settle_junction_groups()
	if graph.id_counters() != original_ids:
		var error := builder.pending_connection_error()
		if not error.is_empty():
			return error
	graph.seed_pending_transition_guides()
	return ""


func _build_straight(placement: BuildPlacement, original_ids: PackedInt32Array) -> String:
	var point := _snap_point(placement.position)
	# @AI:WHY weld first: a junction beside an existing node leaves an untrimmable sliver
	# @AI:WHY skipped while preserving: collapsing nearby nodes bends the roads they anchor
	if auto_junction and not preserve_curves and _chain_anchor != -1:
		var keep: PackedInt32Array = []
		keep.append(_chain_anchor)
		# @AI:WHY without an anchor a global weld merges nodes of unrelated roads: only the chain anchor may pull nodes together
		graph.weld_nearby(maxf(RoadTopology.AUTO_WELD_RADIUS, JunctionConfig.weld_radius), keep, keep)
	# @AI:WHY deferred split: the confirming click performs the surgery the preview announced
	# @AI:WHY the confirming click already shows the leg: it feeds the junction arm reach test
	if _draft_start.is_finite():
		var start_placement := placement.start if placement.start != null else _staged_start_placement(_draft_start)
		var start := _build_target(start_placement, point)
		if start == -1:
			return "建造起点无法连接，请调整位置或角度"
		_chain_anchor = start
	var target := _build_target(placement)
	if target == -1 or target == _chain_anchor or not graph.nodes.has(_chain_anchor):
		return "起终点无法连接，请调整位置或角度"
	if graph.edge_between(_chain_anchor, target) >= 0:
		return "端点之间已有道路"
	var tangent := graph.nodes[target] - graph.nodes[_chain_anchor]
	var reach := _create_chain(_chain_anchor, target)
	if reach == -1 or reach == _chain_anchor or graph.degree(reach) == 0:
		return "端点被路口吸收，请调整道路长度"
	var error := _validate_segment(original_ids)
	if not error.is_empty():
		return error
	_finish_segment(reach, tangent)
	_update_info()
	return ""


# @AI:FN <=_confirm_build first click ; node anchor, or a previewed split on existing asphalt
# @AI:WHY no graph surgery here: splitting on the first click deformed the road before confirm
# @AI:WHY a junction member is routed through _build_target: the group gains a leg, the member keeps one arm
func _begin_anchor(placement: BuildPlacement) -> void:
	var point := _snap_point(placement.position)
	var node_id := placement.node
	var axis := Vector3.ZERO
	var deck := NAN
	var junction := -1
	if node_id >= 0 and builder != null:
		axis = ArmPick.build_axis_at_node(graph, builder, node_id, _selected_edge)
	elif auto_junction and builder != null:
		var picked := ArmPick.build_road_start(graph, builder, point, edge_pick, _build_height_a, _selected_edge)
		_chain_pending_edge = picked.edge
		_chain_pending_point = point
		axis = picked.tangent
		if _chain_pending_edge >= 0:
			junction = _topology.junction_at_point(point, _build_height_a)
			if junction < 0:
				var split := _topology.junction_split_point(_chain_pending_edge, point)
				if split.is_hit():
					deck = split.point.y
					point = split.point
	_stage_start(point, node_id, axis, deck, junction)


func _staged_start_placement(point: Vector3) -> BuildPlacement:
	var placement := BuildPlacement.new()
	placement.requested = _chain_pending_point if _chain_pending_edge >= 0 else point
	placement.requested.y = _draft_start_height()
	placement.position = point
	placement.position.y = placement.requested.y
	placement.node = _draft_start_node
	placement.edge = _chain_pending_edge
	return placement


# @AI:BLOCK tags=ramp,ramp.probe,ramp.attach,edge.trigger
# @AI:SYNC road_topology.gd:attach_ramp_port
# @AI:FN <=_build_straight, _build_curve ; existing node > capture into a junction group > split road under cursor > fresh node
# @AI:WHY clicking asphalt turns into a T junction: the capture or the split node becomes the chain end
# @AI:WHY the group capture runs before the split: cutting an arm inside the body would free a member
# @AI:WHY ramp mouth runs before the centreline split: an endpoint on the asphalt boundary stays there
# @AI:VAR leg_hint: the confirming click of a chain, the only direction known before the leg exists
# @AI:VAR ramp_tangent: explicit branch direction at this endpoint from curve modes; ZERO derives from anchor or leg_hint
func _build_target(placement: BuildPlacement, leg_hint := Vector3.ZERO, ramp_tangent := Vector3.ZERO, ramp_kind := -1) -> int:
	if placement.junction >= 0:
		return _topology.junction_add_captured_leg(placement.junction, placement.capture)
	var point := _snap_point(placement.requested)
	var target_height := placement.requested.y
	var node_id := placement.node if graph.nodes.has(placement.node) else _snap_build_node(point, target_height)
	if node_id != -1:
		point = graph.nodes[node_id]
		var snapped_group := graph.junction_of(node_id)
		if snapped_group < 0:
			return node_id
		# @AI:WHY a member owns one arm: a click on a junction turns the click point into a new leg
		var leg := _topology.junction_add_leg_node(point, snapped_group, _junction_leg_dir(point, leg_hint), _build_width() * 0.5)
		if leg == -1:
			hud.set_info("距离路口过近,角度或间距不足")
			return -1
		return leg
	if auto_junction and builder != null:
		var edge_id := placement.edge if graph.edges.has(placement.edge) else builder.pick_edge_at(point, edge_pick, target_height)
		if edge_id != -1:
			# @AI:WHY height gate: a deck far from this leg never fuses, the node stays a separate level
			if not _edge_height_allows(edge_id, point, target_height):
				return graph.add_node(_snap_point(point), target_height)
			var jid := _topology.junction_at_point(point, target_height)
			if jid >= 0:
				var member := _topology.junction_add_leg_node(point, jid, _junction_leg_dir(point, leg_hint), _build_width() * 0.5)
				if member == -1:
					hud.set_info("距离路口过近,角度或间距不足")
					return -1
				return member
			var ramp := placement.ramp
			if not placement.ramp_checked:
				ramp = _ramp_probe_point(point, leg_hint, target_height, ramp_tangent, ramp_kind)
				if ramp != null and placement.edge >= 0 and ramp.main_edge != edge_id:
					ramp = null
			if ramp != null:
				var branch := graph.add_node(ramp.port_point, ramp.port_point.y)
				var attached := _topology.attach_ramp_port(ramp, branch)
				if not attached.is_empty():
					return branch
				graph.remove_node(branch)
			var split := _topology.split_for_junction(edge_id, point)
			if not split.is_empty():
				var split_node := int(split["node"])
				# @AI:WHY a split next to a dead end leaves a spur: lets the junction take that end
				# @AI:WHY not gated by preserve_curves: the split node owns no curve of its own, it
				# @AI:WHY only sheds a sliver the new junction created, so nothing can be bent here
				_topology.prune_short_stubs(split_node)
				var keep: PackedInt32Array = []
				if _chain_anchor != -1:
					keep.append(_chain_anchor)
				# @AI:WHY split_node sits on the crossed road: only the opposed chain arm trims it
				var planned: Array[Vector3] = []
				if _chain_anchor != -1 and graph.nodes.has(_chain_anchor) and graph.nodes.has(split_node):
					var arm := graph.nodes[_chain_anchor] - graph.nodes[split_node]
					if arm.length() > RoadGeometry.EPS:
						planned.append(arm.normalized())
				elif _chain_anchor == -1 and graph.nodes.has(split_node):
					var hint := leg_hint - graph.nodes[split_node]
					if hint.length() > RoadGeometry.EPS:
						planned.append(hint.normalized())
				_topology.absorb_short_arms(split_node, keep, planned, _build_width() * 0.5)
				if not graph.nodes.has(split_node):
					return _chain_anchor
				return split_node
	var fresh := graph.add_node(_snap_point(point), target_height)
	if auto_junction and builder != null:
		fresh = _attach_fresh_node(fresh, placement, leg_hint, ramp_tangent, ramp_kind)
	return fresh


# @AI:FN <=_build_target, _attach_fresh_node ; endpoint mouth probe, null when no ramp port is valid
# @AI:VAR ramp_kind: explicit role from curve mode; -1 derives merge for chain targets, diverge for leg starts
func _ramp_probe_point(point: Vector3, leg_hint: Vector3, branch_height: float, ramp_tangent: Vector3, ramp_kind: int, report := true) -> RampPort:
	if builder == null:
		return null
	var tangent := ramp_tangent
	var kind := ramp_kind
	if tangent.length() < RoadGeometry.EPS:
		if _chain_anchor != -1 and graph.nodes.has(_chain_anchor):
			tangent = point - graph.nodes[_chain_anchor]
			if kind < 0:
				kind = RampPort.Kind.MERGE
		elif leg_hint != Vector3.ZERO:
			tangent = leg_hint - point
			if kind < 0:
				kind = RampPort.Kind.DIVERGE
	if tangent.length() < RoadGeometry.EPS:
		return null
	if kind < 0:
		kind = RampPort.Kind.MERGE
	var result := RampProbe.probe_endpoint(graph, builder.query_edges_near_segment, builder.get_edge_curve,
		point, tangent, branch_height, kind, _build_width(), PackedInt32Array(), report)
	if result == null or not result.ok:
		return null
	return result.port


# @AI:FN <=_build_curve ; true when nid belongs to a ramp port group
func _is_ramp_node(nid: int) -> bool:
	if not graph.nodes.has(nid):
		return false
	var group := graph.junction_group(graph.junction_of(nid))
	return group != null and group.ramp


# @AI:FN <=_build_curve ; flat tangent from an endpoint offset, falling back to the chord
func _curve_tangent(offset: Vector3, start: Vector3, end: Vector3) -> Vector3:
	if offset.length() > RoadGeometry.EPS:
		return RoadGeometry.flat_normalized(offset)
	var chord := end - start
	if chord.length() > RoadGeometry.EPS:
		return RoadGeometry.flat_normalized(chord)
	return Vector3.ZERO


# @AI:FN <=_build_target ; weld into a nearby node, else capture into a group, else pull onto the road it touches
# @AI:WHY pick radius already covers the half width: touching the asphalt is enough for a T
# @AI:INVARIANT the fresh node never splits a group: on refusal it stays a plain dead end
func _attach_fresh_node(node_id: int, placement: BuildPlacement, leg_hint: Vector3, ramp_tangent: Vector3, ramp_kind: int) -> int:
	if graph.degree(node_id) > 0:
		return node_id
	var placed := graph.nodes[node_id]
	var target_height := placement.requested.y
	# @AI:WHY skipped while preserving: the fresh node is kept, only the cursor position snaps
	if not preserve_curves:
		var neighbour := _nearest_other_node(node_id, placed, maxf(RoadTopology.AUTO_WELD_RADIUS, JunctionConfig.weld_radius), target_height)
		# @AI:WHY only a completed weld returns the neighbour: a refused weld keeps the fresh node alive
		if neighbour != -1 and absf(graph.get_node_height(neighbour) - target_height) <= RoadGraph.JUNCTION_HEIGHT_THRESHOLD and graph.weld_node(node_id, neighbour):
			return neighbour
	var jid := _topology.junction_at_point(placed, target_height)
	if jid >= 0:
		if not placement.capture.is_empty():
			return node_id
		var group := graph.junction_group(jid)
		if group == null or absf(graph.get_node_height(group.rep) - target_height) > RoadGraph.JUNCTION_HEIGHT_THRESHOLD:
			return node_id
		var member := _topology.junction_add_leg_node(placed, jid, _junction_leg_dir(placed, Vector3.ZERO), _build_width() * 0.5)
		if member != -1:
			return member
		# @AI:WHY refusal keeps the fresh node: a capture may not split or weld a member of that group
		return node_id
	# @AI:WHY build height: placed carries y=0, the gate must read the deck this leg aims at
	var edge_id := builder.pick_edge_at(placed, edge_pick, target_height)
	if edge_id == -1 or not graph.edges.has(edge_id):
		return node_id
	# @AI:WHY height gate: a deck far from this leg never splits, the node stays a separate level
	if not _edge_height_allows(edge_id, placed, target_height):
		return node_id
	# @AI:WHY skip the leg just built: splitting it would fold the chain back on itself
	if _chain_anchor != -1 and graph.edges[edge_id].has_node(_chain_anchor):
		return node_id
	var ramp := _ramp_probe_point(placed, leg_hint, target_height, ramp_tangent, ramp_kind)
	if ramp != null:
		var attached := _topology.attach_ramp_port(ramp, node_id)
		if not attached.is_empty():
			return node_id
	var curve: CurveSample = builder.get_edge_curve(edge_id)
	if curve == null or curve.points.size() < 2:
		return node_id
	var target := _nearest_centerline_point(curve, placed)
	graph.move_node(node_id, target)
	var split := _topology.split_for_junction(edge_id, target, node_id)
	if split.is_empty():
		graph.move_node(node_id, placed)
		return node_id
	# @AI:WHY not gated by preserve_curves: only arms shorter than the junction body fold in,
	# @AI:WHY that degenerate sliver carries no curve worth protecting, it would just leave a spur
	_topology.prune_short_stubs(node_id)
	# @AI:WHY keep the chain anchor: welding it into this junction would kill the next leg
	var keep: PackedInt32Array = []
	if _chain_anchor != -1:
		keep.append(_chain_anchor)
	var planned: Array[Vector3] = []
	if _chain_anchor != -1 and graph.nodes.has(_chain_anchor):
		var arm := graph.nodes[_chain_anchor] - graph.nodes[node_id]
		if arm.length() > RoadGeometry.EPS:
			planned.append(arm.normalized())
	_topology.absorb_short_arms(node_id, keep, planned, _build_width() * 0.5)
	if not graph.nodes.has(node_id):
		return _chain_anchor
	return node_id


# @AI:FN <=_attach_fresh_node ; nearest weldable node other than the given one
# @AI:WHY skip unweldable candidates: a member or far deck must not shadow a valid same-deck node
func _nearest_other_node(node_id: int, placed: Vector3, radius: float, target_height := 0.0) -> int:
	var best := -1
	var best_distance := radius
	for nid in graph.spatial_nodes(placed, placed, radius):
		if nid == node_id or not graph.nodes.has(nid) or graph.is_junction_member(nid):
			continue
		if absf(graph.get_node_height(nid) - target_height) > RoadGraph.JUNCTION_HEIGHT_THRESHOLD:
			continue
		var distance := placed.distance_to(graph.nodes[nid])
		if distance < best_distance:
			best_distance = distance
			best = nid
	return best


# @AI:FN <=_attach_fresh_node ; XZ nearest point on the sampled centreline
func _nearest_centerline_point(curve: CurveSample, point: Vector3) -> Vector3:
	if curve.points.size() < 2:
		return point
	return CurveUtil.nearest_point_on_polyline_3d(curve.points, point)


# @AI:FN <=_build_target, _attach_fresh_node ; direction the coming leg uses at the capture point
# @AI:WHY the capture rule reads this as a line only: travel side and outward side are both valid
func _junction_leg_dir(point: Vector3, leg_hint: Vector3) -> Vector3:
	if _chain_anchor != -1 and graph.nodes.has(_chain_anchor):
		return graph.nodes[_chain_anchor] - point
	if leg_hint != Vector3.ZERO:
		return leg_hint - point
	return Vector3.ZERO


# @AI:BLOCK tags=junction.settle,group.explode
# @AI:FN <=_handle_left_click ; turn every plain degree >= 3 node of one click into a junction group
# @AI:INVARIANT an existing group is skipped, so a build never re-splits a protected junction
# @AI:WHY scoped settle: the explosion runs after the surgery and commits only the new groups
func _settle_junction_groups() -> void:
	# @AI:WHY no rebuild: explode_pending_junctions commits its own scoped dirty set and changed signal
	graph.explode_pending_junctions()


# @AI:FN <=hud.curve_reset_requested ; drops manual offsets, auto tangents take over
func _on_curve_reset_requested() -> void:
	_begin_edit()
	if _selected_edge != -1 and graph.edges.has(_selected_edge):
		graph.reset_edge_curve(_selected_edge)
		_update_markers()
	_end_edit("curve.reset")
	_sync_history_buttons()


# @AI:BLOCK tags=build.bar,handlers,replace,curve.build,curve.cross,curve.split
# @AI:FN <=_confirm_build curve branch ; sampled arc or complex curve
# @AI:SCHEMA curve stages: ARC start + quadratic ctrl + end ; COMPLEX start + 2 ctrl + end
# @AI:INVARIANT no graph write until the last click: cancel leaves the network untouched
# @AI:SYNC road_topology_crossings.gd:curve_crossings
# @AI:SYNC road_topology.gd:split_curve_at_targets
func _build_curve(placement: BuildPlacement, original_ids: PackedInt32Array) -> String:
	var start := _snap_point(placement.start.position) if placement.start != null else _curve_points[0]
	var end := _snap_point(placement.position)
	var offsets: PackedVector3Array
	var ctrl_a := Vector3.ZERO
	var ctrl_b := Vector3.ZERO
	if _build_mode == BuildMode.Kind.ARC:
		offsets = BuildMode.quadratic_to_cubic(start, _curve_points[1], end)
		ctrl_a = start + offsets[0]
		ctrl_b = end + offsets[1]
	else:
		offsets = BuildMode.cubic_offsets(start, _curve_points[1], _curve_points[2], end)
		ctrl_a = _curve_points[1]
		ctrl_b = _curve_points[2]
	# @AI:WHY _build_target on both ends: it splits exactly, _begin_anchor would defer a split
	var start_placement := placement.start if placement.start != null else _staged_start_placement(start)
	# @AI:WHY curve endpoint tangents feed the ramp mouth angle: start leaves port, end enters port
	var start_tangent := _curve_tangent(offsets[0], start, end)
	var end_tangent := _curve_tangent(-offsets[1], start, end)
	var from_node := _chain_anchor
	if from_node == -1:
		from_node = _build_target(start_placement, Vector3.ZERO, start_tangent, RampPort.Kind.DIVERGE)
	var to_node := _build_target(placement, Vector3.ZERO, end_tangent, RampPort.Kind.MERGE)
	if from_node == -1 or to_node == -1 or from_node == to_node:
		return "曲线起终点无效，请调整端点"
	# @AI:WHY ramp snap: keep absolute controls and re-derive offsets from the boundary endpoints
	if _is_ramp_node(from_node):
		offsets[0] = ctrl_a - graph.nodes[from_node]
	if _is_ramp_node(to_node):
		offsets[1] = ctrl_b - graph.nodes[to_node]
	var ends := _cleanup_junction_ends(from_node, to_node)
	if ends.size() < 2:
		return "曲线端点被路口吸收，请换一个位置"
	# @AI:WHY sample from the welded ends: a cleanup weld may move a face, and only the drawn curve counts
	# @AI:WHY gated by auto_junction: with the toggle off the build must never split the roads it flies over
	var skip: PackedInt32Array = [int(ends[0]), int(ends[1])]
	# @AI:VAR split targets along the new curve: crossed-road splits plus reused junction nodes
	var targets: Array[Dictionary] = []
	if auto_junction:
		var from_pos := graph.nodes[int(ends[0])]
		var to_pos := graph.nodes[int(ends[1])]
		var samples := BuildMode.sample_curve(from_pos, from_pos + offsets[0], to_pos + offsets[1], to_pos, BuildMode.TRANSITION_SAMPLE)
		var crossings := _topology.curve_crossings(samples, skip, graph.get_node_height(int(ends[0])), graph.get_node_height(int(ends[1])))
		# @AI:WHY apply_crossings writes node into every surviving record: both sources merge into one list
		_topology.apply_crossings(crossings, skip)
		for record in crossings:
			if record.has("node") and graph.nodes.has(int(record["node"])):
				targets.append({"ta": float(record["ta"]), "node": int(record["node"])})
		targets.append_array(_topology.node_hits_on_curve(samples, skip, graph.get_node_height(int(ends[0])), graph.get_node_height(int(ends[1]))))
		_topology.sort_targets_by_ta(targets)
	var edge_id := _add_edge(int(ends[0]), int(ends[1]))
	if edge_id == -1:
		return "曲线端点无法连接"
	graph.set_edge_curve(edge_id, offsets[0], offsets[1])
	# @AI:WHY pieces stay ordered along the curve: each split only re-cuts the piece holding its node,
	# @AI:WHY and de Casteljau keeps the shape, so the curve is never re-derived
	var cut := _topology.split_curve_at_targets(edge_id, targets)
	# @AI:VAR seam nodes: a refused pair keeps a plain seam, the near cleanup must not fold it away
	var seams: PackedInt32Array = cut["seams"]
	for target in targets:
		var nid := int(target["node"])
		if graph.nodes.has(nid):
			_topology.absorb_inside_trim(nid, skip)
	# @AI:WHY after the absorption: a fresh junction left a too close tip or seam behind, drop it now
	var near_keep := skip.duplicate()
	near_keep.append_array(seams)
	for target in targets:
		var nid := int(target["node"])
		if graph.nodes.has(nid) and graph.degree(nid) >= 3:
			_topology.cleanup_near_junction(nid, near_keep)
	var error := _validate_segment(original_ids)
	if not error.is_empty():
		return error
	var current := int(cut["tail"])
	_finish_segment(int(ends[1]), end_tangent)
	_selected_edge = current if graph.edges.has(current) else -1
	_selected_node = -1
	_selected_lane = 0
	_update_markers()
	_update_info()
	# @AI:WHY report the surviving upper half: crossing splits drop the original edge id
	var shown := _selected_edge if _selected_edge != -1 else edge_id
	hud.set_info("%s #%d 已生成" % [BuildMode.LABELS[_build_mode], shown])
	return ""


# @AI:FN <=_confirm_build transition branch ; two end picks become one connector
# @AI:WHY confirm only on the second pick: the first click never mutates the graph
# @AI:INVARIANT existing roads keep their control points: only a new edge is added
# @AI:WHY no automatic junction here by design: a transition only joins its two picked ends, so it
# @AI:WHY never splits roads it happens to fly over
func _build_transition(second: Dictionary, original_ids: PackedInt32Array) -> String:
	var first := _transition_first
	var to_node := _resolve_arm_node(second)
	if not graph.nodes.has(to_node):
		return "过渡曲线的第二个端点无效，请重新选择"
	var from_node := _resolve_arm_node(first)
	if not graph.nodes.has(from_node):
		return "过渡曲线的起点已失效，请返回上一步重新选择"
	if from_node == to_node:
		return "过渡曲线的起终点重合"
	if graph.edge_between(from_node, to_node) != -1:
		return "这两个端点之间已有道路"
	# @AI:WHY before the connector lands: both split ends are junctions now and short stubs must fold
	var ends := _cleanup_junction_ends(from_node, to_node)
	if ends.is_empty():
		return "过渡曲线端点已被路口吸收，请重新选择"
	from_node = int(ends[0])
	to_node = int(ends[1])
	var edge_id := _add_edge(from_node, to_node)
	if edge_id == -1:
		return "过渡曲线端点无法连接"
	var p0 := graph.nodes[from_node]
	var p3 := graph.nodes[to_node]
	var chord := p3 - p0
	var leave_a: Vector3 = first.get("dir", Vector3.ZERO)
	var leave_b: Vector3 = second.get("dir", Vector3.ZERO)
	# @AI:WHY mirror a free arm: either travel side works, the one facing the peer avoids a loop
	if first.get("free", false) and leave_a.dot(chord) < 0.0:
		leave_a = -leave_a
	if second.get("free", false) and leave_b.dot(-chord) < 0.0:
		leave_b = -leave_b
	# @AI:WHY G2 solve: doc section 2-3 shapes C or S from the endpoint curvatures
	var plan := BuildMode.transition_g2(p0, p3, leave_a, leave_b, float(first.get("kappa", 0.0)), float(second.get("kappa", 0.0)))
	var offsets: PackedVector3Array = plan["offsets"]
	graph.set_edge_curve(edge_id, offsets[0], offsets[1])
	# @AI:WHY tangents from the same offsets: a split of this connector must keep its shape
	var tangent_a := offsets[0].normalized() if offsets[0].length() > RoadGeometry.EPS else chord.normalized()
	var tangent_b := offsets[1].normalized() if offsets[1].length() > RoadGeometry.EPS else -chord.normalized()
	graph.set_edge_tangents(edge_id, tangent_a, tangent_b)
	var error := _validate_segment(original_ids)
	if not error.is_empty():
		return error
	_reset_build_draft()
	_selected_edge = edge_id
	_selected_node = -1
	_selected_lane = 0
	_update_markers()
	_update_info()
	var shape_name := "C 型" if int(plan["shape"]) == BuildMode.Shape.C else "S 型"
	hud.set_info("过渡段 #%d 已生成 · %s · 原道路曲线未改动" % [edge_id, shape_name])
	return ""
