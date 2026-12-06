class_name HudBuildBlock
extends HudBlock

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=hud_build_block|extends=HudBlock|deps=block_base.gd,hud_style.gd,hud_build_bar.gd,build_bus.gd|callers=hud.gd|risk=2
#@ai:tags=hud,build,bar,mode,constraint,preset,layout,visibility,lazy.bar,build.height
# @AI:INVARIANT the bar never writes the graph: every change leaves through HudBuildBus
# @AI:WHY adapter: RoadBuildBar stays a pure widget, this block owns docking and bus wiring
# @AI:WHY lazy bar: the bar is hidden at boot, so its dozens of widgets are only built when the
# build tool is first picked; the intent pushed meanwhile is cached and replayed on creation

# @AI:VAR bottom docked bar, created on the first build tool press
var _bar: RoadBuildBar

# @AI:VAR preset rows: owned here so id lookups work before the bar exists, shared with the bar
var _presets: Array[RoadPreset] = []

# @AI:VAR intent cache: the bus pushes land before the bar exists, replayed once it is built
var _mode := 0
var _constraint: BuildConstraint = null
var _preserve := true
var _height_a := 0.0
var _height_b := 0.0


# @AI:BLOCK tags=build,bar
# @AI:FN <=attach ; load the card rows, cache the bar intent, then forward every row to the build bus
# @AI:SIG connect=HudBuildBus.build_mode_changed->_on_mode_changed,HudBuildBus.build_constraints_changed->_on_constraints_changed,HudBuildBus.preserve_curves_state_changed->_on_preserve_changed,HudSessionBus.tool_state_changed->_on_tool_changed
func build() -> void:
	_presets = RoadPreset.load_all()
	HudBuildBus.build_mode_changed.connect(_on_mode_changed)
	HudBuildBus.build_constraints_changed.connect(_on_constraints_changed)
	HudBuildBus.preserve_curves_state_changed.connect(_on_preserve_changed)
	HudSessionBus.tool_state_changed.connect(_on_tool_changed)
	HudBuildBus.road_presets_changed.emit(presets())


# @AI:FN <=HudSessionBus.tool_state_changed ; the bar only docks under the build tool
func _on_tool_changed(tool: int) -> void:
	if tool != RoadHUD.Tool.BUILD:
		if _bar != null:
			_bar.visible = false
		return
	_ensure_bar()
	_bar.visible = true
	layout(hud.hud_view_size())


# @AI:FN <=_on_tool_changed ; build the widget once, wire its rows, then replay the cached intent
# @AI:INVARIANT the seeded preset array is shared: a card saved here stays visible to both sides
func _ensure_bar() -> void:
	if _bar != null:
		return
	_bar = RoadBuildBar.new()
	_bar.preset_seed = _presets
	add_child(_bar)
	_bar.mode_changed.connect(func(mode: int) -> void: HudBuildBus.build_mode_changed.emit(mode))
	_bar.constraint_toggled.connect(func(kind: int, on: bool) -> void:
		HudBuildBus.build_constraint_toggled.emit(kind, on)
		# @AI:WHY deferred: the field row appears after this signal, the bar height changes
		call_deferred("layout", hud.hud_view_size()))
	_bar.constraint_value_changed.connect(func(kind: int, value: float) -> void: HudBuildBus.build_constraint_value_changed.emit(kind, value))
	_bar.preset_selected.connect(func(preset_id: String) -> void: HudBuildBus.road_preset_selected.emit(preset_id))
	_bar.preset_save_requested.connect(func() -> void: HudBuildBus.road_preset_save_requested.emit())
	_bar.preserve_curves_toggled.connect(func(on: bool) -> void: HudBuildBus.preserve_curves_toggled.emit(on))
	_bar.build_height_changed.connect(_on_bar_height_changed)
	_bar.set_mode(_mode)
	if _constraint != null:
		_bar.set_constraints(_constraint)
	_bar.set_preserve_curves(_preserve)
	_bar.set_build_heights(_height_a, _height_b)
	_bar.visible = false


# @AI:FN <=HudBuildBus.build_mode_changed ; mirror into the bar when it exists, cache always
func _on_mode_changed(mode: int) -> void:
	_mode = mode
	if _bar != null:
		_bar.set_mode(mode)


# @AI:FN <=HudBuildBus.build_constraints_changed ; mirror into the bar when it exists, cache always
func _on_constraints_changed(constraint: BuildConstraint) -> void:
	if constraint == null:
		return
	_constraint = constraint
	if _bar != null:
		_bar.set_constraints(constraint)


# @AI:FN <=HudBuildBus.preserve_curves_state_changed ; mirror into the bar when it exists, cache always
func _on_preserve_changed(on: bool) -> void:
	_preserve = on
	if _bar != null:
		_bar.set_preserve_curves(on)


# @AI:FN <=bar.build_height_changed ; cache the live heights and forward the intent
func _on_bar_height_changed(at_b: bool, value: float) -> void:
	if at_b:
		_height_b = value
	else:
		_height_a = value
	HudBuildBus.build_height_changed.emit(at_b, value)


# @AI:FN <=hud.gd:build_presets ; live preset list owned by this block
func presets() -> Array[RoadPreset]:
	return _presets


# @AI:FN <=hud.gd:add_build_preset ; persist a new card and refresh the replace list
func add_preset(preset: RoadPreset) -> void:
	if _bar != null:
		_bar.add_preset(preset)
	else:
		_presets.append(preset)
		RoadPreset.save_all(_presets)
	HudBuildBus.road_presets_changed.emit(presets())


# @AI:FN <=hud.gd:_layout_floats ; keep the bar centred above the status pill
func layout(view: Vector2) -> void:
	if _bar == null:
		return
	_bar.fit_width(view.x)
	_bar.size = _bar.get_combined_minimum_size()
	_bar.position = Vector2(
		(view.x - _bar.size.x) * 0.5,
		view.y - _bar.size.y - HudStyle.BUILD_BAR_BOTTOM)
