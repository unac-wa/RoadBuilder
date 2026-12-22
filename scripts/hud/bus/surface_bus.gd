extends Node

signal clearance_edited(target: float)
signal pier_edited(index: int, station: float)
signal bridge_changed(edge_id: int, target: float, stations: PackedFloat32Array, minimum: float, status: String)

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_surface_bus|deps=mixed_road_fields.gd|callers=hud.gd,surface_page.gd,lane_page.gd,main.gd|risk=2
#@ai:tags=hud,bus,signal,road.width,sidewalk,stop.solid,elevation,ramp,offset,curve
# @AI:INVARIANT region bus: shell owns one instance, blocks only emit or listen
# @AI:INVARIANT plain signals carry UI intent; *_state_* signals carry data layer state back

const MixedRoadFields := preload("res://scripts/game/app/model/mixed_road_fields.gd")

# @AI:VAR UI intent: road surface parameters of the selected edge
signal width_changed(value: float)  # @AI:SIG emit=block_base.gd:_emit_value ; connect=main.gd:_connect_hud
signal sidewalk_left_changed(value: float)  # @AI:SIG emit=block_base.gd:_emit_value ; connect=main.gd:_connect_hud
signal sidewalk_right_changed(value: float)  # @AI:SIG emit=block_base.gd:_emit_value ; connect=main.gd:_connect_hud
signal stop_solid_changed(value: float)  # @AI:SIG emit=block_base.gd:_emit_value ; connect=main.gd:_connect_hud
signal node_height_changed(at_b: bool, value: float)  # @AI:SIG emit=block_base.gd:_emit_pair ; connect=main.gd:_connect_hud
signal vertical_curve_changed(at_b: bool, value: float)  # @AI:SIG emit=block_base.gd:_emit_pair ; connect=main.gd:_connect_hud
signal ramp_setting_edited(at_b: bool, field: StringName, value: float)  # @AI:SIG emit=lane_panel.gd:_build_ramp_row,lane_panel.gd:_edit_ramp,surface_page.gd:_edit_ramp ; connect=main.gd:_connect_hud
signal lane_offset_changed(value: float)  # @AI:SIG emit=block_base.gd:_emit_value ; connect=main.gd:_connect_hud
signal curve_reset_requested  # @AI:SIG emit=surface_page.gd,elevation_panel.gd:_on_mode_toggled ; connect=main.gd:_connect_hud

# @AI:VAR view state kept inside the HUD: width lock is a UI preference, lanes react to it
signal lane_width_lock_changed(on: bool)  # @AI:SIG emit=surface_page.gd,lane_panel.gd:_on_width_lock_toggled ; connect=lane_page.gd,lane_panel.gd:_connect_buses

# @AI:VAR data layer state: mirrored into the fields without echoing back
signal mixed_fields_changed(fields: MixedRoadFields)  # @AI:SIG emit=main_base.gd,selection_presenter.gd ; connect=surface_page.gd,lane_page.gd,lane_panel.gd:_connect_buses
# 每个端点单独同步。负长度隐藏该端，零长度采用自动值。
signal ramp_settings_changed(at_b: bool, run_m: float, gore_m: float, parallel_percent: float, kind: int, mode: int)  # @AI:SIG emit=selection_presenter.gd ; connect=surface_page.gd,lane_panel.gd:_connect_buses
signal ramp_result_changed(at_b: bool, summary: String)  # @AI:SIG emit=selection_presenter.gd ; connect=surface_page.gd,lane_panel.gd:_connect_buses
signal values_changed(width: float, sidewalk_left: float, sidewalk_right: float)  # @AI:SIG emit=hud.gd:set_values ; connect=surface_page.gd,lane_page.gd,lane_panel.gd:_connect_buses
signal elevation_changed(height_a: float, height_b: float, ramp_a: float, ramp_b: float)  # @AI:SIG emit=hud.gd:set_elevation ; connect=surface_page.gd,lane_panel.gd:_connect_buses,elevation_panel.gd:build
signal edge_metrics_changed(length: float)  # @AI:SIG emit=hud.gd:set_edge_metrics ; connect=elevation_panel.gd:_on_edge_metrics,lane_panel.gd:_on_edge_metrics
signal stop_solid_state_changed(value: float)  # @AI:SIG emit=hud.gd:set_stop_solid_length ; connect=surface_page.gd,lane_panel.gd:_connect_buses
signal lane_offset_state_changed(value: float)  # @AI:SIG emit=hud.gd:set_lane_offset ; connect=surface_page.gd,lane_panel.gd:_connect_buses
signal road_width_state_changed(value: float)  # @AI:SIG emit=hud.gd:set_road_width ; connect=surface_page.gd,lane_page.gd,lane_panel.gd:_connect_buses
signal curve_reset_enabled_changed(on: bool)  # @AI:SIG emit=hud.gd:set_curve_reset_enabled ; connect=surface_page.gd,elevation_panel.gd:build
signal width_lock_state_changed(on: bool)  # @AI:SIG emit=hud.gd:set_lane_width_locked ; connect=surface_page.gd,lane_page.gd,lane_panel.gd:_connect_buses
