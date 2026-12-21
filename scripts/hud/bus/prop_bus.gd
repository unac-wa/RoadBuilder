extends Node
# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_prop_bus|deps=sidewalk_prop_settings.gd,facility_settings.gd|callers=hud.gd,props_page.gd,props_panel.gd,main.gd|risk=2
#@ai:tags=hud,bus,signal,props,sidewalk,species,override,facility,roadside
# @AI:INVARIANT region bus: shell owns one instance, blocks only emit or listen
# @AI:INVARIANT plain signals carry UI intent; *_state_* signals carry data layer state back

# @AI:VAR UI intent: one broadcast per props edit, the app routes it to global or one edge
signal prop_settings_changed(settings: SidewalkPropSettings)  # @AI:SIG emit=props_page.gd,props_panel.gd:_commit_prop_change,props_panel.gd:_on_facility_apply_requested ; connect=main.gd:_connect_hud
signal prop_override_clear_requested  # @AI:SIG emit=props_page.gd,props_panel.gd:_on_prop_clear_pressed ; connect=main.gd:_connect_hud

# @AI:VAR data layer state: selected edge override, null = editing the global defaults
signal prop_context_changed(override: SidewalkPropSettings, has_edge: bool)  # @AI:SIG emit=hud.gd:set_prop_context ; connect=props_page.gd,props_panel.gd:build

# @AI:VAR roadside facility interface: non-tree facility drafts have no app handler yet
signal facility_settings_changed(settings: FacilitySettings)  # @AI:SIG emit=props_panel.gd:_publish_facility ; connect=none
signal facility_apply_requested  # @AI:SIG emit=hud.gd:_on_inspector_footer_pressed ; connect=props_panel.gd:build
