
extends Node

signal inspector_tab_selected(tab: int)
# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_session_bus|deps=none|callers=hud.gd,main_card_block.gd,status_panel.gd,main.gd|risk=2
#@ai:tags=hud,bus,signal,tool,session,history,layout,status,measure,stats
# @AI:INVARIANT region bus: shell owns one instance, blocks only emit or listen
# @AI:INVARIANT plain signals carry UI intent; *_state_* signals carry data layer state back
# @AI:WHY session scope: tool buttons, history, save slots and layout are one workflow

# @AI:VAR UI intent: emitted by blocks, consumed by main.gd through HudSignalRouter
signal speed_requested(scale: float)
signal auto_pause_changed(on: bool)
signal handles_changed(on: bool)
signal tool_changed(tool: int)  # @AI:SIG emit=main_card_block.gd ; connect=main.gd:_connect_hud
signal undo_requested  # @AI:SIG emit=main_card_block.gd ; connect=main.gd:_connect_hud
signal redo_requested  # @AI:SIG emit=main_card_block.gd ; connect=main.gd:_connect_hud
signal clear_requested  # @AI:SIG emit=main_card_block.gd ; connect=main.gd:_connect_hud
signal save_requested(slot: int, slot_name: String)  # @AI:SIG emit=main_card_block.gd ; connect=main.gd:_connect_hud
signal load_requested(slot: int)  # @AI:SIG emit=main_card_block.gd ; connect=main.gd:_connect_hud
signal slot_delete_requested(slot: int)  # @AI:SIG emit=main_card_block.gd ; connect=main.gd:_connect_hud

# @AI:VAR shell intent: layout reset is a pure view action, handled inside the HUD
signal layout_reset_requested  # @AI:SIG emit=main_card_block.gd ; connect=hud.gd:reset_layout

# @AI:VAR data layer state: mirrored into the widgets without echoing back
signal tool_state_changed(tool: int)  # @AI:SIG emit=hud.gd:set_tool ; connect=hud.gd,main_card_block.gd
signal history_state_changed(can_undo: bool, can_redo: bool)  # @AI:SIG emit=hud.gd:set_history_state ; connect=main_card_block.gd
signal measure_changed(text: String)  # @AI:SIG emit=hud.gd:set_measure ; connect=main_card_block.gd
signal stats_changed(text: String)  # @AI:SIG emit=hud.gd:set_network_stats ; connect=main_card_block.gd
signal info_changed(text: String)  # @AI:SIG emit=hud.gd:set_info ; connect=status_panel.gd
signal perf_changed(fps: int, vehicles: int)  # @AI:SIG emit=hud.gd:set_perf_stats ; connect=perf_readout.gd
signal status_visible_changed(on: bool)  # @AI:SIG emit=main_card_block.gd,hud.gd:set_status_visible ; connect=status_panel.gd,hud.gd:_on_status_visible
signal selection_mode_changed(mode: int)  # @AI:SIG emit=hud.gd:set_selection_mode ; connect=marking_page.gd,junction_markings.gd
