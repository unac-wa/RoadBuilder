class_name RoadBuilderUI
extends MarkingPopup

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=scene_part5_ui_handlers|extends=marking_popup.gd|deps=marking_popup.gd,selection_presenter.gd,save_slot.gd,session_snapshot.gd,lane_preset.gd,paint_mark.gd,road_preset.gd,build_mode.gd,build_constraint.gd|callers=main_input.gd,main.gd|risk=3
#@ai:split=part5/7|prev=view/marking_popup.gd|next=main_input.gd
#@ai:tags=handlers,build.mode,preset,replace,lane.ops,autosave,junction.design,graph.changed
# @AI:INVARIANT presentation and paint popup live in parts 3-4; this part only wires HUD edits to graph writes
# @AI:HAZARD every handler here assumes the selection ids were validated by _on_graph_changed

# @AI:VAR preset lookup cache: id -> card, rebuilt lazily and dropped when a card is added
var _preset_by_id: Dictionary[String, RoadPreset] = {}


# @AI:BLOCK tags=autosave,timer,dirty
# @AI:FN <=main.gd:_process_frame ; idle autosave into a reserved slot, never steals a user slot
# @AI:WHY idle delay: serialising the graph mid-drag would stutter and save half a stroke
func _tick_autosave() -> void:
	if not _has_unsaved or graph == null or graph.nodes.is_empty():
		return
	if _dragging or _dragging_handle != HandleId.NONE or _dragging_arm.is_active():
		return
	if Time.get_ticks_msec() - _dirty_at_msec < autosave_idle_msec:
		return
	_write_autosave()


# @AI:FN <=_write_autosave, _on_save_requested ; one capture path so both slot kinds freeze the same data
func _capture_snapshot() -> SessionSnapshot:
	return SessionSnapshot.capture(graph, _road_defaults, camera_rig, auto_junction)


# @AI:FN <=_write_autosave, _on_save_requested ; "base · date" keeps two saves of the same text apart
func _saved_name(base_name: String) -> String:
	return "%s%s%s" % [base_name, SaveSlot.NAME_SEPARATOR, SaveSlot.date_stamp()]


# @AI:FN <=_tick_autosave, _try_load_default_slot ; writes the reserved autosave slot under a stamped name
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
	hud.reload_saves()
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
func _on_prop_settings_changed() -> void:
	var settings := hud.get_prop_edge_settings()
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
	_has_unsaved = true
	_dirty_at_msec = Time.get_ticks_msec()
	_update_markers()
	_refresh_network_stats()


# @AI:BLOCK tags=build.mode,constraint,preset,replace,chain.cancel
# @AI:FN <=main_ui handlers, main_input.gd ; drops the chain and any pending split preview
func _cancel_chain() -> void:
	_chain_anchor = -1
	_chain_pending_edge = -1
	_transition_first = {}
	_curve_points.clear()
	_preview.visible = false
	_hide_curve_preview()
	# @AI:WHY the capture anchor owns no arm yet: cancelling must not leave it inside the group
	graph.drop_bare_members()


# @AI:FN <=hud.build_mode_changed ; switching mode drops the pending transition pick
func _on_build_mode_changed(mode: int) -> void:
	_build_mode = clampi(mode, 0, BuildMode.COUNT - 1)
	_hover_dirty = true
	_transition_first = {}
	_cancel_chain()
	_update_info()
	hud.set_info("建造模式: %s\n%s" % [BuildMode.LABELS[_build_mode], BuildMode.TIPS[_build_mode]])


# @AI:FN <=hud.build_constraint_toggled ; live toggle, the next preview already honours it
func _on_build_constraint_toggled(kind: int, on: bool) -> void:
	_hover_dirty = true
	_build_constraints.set_on(kind, on)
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


# @AI:FN <=_on_road_preset_selected, _on_replace_preset_selected ; id lookup over a lazy cache
# @AI:WHY cache: the bar list is stable between card edits, a rescan per dropdown pick is wasted work
func _find_preset(preset_id: String) -> RoadPreset:
	if _preset_by_id.is_empty():
		for preset in hud.build_presets():
			_preset_by_id[preset.id] = preset
	return _preset_by_id.get(preset_id, null)


# @AI:FN <=hud.road_preset_save_requested ; current selection or defaults become a card
func _on_road_preset_save_requested() -> void:
	var stamp := "自定义 %d" % (Time.get_ticks_msec() % 1000)
	var preset: RoadPreset
	if _selected_edge != -1 and graph.edges.has(_selected_edge):
		preset = RoadPreset.from_edge(graph.edges[_selected_edge], stamp, RoadPreset.CATEGORY_CUSTOM)
	else:
		preset = RoadPreset.from_defaults(_road_defaults, null, stamp, RoadPreset.CATEGORY_CUSTOM)
	hud.add_build_preset(preset)
	# @AI:WHY invalidate: the new card must be visible to the next dropdown pick
	_preset_by_id.clear()
	_set_build_preset(preset)
	hud.set_info("已保存预设 %s,并设为当前道路类型" % preset.name)


# @AI:FN <=hud.replace_mode_toggled ; arms click and box replacement, drops line picks
func _on_replace_mode_toggled(on: bool) -> void:
	_replace_active = on
	_line_first = {}
	_popup_mark = null
	hud.close_marking_popup()
	# @AI:WHY seed the first card: arming the mode must not require a dropdown pick first
	if on and _replace_preset == null:
		var presets := hud.build_presets()
		if not presets.is_empty():
			_replace_preset = presets[0]
	if builder != null:
		builder.set_pending_anchor({})
		builder.set_hover_anchor({})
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


# @AI:FN <=hud.junction_wait_changed ; wait area kind + depth + offset of one arm
func _on_junction_wait_changed(edge: int, kind: int, length: float, offset: float) -> void:
	if _selected_node == -1 or not graph.nodes.has(_selected_node):
		return
	_begin_edit()
	var design := graph.get_or_create_junction_design(_selected_node)
	if design == null:
		_end_edit("junction.design")
		return
	design.set_wait_area(edge, kind, length, offset)
	graph.set_junction_design(_selected_node, design)
	_end_edit("junction.design")
	_update_info()


# @AI:FN <=hud.lane_add_requested ; inserts a lane, the selection follows the returned index
func _on_lane_add_requested() -> void:
	_apply_lane_op("lane.add", Callable(graph, "add_lane"), hud.lane_insert_index())


# @AI:FN <=hud.median_add_requested ; inserts a median at the chosen position
func _on_median_add_requested() -> void:
	_apply_lane_op("median.add", Callable(graph, "add_median"), hud.lane_insert_index())


# @AI:FN <=hud.lane_remove_requested ; graph clamps the selection when the last lane goes
func _on_lane_remove_requested() -> void:
	_apply_lane_op("lane.remove", Callable(graph, "remove_lane"), _selected_lane)


# @AI:FN <=_on_lane_add_requested, _on_median_add_requested, _on_lane_remove_requested
# @AI:WHY shared body: the three edits differ only in the graph verb and the insert index
# @AI:INVARIANT one transaction per edit: the width delta lands in the same undo step
func _apply_lane_op(tag: String, op: Callable, index: int) -> void:
	_begin_edit()
	if _selected_edge == -1 or not graph.edges.has(_selected_edge):
		_end_edit(tag)
		return
	var edge := graph.edges[_selected_edge]
	var before := _lane_total_width(edge)
	_selected_lane = int(op.call(_selected_edge, index))
	hud.set_lanes(edge.lane_group, _selected_lane)
	_sync_lane_highlight()
	_apply_lane_width_delta(edge, _lane_total_width(edge) - before)
	_end_edit(tag)
	_update_info(false)


# @AI:FN <=hud.lane_preset_apply_requested ; bulk replace lanes + marking overrides
func _on_lane_preset_apply_requested(preset: LanePreset) -> void:
	_begin_edit()
	if _selected_edge == -1 or not graph.edges.has(_selected_edge) or preset == null:
		_end_edit("lane.preset")
		return
	var edge := graph.edges[_selected_edge]
	var before := _lane_total_width(edge)
	graph.apply_lane_preset(_selected_edge, preset)
	_selected_lane = 0 if not edge.lane_group.lanes.is_empty() else -1
	_apply_lane_width_delta(edge, _lane_total_width(edge) - before)
	_end_edit("lane.preset")
	_update_info()


# @AI:FN <=hud.gd width/sidewalk/stop_solid signals (bind RoadEdge.Param) ; edge-scoped
# @AI:WHY falls back to _road_defaults: width slider doubles as "next new road" parameter
func _on_setting_changed(value: float, param: int) -> void:
	_begin_edit()
	if _selected_edge != -1 and graph.edges.has(_selected_edge):
		graph.set_edge_param(_selected_edge, param, value)
	elif _road_template != null:
		_road_template.set_param(param, value)
	else:
		_road_defaults.set_param(param, value)
	if param == RoadEdge.Param.WIDTH:
		hud.set_road_width(value)
	# @AI:WHY per-param tag: two different sliders must never collapse into one undo step
	_end_edit("setting.%d" % param)
	_update_info(false)


# @AI:FN <=hud.gd node_height_changed ; elevation lives on the node, both roads follow
func _on_node_height_changed(at_b: bool, value: float) -> void:
	if _selected_edge == -1 or not graph.edges.has(_selected_edge):
		return
	_begin_edit()
	var edge := graph.edges[_selected_edge]
	graph.set_node_height(edge.b if at_b else edge.a, value)
	_end_edit("node.height")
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
	var saved_name := _saved_name(base_name)
	var snapshot := _capture_snapshot()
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
		if SaveSlot.read(autosave_slot) != null:
			Log.info("boot: recovered autosave slot=%d" % autosave_slot, "main_ui", "_try_load_default_slot")
			_on_load_requested(autosave_slot)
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
	snapshot.apply_to(graph, _road_defaults, camera_rig)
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
	hud.reload_saves()
	hud.set_info("已删除档位 %d" % slot_index)


# @AI:FN <=_on_load_requested ; drop chain/drag/selection so stale ids never touch restored data
func _reset_before_load() -> void:
	_chain_anchor = -1
	_chain_pending_edge = -1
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
