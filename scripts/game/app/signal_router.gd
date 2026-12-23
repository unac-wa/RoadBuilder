class_name HudSignalRouter
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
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

	# @AI:VAR HudSessionBus: tool, history, save slots
	rows.append(HudBinding.new(HudSessionBus.tool_changed, owner._on_tool_changed))
	rows.append(HudBinding.new(HudSessionBus.undo_requested, owner._history_undo))
	rows.append(HudBinding.new(HudSessionBus.redo_requested, owner._history_redo))
	rows.append(HudBinding.new(HudSessionBus.clear_requested, owner._on_clear_requested))
	rows.append(HudBinding.new(HudSessionBus.save_requested, owner._on_save_requested))
	rows.append(HudBinding.new(HudSessionBus.load_requested, owner._on_load_requested))
	rows.append(HudBinding.new(HudSessionBus.slot_delete_requested, owner._on_slot_delete_requested))
	rows.append(HudBinding.new(HudSessionBus.camera_zoom_requested, owner.camera_rig.zoom_centered))
	rows.append(HudBinding.new(HudSessionBus.camera_view_requested, owner.camera_rig.set_view_angle))
	rows.append(HudBinding.new(HudSessionBus.focus_selected_requested, owner._focus_selected))
	rows.append(HudBinding.new(HudSessionBus.focus_network_requested, owner._focus_network))
	
	# @AI:VAR HudSurfaceBus: road width, sidewalks, elevation and curve
	rows.append(HudBinding.new(HudSurfaceBus.width_changed, owner._on_setting_changed.bind(RoadEdge.Param.WIDTH)))
	rows.append(HudBinding.new(HudSurfaceBus.sidewalk_left_changed, owner._on_setting_changed.bind(RoadEdge.Param.SIDEWALK_LEFT)))
	rows.append(HudBinding.new(HudSurfaceBus.sidewalk_right_changed, owner._on_setting_changed.bind(RoadEdge.Param.SIDEWALK_RIGHT)))
	rows.append(HudBinding.new(HudSurfaceBus.stop_solid_changed, owner._on_setting_changed.bind(RoadEdge.Param.STOP_SOLID)))
	rows.append(HudBinding.new(HudSurfaceBus.node_height_changed, owner._on_node_height_changed))
	rows.append(HudBinding.new(HudSurfaceBus.vertical_curve_changed, owner._on_vertical_curve_changed))
	rows.append(HudBinding.new(HudSurfaceBus.ramp_setting_edited, owner._on_ramp_setting_edited))
	rows.append(HudBinding.new(HudSurfaceBus.lane_offset_changed, owner._on_lane_offset_changed))
	rows.append(HudBinding.new(HudSurfaceBus.curve_reset_requested, owner._on_curve_reset_requested))

	# @AI:VAR HudLaneBus: rows, add/remove, hover and presets
	rows.append(HudBinding.new(HudLaneBus.lane_selected, owner._on_lane_selected))
	rows.append(HudBinding.new(HudLaneBus.lane_forward_changed, owner._on_lane_forward_changed))
	rows.append(HudBinding.new(HudLaneBus.lane_width_changed, owner._on_lane_width_changed))
	rows.append(HudBinding.new(HudLaneBus.lane_kind_changed, owner._on_lane_kind_changed))
	rows.append(HudBinding.new(HudLaneBus.lane_setback_changed, owner._on_lane_setback_changed))
	rows.append(HudBinding.new(HudLaneBus.lane_arrow_changed, owner._on_lane_arrow_changed))
	rows.append(HudBinding.new(HudLaneBus.lane_arrow_size_changed, owner._on_lane_arrow_size_changed))
	rows.append(HudBinding.new(HudLaneBus.bike_setback_changed, owner._on_bike_setback_changed))
	rows.append(HudBinding.new(HudLaneBus.lane_group_reverse_requested, owner._on_lane_group_reverse_requested))
	rows.append(HudBinding.new(HudLaneBus.lane_speed_changed, owner._on_lane_speed_changed))
	rows.append(HudBinding.new(HudLaneBus.lane_speeds_changed, owner._on_lane_speeds_changed))
	rows.append(HudBinding.new(HudLaneBus.lane_add_requested, owner._on_lane_add_requested))
	rows.append(HudBinding.new(HudLaneBus.median_add_requested, owner._on_median_add_requested))
	rows.append(HudBinding.new(HudLaneBus.lane_remove_requested, owner._on_lane_remove_requested))
	rows.append(HudBinding.new(HudLaneBus.lane_preset_apply_requested, owner._on_lane_preset_apply_requested))
	rows.append(HudBinding.new(HudLaneBus.lane_hovered, owner._on_lane_hovered))

	# @AI:VAR HudMarkingBus: road slots, line style and the paint popup
	rows.append(HudBinding.new(HudMarkingBus.marking_form_changed, owner._on_marking_form_changed))
	rows.append(HudBinding.new(HudMarkingBus.marking_pattern_changed, owner._on_marking_pattern_changed))
	rows.append(HudBinding.new(HudMarkingBus.marking_color_changed, owner._on_marking_color_changed))
	rows.append(HudBinding.new(HudMarkingBus.marking_hovered, owner._on_marking_hovered))
	rows.append(HudBinding.new(HudMarkingBus.line_form_changed, owner._on_line_form_changed))
	rows.append(HudBinding.new(HudMarkingBus.line_pattern_changed, owner._on_line_pattern_changed))
	rows.append(HudBinding.new(HudMarkingBus.line_color_changed, owner._on_line_color_changed))
	rows.append(HudBinding.new(HudMarkingBus.line_curve_changed, owner._on_line_curve_changed))
	rows.append(HudBinding.new(HudMarkingBus.marking_popup_form_changed, owner._on_popup_form_changed))
	rows.append(HudBinding.new(HudMarkingBus.marking_popup_pattern_changed, owner._on_popup_pattern_changed))
	rows.append(HudBinding.new(HudMarkingBus.marking_popup_color_changed, owner._on_popup_color_changed))
	rows.append(HudBinding.new(HudMarkingBus.marking_popup_curve_changed, owner._on_popup_curve_changed))
	rows.append(HudBinding.new(HudMarkingBus.marking_popup_length_changed, owner._on_popup_length_changed))
	rows.append(HudBinding.new(HudMarkingBus.marking_popup_delete_requested, owner._on_popup_delete_requested))

	# @AI:VAR HudJunctionBus: arms, flags, channelization and markings
	rows.append(HudBinding.new(HudJunctionBus.junction_arm_offset_changed, owner._on_junction_arm_offset_changed))
	rows.append(HudBinding.new(HudJunctionBus.junction_arm_selection_changed, owner._on_junction_arm_selection_changed))
	rows.append(HudBinding.new(HudJunctionBus.crosswalks_toggled, owner._on_crosswalks_toggled))
	rows.append(HudBinding.new(HudJunctionBus.lights_toggled, owner._on_lights_toggled))
	rows.append(HudBinding.new(HudJunctionBus.transition_median_toggled, owner._on_transition_median_toggled))
	rows.append(HudBinding.new(HudJunctionBus.transition_median_pair_changed, owner._on_transition_median_pair_changed))
	rows.append(HudBinding.new(HudJunctionBus.junction_guide_edit_toggled, owner._on_junction_guide_edit_toggled))
	rows.append(HudBinding.new(HudJunctionBus.junction_guide_clear_requested, owner._on_junction_guide_clear_requested))
	rows.append(HudBinding.new(HudJunctionBus.junction_channel_changed, owner._on_junction_channel_changed))
	rows.append(HudBinding.new(HudJunctionBus.junction_wait_changed, owner._on_junction_wait_changed))
	rows.append(HudBinding.new(HudJunctionBus.auto_junction_toggled, owner._on_auto_junction_toggled))
	rows.append(HudBinding.new(HudJunctionBus.junction_marking_form_changed, owner._on_junction_marking_form_changed))
	rows.append(HudBinding.new(HudJunctionBus.junction_marking_pattern_changed, owner._on_junction_marking_pattern_changed))
	rows.append(HudBinding.new(HudJunctionBus.junction_marking_color_changed, owner._on_junction_marking_color_changed))
	rows.append(HudBinding.new(HudJunctionBus.junction_marking_hovered, owner._on_junction_marking_hovered))
	rows.append(HudBinding.new(HudJunctionBus.junction_marking_remove_requested, owner._on_junction_marking_remove_requested))
	rows.append(HudBinding.new(HudJunctionBus.junction_markings_clear_requested, owner._on_junction_markings_clear_requested))
	rows.append(HudBinding.new(HudJunctionBus.crosswalk_length_changed, owner._on_crosswalk_length_changed))
	rows.append(HudBinding.new(HudJunctionBus.crosswalk_color_changed, owner._on_crosswalk_color_changed))

	# @AI:VAR signal: phase timing table
	rows.append(HudBinding.new(HudSignalBus.signal_plan_saved, owner._on_signal_plan_saved))

	# @AI:VAR HudPropBus: sidewalk street furniture
	rows.append(HudBinding.new(HudPropBus.prop_settings_changed, owner._on_prop_settings_changed))
	rows.append(HudBinding.new(HudPropBus.prop_override_clear_requested, owner._on_prop_override_clear_requested))

	# @AI:VAR HudBuildBus: bar, presets and the replace sub-mode
	rows.append(HudBinding.new(HudBuildBus.build_mode_changed, owner._on_build_mode_changed))
	rows.append(HudBinding.new(HudBuildBus.build_constraint_toggled, owner._on_build_constraint_toggled))
	rows.append(HudBinding.new(HudBuildBus.build_constraint_value_changed, owner._on_build_constraint_value_changed))
	rows.append(HudBinding.new(HudBuildBus.road_preset_selected, owner._on_road_preset_selected))
	rows.append(HudBinding.new(HudBuildBus.road_preset_save_requested, owner._on_road_preset_save_requested))
	rows.append(HudBinding.new(HudBuildBus.road_preset_apply_requested, owner._on_road_preset_apply_requested))
	rows.append(HudBinding.new(HudBuildBus.preserve_curves_toggled, owner._on_preserve_curves_toggled))
	rows.append(HudBinding.new(HudBuildBus.build_height_changed, owner._on_build_height_changed))
	rows.append(HudBinding.new(HudBuildBus.copy_params_requested, owner._copy_road_params))
	rows.append(HudBinding.new(HudBuildBus.replace_mode_toggled, owner._on_replace_mode_toggled))
	rows.append(HudBinding.new(HudBuildBus.replace_preset_selected, owner._on_replace_preset_selected))
	rows.append(HudBinding.new(HudBuildBus.replace_keep_width_toggled, owner._on_replace_keep_width_toggled))
	return rows
