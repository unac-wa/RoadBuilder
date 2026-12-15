class_name HudPerfReadout
extends HudBlock

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_perf_readout|extends=HudBlock|deps=block_base.gd,hud_style.gd|callers=hud.gd|risk=1
#@ai:tags=hud,perf,fps,vehicle.count,readout,layout
# @AI:INVARIANT read only block: it mirrors HudSessionBus.perf_changed
# @AI:WHY fixed width: the panel must not slide when the digits change
# @AI:WHY scene bound: perf_readout.tscn owns the panel skin and the readout label

# @AI:VAR single line readout, top right
@onready var _label: Label = %Label


# @AI:BLOCK tags=build,perf
# @AI:FN <=attach ; the scene supplies the chrome, only the session bus stays here
func build() -> void:
	HudSessionBus.perf_changed.connect(_on_perf)
	_on_perf(0, 0)


# @AI:FN <=HudSessionBus.perf_changed ; one line, never reflows while the numbers grow
func _on_perf(fps: int, vehicles: int) -> void:
	_label.text = "FPS %d   车辆 %d" % [fps, vehicles]
	layout(hud.hud_view_size())


# @AI:FN <=hud.gd:_layout_floats ; pinned to the top right corner
func layout(view: Vector2) -> void:
	size = get_combined_minimum_size()
	position = Vector2(
		view.x - size.x - HudStyle.STACK_OFFSET.x,
		HudStyle.STACK_OFFSET.y)
