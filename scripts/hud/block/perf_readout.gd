class_name HudPerfReadout
extends HudBlock

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_perf_readout|extends=HudBlock|deps=block_base.gd,hud_style.gd,ui_factory.gd|callers=hud.gd|risk=1
#@ai:tags=hud,perf,fps,vehicle.count,readout,layout
# @AI:INVARIANT read only block: it mirrors session_bus.perf_changed
# @AI:WHY fixed width: the panel must not slide when the digits change

# @AI:VAR single line readout, top right
var _label: Label


# @AI:BLOCK tags=build,perf
# @AI:FN <=attach ; skin the panel, then listen to the session bus
func build() -> void:
	theme_type_variation = &"StatusPanel"
	mouse_filter = Control.MOUSE_FILTER_IGNORE
	_label = HudUiFactory.label("", HudStyle.FONT_SMALL, HudStyle.COLOR_MUTED)
	_label.custom_minimum_size = Vector2(HudStyle.PERF_READOUT_WIDTH, 0.0)
	add_child(_label)
	hud.session_bus.perf_changed.connect(_on_perf)
	_on_perf(0, 0)


# @AI:FN <=session_bus.perf_changed ; one line, never reflows while the numbers grow
func _on_perf(fps: int, vehicles: int) -> void:
	_label.text = "FPS %d   车辆 %d" % [fps, vehicles]
	layout(hud.hud_view_size())


# @AI:FN <=hud.gd:_layout_floats ; pinned to the top right corner
func layout(view: Vector2) -> void:
	size = get_combined_minimum_size()
	position = Vector2(
		view.x - size.x - HudStyle.STACK_OFFSET.x,
		HudStyle.STACK_OFFSET.y)
