extends Node
# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_junction_bus|deps=model/junction_arm_entry.gd,junction_design.gd,model/junction_marking_entry.gd,model/crosswalk_entry.gd,model/median_pair_entry.gd|callers=hud.gd,junction_page.gd,junction_markings.gd,main_card_block.gd,main.gd|risk=3
#@ai:tags=hud,bus,signal,junction,arm,crosswalk,median,channel,wait,guide,marking
# @AI:INVARIANT region bus: shell owns one instance, blocks only emit or listen
# @AI:INVARIANT plain signals carry UI intent; *_state_* signals carry data layer state back
# @AI:WHY one junction bus: arm offsets, channelization and markings edit the same node

# @AI:VAR UI intent: arm rows, crosswalk flags and lane links of the selected junction
signal junction_arm_offset_changed(edge_id: int, at_b: bool, lateral: float, slide: float)  # @AI:SIG emit=junction_page.gd ; connect=main.gd:_connect_hud
signal junction_arm_selection_changed(edges: PackedInt32Array)  # @AI:SIG emit=junction_page.gd ; connect=main.gd:_connect_hud
signal crosswalks_toggled(on: bool)  # @AI:SIG emit=junction_page.gd ; connect=main.gd:_connect_hud
signal lights_toggled(on: bool)  # @AI:SIG emit=junction_page.gd ; connect=main.gd:_connect_hud
signal transition_median_toggled(on: bool)  # @AI:SIG emit=junction_page.gd ; connect=main.gd:_connect_hud
signal transition_median_pair_changed(edge: int, lane: int, mode: int, peer_edge: int, peer_lane: int)  # @AI:SIG emit=junction_page.gd ; connect=main.gd:_connect_hud
signal junction_guide_edit_toggled(on: bool)  # @AI:SIG emit=junction_page.gd ; connect=main.gd:_connect_hud
signal junction_guide_clear_requested  # @AI:SIG emit=junction_page.gd ; connect=main.gd:_connect_hud
signal junction_channel_changed(edge: int, enabled: bool, lane_width: float, taper: float, island_width: float)  # @AI:SIG emit=junction_page.gd ; connect=main.gd:_connect_hud
signal junction_wait_changed(edge: int, slot: int, kind: int, length: float)  # @AI:SIG emit=junction_page.gd ; connect=main.gd:_connect_hud
signal wait_curve_requested(edge: int, slot: int)  # @AI:SIG emit=junction_page.gd ; connect=main.gd:_connect_hud
signal auto_junction_toggled(on: bool)  # @AI:SIG emit=main_card_block.gd:_on_auto_junction_toggled,hud_tool_options.gd:_on_auto_junction_toggled ; connect=main.gd:_connect_hud
signal junction_apply_requested  # @AI:SIG emit=hud.gd:_on_inspector_footer_pressed ; connect=none

# @AI:VAR UI intent: crosswalk rows and junction marking rows, key = "x:edge:slot"
signal crosswalk_length_changed(key: String, value: float)  # @AI:SIG emit=junction_markings.gd ; connect=main.gd:_connect_hud
signal crosswalk_color_changed(key: String, value: int)  # @AI:SIG emit=junction_markings.gd ; connect=main.gd:_connect_hud
signal junction_marking_form_changed(key: String, form: int)  # @AI:SIG emit=junction_markings.gd ; connect=main.gd:_connect_hud
signal junction_marking_pattern_changed(key: String, pattern: int)  # @AI:SIG emit=junction_markings.gd ; connect=main.gd:_connect_hud
signal junction_marking_color_changed(key: String, color: int)  # @AI:SIG emit=junction_markings.gd ; connect=main.gd:_connect_hud
signal junction_marking_hovered(key: String)  # @AI:SIG emit=junction_markings.gd ; connect=main.gd:_connect_hud
signal junction_marking_remove_requested(key: String)  # @AI:SIG emit=junction_markings.gd ; connect=main.gd:_connect_hud
signal junction_markings_clear_requested  # @AI:SIG emit=junction_markings.gd ; connect=main.gd:_connect_hud

# @AI:VAR data layer state: junction design, arm rows and flags mirrored into the page
signal junction_design_changed(design: JunctionDesign)  # @AI:SIG emit=hud.gd:set_junction_design ; connect=junction_page.gd
signal junction_design_cleared  # @AI:SIG emit=hud.gd:clear_junction_design ; connect=junction_page.gd
signal wait_lanes_changed(lanes: Array[Dictionary])  # @AI:SIG emit=main.gd ; connect=junction_page.gd
signal junction_arms_changed(arms: Array)  # @AI:SIG emit=hud.gd:set_junction_arms ; connect=junction_page.gd,inspector_card.gd:build
signal junction_arms_cleared  # @AI:SIG emit=hud.gd:clear_junction_arms ; connect=junction_page.gd
signal crosswalks_state_changed(on: bool)  # @AI:SIG emit=hud.gd:set_crosswalks ; connect=junction_page.gd
signal lights_state_changed(on: bool)  # @AI:SIG emit=hud.gd:set_lights ; connect=junction_page.gd
signal transition_median_state_changed(on: bool)  # @AI:SIG emit=hud.gd:set_transition_median ; connect=junction_page.gd
signal transition_median_pairs_changed(entries: Array)  # @AI:SIG emit=hud.gd:set_transition_median_pairs ; connect=junction_page.gd
signal junction_guide_edit_state_changed(on: bool)  # @AI:SIG emit=hud.gd:set_junction_guide_edit ; connect=junction_page.gd
signal auto_junction_state_changed(on: bool)  # @AI:SIG emit=hud.gd:set_auto_junction ; connect=main_card_block.gd,hud_tool_options.gd:_on_auto_junction_state_changed

# @AI:VAR data layer state: junction marking and crosswalk rows mirrored into the page
signal junction_markings_changed(entries: Array)  # @AI:SIG emit=hud.gd:set_junction_markings ; connect=junction_markings.gd
signal junction_markings_cleared  # @AI:SIG emit=hud.gd:clear_junction_markings ; connect=junction_markings.gd
signal crosswalk_rows_changed(entries: Array)  # @AI:SIG emit=hud.gd:set_crosswalk_rows ; connect=junction_markings.gd
signal crosswalk_rows_cleared  # @AI:SIG emit=hud.gd:clear_crosswalk_rows ; connect=junction_markings.gd
