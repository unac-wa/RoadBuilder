extends Node
# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_build_bus|deps=build_mode.gd,build_constraint.gd,road_preset.gd|callers=hud.gd,build_block.gd,main_card_block.gd,main.gd|risk=2
#@ai:tags=hud,bus,signal,build,mode,constraint,preset,replace,curve,build.height
# @AI:INVARIANT region bus: shell owns one instance, blocks only emit or listen
# @AI:INVARIANT plain signals carry UI intent; *_state_* signals carry data layer state back

# @AI:VAR UI intent: build bar modes, constraints and preset cards
signal build_mode_changed(mode: int)  # @AI:SIG emit=build_block.gd ; connect=main.gd:_connect_hud
signal build_constraint_toggled(kind: int, on: bool)  # @AI:SIG emit=build_block.gd ; connect=main.gd:_connect_hud
signal build_constraint_value_changed(kind: int, value: float)  # @AI:SIG emit=build_block.gd ; connect=main.gd:_connect_hud
signal road_preset_selected(preset_id: String)  # @AI:SIG emit=build_block.gd ; connect=main.gd:_connect_hud
signal road_preset_save_requested  # @AI:SIG emit=build_block.gd ; connect=main.gd:_connect_hud
signal preserve_curves_toggled(on: bool)  # @AI:SIG emit=build_block.gd ; connect=main.gd:_connect_hud
signal build_height_changed(at_b: bool, value: float)  # @AI:SIG emit=build_block.gd ; connect=main.gd:_connect_hud

# @AI:VAR UI intent: line tool replace sub-mode, shared with the toolbar options
signal replace_mode_toggled(on: bool)  # @AI:SIG emit=main_card_block.gd ; connect=main.gd:_connect_hud
signal replace_preset_selected(preset_id: String)  # @AI:SIG emit=main_card_block.gd ; connect=main.gd:_connect_hud
signal replace_keep_width_toggled(on: bool)  # @AI:SIG emit=main_card_block.gd ; connect=main.gd:_connect_hud

# @AI:VAR data layer state: mirrored into the build bar and the toolbar options
signal build_mode_state_changed(mode: int)  # @AI:SIG emit=hud.gd:set_build_mode ; connect=build_block.gd
signal build_constraints_changed(constraint: BuildConstraint)  # @AI:SIG emit=hud.gd:set_build_constraints ; connect=build_block.gd
signal preserve_curves_state_changed(on: bool)  # @AI:SIG emit=hud.gd:set_preserve_curves ; connect=build_block.gd
signal replace_mode_state_changed(on: bool)  # @AI:SIG emit=hud.gd:set_replace_mode ; connect=main_card_block.gd
signal road_presets_changed(presets: Array)  # @AI:SIG emit=build_block.gd ; connect=main_card_block.gd
