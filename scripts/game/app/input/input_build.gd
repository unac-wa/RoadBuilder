class_name RoadBuilderInputBuild
extends RoadBuilderInputDelete

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=input_build|extends=input/input_delete.gd|deps=main_base.gd,road_topology.gd,build_mode.gd,road_geometry.gd,road_graph.gd,curve_util.gd|next=input/input_topology.gd|risk=5
#@ai:tags=build,curve.build,curve.arc,transition,junction.capture,height.gate,chain


# @AI:BLOCK tags=build,extend.chain
# @AI:FN build tool: snap target then chain edge through every auto junction
# @AI:WHY chain never closes on _chain_anchor itself: duplicate edges are rejected silently
# @AI:WHY transition mode owns both clicks: no anchor and no chain while it is active
func _build_click(point: Vector3) -> void:
	Log.debug("build click point=(%.1f, %.1f) anchor=%d pending_edge=%d mode=%d" % [point.x, point.z, _chain_anchor, _chain_pending_edge, _build_mode], "main", "_build_click")
	if _build_mode == BuildMode.Kind.TRANSITION:
		_transition_click(point)
		return
	# @AI:WHY curve modes own every click: points are staged, nothing is built before the last
	if _is_curve_mode():
		_curve_click(point)
		return
	# @AI:WHY weld first: a junction beside an existing node leaves an untrimmable sliver
	# @AI:WHY skipped while preserving: collapsing nearby nodes bends the roads they anchor
	if auto_junction and not preserve_curves and _chain_anchor != -1:
		var keep: PackedInt32Array = []
		keep.append(_chain_anchor)
		# @AI:WHY without an anchor a global weld merges nodes of unrelated roads: only the chain anchor may pull nodes together
		graph.weld_nearby(RoadTopology.AUTO_WELD_RADIUS, keep, keep)
	# @AI:WHY deferred split: the confirming click performs the surgery the preview announced
	# @AI:WHY the confirming click already shows the leg: it feeds the junction arm reach test
	if _chain_pending_edge != -1:
		var start := _build_target(_chain_pending_point, point, _build_height_a)
		_chain_pending_edge = -1
		if start == -1:
			return
		_chain_anchor = start
	if _chain_anchor == -1:
		_chain_anchor = _begin_anchor(point)
		Log.info("build anchor=%d" % _chain_anchor, "main", "_build_click")
		_update_info()
		return
	var target := _build_target(point, Vector3.ZERO, _build_height_b)
	if target == -1:
		Log.warn("build target rejected at (%.1f, %.1f)" % [point.x, point.z], "main", "_build_click")
		return
	if target != _chain_anchor:
		# @AI:WHY before the chain: the height decides which crossings become junctions
		_apply_build_height(_chain_anchor, _build_height_a)
		_apply_build_height(target, _build_height_b)
		var reach := _create_chain(_chain_anchor, target)
		Log.info("chain built -> node=%d" % reach, "main", "_build_click")
		# @AI:WHY drop the anchor: straight mode builds one road per click pair, never chains
		_chain_anchor = -1
	_update_info()


# @AI:FN <=_build_click first click ; node anchor, or a previewed split on existing asphalt
# @AI:WHY no graph surgery here: splitting on the first click deformed the road before confirm
# @AI:WHY a junction member is routed through _build_target: the group gains a leg, the member keeps one arm
func _begin_anchor(point: Vector3) -> int:
	var node_id := _snap_target(point, _build_height_a)
	if node_id != -1 and graph.junction_of(node_id) < 0:
		return node_id
	if auto_junction and builder != null:
		var edge_id := builder.pick_edge_at(point, edge_pick, point.y)
		if edge_id != -1:
			_chain_pending_edge = edge_id
			_chain_pending_point = point
			return -1
	return _build_target(point, Vector3.ZERO, _build_height_a)


# @AI:FN <=_build_click ; existing node > capture into a junction group > split road under cursor > fresh node
# @AI:WHY clicking asphalt turns into a T junction: the capture or the split node becomes the chain end
# @AI:WHY the group capture runs before the split: cutting an arm inside the body would free a member
# @AI:VAR leg_hint: the confirming click of a chain, the only direction known before the leg exists
func _build_target(point: Vector3, leg_hint: Vector3 = Vector3.ZERO, target_height := 0.0) -> int:
	var node_id := _snap_target(point, target_height)
	if node_id != -1:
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
		var edge_id := builder.pick_edge_at(point, edge_pick, point.y)
		if edge_id != -1:
			# @AI:WHY height gate: a deck far from this leg never fuses, the node stays a separate level
			if not _edge_height_allows(edge_id, point, target_height):
				return graph.add_node(_snap_point(point), target_height)
			var jid := _topology.junction_at_point(point)
			if jid >= 0:
				var member := _topology.junction_add_leg_node(point, jid, _junction_leg_dir(point, leg_hint), _build_width() * 0.5)
				if member == -1:
					hud.set_info("距离路口过近,角度或间距不足")
					return -1
				return member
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
		fresh = _attach_fresh_node(fresh, target_height)
	return fresh


# @AI:FN <=_build_target ; weld into a nearby node, else capture into a group, else pull onto the road it touches
# @AI:WHY pick radius already covers the half width: touching the asphalt is enough for a T
# @AI:INVARIANT the fresh node never splits a group: on refusal it stays a plain dead end
func _attach_fresh_node(node_id: int, target_height := 0.0) -> int:
	if graph.degree(node_id) > 0:
		return node_id
	var placed := graph.nodes[node_id]
	# @AI:WHY skipped while preserving: the fresh node is kept, only the cursor position snaps
	if not preserve_curves:
		var neighbour := _nearest_other_node(node_id, placed, RoadTopology.AUTO_WELD_RADIUS)
		# @AI:WHY only a completed weld returns the neighbour: a refused weld keeps the fresh node alive
		if neighbour != -1 and absf(graph.get_node_height(neighbour) - target_height) <= RoadGraph.JUNCTION_HEIGHT_THRESHOLD and graph.weld_node(node_id, neighbour):
			return neighbour
	var jid := _topology.junction_at_point(placed)
	if jid >= 0:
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


# @AI:FN <=_attach_fresh_node ; nearest node other than the given one
func _nearest_other_node(node_id: int, placed: Vector3, radius: float) -> int:
	var best := -1
	var best_distance := radius
	for nid in graph.spatial_nodes(placed, placed, radius):
		if nid == node_id:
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
# @AI:WHY one rebuild: the explosion runs after the surgery, the mesh then sees the final grouping
func _settle_junction_groups() -> void:
	if graph.explode_pending_junctions() > 0:
		graph.rebuild()


# @AI:FN <=hud.curve_reset_requested ; drops manual offsets, auto tangents take over
func _on_curve_reset_requested() -> void:
	_begin_edit()
	if _selected_edge != -1 and graph.edges.has(_selected_edge):
		graph.reset_edge_curve(_selected_edge)
		_update_markers()
	_end_edit("curve.reset")
	_sync_history_buttons()


# @AI:BLOCK tags=build.bar,handlers,replace,curve.build,curve.cross
# @AI:FN <=_build_click curve branch ; staged clicks of the arc and complex curve modes
# @AI:SCHEMA curve stages: ARC start + quadratic ctrl + end ; COMPLEX start + 2 ctrl + end
# @AI:INVARIANT no graph write until the last click: cancel leaves the network untouched
# @AI:SYNC road_topology.gd:curve_crossings
func _curve_click(point: Vector3) -> void:
	var need: int = BuildMode.CLICKS[_build_mode]
	_curve_points.append(point)
	if _curve_points.size() < need:
		_update_info()
		return
	var start := _curve_points[0]
	var end := _curve_points[need - 1]
	var offsets: PackedVector3Array
	if _build_mode == BuildMode.Kind.ARC:
		offsets = BuildMode.quadratic_to_cubic(start, _curve_points[1], end)
	else:
		offsets = BuildMode.cubic_offsets(start, _curve_points[1], _curve_points[2], end)
	_curve_points.clear()
	_hide_curve_preview()
	# @AI:WHY _build_target on both ends: it splits exactly, _begin_anchor would defer a split
	_chain_pending_edge = -1
	var from_node := _build_target(start, Vector3.ZERO, _build_height_a)
	var to_node := _build_target(end, Vector3.ZERO, _build_height_b)
	if from_node == -1 or to_node == -1 or from_node == to_node:
		hud.set_info("%s: 起点与终点无效,请重新点击" % BuildMode.LABELS[_build_mode])
		_update_info()
		return
	# @AI:WHY before the crossings: the leg height decides which road it fuses with
	_apply_build_height(from_node, _build_height_a)
	_apply_build_height(to_node, _build_height_b)
	var ends := _cleanup_junction_ends(from_node, to_node)
	if ends.size() < 2:
		hud.set_info("%s: 端点被路口吸收,请换一个位置" % BuildMode.LABELS[_build_mode])
		_update_info()
		return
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
		return
	graph.set_edge_curve(edge_id, offsets[0], offsets[1])
	# @AI:WHY pieces stay ordered along the curve: each split only re-cuts the piece holding its node,
	# @AI:WHY and de Casteljau keeps the shape, so the curve is never re-derived
	var pieces: Array[int] = [edge_id]
	# @AI:VAR seam nodes: a refused pair keeps a plain seam, the near cleanup must not fold it away
	var seams := PackedInt32Array()
	for target in targets:
		var node_id := int(target["node"])
		if not graph.nodes.has(node_id):
			continue
		var in_group := target.has("group")
		var pos: Vector3 = graph.junction_center(node_id) if in_group else graph.nodes[node_id]
		for i in pieces.size():
			# @AI:WHY a group is never reused as a split node: its rep already owns one arm
			var split := _topology.split_for_junction(pieces[i], pos, -1 if in_group else node_id)
			if split.is_empty():
				continue
			var seam := int(split["node"])
			pieces[i] = int(split["lower"])
			pieces.insert(i + 1, int(split["upper"]))
			if in_group:
				seams.append(seam)
				# @AI:WHY the seam becomes a member pair: the curve keeps one arm per member
				_topology.junction_pair_from_seam(seam, int(target["group"]))
			break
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
	var current := edge_id
	if not pieces.is_empty():
		current = pieces[pieces.size() - 1]
	_selected_edge = current if graph.edges.has(current) else -1
	_selected_node = -1
	_selected_lane = 0
	_update_markers()
	_update_info()
	# @AI:WHY report the surviving upper half: crossing splits drop the original edge id
	var shown := _selected_edge if _selected_edge != -1 else edge_id
	hud.set_info("%s #%d 已生成" % [BuildMode.LABELS[_build_mode], shown])


# @AI:FN <=_build_click transition branch ; two end picks become one connector
# @AI:WHY confirm only on the second pick: the first click never mutates the graph
func _transition_click(point: Vector3) -> void:
	if _transition_first.is_empty():
		var arm := _pick_road_arm(point, false)
		if arm.is_empty():
			hud.set_info("过渡曲线: 点击一条道路的端点附近\n先选第一条道路,再选第二条道路")
			return
		_transition_first = arm
		_update_info()
		return
	var first := _transition_first
	var second := _pick_road_arm(point, true)
	_transition_first = {}
	_hide_curve_preview()
	if second.is_empty():
		hud.set_info("过渡曲线: 第二个端点无效,请重新选择")
		_update_info()
		return
	var from_node := _resolve_arm_node(first)
	if from_node == -1:
		hud.set_info("过渡曲线: 第一个端点无法落点,请重新选择")
		_update_info()
		return
	var resolved := first.duplicate()
	resolved["node"] = from_node
	_connect_transition(resolved, second)


# @AI:FN <=_transition_click ; tangent aligned cubic between both chosen ends
# @AI:INVARIANT existing roads keep their control points: only a new edge is added
# @AI:WHY no automatic junction here by design: a transition only joins its two picked ends, so it
# @AI:WHY never splits roads it happens to fly over (unlike the arc/complex build in _curve_click)
func _connect_transition(first: Dictionary, second: Dictionary) -> void:
	var from_node := int(first["node"])
	var to_node := int(second["node"])
	if not graph.nodes.has(from_node) or not graph.nodes.has(to_node) or from_node == to_node:
		hud.set_info("过渡曲线: 两个端点无效或重合,请重新选择")
		return
	if graph.edge_between(from_node, to_node) != -1:
		hud.set_info("这两个端点之间已有道路,无需过渡段")
		return
	# @AI:WHY before the connector lands: both split ends are junctions now and short stubs must fold
	var ends := _cleanup_junction_ends(from_node, to_node)
	if ends.is_empty():
		hud.set_info("过渡曲线: 端点已被路口吸收,请重新选择")
		return
	from_node = int(ends[0])
	to_node = int(ends[1])
	var edge_id := _add_edge(from_node, to_node)
	if edge_id == -1:
		return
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
	_selected_edge = edge_id
	_selected_node = -1
	_selected_lane = 0
	_update_markers()
	_update_info()
	var shape_name := "C 型" if int(plan["shape"]) == BuildMode.Shape.C else "S 型"
	hud.set_info("过渡段 #%d 已生成 · %s · 原道路曲线未改动" % [edge_id, shape_name])
