extends Node
# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_prop_bus|deps=sidewalk_prop_settings.gd|callers=hud.gd,props_page.gd,main.gd|risk=2
#@ai:tags=hud,bus,signal,props,sidewalk,species,override
# @AI:INVARIANT region bus: shell owns one instance, blocks only emit or listen
# @AI:INVARIANT plain signals carry UI intent; *_state_* signals carry data layer state back

# @AI:VAR UI intent: one broadcast per props edit, the app routes it to global or one edge
signal prop_settings_changed(settings: SidewalkPropSettings)  # @AI:SIG emit=props_page.gd ; connect=main.gd:_connect_hud
signal prop_override_clear_requested  # @AI:SIG emit=props_page.gd ; connect=main.gd:_connect_hud

# @AI:VAR data layer state: selected edge override, null = editing the global defaults
signal prop_context_changed(override: SidewalkPropSettings, has_edge: bool)  # @AI:SIG emit=hud.gd:set_prop_context ; connect=props_page.gd
