class_name HudSurfacePage
extends HudBlock

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=hud_surface_page|extends=HudBlock|deps=block_base.gd,hud_style.gd,surface_bus.gd,lock_button.gd,drag_number.gd|callers=hud.gd|risk=2
#@ai:tags=hud,surface,road.width,sidewalk,stop.solid,elevation,ramp,offset,curve,lock
# @AI:INVARIANT the page owns only the road tab fields; lane rows belong to lane_page
# @AI:INVARIANT user edits leave through HudSurfaceBus, state pushes arrive as *_state_* signals
# @AI:WHY width mirror: the lane page shows the lane total against the road width, it needs the
# current value even when the push came from set_values rather than from the lock delta path

const MixedRoadFields := preload("res://scripts/game/app/model/mixed_road_fields.gd")

# @AI:VAR scene chrome: the road section header, body and fold arrow are built by the .tscn
@onready var _road_header: HBoxContainer = %RoadHeader
@onready var _road_body: VBoxContainer = %RoadBody
@onready var _road_arrow: CollapseArrow = %RoadArrow

# @AI:VAR road parameter fields: drag-number inputs, the unit label stays in the scene
@onready var _width_lock: LockButton = %LaneWidthLock
@onready var _width_field: DragNumber = %WidthField
@onready var _sidewalk_left_field: DragNumber = %SidewalkLeftField
@onready var _sidewalk_right_field: DragNumber = %SidewalkRightField
@onready var _stop_solid_field: DragNumber = %StopSolidField

# @AI:VAR elevation rows: node heights plus the per-end transition length
@onready var _height_a_field: DragNumber = %HeightAField
@onready var _height_b_field: DragNumber = %HeightBField
@onready var _ramp_a_field: DragNumber = %RampAField
@onready var _ramp_b_field: DragNumber = %RampBField

# 匝道连接按分支两端独立设置，和道路纵断面的竖曲线分开。
@onready var _ramp_start: VBoxContainer = %RampStart
@onready var _ramp_end: VBoxContainer = %RampEnd

# @AI:VAR lane group offset + smooth curve reset
@onready var _lane_offset_field: DragNumber = %LaneOffsetField
@onready var _curve_reset: Button = %CurveReset

# @AI:VAR width lock is a view preference: locked keeps the width field read-only
var _lane_width_locked := false
var _fields: Dictionary[StringName, DragNumber] = {}


# @AI:BLOCK tags=hud.surface,build,wiring
# @AI:FN <=block_base.gd:attach ; adopt the scene section, configure the fields, wire the bus
func build() -> void:
	HudStyle.adopt_collapsible(_road_header, _road_body, _road_arrow, true)
	_build_width_lock()
	_build_fields()
	_bind_ramp_end(_ramp_start, false)
	_bind_ramp_end(_ramp_end, true)
	HudSurfaceBus.ramp_settings_changed.connect(_on_ramp_settings)
	HudSurfaceBus.ramp_result_changed.connect(_on_ramp_result)
	_curve_reset.pressed.connect(func() -> void: HudSurfaceBus.curve_reset_requested.emit())
	HudSurfaceBus.values_changed.connect(_on_values)
	HudSurfaceBus.elevation_changed.connect(_on_elevation)
	HudSurfaceBus.stop_solid_state_changed.connect(_on_stop_solid_state)
	HudSurfaceBus.lane_offset_state_changed.connect(_on_lane_offset_state)
	HudSurfaceBus.road_width_state_changed.connect(_on_road_width_state)
	HudSurfaceBus.curve_reset_enabled_changed.connect(_on_curve_reset_enabled)
	HudSurfaceBus.width_lock_state_changed.connect(_on_width_lock_state)
	HudSurfaceBus.mixed_fields_changed.connect(_on_mixed_fields)


# @AI:FN <=build ; chain icon colours + one toggle for the road width lock
func _build_width_lock() -> void:
	_width_lock.color = HudStyle.COLOR_LOCK
	_width_lock.accent = HudStyle.COLOR_LOCK_ACTIVE
	_width_lock.toggled.connect(_on_width_lock_toggled)


# @AI:FN <=build ; range/step/decimals come from HudStyle, the widgets come from the scene
func _build_fields() -> void:
	HudStyle.bind_number_field(_width_field, HudStyle.WIDTH_MIN, HudStyle.WIDTH_MAX, HudStyle.WIDTH_STEP, RoadEdge.DEFAULT_WIDTH, 2, false, false)
	_width_field.value_changed.connect(_emit_value.bind(HudSurfaceBus.width_changed))
	HudStyle.bind_number_field(_sidewalk_left_field, HudStyle.SIDEWALK_MIN, HudStyle.SIDEWALK_MAX, HudStyle.SIDEWALK_STEP, RoadEdge.DEFAULT_SIDEWALK, 2)
	_sidewalk_left_field.custom_minimum_size.x = HudStyle.SIDEWALK_FIELD_WIDTH
	_sidewalk_left_field.tooltip_text = "左人行道宽度\n直接输入，或按住左键左右拖动"
	_sidewalk_left_field.value_changed.connect(_emit_value.bind(HudSurfaceBus.sidewalk_left_changed))
	HudStyle.bind_number_field(_sidewalk_right_field, HudStyle.SIDEWALK_MIN, HudStyle.SIDEWALK_MAX, HudStyle.SIDEWALK_STEP, RoadEdge.DEFAULT_SIDEWALK, 2)
	_sidewalk_right_field.custom_minimum_size.x = HudStyle.SIDEWALK_FIELD_WIDTH
	_sidewalk_right_field.tooltip_text = "右人行道宽度\n直接输入，或按住左键左右拖动"
	_sidewalk_right_field.value_changed.connect(_emit_value.bind(HudSurfaceBus.sidewalk_right_changed))
	HudStyle.bind_number_field(_stop_solid_field, HudStyle.STOP_SOLID_MIN, HudStyle.STOP_SOLID_MAX, HudStyle.STOP_SOLID_STEP, RoadEdge.DEFAULT_STOP_SOLID, 2)
	_stop_solid_field.value_changed.connect(_emit_value.bind(HudSurfaceBus.stop_solid_changed))
	# @AI:VAR elevation row: node heights are shared by every incident road
	HudStyle.bind_number_field(_height_a_field, HudStyle.HEIGHT_MIN, HudStyle.HEIGHT_MAX, HudStyle.HEIGHT_STEP, 0.0, 2)
	_height_a_field.custom_minimum_size.x = HudStyle.SIDEWALK_FIELD_WIDTH
	_height_a_field.tooltip_text = "起点节点高程\n高程由相连道路共享,改一处两边同步抬升"
	_height_a_field.value_changed.connect(_emit_pair.bind(false, HudSurfaceBus.node_height_changed))
	HudStyle.bind_number_field(_height_b_field, HudStyle.HEIGHT_MIN, HudStyle.HEIGHT_MAX, HudStyle.HEIGHT_STEP, 0.0, 2)
	_height_b_field.custom_minimum_size.x = HudStyle.SIDEWALK_FIELD_WIDTH
	_height_b_field.tooltip_text = "终点节点高程\n高程由相连道路共享,改一处两边同步抬升"
	_height_b_field.value_changed.connect(_emit_pair.bind(true, HudSurfaceBus.node_height_changed))
	# @AI:VAR transition row: 0 = follow the auto shared grade, larger = flatter entry
	HudStyle.bind_number_field(_ramp_a_field, HudStyle.RAMP_MIN, HudStyle.RAMP_MAX, HudStyle.RAMP_STEP, 0.0, 2)
	_ramp_a_field.custom_minimum_size.x = HudStyle.SIDEWALK_FIELD_WIDTH
	_ramp_a_field.tooltip_text = "起点竖曲线长度\n0 = 跟随相邻道路坡度,数值越大进出越平缓"
	_ramp_a_field.value_changed.connect(_emit_pair.bind(false, HudSurfaceBus.vertical_curve_changed))
	HudStyle.bind_number_field(_ramp_b_field, HudStyle.RAMP_MIN, HudStyle.RAMP_MAX, HudStyle.RAMP_STEP, 0.0, 2)
	_ramp_b_field.custom_minimum_size.x = HudStyle.SIDEWALK_FIELD_WIDTH
	_ramp_b_field.tooltip_text = "终点竖曲线长度\n0 = 跟随相邻道路坡度,数值越大进出越平缓"
	_ramp_b_field.value_changed.connect(_emit_pair.bind(true, HudSurfaceBus.vertical_curve_changed))
	HudStyle.bind_number_field(_lane_offset_field, HudStyle.LANE_OFFSET_MIN, HudStyle.LANE_OFFSET_MAX, HudStyle.LANE_OFFSET_STEP, 0.0, 2, true, false)
	_lane_offset_field.value_changed.connect(_emit_value.bind(HudSurfaceBus.lane_offset_changed))
	_fields = {
		&"width": _width_field,
		&"sidewalk_left": _sidewalk_left_field,
		&"sidewalk_right": _sidewalk_right_field,
		&"height_a": _height_a_field,
		&"height_b": _height_b_field,
		&"ramp_a": _ramp_a_field,
		&"ramp_b": _ramp_b_field,
		&"lane_offset": _lane_offset_field,
		&"stop_solid": _stop_solid_field,
	}
	for key in _fields:
		_fields[key].preview_changed.connect(_preview.bind(key))
		_fields[key].preview_ended.connect(HudLaneBus.preview_ended.emit)


func _bind_ramp_end(row: VBoxContainer, at_b: bool) -> void:
	var title: Label = row.get_node("Header/Title")
	title.text = "终点匝道" if at_b else "起点匝道"
	var reset: Button = row.get_node("Header/Reset")
	reset.pressed.connect(func() -> void: HudSurfaceBus.ramp_setting_edited.emit(at_b, &"reset", 0.0))
	var method: OptionButton = row.get_node("Method")
	method.add_item("原接法")
	method.set_item_disabled(JunctionGroup.RampMode.LEGACY, true)
	method.add_item("直接接入")
	method.add_item("变速车道")
	method.item_selected.connect(func(index: int) -> void:
		_edit_ramp(float(index == JunctionGroup.RampMode.SPEED), at_b, &"speed_lane"))
	var run: DragNumber = row.get_node("Fields/Run")
	var gore: DragNumber = row.get_node("Fields/Gore")
	var parallel: DragNumber = row.get_node("Fields/Parallel")
	HudStyle.bind_number_field(run, 0.0, JunctionGroup.MAX_RUN_M, 1.0, 0.0, 2)
	HudStyle.bind_number_field(gore, 0.0, JunctionGroup.MAX_GORE_M, 0.5, 0.0, 2)
	HudStyle.bind_number_field(parallel, 0.0, JunctionGroup.MAX_PARALLEL_PERCENT, 1.0, JunctionGroup.DEFAULT_PARALLEL_PERCENT, 1)
	run.tooltip_text = "主路为加速或减速预留的目标长度，最多 120 m。实际长度受可用路段限制。"
	gore.tooltip_text = "从主路和匝道分开的端面到鼻端的目标长度，最多 60 m。实际长度受连接形状限制。"
	parallel.tooltip_text = "鼻端至渐变结束之间，变速车道保持原宽的比例。占比越大，收窄或展宽越集中。"
	run.value_changed.connect(_edit_ramp.bind(at_b, &"run_m"))
	gore.value_changed.connect(_edit_ramp.bind(at_b, &"gore_m"))
	parallel.value_changed.connect(_edit_ramp.bind(at_b, &"parallel_percent"))


func _edit_ramp(value: float, at_b: bool, field: StringName) -> void:
	if not _is_syncing:
		HudSurfaceBus.ramp_setting_edited.emit(at_b, field, value)


func _on_ramp_settings(at_b: bool, run_m: float, gore_m: float, parallel_percent: float, kind: int, mode: int) -> void:
	var row := _ramp_end if at_b else _ramp_start
	row.visible = run_m >= 0.0
	if not row.visible:
		_on_ramp_result(at_b, "")
		return
	_is_syncing = true
	var method: OptionButton = row.get_node("Method")
	var merge := kind == JunctionGroup.Kind.MERGE
	method.set_item_text(JunctionGroup.RampMode.DIRECT, "直入" if merge else "直出")
	method.set_item_text(JunctionGroup.RampMode.SPEED, "加速车道" if merge else "减速车道")
	method.select(mode)
	var run: DragNumber = row.get_node("Fields/Run")
	run.editable = mode != JunctionGroup.RampMode.DIRECT
	run.set_value(run_m)
	(row.get_node("Fields/Gore") as DragNumber).set_value(gore_m)
	(row.get_node("Fields/Parallel") as DragNumber).set_value(parallel_percent)
	_is_syncing = false


func _on_ramp_result(at_b: bool, summary: String) -> void:
	var row := _ramp_end if at_b else _ramp_start
	var result: Label = row.get_node("Result")
	result.text = summary
	result.visible = not summary.is_empty()


func _preview(value: float, field: StringName) -> void:
	HudLaneBus.preview_requested.emit(field, -1, value)


func _on_mixed_fields(fields: MixedRoadFields) -> void:
	_width_field.set_mixed(fields.width)
	_sidewalk_left_field.set_mixed(fields.sidewalk_left)
	_sidewalk_right_field.set_mixed(fields.sidewalk_right)
	_stop_solid_field.set_mixed(fields.stop_solid)
	_height_a_field.set_mixed(fields.height_a)
	_height_b_field.set_mixed(fields.height_b)
	_ramp_a_field.set_mixed(fields.ramp_a)
	_ramp_b_field.set_mixed(fields.ramp_b)
	_lane_offset_field.set_mixed(fields.lane_offset)


# @AI:BLOCK tags=hud.surface,edit
# @AI:FN <=width lock ; locked disables typing and dragging the width field
func _on_width_lock_toggled(pressed: bool) -> void:
	_lane_width_locked = pressed
	if pressed:
		hud.release_input_focus()
	_width_field.editable = not pressed
	HudSurfaceBus.lane_width_lock_changed.emit(pressed)


# @AI:BLOCK tags=hud.surface,state
# @AI:FN <=HudSurfaceBus.values_changed ; width + sidewalks of the selected edge, silent writes
func _on_values(width: float, sidewalk_left: float, sidewalk_right: float) -> void:
	_is_syncing = true
	_width_field.set_value(width)
	_sidewalk_left_field.set_value(sidewalk_left)
	_sidewalk_right_field.set_value(sidewalk_right)
	_is_syncing = false
	# @AI:WHY relay: the lane page keeps its own total display and never reads this block
	HudSurfaceBus.road_width_state_changed.emit(width)


# @AI:FN <=HudSurfaceBus.elevation_changed ; both node heights and both transition lengths
func _on_elevation(height_a: float, height_b: float, ramp_a: float, ramp_b: float) -> void:
	_is_syncing = true
	_height_a_field.set_value(height_a)
	_height_b_field.set_value(height_b)
	_ramp_a_field.set_value(ramp_a)
	_ramp_b_field.set_value(ramp_b)
	_is_syncing = false


# @AI:FN <=HudSurfaceBus.stop_solid_state_changed ; edge or default approach solid length
func _on_stop_solid_state(value: float) -> void:
	_is_syncing = true
	_stop_solid_field.set_value(value)
	_is_syncing = false


# @AI:FN <=HudSurfaceBus.lane_offset_state_changed ; lateral offset of the lane group
func _on_lane_offset_state(value: float) -> void:
	_is_syncing = true
	_lane_offset_field.set_value(value)
	_is_syncing = false


# @AI:FN <=HudSurfaceBus.road_width_state_changed ; locked lane edits resize the road here
func _on_road_width_state(value: float) -> void:
	_is_syncing = true
	_width_field.set_value(value)
	_is_syncing = false


# @AI:FN <=HudSurfaceBus.curve_reset_enabled_changed ; only a curved selected edge can reset
func _on_curve_reset_enabled(on: bool) -> void:
	_curve_reset.disabled = not on


# @AI:FN <=HudSurfaceBus.width_lock_state_changed ; mirror the lock without an echo
func _on_width_lock_state(on: bool) -> void:
	_lane_width_locked = on
	_width_lock.set_pressed_no_signal(on)
	_width_field.editable = not on


# @AI:FN =>hud.gd:is_lane_width_locked ; true = road width follows lane total deltas
func is_lane_width_locked() -> bool:
	return _lane_width_locked
