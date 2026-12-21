extends Node
# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_marking_bus|deps=road_edge.gd|callers=hud.gd,marking_page.gd,marking_popup.gd,main_card_block.gd,main.gd|risk=2
#@ai:tags=hud,bus,signal,marking,line,paint,popup,curve,color,pattern
# @AI:INVARIANT region bus: shell owns one instance, blocks only emit or listen
# @AI:INVARIANT plain signals carry UI intent; *_state_* signals carry data layer state back

# @AI:VAR UI intent: road slot rows, slot = lane boundary index
signal marking_form_changed(slot: int, form: int)  # @AI:SIG emit=marking_page.gd,markings_panel.gd:_on_form_toggled ; connect=main.gd:_connect_hud
signal marking_pattern_changed(slot: int, pattern: int)  # @AI:SIG emit=marking_page.gd,markings_panel.gd:_on_pattern_toggled ; connect=main.gd:_connect_hud
signal marking_color_changed(slot: int, color: int)  # @AI:SIG emit=marking_page.gd,markings_panel.gd:_on_color_toggled ; connect=main.gd:_connect_hud
signal marking_hovered(slot: int)  # @AI:SIG emit=marking_page.gd,markings_panel.gd:_on_preview_hover,markings_panel.gd:_resolve_selection ; connect=main.gd:_connect_hud
signal markings_apply_requested  # @AI:SIG emit=hud.gd:_on_inspector_footer_pressed ; connect=none

# @AI:VAR UI intent: line tool style shared by the toolbar and the floating editor
signal line_form_changed(form: int)  # @AI:SIG emit=main_card_block.gd:_on_line_form_selected,hud_tool_options.gd:_on_line_form_selected ; connect=main.gd:_connect_hud
signal line_pattern_changed(pattern: int)  # @AI:SIG emit=main_card_block.gd:_on_line_pattern_selected,hud_tool_options.gd:_on_line_pattern_selected ; connect=main.gd:_connect_hud
signal line_color_changed(color: int)  # @AI:SIG emit=main_card_block.gd:_on_line_color_selected,hud_tool_options.gd:_on_line_color_selected ; connect=main.gd:_connect_hud
signal line_curve_changed(percent: float)  # @AI:SIG emit=main_card_block.gd:_on_line_curve_slider,marking_popup.gd,hud_tool_options.gd:_on_line_curve_slider ; connect=main.gd:_connect_hud

# @AI:VAR UI intent: paint quick editor, one row per editable field
signal marking_popup_form_changed(form: int)  # @AI:SIG emit=marking_popup.gd ; connect=main.gd:_connect_hud
signal marking_popup_pattern_changed(pattern: int)  # @AI:SIG emit=marking_popup.gd ; connect=main.gd:_connect_hud
signal marking_popup_color_changed(color: int)  # @AI:SIG emit=marking_popup.gd ; connect=main.gd:_connect_hud
signal marking_popup_curve_changed(percent: float)  # @AI:SIG emit=marking_popup.gd ; connect=main.gd:_connect_hud
signal marking_popup_length_changed(value: float)  # @AI:SIG emit=marking_popup.gd ; connect=main.gd:_connect_hud
signal marking_popup_delete_requested  # @AI:SIG emit=marking_popup.gd ; connect=main.gd:_connect_hud

# @AI:VAR data layer state: road slot values, crosswalk flags are degree probes
signal markings_changed(forms: Dictionary, patterns: Dictionary, colors: Dictionary, lane_count: int, crosswalk_a: bool, crosswalk_b: bool)  # @AI:SIG emit=hud.gd:set_markings ; connect=marking_page.gd,markings_panel.gd:build
signal line_curve_state_changed(percent: float)  # @AI:SIG emit=hud.gd:set_line_curve ; connect=main_card_block.gd,marking_popup.gd,hud_tool_options.gd:_on_line_curve_state_changed

# @AI:VAR popup lifecycle: the app opens it at a view position with the paint values
signal popup_requested(pos: Vector2, title: String, form: int, pattern: int, color: int, percent: float, can_delete: bool, is_crosswalk: bool, length: float)  # @AI:SIG emit=hud.gd:open_marking_popup ; connect=marking_popup.gd
signal popup_closed  # @AI:SIG emit=hud.gd:close_marking_popup ; connect=marking_popup.gd
