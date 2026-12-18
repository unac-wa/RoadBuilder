extends Node
# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_signal_bus|deps=signal_plan.gd|callers=hud.gd,signal_page.gd,main.gd|risk=2
#@ai:tags=hud,bus,signal,traffic.light,phase,timing,monitor
# @AI:INVARIANT region bus: shell owns one instance, blocks only emit or listen
# @AI:INVARIANT plain signals carry UI intent; *_state_* signals carry data layer state back

# @AI:VAR UI intent: a detached copy of the signal plan
signal signal_plan_saved(node_id: int, plan: SignalPlan)  # @AI:SIG emit=signal_page.gd ; connect=main.gd:_connect_hud
signal map_edit_requested  # @AI:SIG emit=signal_page.gd ; connect=main.gd:_connect_hud

# @AI:VAR data layer state: editable signal plan, lane metadata and live monitor rows
signal signal_editor_changed(node_id: int, plan: SignalPlan, lanes: Array[Dictionary])  # @AI:SIG emit=main.gd ; connect=signal_page.gd
signal signal_monitor_changed(rows: Array)  # @AI:SIG emit=hud.gd:set_signal_monitor ; connect=signal_page.gd
