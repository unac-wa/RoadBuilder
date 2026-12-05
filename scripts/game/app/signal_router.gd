class_name HudSignalRouter
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_signal_router|deps=hud.gd,bus/session_bus.gd,bus/surface_bus.gd,bus/lane_bus.gd,bus/marking_bus.gd,bus/junction_bus.gd,bus/signal_bus.gd,bus/prop_bus.gd,bus/build_bus.gd,road_edge.gd|callers=main.gd:_connect_hud|risk=3
#@ai:tags=hud.wiring,signal,router,table,binding,bus,phase,monitor
# @AI:INVARIANT one row per bus signal; each row is a persistent connection, no one-shot flag
# @AI:INVARIANT the app layer never touches a HUD block: it only sees the eight region buses
# @AI:WHY table instead of 75 connect lines: a missing or duplicated signal becomes visible as data


# @AI:SCHEMA binding: sig:Signal ; handler:Callable
class HudBinding extends RefCounted:
	var sig: Signal
	var handler: Callable

	# @AI:FN <=bindings ; one record per bus signal
	func _init(bound_signal: Signal, bound_handler: Callable) -> void:
		sig = bound_signal
		handler = bound_handler



# @AI:BLOCK tags=hud.wiring,table
# @AI:FN <=main.gd:_connect_hud ; every bus signal paired with its single owner handler
# @AI:WHY buses: the app depends on the region contract, not on the block layout
static func bindings(hud: RoadHUD, owner: Node) -> Array[HudBinding]:
	var rows: Array[HudBinding] = []
	var session := hud.session_bus
	var surface := hud.surface_bus
	var lane := hud.lane_bus
	var marking := hud.marking_bus
	var junction := hud.junction_bus
	var signal_bus := hud.signal_bus
	var prop := hud.prop_bus
	var build := hud.build_bus

	# @AI:VAR session: tool, history, save slots
	rows.append(HudBinding.new(session.tool_changed, owner._on_tool_changed))
	rows.append(HudBinding.new(session.undo_requested, owner._history_undo))
	rows.append(HudBinding.new(session.redo_requested, owner._history_redo))
	rows.append(HudBinding.new(session.clear_requested, owner._on_clear_requested))
	rows.append(HudBinding.new(session.save_requested, owner._on_save_requested))
	rows.append(HudBinding.new(session.load_requested, owner._on_load_requested))
	rows.append(HudBinding.new(session.slot_delete_requested, owner._on_slot_delete_requested))

	# @AI:VAR surface: road width, sidewalks, elevation and curve
	rows.append(HudBinding.new(surface.width_changed, owner._on_setting_changed.bind(RoadEdge.Param.WIDTH)))
	rows.append(HudBinding.new(surface.sidewalk_left_changed, owner._on_setting_changed.bind(RoadEdge.Param.SIDEWALK_LEFT)))
	rows.append(HudBinding.new(surface.sidewalk_right_changed, owner._on_setting_changed.bind(RoadEdge.Param.SIDEWALK_RIGHT)))
	rows.append(HudBinding.new(surface.stop_solid_changed, owner._on_setting_changed.bind(RoadEdge.Param.STOP_SOLID)))
	rows.append(HudBinding.new(surface.node_height_changed, owner._on_node_height_changed))
	rows.append(HudBinding.new(surface.vertical_curve_changed, owner._on_vertical_curve_changed))
	rows.append(HudBinding.new(surface.lane_offset_changed, owner._on_lane_offset_changed))
	rows.append(HudBinding.new(surface.curve_reset_requested, owner._on_curve_reset_requested))

	# @AI:VAR lane: rows, add/remove, hover and presets
	rows.append(HudBinding.new(lane.lane_selected, owner._on_lane_selected))
	rows.append(HudBinding.new(lane.lane_forward_changed, owner._on_lane_forward_changed))
	rows.append(HudBinding.new(lane.lane_width_changed, owner._on_lane_width_changed))
	rows.append(HudBinding.new(lane.lane_kind_changed, owner._on_lane_kind_changed))
	rows.append(HudBinding.new(lane.lane_setback_changed, owner._on_lane_setback_changed))
	rows.append(HudBinding.new(lane.lane_arrow_changed, owner._on_lane_arrow_changed))
	rows.append(HudBinding.new(lane.lane_arrow_size_changed, owner._on_lane_arrow_size_changed))
	rows.append(HudBinding.new(lane.bike_setback_changed, owner._on_bike_setback_changed))
	rows.append(HudBinding.new(lane.lane_group_reverse_requested, owner._on_lane_group_reverse_requested))
	rows.append(HudBinding.new(lane.lane_speed_changed, owner._on_lane_speed_changed))
	rows.append(HudBinding.new(lane.lane_speeds_changed, owner._on_lane_speeds_changed))
	rows.append(HudBinding.new(lane.lane_add_requested, owner._on_lane_add_requested))
	rows.append(HudBinding.new(lane.median_add_requested, owner._on_median_add_requested))
	rows.append(HudBinding.new(lane.lane_remove_requested, owner._on_lane_remove_requested))
	rows.append(HudBinding.new(lane.lane_preset_apply_requested, owner._on_lane_preset_apply_requested))
	rows.append(HudBinding.new(lane.lane_hovered, owner._on_lane_hovered))

	# @AI:VAR marking: road slots, line style and the paint popup
	rows.append(HudBinding.new(marking.marking_form_changed, owner._on_marking_form_changed))
	rows.append(HudBinding.new(marking.marking_pattern_changed, owner._on_marking_pattern_changed))
	rows.append(HudBinding.new(marking.marking_color_changed, owner._on_marking_color_changed))
	rows.append(HudBinding.new(marking.marking_hovered, owner._on_marking_hovered))
	rows.append(HudBinding.new(marking.line_form_changed, owner._on_line_form_changed))
	rows.append(HudBinding.new(marking.line_pattern_changed, owner._on_line_pattern_changed))
	rows.append(HudBinding.new(marking.line_color_changed, owner._on_line_color_changed))
	rows.append(HudBinding.new(marking.line_curve_changed, owner._on_line_curve_changed))
	rows.append(HudBinding.new(marking.marking_popup_form_changed, owner._on_popup_form_changed))
	rows.append(HudBinding.new(marking.marking_popup_pattern_changed, owner._on_popup_pattern_changed))
	rows.append(HudBinding.new(marking.marking_popup_color_changed, owner._on_popup_color_changed))
	rows.append(HudBinding.new(marking.marking_popup_curve_changed, owner._on_popup_curve_changed))
	rows.append(HudBinding.new(marking.marking_popup_length_changed, owner._on_popup_length_changed))
	rows.append(HudBinding.new(marking.marking_popup_delete_requested, owner._on_popup_delete_requested))

	# @AI:VAR junction: arms, flags, channelization and markings
	rows.append(HudBinding.new(junction.junction_arm_offset_changed, owner._on_junction_arm_offset_changed))
	rows.append(HudBinding.new(junction.junction_arm_selection_changed, owner._on_junction_arm_selection_changed))
	rows.append(HudBinding.new(junction.crosswalks_toggled, owner._on_crosswalks_toggled))
	rows.append(HudBinding.new(junction.lights_toggled, owner._on_lights_toggled))
	rows.append(HudBinding.new(junction.transition_median_toggled, owner._on_transition_median_toggled))
	rows.append(HudBinding.new(junction.transition_median_pair_changed, owner._on_transition_median_pair_changed))
	rows.append(HudBinding.new(junction.junction_guide_edit_toggled, owner._on_junction_guide_edit_toggled))
	rows.append(HudBinding.new(junction.junction_guide_clear_requested, owner._on_junction_guide_clear_requested))
	rows.append(HudBinding.new(junction.junction_channel_changed, owner._on_junction_channel_changed))
	rows.append(HudBinding.new(junction.junction_wait_changed, owner._on_junction_wait_changed))
	rows.append(HudBinding.new(junction.auto_junction_toggled, owner._on_auto_junction_toggled))
	rows.append(HudBinding.new(junction.junction_marking_form_changed, owner._on_junction_marking_form_changed))
	rows.append(HudBinding.new(junction.junction_marking_pattern_changed, owner._on_junction_marking_pattern_changed))
	rows.append(HudBinding.new(junction.junction_marking_color_changed, owner._on_junction_marking_color_changed))
	rows.append(HudBinding.new(junction.junction_marking_hovered, owner._on_junction_marking_hovered))
	rows.append(HudBinding.new(junction.junction_marking_remove_requested, owner._on_junction_marking_remove_requested))
	rows.append(HudBinding.new(junction.junction_markings_clear_requested, owner._on_junction_markings_clear_requested))
	rows.append(HudBinding.new(junction.crosswalk_length_changed, owner._on_crosswalk_length_changed))
	rows.append(HudBinding.new(junction.crosswalk_color_changed, owner._on_crosswalk_color_changed))

	# @AI:VAR signal: phase timing table
	rows.append(HudBinding.new(signal_bus.signal_phase_saved, owner._on_signal_phase_saved))

	# @AI:VAR prop: sidewalk street furniture
	rows.append(HudBinding.new(prop.prop_settings_changed, owner._on_prop_settings_changed))
	rows.append(HudBinding.new(prop.prop_override_clear_requested, owner._on_prop_override_clear_requested))

	# @AI:VAR build: bar, presets and the replace sub-mode
	rows.append(HudBinding.new(build.build_mode_changed, owner._on_build_mode_changed))
	rows.append(HudBinding.new(build.build_constraint_toggled, owner._on_build_constraint_toggled))
	rows.append(HudBinding.new(build.build_constraint_value_changed, owner._on_build_constraint_value_changed))
	rows.append(HudBinding.new(build.road_preset_selected, owner._on_road_preset_selected))
	rows.append(HudBinding.new(build.road_preset_save_requested, owner._on_road_preset_save_requested))
	rows.append(HudBinding.new(build.preserve_curves_toggled, owner._on_preserve_curves_toggled))
	rows.append(HudBinding.new(build.replace_mode_toggled, owner._on_replace_mode_toggled))
	rows.append(HudBinding.new(build.replace_preset_selected, owner._on_replace_preset_selected))
	rows.append(HudBinding.new(build.replace_keep_width_toggled, owner._on_replace_keep_width_toggled))
	return rows
