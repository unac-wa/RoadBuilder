class_name HudSignalBus
extends RefCounted

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_signal_bus|deps=none|callers=hud.gd,signal_page.gd,main.gd|risk=2
#@ai:tags=hud,bus,signal,traffic.light,phase,timing,monitor
# @AI:INVARIANT region bus: shell owns one instance, blocks only emit or listen
# @AI:INVARIANT plain signals carry UI intent; *_state_* signals carry data layer state back

# @AI:VAR UI intent: one phase timing saved by the user, seconds per state
signal signal_phase_saved(node_id: int, phase_index: int, green: float, yellow: float, red: float)  # @AI:SIG emit=signal_page.gd ; connect=main.gd:_connect_hud

# @AI:VAR data layer state: editable timing table and live monitor rows
signal signal_plan_changed(node_id: int, timings: PackedVector3Array)  # @AI:SIG emit=hud.gd:set_signal_plan ; connect=signal_page.gd
signal signal_monitor_changed(rows: Array)  # @AI:SIG emit=hud.gd:set_signal_monitor ; connect=signal_page.gd
