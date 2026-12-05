class_name HudBuildBlock
extends HudBlock

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_build_block|extends=HudBlock|deps=block_base.gd,hud_style.gd,hud_build_bar.gd,build_bus.gd|callers=hud.gd|risk=2
#@ai:tags=hud,build,bar,mode,constraint,preset,layout,visibility
# @AI:INVARIANT the bar never writes the graph: every change leaves through build_bus
# @AI:WHY adapter: RoadBuildBar stays a pure widget, this block owns docking and bus wiring

# @AI:VAR bottom docked bar, hidden until the build tool is picked
var _bar: RoadBuildBar


# @AI:BLOCK tags=build,bar
# @AI:FN <=attach ; create the widget, then forward every row to the build bus
func build() -> void:
	_bar = RoadBuildBar.new()
	add_child(_bar)
	_bar.mode_changed.connect(func(mode: int) -> void: hud.build_bus.build_mode_changed.emit(mode))
	_bar.constraint_toggled.connect(func(kind: int, on: bool) -> void:
		hud.build_bus.build_constraint_toggled.emit(kind, on)
		# @AI:WHY deferred: the field row appears after this signal, the bar height changes
		call_deferred("layout", hud.hud_view_size()))
	_bar.constraint_value_changed.connect(func(kind: int, value: float) -> void: hud.build_bus.build_constraint_value_changed.emit(kind, value))
	_bar.preset_selected.connect(func(preset_id: String) -> void: hud.build_bus.road_preset_selected.emit(preset_id))
	_bar.preset_save_requested.connect(func() -> void: hud.build_bus.road_preset_save_requested.emit())
	_bar.preserve_curves_toggled.connect(func(on: bool) -> void: hud.build_bus.preserve_curves_toggled.emit(on))
	hud.build_bus.build_mode_state_changed.connect(_bar.set_mode)
	hud.build_bus.build_constraints_changed.connect(_bar.set_constraints)
	hud.build_bus.preserve_curves_state_changed.connect(_bar.set_preserve_curves)
	hud.session_bus.tool_state_changed.connect(_on_tool_changed)
	_bar.visible = false
	hud.build_bus.road_presets_changed.emit(presets())


# @AI:FN <=session_bus.tool_state_changed ; the bar only docks under the build tool
func _on_tool_changed(tool: int) -> void:
	_bar.visible = tool == RoadHUD.Tool.BUILD
	layout(hud.hud_view_size())


# @AI:FN <=hud.gd:build_presets ; live preset list owned by the bar
func presets() -> Array[RoadPreset]:
	return _bar.presets()


# @AI:FN <=hud.gd:add_build_preset ; persist a new card and refresh the replace list
func add_preset(preset: RoadPreset) -> void:
	_bar.add_preset(preset)
	hud.build_bus.road_presets_changed.emit(presets())


# @AI:FN <=hud.gd:_layout_floats ; keep the bar centred above the status pill
func layout(view: Vector2) -> void:
	if _bar == null:
		return
	_bar.fit_width(view.x)
	_bar.size = _bar.get_combined_minimum_size()
	_bar.position = Vector2(
		(view.x - _bar.size.x) * 0.5,
		view.y - _bar.size.y - HudStyle.BUILD_BAR_BOTTOM)
