
extends Node

signal inspector_tab_selected(tab: int)  # @AI:SIG emit=hud.gd:_bind_tabs ; connect=main.gd:_on_inspector_tab_selected,hud_action_bar.gd:_on_inspector_tab_selected
# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_session_bus|deps=none|callers=hud.gd,main_card_block.gd,status_panel.gd,main.gd|risk=2
#@ai:tags=hud,bus,signal,tool,session,history,layout,status,measure,stats
# @AI:INVARIANT region bus: shell owns one instance, blocks only emit or listen
# @AI:INVARIANT plain signals carry UI intent; *_state_* signals carry data layer state back
# @AI:WHY session scope: tool buttons, history, save slots and layout are one workflow

# @AI:VAR UI intent: emitted by blocks, consumed by main.gd through HudSignalRouter
signal speed_requested(scale: float)  # @AI:SIG emit=main_card_block.gd:_request_speed,hud_top_bar.gd:_on_play_pressed,hud_top_bar.gd:_on_speed_pressed ; connect=main.gd:_connect_hud
signal auto_pause_changed(on: bool)  # @AI:SIG emit=main_card_block.gd:_wire_top,hud_top_bar.gd:_on_auto_pause_toggled ; connect=main.gd:_connect_hud
signal handles_changed(on: bool)  # @AI:SIG emit=main_card_block.gd:_wire_top,hud_context_bar.gd:_on_handles_toggled ; connect=main.gd:_connect_hud
signal tool_changed(tool: int)  # @AI:SIG emit=main_card_block.gd:_emit_tool,hud_tool_rail.gd:_on_tool_pressed,hud_tool_rail.gd:_on_eyedropper_pressed,hud_action_bar.gd:_on_replace_pressed,hud_action_bar.gd:_on_delete_pressed ; connect=main.gd:_connect_hud
signal undo_requested  # @AI:SIG emit=main_card_block.gd:_wire_toolbar,hud_top_bar.gd:_wire_top ; connect=main.gd:_connect_hud
signal redo_requested  # @AI:SIG emit=main_card_block.gd:_wire_toolbar,hud_top_bar.gd:_wire_top ; connect=main.gd:_connect_hud
signal clear_requested  # @AI:SIG emit=main_card_block.gd:_wire_actions,hud_top_bar.gd:_wire_actions ; connect=main.gd:_connect_hud
signal save_requested(slot: int, slot_name: String)  # @AI:SIG emit=main_card_block.gd:_on_save_pressed,hud_top_bar.gd:_on_save_pressed ; connect=main.gd:_connect_hud
signal load_requested(slot: int)  # @AI:SIG emit=main_card_block.gd:_on_load_pressed,hud_top_bar.gd:_on_load_pressed ; connect=main.gd:_connect_hud
signal slot_delete_requested(slot: int)  # @AI:SIG emit=main_card_block.gd:_on_slot_delete_pressed,hud_top_bar.gd:_on_slot_delete_pressed ; connect=main.gd:_connect_hud
signal camera_zoom_requested(closer: bool)
signal camera_view_requested(top_down: bool)
signal focus_selected_requested
signal focus_network_requested

# @AI:VAR shell intent: layout reset is a pure view action, handled inside the HUD
signal layout_reset_requested  # @AI:SIG emit=main_card_block.gd:_wire_actions,hud_top_bar.gd:_wire_actions ; connect=hud.gd:reset_layout

# @AI:VAR data layer state: mirrored into the widgets without echoing back
signal tool_state_changed(tool: int)  # @AI:SIG emit=hud.gd:set_tool ; connect=hud.gd,main_card_block.gd,hud_tool_rail.gd:_on_tool_state_changed,hud_context_bar.gd:_on_tool_state_changed,hud_tool_options.gd:_on_tool_state_changed,hud_action_bar.gd:_on_tool_state_changed
signal history_state_changed(can_undo: bool, can_redo: bool)  # @AI:SIG emit=hud.gd:set_history_state ; connect=main_card_block.gd,hud_top_bar.gd:_on_history_state_changed
signal measure_changed(text: String)  # @AI:SIG emit=hud.gd:set_measure ; connect=main_card_block.gd
signal stats_changed(text: String)  # @AI:SIG emit=hud.gd:set_network_stats ; connect=main_card_block.gd
signal info_changed(text: String)  # @AI:SIG emit=hud.gd:set_info,hud.gd:_on_inspector_footer_pressed,props_panel.gd:_on_facility_apply_requested ; connect=status_panel.gd,hud_footer_bar.gd:_on_info
signal perf_changed(fps: int, vehicles: int)  # @AI:SIG emit=hud.gd:set_perf_stats ; connect=perf_readout.gd
signal status_visible_changed(on: bool)  # @AI:SIG emit=main_card_block.gd:_on_status_check_toggled,hud.gd:set_status_visible,hud_top_bar.gd:_on_status_check_toggled,hud_tool_rail.gd:_on_display_toggled ; connect=status_panel.gd,hud.gd:_on_status_visible,hud_top_bar.gd:_on_status_visible_changed,hud_tool_rail.gd:_on_status_visible_changed,hud_footer_bar.gd:_on_visible
signal selection_mode_changed(mode: int)  # @AI:SIG emit=hud.gd:set_selection_mode ; connect=marking_page.gd,markings_panel.gd:build,junction_markings.gd,inspector_card.gd:build,hud_action_bar.gd:_on_selection_mode_changed
