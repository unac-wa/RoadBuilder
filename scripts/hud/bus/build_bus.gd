extends Node
signal continuous_toggled(on: bool)
signal tangent_toggled(on: bool)
signal relaxed_build_toggled(on: bool)
signal ramp_draft_edited(at_b: bool, field: StringName, value: float)
signal ramp_draft_reset
signal heights_updated(height_a: float, height_b: float)  # @AI:SIG emit=input_build.gd:_finish_segment,_confirm_build ; connect=hud_build_bar.gd:_wire_bus
# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_build_bus|deps=build_mode.gd,build_constraint.gd,road_preset.gd,build_hint.gd|callers=hud.gd,main_card_block.gd,main.gd,main_base.gd,input_build.gd,build_readout.gd|risk=2
#@ai:tags=hud,bus,signal,build,mode,constraint,preset,replace,curve,build.height,readout,hint
# @AI:INVARIANT region bus: shell owns one instance, blocks only emit or listen
# @AI:INVARIANT plain signals carry UI intent; *_state_* signals carry data layer state back

# @AI:VAR UI intent: build bar modes, constraints and preset cards
signal copy_params_requested
signal build_mode_changed(mode: int)  # @AI:SIG emit=hud_build_bar.gd:_wire_bus ; connect=signal_router.gd
signal build_constraint_toggled(kind: int, on: bool)  # @AI:SIG emit=hud_build_bar.gd:_wire_bus ; connect=signal_router.gd
signal build_constraint_value_changed(kind: int, value: float)  # @AI:SIG emit=hud_build_bar.gd:_wire_bus ; connect=signal_router.gd
signal road_preset_selected(preset_id: String)  # @AI:SIG emit=hud_build_bar.gd:_wire_bus ; connect=signal_router.gd
signal road_preset_save_requested  # @AI:SIG emit=hud_build_bar.gd:_wire_bus,hud.gd:_on_inspector_footer_pressed ; connect=signal_router.gd
signal road_preset_apply_requested(preset_id: String)  # @AI:SIG emit=presets_panel.gd:apply_selected ; connect=signal_router.gd
signal road_preset_rename_requested(preset_id: String, new_name: String)
signal road_preset_delete_requested(preset_id: String)
signal preserve_curves_toggled(on: bool)  # @AI:SIG emit=hud_build_bar.gd:_wire_bus ; connect=signal_router.gd
signal build_height_changed(at_b: bool, value: float)  # @AI:SIG emit=hud_build_bar.gd:_wire_bus ; connect=signal_router.gd

# @AI:VAR UI intent: line tool replace sub-mode, shared with the toolbar options
signal replace_mode_toggled(on: bool)  # @AI:SIG emit=main_card_block.gd:_on_replace_toggled,hud_tool_options.gd:_on_replace_toggled,hud_action_bar.gd:_on_replace_pressed ; connect=main.gd:_connect_hud
signal replace_preset_selected(preset_id: String)  # @AI:SIG emit=main_card_block.gd:_on_replace_preset_selected,hud_tool_options.gd:_on_replace_preset_selected ; connect=main.gd:_connect_hud
signal replace_keep_width_toggled(on: bool)  # @AI:SIG emit=main_card_block.gd:_on_replace_keep_width_toggled,hud_tool_options.gd:_on_replace_keep_width_toggled ; connect=main.gd:_connect_hud

# @AI:VAR readout: cursor build hint pushed from logic to the readout widget
signal readout_changed(level: int, caption: String, marker: Vector2, guides: Dictionary)  # @AI:SIG emit=main.gd:_refresh_build_ghost ; connect=widget/build_readout.gd:_ready
signal readout_hidden  # @AI:SIG emit=main.gd:_refresh_build_ghost,main_base.gd:_reset_build_draft ; connect=widget/build_readout.gd:_ready

# @AI:VAR key handler: Tab/Escape hook installed by the build input part
signal build_key_handler_changed(handler: Callable)  # @AI:SIG emit=input_build.gd:_setup_build_assist ; connect=widget/build_readout.gd:_ready

# @AI:VAR data layer state: mirrored into the build bar and the toolbar options
signal build_mode_state_changed(mode: int)  # @AI:SIG emit=hud.gd:set_build_mode ; connect=hud.gd:_build_bar
signal build_constraints_changed(constraint: BuildConstraint)  # @AI:SIG emit=hud.gd:set_build_constraints ; connect=hud.gd:_build_bar
signal preserve_curves_state_changed(on: bool)  # @AI:SIG emit=hud.gd:set_preserve_curves ; connect=hud.gd:_build_bar
signal replace_mode_state_changed(on: bool)  # @AI:SIG emit=hud.gd:set_replace_mode ; connect=main_card_block.gd,hud_tool_options.gd:_on_replace_mode_state_changed,hud_action_bar.gd:_on_replace_mode_state_changed
signal road_presets_changed(presets: Array)  # @AI:SIG emit=hud.gd ; connect=main_card_block.gd,hud_tool_options.gd:_on_road_presets_changed,presets_panel.gd:build
