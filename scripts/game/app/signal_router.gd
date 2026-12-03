class_name HudSignalRouter
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_signal_router|deps=hud.gd,road_edge.gd|callers=main.gd:_connect_hud|risk=3
#@ai:tags=hud.wiring,signal,router,table,binding,phase,monitor
# @AI:INVARIANT one row per HUD signal; each row is a persistent connection, no one-shot flag
# @AI:INVARIANT row order mirrors the historical connect order: it is kept only for reviewability
# @AI:WHY table instead of 70 connect lines: a missing or duplicated signal becomes visible as data


# @AI:SCHEMA binding: sig:Signal ; handler:Callable
class HudBinding extends RefCounted:
	var sig: Signal
	var handler: Callable

	# @AI:FN <=bindings ; one record per HUD signal
	func _init(bound_signal: Signal, bound_handler: Callable) -> void:
		sig = bound_signal
		handler = bound_handler



# @AI:BLOCK tags=hud.wiring,table
# @AI:FN <=main.gd:_connect_hud ; every hud.gd signal paired with its single owner handler
# @AI:WHY handlers are named here as strings: they are declared across parts 2-5 of the app chain
static func bindings(hud: RoadHUD, owner: Node) -> Array[HudBinding]:
	var rows: Array[HudBinding] = []
	rows.append(HudBinding.new(hud.tool_changed, Callable(owner, "_on_tool_changed")))
	rows.append(HudBinding.new(hud.width_changed, Callable(owner, "_on_setting_changed").bind(RoadEdge.Param.WIDTH)))
	rows.append(HudBinding.new(hud.sidewalk_left_changed, Callable(owner, "_on_setting_changed").bind(RoadEdge.Param.SIDEWALK_LEFT)))
	rows.append(HudBinding.new(hud.sidewalk_right_changed, Callable(owner, "_on_setting_changed").bind(RoadEdge.Param.SIDEWALK_RIGHT)))
	rows.append(HudBinding.new(hud.stop_solid_changed, Callable(owner, "_on_setting_changed").bind(RoadEdge.Param.STOP_SOLID)))
	rows.append(HudBinding.new(hud.node_height_changed, Callable(owner, "_on_node_height_changed")))
	rows.append(HudBinding.new(hud.vertical_curve_changed, Callable(owner, "_on_vertical_curve_changed")))
	rows.append(HudBinding.new(hud.junction_arm_offset_changed, Callable(owner, "_on_junction_arm_offset_changed")))
	rows.append(HudBinding.new(hud.junction_arm_selection_changed, Callable(owner, "_on_junction_arm_selection_changed")))
	rows.append(HudBinding.new(hud.crosswalks_toggled, Callable(owner, "_on_crosswalks_toggled")))
	rows.append(HudBinding.new(hud.lights_toggled, Callable(owner, "_on_lights_toggled")))
	rows.append(HudBinding.new(hud.transition_median_toggled, Callable(owner, "_on_transition_median_toggled")))
	rows.append(HudBinding.new(hud.transition_median_pair_changed, Callable(owner, "_on_transition_median_pair_changed")))
	rows.append(HudBinding.new(hud.signal_phase_saved, Callable(owner, "_on_signal_phase_saved")))
	rows.append(HudBinding.new(hud.junction_guide_edit_toggled, Callable(owner, "_on_junction_guide_edit_toggled")))
	rows.append(HudBinding.new(hud.junction_guide_clear_requested, Callable(owner, "_on_junction_guide_clear_requested")))
	rows.append(HudBinding.new(hud.junction_channel_changed, Callable(owner, "_on_junction_channel_changed")))
	rows.append(HudBinding.new(hud.junction_wait_changed, Callable(owner, "_on_junction_wait_changed")))
	rows.append(HudBinding.new(hud.auto_junction_toggled, Callable(owner, "_on_auto_junction_toggled")))
	rows.append(HudBinding.new(hud.clear_requested, Callable(owner, "_on_clear_requested")))
	rows.append(HudBinding.new(hud.curve_reset_requested, Callable(owner, "_on_curve_reset_requested")))
	rows.append(HudBinding.new(hud.lane_selected, Callable(owner, "_on_lane_selected")))
	rows.append(HudBinding.new(hud.lane_forward_changed, Callable(owner, "_on_lane_forward_changed")))
	rows.append(HudBinding.new(hud.lane_width_changed, Callable(owner, "_on_lane_width_changed")))
	rows.append(HudBinding.new(hud.lane_kind_changed, Callable(owner, "_on_lane_kind_changed")))
	rows.append(HudBinding.new(hud.lane_setback_changed, Callable(owner, "_on_lane_setback_changed")))
	rows.append(HudBinding.new(hud.lane_arrow_changed, Callable(owner, "_on_lane_arrow_changed")))
	rows.append(HudBinding.new(hud.lane_arrow_size_changed, Callable(owner, "_on_lane_arrow_size_changed")))
	rows.append(HudBinding.new(hud.bike_setback_changed, Callable(owner, "_on_bike_setback_changed")))
	rows.append(HudBinding.new(hud.lane_group_reverse_requested, Callable(owner, "_on_lane_group_reverse_requested")))
	rows.append(HudBinding.new(hud.lane_speed_changed, Callable(owner, "_on_lane_speed_changed")))
	rows.append(HudBinding.new(hud.lane_speeds_changed, Callable(owner, "_on_lane_speeds_changed")))
	rows.append(HudBinding.new(hud.lane_add_requested, Callable(owner, "_on_lane_add_requested")))
	rows.append(HudBinding.new(hud.median_add_requested, Callable(owner, "_on_median_add_requested")))
	rows.append(HudBinding.new(hud.lane_remove_requested, Callable(owner, "_on_lane_remove_requested")))
	rows.append(HudBinding.new(hud.lane_offset_changed, Callable(owner, "_on_lane_offset_changed")))
	rows.append(HudBinding.new(hud.lane_preset_apply_requested, Callable(owner, "_on_lane_preset_apply_requested")))
	rows.append(HudBinding.new(hud.marking_form_changed, Callable(owner, "_on_marking_form_changed")))
	rows.append(HudBinding.new(hud.marking_pattern_changed, Callable(owner, "_on_marking_pattern_changed")))
	rows.append(HudBinding.new(hud.marking_color_changed, Callable(owner, "_on_marking_color_changed")))
	rows.append(HudBinding.new(hud.lane_hovered, Callable(owner, "_on_lane_hovered")))
	rows.append(HudBinding.new(hud.marking_hovered, Callable(owner, "_on_marking_hovered")))
	rows.append(HudBinding.new(hud.line_form_changed, Callable(owner, "_on_line_form_changed")))
	rows.append(HudBinding.new(hud.line_pattern_changed, Callable(owner, "_on_line_pattern_changed")))
	rows.append(HudBinding.new(hud.line_color_changed, Callable(owner, "_on_line_color_changed")))
	rows.append(HudBinding.new(hud.line_curve_changed, Callable(owner, "_on_line_curve_changed")))
	rows.append(HudBinding.new(hud.marking_popup_form_changed, Callable(owner, "_on_popup_form_changed")))
	rows.append(HudBinding.new(hud.marking_popup_pattern_changed, Callable(owner, "_on_popup_pattern_changed")))
	rows.append(HudBinding.new(hud.marking_popup_color_changed, Callable(owner, "_on_popup_color_changed")))
	rows.append(HudBinding.new(hud.marking_popup_curve_changed, Callable(owner, "_on_popup_curve_changed")))
	rows.append(HudBinding.new(hud.marking_popup_length_changed, Callable(owner, "_on_popup_length_changed")))
	rows.append(HudBinding.new(hud.marking_popup_delete_requested, Callable(owner, "_on_popup_delete_requested")))
	rows.append(HudBinding.new(hud.junction_marking_form_changed, Callable(owner, "_on_junction_marking_form_changed")))
	rows.append(HudBinding.new(hud.junction_marking_pattern_changed, Callable(owner, "_on_junction_marking_pattern_changed")))
	rows.append(HudBinding.new(hud.junction_marking_color_changed, Callable(owner, "_on_junction_marking_color_changed")))
	rows.append(HudBinding.new(hud.junction_marking_hovered, Callable(owner, "_on_junction_marking_hovered")))
	rows.append(HudBinding.new(hud.junction_marking_remove_requested, Callable(owner, "_on_junction_marking_remove_requested")))
	rows.append(HudBinding.new(hud.junction_markings_clear_requested, Callable(owner, "_on_junction_markings_clear_requested")))
	rows.append(HudBinding.new(hud.crosswalk_length_changed, Callable(owner, "_on_crosswalk_length_changed")))
	rows.append(HudBinding.new(hud.crosswalk_color_changed, Callable(owner, "_on_crosswalk_color_changed")))
	rows.append(HudBinding.new(hud.save_requested, Callable(owner, "_on_save_requested")))
	rows.append(HudBinding.new(hud.load_requested, Callable(owner, "_on_load_requested")))
	rows.append(HudBinding.new(hud.slot_delete_requested, Callable(owner, "_on_slot_delete_requested")))
	rows.append(HudBinding.new(hud.undo_requested, Callable(owner, "_history_undo")))
	rows.append(HudBinding.new(hud.redo_requested, Callable(owner, "_history_redo")))
	rows.append(HudBinding.new(hud.build_mode_changed, Callable(owner, "_on_build_mode_changed")))
	rows.append(HudBinding.new(hud.build_constraint_toggled, Callable(owner, "_on_build_constraint_toggled")))
	rows.append(HudBinding.new(hud.build_constraint_value_changed, Callable(owner, "_on_build_constraint_value_changed")))
	rows.append(HudBinding.new(hud.road_preset_selected, Callable(owner, "_on_road_preset_selected")))
	rows.append(HudBinding.new(hud.road_preset_save_requested, Callable(owner, "_on_road_preset_save_requested")))
	rows.append(HudBinding.new(hud.preserve_curves_toggled, Callable(owner, "_on_preserve_curves_toggled")))
	rows.append(HudBinding.new(hud.replace_mode_toggled, Callable(owner, "_on_replace_mode_toggled")))
	rows.append(HudBinding.new(hud.replace_preset_selected, Callable(owner, "_on_replace_preset_selected")))
	rows.append(HudBinding.new(hud.replace_keep_width_toggled, Callable(owner, "_on_replace_keep_width_toggled")))
	rows.append(HudBinding.new(hud.prop_settings_changed, Callable(owner, "_on_prop_settings_changed")))
	rows.append(HudBinding.new(hud.prop_override_clear_requested, Callable(owner, "_on_prop_override_clear_requested")))
	return rows
