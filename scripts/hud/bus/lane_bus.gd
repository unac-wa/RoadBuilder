extends Node
# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_lane_bus|deps=lane.gd,lane_group.gd,lane_preset.gd|callers=hud.gd,lane_page.gd,main.gd|risk=2
#@ai:tags=hud,bus,signal,lane,median,bike,arrow,speed,setback,hover,preset
# @AI:INVARIANT region bus: shell owns one instance, blocks only emit or listen
# @AI:INVARIANT plain signals carry UI intent; *_state_* signals carry data layer state back

# @AI:VAR UI intent: one signal per lane row edit, index = lane position in the group
signal preview_requested(field: StringName, index: int, value: float)
signal preview_ended
signal lane_order_requested(from_index: int, to_index: int)
signal lane_markings_requested(index: int)
signal lane_insert_position_changed(position: int)
signal presets_requested
signal preset_save_requested(index: int, preset_name: String)
signal preset_delete_requested(index: int)
signal lane_selected(index: int)  # @AI:SIG emit=lane_page.gd ; connect=main.gd:_connect_hud
signal lane_forward_changed(index: int, forward: bool)  # @AI:SIG emit=lane_page.gd ; connect=main.gd:_connect_hud
signal lane_width_changed(index: int, width: float)  # @AI:SIG emit=lane_page.gd ; connect=main.gd:_connect_hud
signal lane_kind_changed(index: int, kind: int)  # @AI:SIG emit=lane_page.gd ; connect=main.gd:_connect_hud
signal lane_speed_changed(index: int, speed: int)  # @AI:SIG emit=lane_page.gd ; connect=main.gd:_connect_hud
signal lane_speeds_changed(speeds: PackedInt32Array)  # @AI:SIG emit=lane_page.gd ; connect=main.gd:_connect_hud
signal lane_setback_changed(index: int, value: float)  # @AI:SIG emit=lane_page.gd ; connect=main.gd:_connect_hud
signal lane_arrow_changed(index: int, arrow: int)  # @AI:SIG emit=lane_page.gd ; connect=main.gd:_connect_hud
signal lane_arrow_size_changed(index: int, size: int)  # @AI:SIG emit=lane_page.gd ; connect=main.gd:_connect_hud
signal bike_setback_changed(left: bool, value: float)  # @AI:SIG emit=lane_page.gd ; connect=main.gd:_connect_hud
signal lane_add_requested  # @AI:SIG emit=lane_page.gd ; connect=main.gd:_connect_hud
signal median_add_requested  # @AI:SIG emit=lane_page.gd ; connect=main.gd:_connect_hud
signal lane_remove_requested  # @AI:SIG emit=lane_page.gd ; connect=main.gd:_connect_hud
signal lane_group_reverse_requested  # @AI:SIG emit=lane_page.gd ; connect=main.gd:_connect_hud
signal lane_preset_apply_requested(preset: LanePreset)  # @AI:SIG emit=presets_page.gd ; connect=main.gd:_connect_hud
signal lane_hovered(index: int)  # @AI:SIG emit=lane_page.gd ; connect=main.gd:_connect_hud

# @AI:VAR data layer state: the selected edge lane group, owned copy inside the page
signal presets_changed(presets: Array[LanePreset], selected_index: int)
signal lane_hover_changed(index: int)
signal lanes_changed(group: LaneGroup, selected: int)  # @AI:SIG emit=hud.gd:set_lanes ; connect=lane_page.gd
signal lanes_cleared  # @AI:SIG emit=hud.gd:clear_lanes ; connect=lane_page.gd
signal bike_setbacks_changed(left: float, right: float)  # @AI:SIG emit=hud.gd:set_bike_setbacks ; connect=lane_page.gd
