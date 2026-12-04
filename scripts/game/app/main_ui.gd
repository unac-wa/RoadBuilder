class_name RoadBuilderUI
extends MarkingPopup

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=scene_part5_ui_handlers|extends=marking_popup.gd|deps=marking_popup.gd,selection_presenter.gd,save_slot.gd,session_snapshot.gd,lane_preset.gd,paint_mark.gd|next=main.gd|risk=3
#@ai:split=part5/6|next=main.gd
#@ai:tags=handlers,graph.changed,save.slot,autosave,lane.ops,props,toggles,ui.sync,junction.drag
# @AI:INVARIANT presentation and paint popup live in parts 3-4; this part only wires HUD edits to graph writes
# @AI:HAZARD every handler here assumes the selection ids were validated by _on_graph_changed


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
	# @AI:WHY drop the junction drag ids with their nodes: a stale member would move a deleted id
	if _drag_member != -1 and not graph.nodes.has(_drag_member):
		_drag_member = -1
		_member_grab = Vector3.ZERO
	if _dragging_member != -1 and not graph.nodes.has(_dragging_member):
		_dragging_member = -1
		_member_grab = Vector3.ZERO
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
