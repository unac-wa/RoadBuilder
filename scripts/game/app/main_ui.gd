class_name RoadBuilderUI
extends MarkingPopup

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=scene_part5_ui_handlers|extends=marking_popup.gd|deps=marking_popup.gd,selection_presenter.gd,save_slot.gd,session_snapshot.gd,lane_preset.gd,paint_mark.gd,road_preset.gd,build_mode.gd,build_constraint.gd,road_graph.gd,lane.gd,road_geometry.gd|callers=input/input_select.gd,main_input.gd,main.gd|risk=3
#@ai:split=part5/7|prev=view/marking_popup.gd|next=main_input.gd
#@ai:tags=handlers,build.mode,preset,replace,lane.ops,autosave,junction.design,graph.changed,guide.click,guide.line,lane.arrow,arrow.mask,transition,arrow.aggregate
# @AI:INVARIANT presentation and paint popup live in parts 3-4; this part wires HUD edits and guide clicks to graph writes
# @AI:HAZARD every handler here assumes the selection ids were validated by _on_graph_changed

# The application owns persisted presets. Controls receive detached copies.
var _road_presets: Array[RoadPreset] = []
var _batch_refresh_pending := false

# @AI:VAR arrow bit masks: one entry lane may link many exits, directions are OR-ed together
const ARROW_MASK_STRAIGHT := 1
const ARROW_MASK_LEFT := 2
const ARROW_MASK_RIGHT := 4
const ARROW_MASK_U_TURN := 8


# @AI:BLOCK tags=autosave,timer,dirty
# @AI:FN <=main.gd:_process_frame ; idle autosave into a reserved slot, never steals a user slot
# @AI:WHY idle delay: serialising the graph mid-drag would stutter and save half a stroke
func _tick_autosave() -> void:
	if not _has_unsaved or graph == null or (graph.nodes.is_empty() and _buildings.is_empty()):
		return
	if _dragging or _dragging_handle != HandleId.NONE or _dragging_arm.is_active():
		return
	if Time.get_ticks_msec() - _dirty_at_msec < autosave_idle_msec:
		return
	_write_autosave()


# @AI:FN <=_write_autosave, _on_save_requested ; one capture path so both slot kinds freeze the same data
func _capture_snapshot() -> SessionSnapshot:
	return SessionSnapshot.capture(graph, _road_defaults, camera_rig, auto_junction, _buildings.data)


# @AI:FN <=_write_autosave, _on_save_requested ; "base · date" keeps two saves of the same text apart
func _saved_name(base_name: String) -> String:
	return "%s%s%s" % [base_name, SaveSlot.NAME_SEPARATOR, SaveSlot.date_stamp()]


# @AI:FN <=main.gd:_notification ; window close writes the live session, empty scenes are skipped
func _save_on_close() -> void:
	if graph == null or (graph.nodes.is_empty() and _buildings.is_empty()):
		return
	_write_autosave()


# @AI:FN <=_tick_autosave, _try_load_default_slot, _save_on_close ; writes the reserved autosave slot under a stamped name
func _write_autosave() -> void:
	var saved_name := _saved_name(AUTOSAVE_BASE)
	var snapshot := _capture_snapshot()
	if not SaveSlot.write(autosave_slot, saved_name, snapshot):
		Log.warn("autosave failed slot=%d" % autosave_slot, "main_ui", "_write_autosave")
		# @AI:WHY push the deadline out: a broken disk must not retry every frame
		_dirty_at_msec = Time.get_ticks_msec()
		return
	_has_unsaved = false
	var now := Time.get_datetime_dict_from_system()
	_autosave_stamp = "%02d:%02d" % [int(now["hour"]), int(now["minute"])]
	Log.info("autosave ok slot=%d nodes=%d edges=%d" % [autosave_slot, graph.nodes.size(), graph.edges.size()], "main_ui", "_write_autosave")
	hud.set_save_slots(SaveSlot.list_all())
	_refresh_network_stats()


# @AI:BLOCK tags=handlers,toggles,junction.switch
# @AI:FN <=junction_page.gd:crosswalks_toggled ; per junction instance switch, the graph emit rebuilds the zebra
func _on_crosswalks_toggled(on: bool) -> void:
	if _selected_node == -1 or not graph.nodes.has(_selected_node):
		return
	_begin_edit()
	graph.set_junction_crosswalk(_selected_node, on)
	_end_edit("junction.crosswalk")
	_update_markers()


# @AI:FN <=junction_page.gd:lights_toggled ; per junction instance switch, the graph emit rebuilds the signals
func _on_lights_toggled(on: bool) -> void:
	if _selected_node == -1 or not graph.nodes.has(_selected_node):
		return
	_begin_edit()
	graph.set_junction_lights(_selected_node, on)
	_end_edit("junction.lights")
	_update_markers()


# @AI:FN <=hud.prop_settings_changed ; every props edit becomes one undo step on the selected edge or node
func _on_prop_settings_changed(settings: SidewalkPropSettings) -> void:
	# @AI:BOUNDARY a missing draft must not reach the graph: null would clear the override
	if settings == null:
		return
	# @AI:WHY node first: a junction/transition selection owns the props draft over any stale edge id
	if _selected_node != -1 and graph.nodes.has(_selected_node):
		_begin_edit()
		graph.set_node_prop_override(_selected_node, settings)
		_end_edit("node.props")
		return
	if _selected_edge == -1 or not graph.edges.has(_selected_edge):
		return
	_begin_edit()
	graph.set_edge_prop_override(_selected_edge, settings)
	_end_edit("edge.props")


# @AI:FN <=hud.prop_override_clear_requested ; drop the edge/node override, fall back to defaults
func _on_prop_override_clear_requested() -> void:
	if _selected_node != -1 and graph.nodes.has(_selected_node):
		_begin_edit()
		graph.set_node_prop_override(_selected_node, null)
		_end_edit("node.props.clear")
		hud.set_prop_context(null, true)
		_update_info(false)
		return
	if _selected_edge == -1 or not graph.edges.has(_selected_edge):
		return
	_begin_edit()
	graph.set_edge_prop_override(_selected_edge, null)
	_end_edit("edge.props.clear")
	hud.set_prop_context(null, true)
	_update_info(false)


# @AI:FN <=hud.transition_median_toggled ; per node switch, the graph emit rebuilds the seam
func _on_transition_median_toggled(on: bool) -> void:
	if _selected_node == -1 or not graph.nodes.has(_selected_node):
		return
	_begin_edit()
	graph.set_transition_median(_selected_node, on)
	_end_edit("transition.median")
	_update_markers()


# @AI:FN <=hud.transition_median_pair_changed ; manual medians pairing, one graph emit rebuilds the seam
func _on_transition_median_pair_changed(edge: int, lane: int, mode: int, peer_edge: int, peer_lane: int) -> void:
	if _selected_node == -1 or not graph.nodes.has(_selected_node):
		return
	_begin_edit()
	graph.set_transition_median_link(_selected_node, edge, lane, mode, peer_edge, peer_lane)
	_end_edit("transition.median.link")
	# @AI:WHY deferred: the row must not rewrite its own dropdown inside the selection callback
	call_deferred("_update_info")


# @AI:FN <=hud.auto_junction_toggled ; build tool gates every split behind this flag
func _on_auto_junction_toggled(on: bool) -> void:
	auto_junction = on
	_update_info()


# @AI:FN <=hud.junction_arm_selection_changed ; checked arms own one gizmo pair each
func _on_junction_arm_selection_changed(edges: PackedInt32Array) -> void:
	_selected_arms = edges
	_rebuild_arm_handles()


# @AI:FN <=hud.clear_requested ; resets all selection + graph (ids restart at 1)
func _on_clear_requested() -> void:
	Log.info("clear requested nodes=%d edges=%d" % [graph.nodes.size(), graph.edges.size()], "main_ui", "_on_clear_requested")
	_cancel_active_shape_edit()
	_cancel_chain()
	_dragging = false
	_dragging_handle = HandleId.NONE
	_clear_selection()
	_preview.visible = false
	# @AI:WHY clear the template too: a wiped network must not keep an absorbed road alive
	_road_template = null
	if _eyedropper != null:
		_eyedropper.clear()
	graph.clear()
	_buildings.command("cancel")
	# @AI:WHY drop history with the network: undoing into a cleared document would be a surprise
	_history.reset()
	_sync_history_buttons()
	_has_unsaved = not _buildings.is_empty()
	_autosave_stamp = ""
	_update_markers()
	_update_info()


func _mark_unsaved() -> void:
	_has_unsaved = true
	_dirty_at_msec = Time.get_ticks_msec()


# @AI:BLOCK tags=graph.changed,refresh,stats.cache
# @AI:FN <=road_graph.gd:changed ; GC stale selection ids, then refresh markers
# @AI:WHY selection may outlive its entity when remove_node cascades edges or clear runs
func _on_graph_changed() -> void:
	_hover_dirty = true
	_stats_dirty = true
	for i in range(_batch.ids.size() - 1, -1, -1):
		if not graph.edges.has(_batch.ids[i]):
			_batch.ids.remove_at(i)
	# @AI:WHY level guard: skip the format when debug rows are filtered or logging is off
	if Log.is_enabled() and Log._min_level <= Log.Level.DEBUG:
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
	# @AI:WHY drop the junction drag ids with their nodes: a stale member would move a deleted id
	if _drag_member != -1 and not graph.nodes.has(_drag_member):
		_drag_member = -1
		_member_grab = Vector3.ZERO
	if _dragging_member != -1 and not graph.nodes.has(_dragging_member):
		_dragging_member = -1
		_member_grab = Vector3.ZERO
	if _node_merge_first != -1 and not graph.nodes.has(_node_merge_first):
		_node_merge_first = -1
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
	_mark_unsaved()
	if _batch.ids.size() > 1:
		# One inspector edit can emit changed once for every road.
		if not _batch_refresh_pending:
			_batch_refresh_pending = true
			_refresh_batch_view.call_deferred()
		return
	_update_markers()
	_refresh_network_stats()


func _refresh_batch_view() -> void:
	_batch_refresh_pending = false
	_update_markers()
	_refresh_network_stats()


# @AI:BLOCK tags=build.mode,constraint,preset,replace,chain.cancel
# @AI:FN <=main_ui handlers, main_input.gd ; drops the chain and any pending split preview
func _cancel_chain() -> void:
	_reset_build_draft()


func _on_build_mode_changed(mode: int) -> void:
	_switch_build_mode(mode)
	_update_info()


# @AI:FN <=hud.build_constraint_toggled ; live toggle, the next preview already honours it
func _on_build_constraint_toggled(kind: int, on: bool) -> void:
	_hover_dirty = true
	_build_constraints.set_on(kind, on)
	hud.set_build_constraints(_build_constraints)
	var hint := _build_constraints.hint()
	hud.set_info(hint if not hint.is_empty() else "约束已全部关闭,落点自由")


# @AI:FN <=hud.build_constraint_value_changed ; angle and spacing live values
func _on_build_constraint_value_changed(kind: int, value: float) -> void:
	_hover_dirty = true
	if kind == BuildConstraint.Kind.FIXED_ANGLE:
		_build_constraints.set_angle(value)
	else:
		_build_constraints.set_distance(value)


# @AI:FN <=hud.build_height_changed ; elevation of the next leg start and end
func _on_build_height_changed(at_b: bool, value: float) -> void:
	if at_b:
		_build_height_b = value
	else:
		_build_height_a = value
	_hover_dirty = true
	hud.set_info("建造高度: 起点 %.1f m · 终点 %.1f m" % [_build_height_a, _build_height_b])


# @AI:FN <=hud.preserve_curves_toggled ; off restores the legacy nearby-node weld only
# @AI:WHY short arm absorb is no longer gated: this switch only protects a road from being bent
func _on_preserve_curves_toggled(on: bool) -> void:
	preserve_curves = on
	if on:
		hud.set_info("已开启曲线保护: 新建道路只做精确切分,不改动现有道路走向")
	else:
		hud.set_info("已关闭曲线保护: 路口会把相近节点焊接在一起")


# @AI:FN <=hud.road_preset_selected ; the chosen card becomes the next road template
func _on_road_preset_selected(preset_id: String) -> void:
	var preset := _find_preset(preset_id)
	if preset == null:
		return
	_set_build_preset(preset)
	_hover_dirty = true
	hud.set_values(preset.width, preset.sidewalk_left, preset.sidewalk_right)
	_update_info()
	hud.set_info("已选用 %s · %s\n左键放置同参数道路" % [preset.name, preset.summary()])


func _find_preset(preset_id: String) -> RoadPreset:
	for preset in _road_presets:
		if preset.id == preset_id:
			return preset
	return null


# @AI:FN <=hud.road_preset_save_requested ; current selection or defaults become a card
func _on_road_preset_save_requested() -> void:
	var stamp := "自定义 %d" % (Time.get_ticks_msec() % 1000)
	var preset: RoadPreset
	if _selected_edge != -1 and graph.edges.has(_selected_edge):
		preset = RoadPreset.from_edge(graph.edges[_selected_edge], stamp, RoadPreset.CATEGORY_CUSTOM)
	elif _preset_edge != null or _road_template != null:
		var current := _preset_edge if _preset_edge != null else _road_template
		preset = RoadPreset.from_edge(current, stamp, RoadPreset.CATEGORY_CUSTOM)
	else:
		preset = RoadPreset.from_defaults(_road_defaults, null, stamp, RoadPreset.CATEGORY_CUSTOM)
	_road_presets.append(preset)
	RoadPreset.save_all(_road_presets)
	_publish_road_presets()
	_set_build_preset(preset)
	hud.set_info("已保存预设 %s,并设为当前道路类型" % preset.name)


# @AI:FN <=HudBuildBus.road_preset_apply_requested ; write the picked preset into the selected road
func _on_road_preset_apply_requested(preset_id: String) -> void:
	var preset := _find_preset(preset_id)
	if preset == null:
		return
	if _selected_edge == -1 or not graph.edges.has(_selected_edge):
		hud.set_info("请先选中一条路段再应用预设")
		return
	for id in _batch.targets(_selected_edge):
		if not graph.can_apply_road_preset(id, preset):
			hud.set_info("连接其他路段的道路不能单独切换车行与步行类型")
			return
	_begin_edit()
	for id in _batch.targets(_selected_edge):
		var edge := graph.edges[id]
		var previous_kind := edge.kind
		var before := edge.lane_group.total_width()
		graph.apply_road_presets(PackedInt32Array([id]), preset, false)
		if previous_kind == edge.kind and not edge.is_sidewalk():
			_apply_lane_width_delta(id, edge, edge.lane_group.total_width() - before)
	_selected_lane = 0
	_end_edit("road.preset.apply")
	_update_info()
	hud.set_info("已应用预设 %s · %s" % [preset.name, preset.summary()])


# @AI:FN <=hud.replace_mode_toggled ; arms click and box replacement, drops line picks
func _on_replace_mode_toggled(on: bool) -> void:
	_replace_active = on
	_line_first = {}
	_popup_mark = null
	hud.close_marking_popup()
	# @AI:WHY seed the first card: arming the mode must not require a dropdown pick first
	if on and _replace_preset == null:
		var presets := _road_presets
		if not presets.is_empty():
			_replace_preset = presets[0]
	if builder != null:
		builder.set_pending_anchor({})
		builder.set_hover_anchor({})
	# @AI:WHY mirror: HUD buttons read replace_mode_state_changed, not the local _replace_active flag
	hud.set_replace_mode(on)
	_update_info()


# @AI:FN <=hud.replace_preset_selected ; target type applied by every replacement
func _on_replace_preset_selected(preset_id: String) -> void:
	var preset := _find_preset(preset_id)
	if preset == null:
		return
	_replace_preset = preset
	hud.set_info("替换目标: %s · %s" % [preset.name, preset.summary()])


# @AI:FN <=hud.replace_keep_width_toggled ; width policy of the replacement
func _on_replace_keep_width_toggled(on: bool) -> void:
	_replace_keep_width = on
	hud.set_info("替换时保留原道路宽度" if on else "替换时按目标类型改写宽度")


# @AI:BLOCK tags=junction.channel,wait.area
# @AI:FN <=hud.junction_channel_changed ; right-turn channelization of one arm
func _on_junction_channel_changed(edge: int, enabled: bool, lane_width: float, taper: float, island_width: float) -> void:
	if _selected_node == -1 or not graph.nodes.has(_selected_node):
		return
	_begin_edit()
	var design := graph.get_or_create_junction_design(_selected_node)
	if design == null:
		_end_edit("junction.design")
		return
	design.set_channelization(edge, enabled, lane_width, taper, island_width)
	graph.set_junction_design(_selected_node, design)
	_end_edit("junction.design")
	_update_info()


# @AI:FN <=HudJunctionBus.junction_wait_changed ; one inbound lane per edit
func _on_junction_wait_changed(edge: int, slot: int, kind: int, length: float) -> void:
	if not graph.nodes.has(_selected_node) or not graph.edges.has(edge) or graph.junction_degree(_selected_node) < 3:
		return
	var road := graph.edges[edge]
	var lanes := road.lane_group.lanes
	if slot < 0 or slot >= lanes.size() or Lane.is_median(lanes[slot].kind):
		return
	var exit_node := road.a if lanes[slot].forward else road.b
	if graph.junction_rep(exit_node) != _selected_node:
		return
	var design := graph.get_junction_design(_selected_node)
	design = design.copy() if design != null else JunctionDesign.new()
	var previous := design.wait_for(edge, slot)
	design.set_wait_area(edge, slot, kind, length)
	if design.wait_for(edge, slot) == previous:
		return
	_begin_edit()
	graph.set_junction_design(_selected_node, design)
	_end_edit("junction.wait.%d.%d.%d" % [_selected_node, edge, slot])


func _on_junction_setback_changed(node: int, edge: int, slot: int, value: float) -> void:
	if node != _selected_node or not graph.edges.has(edge):
		return
	var road := graph.edges[edge]
	var at_a := graph.junction_rep(road.a) == node
	if not at_a and graph.junction_rep(road.b) != node:
		return
	if slot >= 0:
		if slot >= road.lane_group.lanes.size() or road.lane_group.lanes[slot].forward != at_a:
			return
		_begin_edit()
		graph.set_lane_setback(edge, slot, value)
	elif road.inbound_bike_strips(at_a).has(slot):
		_begin_edit()
		graph.set_bike_setback(edge, slot == SignalPlan.BIKE_LEFT_SLOT, value)
	else:
		return
	_end_edit("junction.setback.%d.%d.%d" % [node, edge, slot])


func _on_wait_controls_changed(node: int, edge: int, slot: int, controls: PackedVector2Array) -> void:
	if node != _selected_node or not graph.nodes.has(node) or not graph.edges.has(edge):
		return
	var design := graph.get_junction_design(node)
	if design == null or design.wait_for(edge, slot).x == JunctionDesign.WaitKind.NONE:
		return
	if design.controls_for(edge, slot) == controls:
		return
	var updated := design.copy()
	updated.set_wait_controls(edge, slot, controls)
	_begin_edit()
	graph.set_junction_design(node, updated)
	_end_edit("junction.curve.%d.%d.%d" % [node, edge, slot])


# @AI:FN <=hud.lane_add_requested ; inserts a lane, the selection follows the returned index
func _on_lane_add_requested() -> void:
	_apply_lane_op("lane.add", Callable(graph, "add_lane"), _insert_at())


# @AI:FN <=hud.median_add_requested ; inserts a median at the chosen position
func _on_median_add_requested() -> void:
	_apply_lane_op("median.add", Callable(graph, "add_median"), _insert_at())


# @AI:FN <=hud.lane_remove_requested ; graph clamps the selection when the last lane goes
func _on_lane_remove_requested() -> void:
	_apply_lane_op("lane.remove", Callable(graph, "remove_lane"), _selected_lane)


# @AI:FN <=_on_lane_add_requested, _on_median_add_requested, _on_lane_remove_requested
# @AI:WHY shared body: the three edits differ only in the graph verb and the insert index
# @AI:INVARIANT one transaction per edit: the width delta lands in the same undo step
func _apply_lane_op(tag: String, op: Callable, index: int) -> void:
	if not graph.edges.has(_selected_edge):
		return
	var ids := _batch.targets(_selected_edge)
	var count := graph.edges[_selected_edge].lane_group.lane_count()
	for id in ids:
		if graph.edges[id].lane_group.lane_count() != count:
			hud.set_info("所选路段的车道数量不同，无法同时增删")
			return
	_begin_edit()
	for id in ids:
		var edge := graph.edges[id]
		var before := edge.lane_group.total_width()
		_selected_lane = int(op.call(id, index))
		_apply_lane_width_delta(id, edge, edge.lane_group.total_width() - before)
	_end_edit(tag)
	_update_info()


# @AI:FN <=hud.lane_preset_apply_requested ; bulk replace lanes + marking overrides
func _on_lane_preset_apply_requested(preset: LanePreset) -> void:
	if not graph.edges.has(_selected_edge) or preset == null:
		return
	_begin_edit()
	for id in _batch.targets(_selected_edge):
		var edge := graph.edges[id]
		var before := edge.lane_group.total_width()
		graph.apply_lane_preset(id, preset)
		_apply_lane_width_delta(id, edge, edge.lane_group.total_width() - before)
	_selected_lane = 0
	_end_edit("lane.preset")
	_update_info()


# @AI:FN <=hud.gd width/sidewalk/stop_solid signals (bind RoadEdge.Param) ; edge-scoped
# @AI:WHY falls back to _road_defaults: width slider doubles as "next new road" parameter
func _on_setting_changed(value: float, param: int) -> void:
	if not is_finite(value) or (param == RoadEdge.Param.WIDTH and value <= 0.0):
		_update_info(false)
		hud.set_info("尺寸无效，路宽必须大于零")
		return
	_begin_edit()
	if _selected_edge != -1 and graph.edges.has(_selected_edge):
		for id in _batch.targets(_selected_edge):
			graph.set_edge_param(id, param, value)
	elif _preset_edge != null:
		_preset_edge.set_param(param, value)
	elif _road_template != null:
		_road_template.set_param(param, value)
	else:
		_road_defaults.set_param(param, value)
	if param == RoadEdge.Param.WIDTH:
		hud.set_road_width(graph.edges[_selected_edge].width if graph.edges.has(_selected_edge) else value)
	# @AI:WHY per-param tag: two different sliders must never collapse into one undo step
	if _reject_unsupported_edit():
		return
	_end_edit("setting.%d" % param)
	_update_info(false)


# @AI:FN <=hud.gd node_height_changed ; elevation lives on the node, both roads follow
func _on_node_height_changed(at_b: bool, value: float) -> void:
	if _selected_edge == -1 or not graph.edges.has(_selected_edge):
		return
	_begin_edit()
	for id in _batch.targets(_selected_edge):
		var edge := graph.edges[id]
		graph.set_node_height(edge.b if at_b else edge.a, value)
	if _reject_unsupported_edit():
		return
	_end_edit("node.height")
	_update_info(false)


# @AI:FN <=hud.gd vertical_curve_changed ; edge-scoped param, same routing as the width row
func _on_vertical_curve_changed(at_b: bool, value: float) -> void:
	var param := RoadEdge.Param.VERTICAL_CURVE_B if at_b else RoadEdge.Param.VERTICAL_CURVE_A
	_on_setting_changed(value, param)


func _reject_unsupported_edit() -> bool:
	if not graph.edges.has(_selected_edge) or graph.node_heights.is_empty():
		return false
	for plan in builder.bridges.preview_edit():
		if not plan.unsupported_spans.is_empty():
			_history.rollback(graph)
			_update_info(false)
			hud.set_info(builder.bridges.support_error(plan) + "，已恢复原参数")
			return true
	return false


func _on_clearance_edited(target: float) -> void:
	if not is_finite(target) or is_equal_approx(graph.clearance_target, target):
		return
	_begin_edit()
	graph.clearance_target = clampf(target, 0.1, RoadGraph.HEIGHT_MAX)
	_end_edit("bridge.clearance")
	_mark_unsaved()
	_hover_dirty = true
	_sync_bridge_settings()


func _on_pier_edited(index: int, station: float) -> void:
	var plan: RoadBridgePlan = builder.bridges.plans.get(_selected_edge)
	if plan == null or not graph.edges.has(_selected_edge) or not is_finite(station):
		return
	var pins := PackedFloat32Array()
	if index >= 0:
		if index >= plan.stations.size():
			return
		pins = plan.stations.duplicate()
		pins[index] = station
		pins.sort()
		var trial := builder.bridges.trial_piers(_selected_edge, pins)
		if not trial.invalid_manual_stations.is_empty() or not trial.unsupported_spans.is_empty():
			_sync_bridge_settings()
			hud.set_info("墩位不可用，请避开车行道、交口和步行通道，并检查跨距")
			return
	_begin_edit()
	graph.set_bridge_piers(_selected_edge, pins)
	_end_edit("bridge.piers")


func _on_ramp_setting_edited(at_b: bool, field: StringName, value: float) -> void:
	var edge: RoadEdge = graph.edges.get(_selected_edge)
	if edge == null or _batch.ids.size() > 1:
		return
	var member := edge.b if at_b else edge.a
	if graph.ramp_at_branch(member) == null:
		return
	_begin_edit()
	if graph.set_ramp_setting(member, field, value):
		var error := builder.pending_connection_error(true)
		if not error.is_empty():
			_history.rollback(graph)
			_update_info(false)
			hud.set_info("已保留原匝道参数。%s" % error)
			return
	_end_edit("ramp.%s" % field)
	_update_info(false)


# @AI:BLOCK tags=save.slot,session
# @AI:FN <=hud.save_requested ; freeze the live session into one slot
# @AI:WHY slot 0 means create: the HUD needs no free-slot bookkeeping
func _on_save_requested(slot_index: int, slot_name: String) -> void:
	Log.begin_trace("save")
	if graph.nodes.is_empty() and _buildings.is_empty():
		Log.warn("save rejected: empty session", "main_ui", "_on_save_requested")
		hud.set_info("场景为空，没有可存档的内容")
		return
	var index := slot_index if slot_index > 0 else SaveSlot.next_index()
	var base_name := slot_name if not slot_name.is_empty() else "存档 %d" % index
	var saved_name := _saved_name(base_name)
	var snapshot := _capture_snapshot()
	if not SaveSlot.write(index, saved_name, snapshot):
		Log.error("save failed slot=%d name=%s" % [index, saved_name], "", "main_ui", "_on_save_requested")
		hud.set_save_slots(SaveSlot.list_all(), index)
		hud.set_info("保存失败,请检查日志")
		return
	Log.info("save ok slot=%d name=%s nodes=%d edges=%d" % [index, saved_name, graph.nodes.size(), graph.edges.size()], "main_ui", "_on_save_requested")
	hud.set_save_slots(SaveSlot.list_all(), index)
	_has_unsaved = false
	hud.set_info("已保存到档位 %d · %s" % [index, saved_name])
	_refresh_network_stats()


# @AI:FN <=main.gd:_ready ; boot into the last closed session, false means the caller builds a new scene
# @AI:WHY last session first: closing writes the autosave slot, so it is the exact state at last close
func _try_load_default_slot() -> bool:
	if SaveSlot.read(autosave_slot) != null:
		Log.info("boot: restoring last session slot=%d" % autosave_slot, "main_ui", "_try_load_default_slot")
		_on_load_requested(autosave_slot)
		return not graph.nodes.is_empty() or not _buildings.is_empty()
	var slot := SaveSlot.find_by_base_name(SaveSlot.DEFAULT_NAME)
	if slot == null:
		Log.info("boot: no %s slot, start a new scene" % SaveSlot.DEFAULT_NAME, "main_ui", "_try_load_default_slot")
		return false
	Log.info("boot: loading %s slot=%d" % [SaveSlot.DEFAULT_NAME, slot.index], "main_ui", "_try_load_default_slot")
	_on_load_requested(slot.index)
	return not graph.nodes.is_empty() or not _buildings.is_empty()


# @AI:FN <=hud.load_requested ; rebuild topology, defaults, camera pose and display gates
func _on_load_requested(slot_index: int) -> void:
	Log.begin_trace("load")
	var snapshot := SaveSlot.read(slot_index)
	if snapshot == null:
		Log.error("load failed slot=%d: missing or corrupt snapshot" % slot_index, "", "main_ui", "_on_load_requested")
		hud.set_info("档位 %d 没有可读取的存档" % slot_index)
		hud.set_save_slots(SaveSlot.list_all())
		return
	_reset_before_load()
	snapshot.apply_to(graph, _road_defaults, camera_rig)
	_buildings.restore(snapshot.buildings, true)
	# @AI:WHY drop history on load: undoing across two different documents makes no sense
	_history.reset()
	_sync_history_buttons()
	_has_unsaved = false
	_autosave_stamp = ""
	auto_junction = snapshot.flags.auto_junction
	hud.set_auto_junction(auto_junction)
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
	hud.set_save_slots(SaveSlot.list_all())
	hud.set_info("已删除档位 %d" % slot_index)


# @AI:FN <=_on_load_requested ; drop chain/drag/selection so stale ids never touch restored data
func _reset_before_load() -> void:
	_cancel_active_shape_edit()
	_cancel_chain()
	_dragging = false
	_dragging_handle = HandleId.NONE
	_dragging_arm.clear()
	_node_merge_first = -1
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

func _insert_at() -> int:
	if not graph.edges.has(_selected_edge):
		return -1
	var count := graph.edges[_selected_edge].lane_group.lane_count()
	match _insert_position:
		RoadHUD.InsertPos.HEAD:
			return 0
		RoadHUD.InsertPos.ABOVE:
			return clampi(_selected_lane, 0, count)
		RoadHUD.InsertPos.TAIL:
			return count
	return clampi(_selected_lane + 1, 0, count)


func _load_lane_presets() -> void:
	HudLaneBus.presets_changed.emit(LanePreset.load_all(), -1)


func _save_lane_preset(index: int, preset_name: String) -> void:
	if not graph.edges.has(_selected_edge) or preset_name.strip_edges().is_empty():
		hud.set_info("请先选中路段并填写预设名称")
		return
	var rows := LanePreset.load_all()
	var preset := LanePreset.from_edge(graph.edges[_selected_edge], preset_name.strip_edges())
	if index == -1:
		index = rows.size()
		rows.append(preset)
	elif index >= 0 and index < rows.size():
		rows[index] = preset
	else:
		return
	LanePreset.save_all(rows)
	HudLaneBus.presets_changed.emit(rows, index)


func _delete_lane_preset(index: int) -> void:
	var rows := LanePreset.load_all()
	if index < 0 or index >= rows.size():
		return
	rows.remove_at(index)
	LanePreset.save_all(rows)
	HudLaneBus.presets_changed.emit(rows, mini(index, rows.size() - 1))

func _publish_road_presets() -> void:
	var rows: Array[RoadPreset] = []
	for preset in _road_presets:
		rows.append(RoadPreset.from_dict(preset.to_dict()))
	hud.set_build_presets(rows)


func _rename_road_preset(id: String, title: String) -> void:
	if id == RoadPreset.SIDEWALK_ID:
		hud.set_info("内置人行道可另存为自定义预设")
		return
	var preset := _find_preset(id)
	if preset == null or title.strip_edges().is_empty():
		return
	preset.name = title.strip_edges()
	RoadPreset.save_all(_road_presets)
	_publish_road_presets()


func _delete_road_preset(id: String) -> void:
	if id == RoadPreset.SIDEWALK_ID:
		hud.set_info("内置人行道预设保留在建造栏")
		return
	var preset := _find_preset(id)
	if preset == null:
		return
	_road_presets.erase(preset)
	if _build_preset == preset:
		_set_build_preset(null)
	if _replace_preset == preset:
		_replace_preset = _road_presets.front() if not _road_presets.is_empty() else null
	RoadPreset.save_all(_road_presets)
	_publish_road_presets()


# @AI:BLOCK tags=guide.pick,lane.arrow,arrow.mask
# @AI:FN <=Esc, tool switch, node switch, node delete, click on empty ground ; drops the pick only, never writes the graph
func _cancel_guide_click() -> void:
	if _guide_click_row.is_empty():
		return
	_guide_click_row = {}
	set_guide_click_source({})


# @AI:FN <=_select_click, _unhandled_input motion ; after a source is picked each click adds or removes one link
# @AI:INVARIANT the source survives until right click/Esc/same dot/node switch: one lane must fan out to many targets
func _guide_pick_click(row: Dictionary) -> void:
	if _selected_node == -1 or not graph.nodes.has(_selected_node):
		return
	# @AI:WHY first click only picks the source: blue source, green connectable, orange already linked
	if _guide_click_row.is_empty():
		_guide_click_row = row.duplicate()
		set_guide_click_source(_guide_click_row)
		hud.set_info("已选车道端点: 点击绿色目标建立对接, 点击橙色目标删除对接\n仅供车流模拟使用,不绘制路面标线;右键或 Esc 取消")
		return
	# @AI:WHY same dot again = cancel the source
	if _guide_endpoint_key(row) == _guide_endpoint_key(_guide_click_row):
		_cancel_guide_click()
		return
	var pair := _guide_pair(_guide_click_row, row)
	# @AI:WHY same arm or same travel direction cannot link: that dot becomes the new source and keeps its highlight
	if pair.x < 0:
		_guide_click_row = row.duplicate()
		set_guide_click_source(_guide_click_row)
		return
	# @AI:WHY the link table only: lane guidance is no longer painted, the sim reads design.guide_overrides
	_begin_edit()
	var created := graph.toggle_junction_guide_override(_selected_node, pair.x, pair.y, pair.z, pair.w)
	_refresh_guide_lane_arrow(_selected_node, pair.x, pair.y)
	# @AI:WHY chain refresh: for A -> transition -> B a change on B must walk back to A
	_propagate_guide_arrows_upstream([Vector2i(pair.x, pair.y)])
	_end_edit("guide.link")
	# @AI:WHY keep the source: one entry lane must fan out to many exits
	set_guide_click_source(_guide_click_row)
	# @AI:WHY set it before and after: _update_info may rebuild the markers, the highlight must survive that
	_update_info()
	set_guide_click_source(_guide_click_row)
	hud.set_info("已%s对接: 可继续点击其他目标\n右键或 Esc 取消当前源" % ["建立" if created else "删除"])


# @AI:FN <=_guide_arrow ; arm face outward, graph fallback for a deg-2 transition node
# @AI:WHY a transition has no hull arm face: fall back to the direction away from the other end node
func _arm_outward(nid: int, edge_id: int) -> Vector3:
	if builder != null:
		var face := builder.get_arm_face(nid, edge_id)
		if face != null:
			return face.outward
	if graph == null or not graph.nodes.has(nid) or not graph.edges.has(edge_id):
		return Vector3.ZERO
	var edge: RoadEdge = graph.edges[edge_id]
	var other := edge.b if edge.a == nid else edge.a
	if not graph.nodes.has(other):
		return Vector3.ZERO
	return RoadGeometry.arm_outward_chord(graph.nodes[nid], graph.nodes[other])


# @AI:FN <=_guide_pick_click ; turn class of both arm faces, same 45/135 deg windows as the mesh
# @AI:INVARIANT travel points into the node, out points out of it: cross.y > 0 means left
func _guide_arrow(nid: int, from_edge: int, to_edge: int) -> int:
	if builder == null:
		return Lane.Arrow.STRAIGHT
	var outward_in := _arm_outward(nid, from_edge)
	var outward_out := _arm_outward(nid, to_edge)
	if outward_in == Vector3.ZERO or outward_out == Vector3.ZERO:
		return Lane.Arrow.STRAIGHT
	var travel := -outward_in
	var out_dir := outward_out
	var angle := absf(travel.angle_to(out_dir))
	if angle < PI * 0.25:
		return Lane.Arrow.STRAIGHT
	if angle > PI * 0.75:
		return Lane.Arrow.U_TURN
	return Lane.Arrow.LEFT if travel.cross(out_dir).y > 0.0 else Lane.Arrow.RIGHT


# @AI:FN <=_guide_pick_click ; arrow of one entry lane = aggregate of every linked direction
# @AI:WHY no link left -> mask 0 -> back to AUTO
func _refresh_guide_lane_arrow(nid: int, in_edge: int, in_lane: int) -> void:
	graph.set_lane_arrow(in_edge, in_lane, _arrow_for_mask(_guide_arrow_mask(nid, in_edge, in_lane)))


# @AI:FN <=_refresh_guide_lane_arrow ; every link row of this entry lane folds into the mask
func _guide_arrow_mask(nid: int, in_edge: int, in_lane: int) -> int:
	var design: JunctionDesign = graph.get_junction_design(nid)
	if design == null:
		return 0
	var mask := 0
	var transition := graph.junction_degree(nid) == 2
	for row in design.guide_overrides:
		if int(row.x) != in_edge or int(row.y) != in_lane:
			continue
		# @AI:WHY transition aggregates the target lane arrow: A -> transition -> B is always straight, only B carries meaning
		if transition:
			mask |= _lane_arrow_mask(int(row.z), int(row.w))
			continue
		var direction := _guide_arrow(nid, in_edge, int(row.z))
		if direction == Lane.Arrow.STRAIGHT:
			mask |= ARROW_MASK_STRAIGHT
		elif direction == Lane.Arrow.LEFT:
			mask |= ARROW_MASK_LEFT
		elif direction == Lane.Arrow.RIGHT:
			mask |= ARROW_MASK_RIGHT
		elif direction == Lane.Arrow.U_TURN:
			mask |= ARROW_MASK_U_TURN
	return mask


# @AI:FN <=_guide_arrow_mask ; exit lane arrow -> direction bits, transition only
func _lane_arrow_mask(edge_id: int, lane_index: int) -> int:
	if not graph.edges.has(edge_id):
		return 0
	var edge: RoadEdge = graph.edges[edge_id]
	if lane_index < 0 or lane_index >= edge.lane_group.lanes.size():
		return 0
	return _arrow_to_mask(Lane.resolve_arrow(edge.lane_group.lanes[lane_index]))


# @AI:FN <=_lane_arrow_mask ; one arrow enum -> direction bits, 0 = no direction
func _arrow_to_mask(arrow: int) -> int:
	match arrow:
		Lane.Arrow.STRAIGHT:
			return ARROW_MASK_STRAIGHT
		Lane.Arrow.LEFT, Lane.Arrow.SLIGHT_LEFT:
			return ARROW_MASK_LEFT
		Lane.Arrow.RIGHT, Lane.Arrow.SLIGHT_RIGHT:
			return ARROW_MASK_RIGHT
		Lane.Arrow.U_TURN:
			return ARROW_MASK_U_TURN
		Lane.Arrow.LEFT_RIGHT:
			return ARROW_MASK_LEFT | ARROW_MASK_RIGHT
		Lane.Arrow.LEFT_STRAIGHT:
			return ARROW_MASK_LEFT | ARROW_MASK_STRAIGHT
		Lane.Arrow.RIGHT_STRAIGHT:
			return ARROW_MASK_RIGHT | ARROW_MASK_STRAIGHT
		Lane.Arrow.LEFT_U_TURN:
			return ARROW_MASK_LEFT | ARROW_MASK_U_TURN
		Lane.Arrow.RIGHT_U_TURN:
			return ARROW_MASK_RIGHT | ARROW_MASK_U_TURN
		Lane.Arrow.STRAIGHT_U_TURN:
			return ARROW_MASK_STRAIGHT | ARROW_MASK_U_TURN
		_:
			return 0


# @AI:FN <=_refresh_guide_lane_arrow ; bit mask -> Lane.Arrow
# @AI:WHY three or more directions have no icon: approximate with the two-way icons instead of dropping meaning
func _arrow_for_mask(mask: int) -> int:
	if mask == 0:
		return Lane.Arrow.AUTO
	if mask == ARROW_MASK_STRAIGHT:
		return Lane.Arrow.STRAIGHT
	if mask == ARROW_MASK_LEFT:
		return Lane.Arrow.LEFT
	if mask == ARROW_MASK_RIGHT:
		return Lane.Arrow.RIGHT
	if mask == ARROW_MASK_U_TURN:
		return Lane.Arrow.U_TURN
	var straight := (mask & ARROW_MASK_STRAIGHT) != 0
	var left := (mask & ARROW_MASK_LEFT) != 0
	var right := (mask & ARROW_MASK_RIGHT) != 0
	var u_turn := (mask & ARROW_MASK_U_TURN) != 0
	if left and right:
		return Lane.Arrow.LEFT_RIGHT
	if left and u_turn:
		return Lane.Arrow.LEFT_U_TURN
	if right and u_turn:
		return Lane.Arrow.RIGHT_U_TURN
	if straight and u_turn:
		return Lane.Arrow.STRAIGHT_U_TURN
	if straight and left:
		return Lane.Arrow.LEFT_STRAIGHT
	if straight and right:
		return Lane.Arrow.RIGHT_STRAIGHT
	return Lane.Arrow.AUTO
