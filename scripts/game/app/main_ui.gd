class_name RoadBuilderUI
extends RoadBuilderBase

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=scene_part2_ui_sync|extends=main_base.gd|deps=main_base.gd,junction_marking_entry.gd,marking_row.gd,junction_arm_row.gd,paint_mark.gd,save_slot.gd,session_snapshot.gd|next=main.gd|risk=4
#@ai:split=part2/3|next=main.gd
#@ai:tags=ui.sync,info,markup,arm.gizmo,popup,graph.changed,save.slot,session,stats,network,mileage,autosave,timer,dirty



# @AI:BLOCK tags=markers,gizmo,refresh
# @AI:FN selection visual sync; also pushes edge selection to builder (ribbon rebuild)
func _update_markers() -> void:
	_node_marker.visible = false
	if _selected_node != -1 and graph.nodes.has(_selected_node):
		_node_marker.visible = true
		_node_marker.position = graph.nodes[_selected_node] + Vector3(0.0, NODE_MARKER_LIFT, 0.0)
	if builder != null:
		builder.set_selected_edge(_selected_edge if graph.edges.has(_selected_edge) else -1)
	_update_curve_markers()
	_rebuild_arm_handles()
	_sync_node_dots()


# @AI:FN <=_update_markers ; every node gets a dot while split or merge is active
# @AI:WHY both tools act on a node the user must see: no hidden pick target
func _sync_node_dots() -> void:
	var wanted := _tool == RoadHUD.Tool.SPLIT or _tool == RoadHUD.Tool.MERGE
	if not wanted or _node_dot_mesh == null:
		for dot in _node_dots:
			dot.visible = false
		return
	var ids: Array = graph.nodes.keys()
	ids.sort()
	while _node_dots.size() < ids.size():
		var inst := MeshInstance3D.new()
		inst.mesh = _node_dot_mesh
		inst.material_override = _node_dot_mat
		inst.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		inst.visible = false
		add_child(inst)
		_node_dots.append(inst)
	for i in _node_dots.size():
		var dot := _node_dots[i]
		if i < ids.size():
			dot.visible = true
			dot.position = graph.nodes[int(ids[i])] + Vector3(0.0, NODE_DOT_LIFT, 0.0)
		else:
			dot.visible = false


# @AI:FN <=_update_markers ; shows 4 Bezier markers only in select mode on a valid edge
# @AI:WHY every early-out hides all four: stale handles would show for another edge
func _update_curve_markers() -> void:
	var show := _tool == RoadHUD.Tool.SELECT and _selected_edge != -1 and graph.edges.has(_selected_edge) and builder != null
	if not show:
		_hide_curve_markers()
		return
	var controls := builder.get_edge_control_points(_selected_edge)
	if controls == null:
		_hide_curve_markers()
		return
	# @AI:VAR ends lifted 0.45m, handles 0.55m: handles must never hide behind endpoints
	_ctrl_end_a.position = controls.p0 + Vector3(0.0, CONTROL_END_LIFT, 0.0)
	_ctrl_end_b.position = controls.p3 + Vector3(0.0, CONTROL_END_LIFT, 0.0)
	_ctrl_handle_a.position = controls.ctrl_a + Vector3(0.0, CONTROL_HANDLE_LIFT, 0.0)
	_ctrl_handle_b.position = controls.ctrl_b + Vector3(0.0, CONTROL_HANDLE_LIFT, 0.0)
	_ctrl_end_a.visible = true
	_ctrl_end_b.visible = true
	_ctrl_handle_a.visible = true
	_ctrl_handle_b.visible = true
	_aim_link(_ctrl_link_a, controls.p0, controls.ctrl_a)
	_aim_link(_ctrl_link_b, controls.p3, controls.ctrl_b)


# @AI:FN <=_update_curve_markers ; unit rod stretched along the tangent, drawn flat on the asphalt
# @AI:WHY ground projection: the guide must not cut through the lifted core or the road mesh
func _aim_link(link: MeshInstance3D, from: Vector3, to: Vector3) -> void:
	var delta := to - from
	var length := delta.length()
	link.visible = length > 0.05
	if not link.visible:
		return
	var axis := delta / length
	var side := Vector3.UP.cross(axis).normalized()
	var up := side.cross(axis)
	var mid := (from + to) * 0.5 + Vector3(0.0, LINK_LIFT, 0.0)
	link.transform = Transform3D(Basis(side, axis * length, up), mid)


# @AI:FN <=_update_curve_markers early-outs ; one place hides the Bezier marker set
func _hide_curve_markers() -> void:
	_ctrl_end_a.visible = false
	_ctrl_end_b.visible = false
	_ctrl_handle_a.visible = false
	_ctrl_handle_b.visible = false
	_ctrl_link_a.visible = false
	_ctrl_link_b.visible = false


# @AI:FN <=_update_markers ; one slide gizmo per checked arm
# @AI:INVARIANT handle centres derive from get_arm_face: they always sit on the drawn face
func _rebuild_arm_handles() -> void:
	# @AI:WHY free() not queue_free(): stale gizmos must not linger one frame at old spots
	_clear_hover_gizmo()
	for handle in _arm_handles:
		handle.free()
	_arm_handles.clear()
	_arm_handle_data.clear()
	if _tool != RoadHUD.Tool.SELECT or _selected_node == -1 or builder == null:
		return
	if not graph.nodes.has(_selected_node):
		return
	for edge_id in _selected_arms:
		if not graph.edges.has(edge_id):
			continue
		var face := builder.get_arm_face(_selected_node, edge_id)
		if face == null:
			continue
		var at_b := graph.edges[edge_id].b == _selected_node
		# @AI:WHY anchor strips slide so the gizmo does not drift while slide changes
		var anchor := face.center - face.left * face.lateral - face.outward * face.slide
		var slide_pos := anchor + face.outward * (face.slide + ARM_SLIDE_GAP) + Vector3(0.0, ARM_HANDLE_LIFT, 0.0)
		_arm_handles.append(_make_arm_handle("ArmSlide", _arm_mat_slide, slide_pos, face.outward))
		_arm_handle_data.append(ArmHandleData.new(edge_id, at_b, slide_pos, face))


# @AI:FN <=main.gd:_process ; one gizmo lights up under the cursor, same radii as _select_click
# @AI:WHY select tool only: no other tool acts on a handle, a highlight would promise a drag
func _update_gizmo_hover(hit: PointHit, blocked: bool) -> void:
	if blocked or not hit.is_hit() or _tool != RoadHUD.Tool.SELECT:
		_clear_hover_gizmo()
		return
	if _dragging_arm.is_active() or _dragging_handle != HandleId.NONE:
		_clear_hover_gizmo()
		return
	var point := hit.point
	var arm := _try_pick_arm_handle(point)
	if arm != null:
		var index := _arm_handle_data.find(arm)
		if index != -1:
			_set_hover_gizmo(_arm_handles[index], COLOR_ARM_SLIDE)
			return
	if _selected_edge != -1 and graph.edges.has(_selected_edge) and builder != null:
		var controls := builder.get_edge_control_points(_selected_edge)
		if controls != null:
			if RoadGeometry.flat_distance(point, controls.ctrl_a) < CONTROL_HANDLE_PICK:
				_set_hover_gizmo(_ctrl_handle_a, COLOR_HANDLE_A)
				return
			if RoadGeometry.flat_distance(point, controls.ctrl_b) < CONTROL_HANDLE_PICK:
				_set_hover_gizmo(_ctrl_handle_b, COLOR_HANDLE_B)
				return
	_clear_hover_gizmo()


# @AI:FN <=_rebuild_arm_handles ; single headed arrow pointing away from the junction
func _make_arm_handle(handle_name: String, material: Material, pos: Vector3, dir: Vector3) -> Node3D:
	var handle := Node3D.new()
	handle.name = handle_name
	handle.position = pos
	handle.rotation.y = atan2(dir.x, dir.z)
	_add_arm_rod(handle, 0.0, ARM_SLIDE_LENGTH - ARM_HEAD_LENGTH * 0.5, material)
	_add_arm_head(handle, ARM_SLIDE_LENGTH, material)
	add_child(handle)
	return handle


# @AI:FN <=_make_arm_handle ; shared unit rod stretched along local z
func _add_arm_rod(handle: Node3D, from_z: float, to_z: float, material: Material) -> void:
	var rod := MeshInstance3D.new()
	rod.name = "Rod"
	rod.mesh = _arm_shaft_mesh
	rod.material_override = material
	rod.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	rod.rotation.x = PI * 0.5
	rod.scale = Vector3(1.0, absf(to_z - from_z), 1.0)
	rod.position.z = (from_z + to_z) * 0.5
	handle.add_child(rod)


# @AI:FN <=_make_arm_handle ; cone tip points to local +z
func _add_arm_head(handle: Node3D, z: float, material: Material) -> void:
	var head := MeshInstance3D.new()
	head.name = "Head"
	head.mesh = _arm_head_mesh
	head.material_override = material
	head.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	head.rotation.x = PI * 0.5
	head.position.z = z
	handle.add_child(head)



# @AI:FN <=_update_info ; one line naming what the next staged click places
func _curve_step_label(step: int, need: int) -> String:
	if step <= 1:
		return "点击曲线起点"
	if step >= need:
		return "移动鼠标调整形状,再点击确定终点"
	if need == 3:
		return "点击二阶控制点"
	if step == 2:
		return "点击第一个三阶控制点"
	return "点击第二个三阶控制点"


# @AI:BLOCK tags=info,inspector
# @AI:FN <= nearly every handler ; single writer of HUD values/lanes/info
# @AI:WHY reload_lanes=false keeps lane-button focus during width/height edits
func _update_info(reload_lanes: bool = true) -> void:
	# @AI:WHY every refresh mirrors the bar: mode and constraints have no other writer
	hud.set_build_mode(_build_mode)
	hud.set_build_constraints(_build_constraints)
	hud.set_preserve_curves(_preserve_curves)
	if _selected_edge != -1 and graph.edges.has(_selected_edge):
		var edge := graph.edges[_selected_edge]
		_selected_arms.clear()
		hud.set_selection_mode(RoadHUD.SelectionMode.ROAD)
		hud.clear_junction_arms()
		hud.set_values(edge.width, edge.sidewalk_left, edge.sidewalk_right)
		hud.set_stop_solid_length(edge.stop_solid)
		hud.set_elevation(graph.get_node_height(edge.a), graph.get_node_height(edge.b), edge.vertical_curve_a, edge.vertical_curve_b)
		hud.set_prop_context(edge.get_prop_override(), true)
		hud.set_lane_offset(edge.lane_group.offset)
		hud.set_markings(edge.marking_forms, edge.marking_patterns, edge.marking_colors, edge.lane_group.lane_count(), graph.degree(edge.a) >= 3, graph.degree(edge.b) >= 3)
		hud.set_curve_reset_enabled(true)
		hud.clear_junction_markings()
		hud.set_transition_median_pairs([])
		if builder != null and _popup_mark == null:
			builder.set_hover_paint(null)
		if reload_lanes:
			_selected_lane = edge.lane_group.clamp_index(_selected_lane) if not edge.lane_group.lanes.is_empty() else -1
			hud.set_lanes(edge.lane_group, _selected_lane)
			_sync_lane_highlight()
			hud.set_bike_setbacks(edge.bike_setback_left, edge.bike_setback_right)
		hud.set_info("已选中路段 #%d\n起终点距离约 %.1f m,共 %d 条车道" % [
			_selected_edge, graph.edge_length(_selected_edge), edge.lane_group.lane_count(),
		])
	elif _selected_node != -1 and graph.nodes.has(_selected_node):
		hud.set_selection_mode(RoadHUD.SelectionMode.JUNCTION)
		hud.set_prop_context(graph.get_node_prop_override(_selected_node), true)
		_push_default_params()
		# @AI:WHY both fields: a junction has one elevation, both ends read the same node
		var node_height := graph.get_node_height(_selected_node)
		hud.set_elevation(node_height, node_height, 0.0, 0.0)
		hud.set_curve_reset_enabled(false)
		if reload_lanes:
			_selected_lane = -1
			hud.clear_lanes()
			_sync_lane_highlight()
		hud.set_junction_arms(_build_junction_arms(_selected_node))
		hud.set_junction_markings(_build_junction_markings(_selected_node))
		hud.set_crosswalk_rows(_build_crosswalk_rows(_selected_node))
		hud.set_transition_median(graph.get_transition_median(_selected_node))
		hud.set_transition_median_pairs(_build_median_pair_entries(_selected_node))
		hud.set_info("已选中路口 #%d\n连接 %d 条道路,拖动节点可变形" % [_selected_node, graph.degree(_selected_node)])
	else:
		_selected_arms.clear()
		hud.set_selection_mode(RoadHUD.SelectionMode.NONE)
		hud.set_prop_context(null, false)
		hud.clear_junction_arms()
		hud.clear_junction_markings()
		hud.clear_crosswalk_rows()
		hud.set_transition_median_pairs([])
		if builder != null and _popup_mark == null:
			builder.set_hover_paint(null)
		_push_default_params()
		hud.set_elevation(0.0, 0.0, 0.0, 0.0)
		hud.set_curve_reset_enabled(false)
		if reload_lanes:
			_selected_lane = -1
			hud.clear_lanes()
			_sync_lane_highlight()
		if _tool == RoadHUD.Tool.BUILD:
			var build_hint := "%s · %s" % [BuildMode.LABELS[_build_mode], BuildMode.TIPS[_build_mode]]
			if _is_curve_mode():
				var need: int = BuildMode.CLICKS[_build_mode]
				var step := mini(_curve_points.size() + 1, need)
				build_hint += "\n第 %d/%d 步: %s" % [step, need, _curve_step_label(step, need)]
			elif _build_mode == BuildMode.Kind.TRANSITION and not _transition_first.is_empty():
				build_hint += "\n已选第一条道路端点,再点击另一条道路的端点"
			var constraint_hint := _build_constraints.hint()
			if not constraint_hint.is_empty():
				build_hint += "\n" + constraint_hint
			# @AI:WHY straight ends after one road: only the staged modes keep a live anchor
			if _build_mode == BuildMode.Kind.STRAIGHT:
				build_hint += "\n第 1 击起点,第 2 击终点;每次建成一条道路"
			else:
				build_hint += "\n右键或 Esc 取消当前起点"
			hud.set_info(build_hint)
		elif _tool == RoadHUD.Tool.SELECT:
			hud.set_info("点击节点或路段进行选择,拖动节点形成曲线")
		elif _tool == RoadHUD.Tool.SPLIT:
			hud.set_info("增节点: 点击道路在点击处插入节点")
		elif _tool == RoadHUD.Tool.CROSS:
			if _cross_first_edge == -1:
				hud.set_info("成交口: 先后点击两条道路,在交叉处生成路口")
			else:
				hud.set_info("已选道路 #%d,再点击另一条道路\n在两条道路的交叉处生成路口" % _cross_first_edge)
		elif _tool == RoadHUD.Tool.LINE:
			if _replace_active:
				hud.set_info("道路替换: 点击道路直接替换,或按住左键拖出选框批量替换\n只替换类型与标线,原位置、走向与曲线保持")
			elif _line_first.is_empty():
				hud.set_info("设置标线: 点击青色顶点选起点,再点另一个顶点连线\n顶点涵盖过渡段与路口端面,类型与弧度在顶部可选\n悬停标线高亮,点击可快捷改类型\n右键或 Esc 取消")
			else:
				hud.set_info("已选起点顶点,再点击另一个顶点完成连线\n右键或 Esc 取消")
		elif _tool == RoadHUD.Tool.MERGE:
			hud.set_info("删节点: 点击两段道路之间的节点,合为一段并删除该节点")
		elif _tool == RoadHUD.Tool.EYEDROPPER:
			if _eyedropper != null and _eyedropper.has_snapshot():
				hud.set_info("%s\n点击任意道路重新吸取" % _eyedropper.snapshot_label())
			else:
				hud.set_info("吸管: 点击一条道路吸取其全部参数\n吸取后自动进入建造模式,新道路与原道路完全一致")
		else:
			hud.set_info("点击节点或路段将其删除")
	_refresh_network_stats()


# @AI:BLOCK tags=stats,network,mileage
# @AI:FN <=_on_graph_changed, _update_info ; segments + mileage + junctions, selected leg appended
# @AI:WHY curve arclength: straight node distance under-reports curved roads
func _refresh_network_stats() -> void:
	if hud == null:
		return
	# @AI:WHY skip mid-drag: the curve cache is cold while geometry moves, a per-frame resample would stutter
	if _dragging or _dragging_handle != HandleId.NONE or _dragging_arm.is_active():
		return
	var total_length := 0.0
	for eid in graph.edges:
		var curve: CurveSample = builder.get_edge_curve(int(eid)) if builder != null else null
		if curve != null:
			total_length += curve.drawn_length()
		else:
			total_length += graph.edge_length(int(eid))
	var junctions := 0
	for nid in graph.nodes:
		if graph.degree(int(nid)) >= 3:
			junctions += 1
	var text := "路网 %d 段 · %.2f km · 路口 %d" % [graph.edges.size(), total_length / 1000.0, junctions]
	if _selected_edge != -1 and graph.edges.has(_selected_edge):
		var selected := 0.0
		var selected_curve: CurveSample = builder.get_edge_curve(_selected_edge) if builder != null else null
		if selected_curve != null:
			selected = selected_curve.drawn_length()
		else:
			selected = graph.edge_length(_selected_edge)
		text += "  |  选中 %.1f m" % selected
	if _has_unsaved:
		text += "  ·  未保存"
	if not _autosave_stamp.is_empty():
		text += "  ·  自动保存 %s" % _autosave_stamp
	hud.set_network_stats(text)


# @AI:BLOCK tags=autosave,timer,dirty
# @AI:FN <=main.gd:_process ; idle autosave into a reserved slot, never steals a user slot
# @AI:WHY idle delay: serialising the graph mid-drag would stutter and save half a stroke
func _tick_autosave() -> void:
	if not _has_unsaved or graph == null or graph.nodes.is_empty():
		return
	if _dragging or _dragging_handle != HandleId.NONE or _dragging_arm.is_active():
		return
	if Time.get_ticks_msec() - _dirty_at_msec < AUTOSAVE_IDLE_MSEC:
		return
	_write_autosave()


# @AI:FN <=_tick_autosave, _try_load_default_slot ; writes slot AUTOSAVE_SLOT with a timestamped name
func _write_autosave() -> void:
	var saved_name := "%s%s%s" % [AUTOSAVE_BASE, SaveSlot.NAME_SEPARATOR, SaveSlot.date_stamp()]
	var snapshot := SessionSnapshot.capture(graph, _road_defaults, camera_rig, builder, _auto_junction)
	if not SaveSlot.write(AUTOSAVE_SLOT, saved_name, snapshot):
		Log.warn("autosave failed slot=%d" % AUTOSAVE_SLOT, "main_ui", "_write_autosave")
		# @AI:WHY push the deadline out: a broken disk must not retry every frame
		_dirty_at_msec = Time.get_ticks_msec()
		return
	_has_unsaved = false
	var now := Time.get_datetime_dict_from_system()
	_autosave_stamp = "%02d:%02d" % [int(now["hour"]), int(now["minute"])]
	Log.info("autosave ok slot=%d nodes=%d edges=%d" % [AUTOSAVE_SLOT, graph.nodes.size(), graph.edges.size()], "main_ui", "_write_autosave")
	hud.reload_saves()
	_refresh_network_stats()


# @AI:FN <=_update_info, _apply_arm_drag ; arm rows shown in the junction card
func _build_junction_arms(nid: int) -> Array[JunctionArm]:
	var arms: Array[JunctionArm] = []
	if builder == null or not graph.nodes.has(nid):
		return arms
	var incidents := graph.incident_edges(nid)
	incidents.sort()
	for eid in incidents:
		var face := builder.get_arm_face(nid, eid)
		if face == null:
			continue
		var arm := JunctionArm.new(eid, graph.edges[eid].b == nid)
		arm.label = "道路 #%d · %s端" % [eid, "B" if arm.at_b else "A"]
		arm.lateral = face.lateral
		arm.slide = face.slide
		arms.append(arm)
	return arms


# @AI:FN <=_update_info junction branch ; rows = transition seams + custom links
# @AI:INVARIANT crosswalks live in their own HUD section: they carry a length field
func _build_junction_markings(nid: int) -> Array[JunctionMarkingEntry]:
	var entries: Array[JunctionMarkingEntry] = []
	if not graph.nodes.has(nid):
		return entries
	if builder != null:
		for seam in builder.get_transition_seams(nid):
			var ea := int(seam["edge_a"])
			var sa := int(seam["slot_a"])
			var eb := int(seam["edge_b"])
			var sb := int(seam["slot_b"])
			var seam_form := graph.get_transition_form(nid, ea, sa, eb, sb)
			# @AI:WHY AUTO text: the seam inherits the a-side road slot, so resolve against that edge
			var auto_spec := Vector3i(-1, -1, -1)
			if graph.edges.has(ea):
				auto_spec = hud.auto_marking_spec(graph.edges[ea].lane_group.lanes, sa)
			entries.append(JunctionMarkingEntry.new(
				_junction_transition_key(nid, ea, sa, eb, sb),
				seam_form,
				graph.get_transition_pattern(nid, ea, sa, eb, sb),
				graph.get_transition_color(nid, ea, sa, eb, sb),
				auto_spec))
	for link in graph.custom_markings:
		if not _link_touches_node(link, nid):
			continue
		var id := int(link["id"])
		var link_form := int(link["form"])
		var link_pattern := int(link.get("pattern", RoadEdge.MarkingPattern.AUTO))
		var link_color := int(link.get("color", RoadEdge.MarkingColor.AUTO))
		# @AI:WHY custom link AUTO mirrors the mesh: solid form, single strand, anchor colour
		var link_auto := Vector3i(-1, -1, -1)
		if link_form == RoadEdge.MarkingForm.AUTO or link_pattern == RoadEdge.MarkingPattern.AUTO or link_color == RoadEdge.MarkingColor.AUTO:
			var yellow := false
			if builder != null:
				yellow = builder.anchor_is_yellow(link.get("a", {}) as Dictionary) or builder.anchor_is_yellow(link.get("b", {}) as Dictionary)
			link_auto = Vector3i(
				RoadEdge.MarkingForm.SOLID if link_form == RoadEdge.MarkingForm.AUTO else link_form,
				RoadEdge.MarkingColor.YELLOW if yellow else RoadEdge.MarkingColor.WHITE,
				RoadEdge.MarkingPattern.SINGLE if link_pattern == RoadEdge.MarkingPattern.AUTO else link_pattern)
		entries.append(JunctionMarkingEntry.new(
			_junction_custom_key(id),
			link_form,
			link_pattern,
			link_color,
			link_auto))
	return entries


# @AI:FN <=_update_info junction branch ; one crosswalk row per arm of a real junction
# @AI:INVARIANT length is the arm-end value: the same edge can differ at a and b
func _build_crosswalk_rows(nid: int) -> Array[CrosswalkEntry]:
	var entries: Array[CrosswalkEntry] = []
	if graph.degree(nid) < 3:
		return entries
	var incidents := graph.incident_edges(nid)
	incidents.sort()
	for eid in incidents:
		var edge := graph.edges[eid]
		var at_b := edge.b == nid
		var slot := RoadEdge.SLOT_CROSSWALK_B if at_b else RoadEdge.SLOT_CROSSWALK_A
		entries.append(CrosswalkEntry.new(
			_junction_crosswalk_key(eid, slot),
			edge.get_crosswalk_length(at_b),
			edge.get_marking_color(slot)))
	return entries



# @AI:BLOCK tags=selection,paint.owner
# @AI:FN <=_open_marking_popup, _select_click ; junction owning a paint, -1 = plain road paint
# @AI:INVARIANT transition/custom/crosswalk paint is always junction owned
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
		return cw.b if paint.slot == RoadEdge.SLOT_CROSSWALK_B else cw.a
	var edge_id := paint.edge
	if not graph.edges.has(edge_id) or not point.is_finite():
		return -1
	var edge := graph.edges[edge_id]
	var reach := edge.width * 0.5 + JUNCTION_PAINT_MARGIN
	if graph.degree(edge.a) >= 3 and RoadGeometry.flat_distance(point, graph.nodes[edge.a]) <= reach:
		return edge.a
	if graph.degree(edge.b) >= 3 and RoadGeometry.flat_distance(point, graph.nodes[edge.b]) <= reach:
		return edge.b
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


# @AI:FN <=_process ; 3D -> HUD hover; junction rows follow their paint key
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
	if graph.degree(arm_node) < 3:
		return ""
	return _junction_crosswalk_key(mark.edge, mark.slot)



# @AI:BLOCK tags=popup,inspector
# @AI:FN <=_line_click, _process ; select the paint owner and show the quick editor
# @AI:INVARIANT junction-owned paint selects the node so the junction panel and rows follow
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


# @AI:FN <=hud.junction_marking_form_changed ; "c:" custom link, "x:" crosswalk, "t:" transition seam
func _on_junction_marking_form_changed(key: String, form: int) -> void:
	_history.begin(graph)
	if key.begins_with("c:"):
		graph.set_custom_marking_form(int(key.substr(2)), form)
	elif key.begins_with("x:"):
		var parts := _parse_crosswalk_key(key)
		if parts.size() == 2:
			graph.set_marking_form(parts[0], parts[1], form)
	elif key.begins_with("t:"):
		var ids := _parse_transition_key(key)
		if ids.size() == 5:
			graph.set_transition_form(ids[0], ids[1], ids[2], ids[3], ids[4], form)
	_history.commit(graph, "junction.marking.form")
	_update_info(false)


# @AI:FN <=hud.junction_marking_pattern_changed ; same key scheme as the form rows
func _on_junction_marking_pattern_changed(key: String, pattern: int) -> void:
	_history.begin(graph)
	if key.begins_with("c:"):
		graph.set_custom_marking_pattern(int(key.substr(2)), pattern)
	elif key.begins_with("x:"):
		var parts := _parse_crosswalk_key(key)
		if parts.size() == 2:
			graph.set_marking_pattern(parts[0], parts[1], pattern)
	elif key.begins_with("t:"):
		var ids := _parse_transition_key(key)
		if ids.size() == 5:
			graph.set_transition_pattern(ids[0], ids[1], ids[2], ids[3], ids[4], pattern)
	_history.commit(graph, "junction.marking.pattern")
	_update_info(false)


# @AI:FN <=hud.junction_marking_color_changed ; same key scheme as the form rows
func _on_junction_marking_color_changed(key: String, color: int) -> void:
	_history.begin(graph)
	if key.begins_with("c:"):
		graph.set_custom_marking_color(int(key.substr(2)), color)
	elif key.begins_with("x:"):
		var parts := _parse_crosswalk_key(key)
		if parts.size() == 2:
			graph.set_marking_color(parts[0], parts[1], color)
	elif key.begins_with("t:"):
		var ids := _parse_transition_key(key)
		if ids.size() == 5:
			graph.set_transition_color(ids[0], ids[1], ids[2], ids[3], ids[4], color)
	_history.commit(graph, "junction.marking.color")
	_update_info(false)


# @AI:FN <=hud.junction_marking_remove_requested ; custom link dropped, other rows reset to NONE
func _on_junction_marking_remove_requested(key: String) -> void:
	_history.begin(graph)
	if key.begins_with("c:"):
		graph.remove_custom_marking(int(key.substr(2)))
	elif key.begins_with("x:"):
		var parts := _parse_crosswalk_key(key)
		if parts.size() == 2:
			graph.set_marking_form(parts[0], parts[1], RoadEdge.MarkingForm.NONE)
	elif key.begins_with("t:"):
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
	if key.begins_with("c:"):
		var mark := PaintMark.new()
		mark.kind = PaintMark.Kind.CUSTOM
		mark.id = int(key.substr(2))
		builder.set_hover_paint(mark)
		return
	if key.begins_with("x:"):
		var parts := _parse_crosswalk_key(key)
		if parts.size() == 2:
			var crosswalk_mark := PaintMark.new()
			crosswalk_mark.kind = PaintMark.Kind.CROSSWALK
			crosswalk_mark.edge = parts[0]
			crosswalk_mark.slot = parts[1]
			builder.set_hover_paint(crosswalk_mark)
			return
	if key.begins_with("t:"):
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



# @AI:BLOCK tags=handlers,toggles
# @AI:FN <=hud.crosswalks_toggled ; delegates to builder.set_show_crosswalks
func _on_crosswalks_toggled(on: bool) -> void:
	builder.set_show_crosswalks(on)


# @AI:FN <=hud.lights_toggled ; delegates to builder.set_show_traffic_lights
func _on_lights_toggled(on: bool) -> void:
	builder.set_show_traffic_lights(on)


# @AI:FN <=hud.prop_settings_changed ; every props edit becomes one undo step on the selected edge or node
func _on_prop_settings_changed() -> void:
	var settings := hud.get_prop_edge_settings()
	# @AI:BOUNDARY a missing draft must not reach the graph: null would clear the override
	if settings == null:
		return
	# @AI:WHY node first: a junction/transition selection owns the props draft over any stale edge id
	if _selected_node != -1 and graph.nodes.has(_selected_node):
		_history.begin(graph)
		graph.set_node_prop_override(_selected_node, settings)
		_history.commit(graph, "node.props")
		return
	if _selected_edge == -1 or not graph.edges.has(_selected_edge):
		return
	_history.begin(graph)
	graph.set_edge_prop_override(_selected_edge, settings)
	_history.commit(graph, "edge.props")


# @AI:FN <=hud.prop_override_clear_requested ; drop the edge/node override, fall back to defaults
func _on_prop_override_clear_requested() -> void:
	if _selected_node != -1 and graph.nodes.has(_selected_node):
		_history.begin(graph)
		graph.set_node_prop_override(_selected_node, null)
		_history.commit(graph, "node.props.clear")
		hud.set_prop_context(null, true)
		_update_info(false)
		return
	if _selected_edge == -1 or not graph.edges.has(_selected_edge):
		return
	_history.begin(graph)
	graph.set_edge_prop_override(_selected_edge, null)
	_history.commit(graph, "edge.props.clear")
	hud.set_prop_context(null, true)
	_update_info(false)


# @AI:FN <=hud.transition_median_toggled ; per node switch, the graph emit rebuilds the seam
func _on_transition_median_toggled(on: bool) -> void:
	if _selected_node == -1 or not graph.nodes.has(_selected_node):
		return
	_history.begin(graph)
	graph.set_transition_median(_selected_node, on)
	_history.commit(graph, "transition.median")
	_update_markers()


# @AI:FN <=_update_info junction branch ; one row per median lane of both transition arms
# @AI:WHY deg-2 only: a real junction has no single seam to bridge
func _build_median_pair_entries(nid: int) -> Array[MedianPairEntry]:
	var entries: Array[MedianPairEntry] = []
	if not graph.nodes.has(nid) or graph.degree(nid) != 2 or not graph.get_transition_median(nid):
		return entries
	var incidents := graph.incident_edges(nid)
	incidents.sort()
	if incidents.size() != 2:
		return entries
	var runs: Array[MedianPairEntry] = []
	for eid in incidents:
		var lanes := graph.edges[eid].lane_group.lanes
		for lane_index in lanes.size():
			var lane := lanes[lane_index]
			if not Lane.is_median(lane.kind):
				continue
			runs.append(MedianPairEntry.new(eid, lane_index, lane.kind,
				"道路 #%d · %s %.2fm" % [eid, Lane.kind_label(lane.kind), lane.width]))
	for entry in runs:
		var current := _manual_median_link(nid, entry.edge, entry.lane)
		entry.mode = current.x
		entry.peer_edge = current.y
		entry.peer_lane = current.z
		# @AI:WHY same kind only: joining green to rail would rebuild the old mismatched band
		for other in runs:
			if other.edge == entry.edge or other.kind != entry.kind:
				continue
			entry.peers.append(Vector2i(other.edge, other.lane))
			entry.peer_labels.append("→ 道路 #%d · %s" % [other.edge, Lane.kind_label(other.kind)])
		entries.append(entry)
	return entries


# @AI:FN <=_build_median_pair_entries ; read back one run's manual state, x = RoadGraph.MedianLink
func _manual_median_link(nid: int, edge: int, lane: int) -> Vector3i:
	for row in graph.get_transition_median_pairs(nid):
		if int(row[0]) == edge and int(row[1]) == lane:
			if int(row[2]) < 0:
				return Vector3i(RoadGraph.MedianLink.NONE, -1, -1)
			return Vector3i(RoadGraph.MedianLink.PAIR, int(row[2]), int(row[3]))
		if int(row[2]) == edge and int(row[3]) == lane:
			return Vector3i(RoadGraph.MedianLink.PAIR, int(row[0]), int(row[1]))
	return Vector3i(RoadGraph.MedianLink.AUTO, -1, -1)


# @AI:FN <=hud.transition_median_pair_changed ; manual medians pairing, one graph emit rebuilds the seam
func _on_transition_median_pair_changed(edge: int, lane: int, mode: int, peer_edge: int, peer_lane: int) -> void:
	if _selected_node == -1 or not graph.nodes.has(_selected_node):
		return
	_history.begin(graph)
	graph.set_transition_median_link(_selected_node, edge, lane, mode, peer_edge, peer_lane)
	_history.commit(graph, "transition.median.link")
	# @AI:WHY deferred: the row must not rewrite its own dropdown inside the selection callback
	call_deferred("_update_info")


# @AI:FN <=hud.auto_junction_toggled ; build tool gates every split behind this flag
func _on_auto_junction_toggled(on: bool) -> void:
	_auto_junction = on
	_update_info()


# @AI:FN <=hud.junction_arm_selection_changed ; checked arms own one gizmo pair each
func _on_junction_arm_selection_changed(edges: PackedInt32Array) -> void:
	_selected_arms = edges
	_rebuild_arm_handles()


# @AI:FN <=hud.clear_requested ; resets all selection + graph (ids restart at 1)
func _on_clear_requested() -> void:
	Log.info("clear requested nodes=%d edges=%d" % [graph.nodes.size(), graph.edges.size()], "main_ui", "_on_clear_requested")
	_chain_anchor = -1
	_chain_pending_edge = -1
	_dragging = false
	_dragging_handle = HandleId.NONE
	_clear_selection()
	_preview.visible = false
	# @AI:WHY clear the template too: a wiped network must not keep an absorbed road alive
	_road_template = null
	if _eyedropper != null:
		_eyedropper.clear()
	graph.clear()
	# @AI:WHY drop history with the network: undoing into a cleared document would be a surprise
	_history.reset()
	_sync_history_buttons()
	_has_unsaved = false
	_autosave_stamp = ""
	_update_markers()
	_update_info()



# @AI:BLOCK tags=graph.changed,refresh
# @AI:FN <=road_graph.gd:changed ; GC stale selection ids, then refresh markers
# @AI:WHY selection may outlive its entity when remove_node cascades edges or clear runs
func _on_graph_changed() -> void:
	_hover_dirty = true
	Log.debug("graph changed nodes=%d edges=%d" % [graph.nodes.size(), graph.edges.size()], "main_ui", "_on_graph_changed")
	if _selected_node != -1 and not graph.nodes.has(_selected_node):
		_selected_node = -1
	if _selected_edge != -1 and not graph.edges.has(_selected_edge):
		_selected_edge = -1
		_selected_lane = -1
	if _chain_anchor != -1 and not graph.nodes.has(_chain_anchor):
		_chain_anchor = -1
	if _chain_pending_edge != -1 and not graph.edges.has(_chain_pending_edge):
		_chain_pending_edge = -1
	if _cross_first_edge != -1 and not graph.edges.has(_cross_first_edge):
		_cross_first_edge = -1
	if _popup_mark != null:
		if _popup_mark.kind == PaintMark.Kind.CUSTOM:
			if not graph.has_custom_marking(_popup_mark.id):
				_popup_mark = null
				hud.close_marking_popup()
		else:
			var owner_edge := _popup_mark.edge if _popup_mark.kind != PaintMark.Kind.TRANSITION else _popup_mark.edge_a
			if not graph.edges.has(owner_edge):
				_popup_mark = null
				hud.close_marking_popup()
	if _selected_node == -1:
		_selected_arms.clear()
		_dragging_arm.clear()
	# @AI:WHY every topology edit restarts the autosave idle timer
	_has_unsaved = true
	_dirty_at_msec = Time.get_ticks_msec()
	_update_markers()
	_refresh_network_stats()


# @AI:FN <=hud.lane_add_requested ; selection follows the inserted lane returned by graph
func _on_lane_add_requested() -> void:
	_history.begin(graph)
	if _selected_edge == -1 or not graph.edges.has(_selected_edge):
		_history.commit(graph, "lane.add")
		return
	var edge := graph.edges[_selected_edge]
	var before := _lane_total_width(edge)
	_selected_lane = graph.add_lane(_selected_edge, hud.lane_insert_index())
	hud.set_lanes(edge.lane_group, _selected_lane)
	_sync_lane_highlight()
	_apply_lane_width_delta(edge, _lane_total_width(edge) - before)
	_history.commit(graph, "lane.add")
	_update_info(false)


# @AI:FN <=hud.median_add_requested ; inserts a median at the chosen position
func _on_median_add_requested() -> void:
	_history.begin(graph)
	if _selected_edge == -1 or not graph.edges.has(_selected_edge):
		_history.commit(graph, "median.add")
		return
	var edge := graph.edges[_selected_edge]
	var before := _lane_total_width(edge)
	_selected_lane = graph.add_median(_selected_edge, hud.lane_insert_index())
	hud.set_lanes(edge.lane_group, _selected_lane)
	_sync_lane_highlight()
	_apply_lane_width_delta(edge, _lane_total_width(edge) - before)
	_history.commit(graph, "median.add")
	_update_info(false)


# @AI:FN <=hud.lane_remove_requested ; graph clamps selection when last lane removed
func _on_lane_remove_requested() -> void:
	_history.begin(graph)
	if _selected_edge == -1 or not graph.edges.has(_selected_edge):
		_history.commit(graph, "lane.remove")
		return
	var edge := graph.edges[_selected_edge]
	var before := _lane_total_width(edge)
	_selected_lane = graph.remove_lane(_selected_edge, _selected_lane)
	hud.set_lanes(edge.lane_group, _selected_lane)
	_sync_lane_highlight()
	_apply_lane_width_delta(edge, _lane_total_width(edge) - before)
	_history.commit(graph, "lane.remove")
	_update_info(false)


# @AI:FN <=hud.lane_preset_apply_requested ; bulk replace lanes + marking overrides
func _on_lane_preset_apply_requested(preset: LanePreset) -> void:
	_history.begin(graph)
	if _selected_edge == -1 or not graph.edges.has(_selected_edge) or preset == null:
		_history.commit(graph, "lane.preset")
		return
	var edge := graph.edges[_selected_edge]
	var before := _lane_total_width(edge)
	graph.apply_lane_preset(_selected_edge, preset)
	_selected_lane = 0 if not edge.lane_group.lanes.is_empty() else -1
	_apply_lane_width_delta(edge, _lane_total_width(edge) - before)
	_history.commit(graph, "lane.preset")
	_update_info()


# @AI:FN <=hud.gd width/sidewalk/stop_solid signals (bind RoadEdge.Param) ; edge-scoped
# @AI:WHY falls back to _road_defaults: width slider doubles as "next new road" parameter
func _on_setting_changed(value: float, param: int) -> void:
	_history.begin(graph)
	if _selected_edge != -1 and graph.edges.has(_selected_edge):
		graph.set_edge_param(_selected_edge, param, value)
	elif _road_template != null:
		_road_template.set_param(param, value)
	else:
		_road_defaults.set_param(param, value)
	if param == RoadEdge.Param.WIDTH:
		hud.set_road_width(value)
	# @AI:WHY per-param tag: two different sliders must never collapse into one undo step
	_history.commit(graph, "setting.%d" % param)
	_update_info(false)


# @AI:FN <=hud.gd node_height_changed ; elevation lives on the node, both roads follow
func _on_node_height_changed(at_b: bool, value: float) -> void:
	if _selected_edge == -1 or not graph.edges.has(_selected_edge):
		return
	_history.begin(graph)
	var edge := graph.edges[_selected_edge]
	graph.set_node_height(edge.b if at_b else edge.a, value)
	_history.commit(graph, "node.height")
	_update_info(false)


# @AI:FN <=hud.gd vertical_curve_changed ; edge-scoped param, same routing as the width row
func _on_vertical_curve_changed(at_b: bool, value: float) -> void:
	var param := RoadEdge.Param.VERTICAL_CURVE_B if at_b else RoadEdge.Param.VERTICAL_CURVE_A
	_on_setting_changed(value, param)



# @AI:BLOCK tags=save.slot,session
# @AI:FN <=hud.save_requested ; freeze the live session into one slot
# @AI:WHY slot 0 means create: the HUD needs no free-slot bookkeeping
func _on_save_requested(slot_index: int, slot_name: String) -> void:
	Log.begin_trace("save")
	if graph.nodes.is_empty():
		Log.warn("save rejected: empty road network", "main_ui", "_on_save_requested")
		hud.set_info("路网为空,没有可存档的内容")
		return
	var index := slot_index if slot_index > 0 else SaveSlot.next_index()
	var base_name := slot_name if not slot_name.is_empty() else "存档 %d" % index
	# @AI:WHY date suffix: same text saved twice must still read differently in the dropdown
	var saved_name := "%s%s%s" % [base_name, SaveSlot.NAME_SEPARATOR, SaveSlot.date_stamp()]
	var snapshot := SessionSnapshot.capture(graph, _road_defaults, camera_rig, builder, _auto_junction)
	if not SaveSlot.write(index, saved_name, snapshot):
		Log.error("save failed slot=%d name=%s" % [index, saved_name], "", "main_ui", "_on_save_requested")
		hud.reload_saves(index)
		hud.set_info("保存失败,请检查日志")
		return
	Log.info("save ok slot=%d name=%s nodes=%d edges=%d" % [index, saved_name, graph.nodes.size(), graph.edges.size()], "main_ui", "_on_save_requested")
	hud.reload_saves(index)
	_has_unsaved = false
	hud.set_info("已保存到档位 %d · %s" % [index, saved_name])
	_refresh_network_stats()


# @AI:FN <=main.gd:_ready ; boot into the default slot, false means the caller builds a new scene
# @AI:WHY autosave fallback: a crash without a manual save must not cost the whole session
func _try_load_default_slot() -> bool:
	var slot := SaveSlot.find_by_base_name(SaveSlot.DEFAULT_NAME)
	if slot == null:
		if SaveSlot.read(AUTOSAVE_SLOT) != null:
			Log.info("boot: recovered autosave slot=%d" % AUTOSAVE_SLOT, "main_ui", "_try_load_default_slot")
			_on_load_requested(AUTOSAVE_SLOT)
			return not graph.nodes.is_empty()
		Log.info("boot: no %s slot, start a new scene" % SaveSlot.DEFAULT_NAME, "main_ui", "_try_load_default_slot")
		return false
	Log.info("boot: loading %s slot=%d" % [SaveSlot.DEFAULT_NAME, slot.index], "main_ui", "_try_load_default_slot")
	_on_load_requested(slot.index)
	return not graph.nodes.is_empty()


# @AI:FN <=hud.load_requested ; rebuild topology, defaults, camera pose and display gates
func _on_load_requested(slot_index: int) -> void:
	Log.begin_trace("load")
	var snapshot := SaveSlot.read(slot_index)
	if snapshot == null:
		Log.error("load failed slot=%d: missing or corrupt snapshot" % slot_index, "", "main_ui", "_on_load_requested")
		hud.set_info("档位 %d 没有可读取的存档" % slot_index)
		hud.reload_saves()
		return
	_reset_before_load()
	snapshot.apply_to(graph, _road_defaults, camera_rig, builder)
	# @AI:WHY drop history on load: undoing across two different documents makes no sense
	_history.reset()
	_sync_history_buttons()
	_has_unsaved = false
	_autosave_stamp = ""
	_auto_junction = snapshot.flags.auto_junction
	hud.set_auto_junction(_auto_junction)
	hud.set_crosswalks(snapshot.flags.crosswalks)
	hud.set_lights(snapshot.flags.traffic_lights)
	_push_default_params()
	_update_markers()
	_update_info()
	Log.info("load ok slot=%d nodes=%d edges=%d" % [slot_index, graph.nodes.size(), graph.edges.size()], "main_ui", "_on_load_requested")
	hud.set_info("已读取档位 %d · %d 节点 %d 路段" % [slot_index, graph.nodes.size(), graph.edges.size()])


# @AI:FN <=hud.slot_delete_requested ; one slot dropped, the dropdown keeps its order
func _on_slot_delete_requested(slot_index: int) -> void:
	Log.begin_trace("delete_slot")
	if not SaveSlot.erase(slot_index):
		Log.error("delete slot failed slot=%d" % slot_index, "", "main_ui", "_on_slot_delete_requested")
		hud.set_info("删除档位 %d 失败" % slot_index)
		return
	Log.info("delete slot ok slot=%d" % slot_index, "main_ui", "_on_slot_delete_requested")
	hud.reload_saves()
	hud.set_info("已删除档位 %d" % slot_index)


# @AI:FN <=_on_load_requested ; drop chain/drag/selection so stale ids never touch restored data
func _reset_before_load() -> void:
	_chain_anchor = -1
	_chain_pending_edge = -1
	_dragging = false
	_dragging_handle = HandleId.NONE
	_dragging_arm.clear()
	_cross_first_edge = -1
	_line_first = {}
	_popup_mark = null
	_preview.visible = false
	_transition_first = {}
	_curve_points.clear()
	_replace_rect_from = Vector3.INF
	_hide_curve_preview()
	_clear_selection()
	_road_template = null
	if _eyedropper != null:
		_eyedropper.clear()
	hud.close_marking_popup()
	if builder != null:
		builder.set_hover_lane(-1)
		builder.set_hover_marking(0)
		builder.set_hover_anchor({})
		builder.set_hover_paint(null)
		builder.set_pending_anchor({})
