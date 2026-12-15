class_name TrafficLightSystem
extends Node3D

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=traffic_signals|deps=signal_spec.gd,signal_unit.gd|callers=road_mesh_builder.gd|risk=2
#@ai:tags=traffic,signal,light,node,reuse,view.range,cull
# @AI:INVARIANT reuse units by key+phase to avoid rebuild churn
# @AI:INVARIANT phase 0 and 1 alternate opposing arms; no all-green overlap
# @AI:HAZARD _process runs even when hidden; early-out relies on _units emptiness

enum PhaseGroup {
	A,
	B,
}

# @AI:VAR phase timeline (s): p0 green<6.5, yellow<8, red<8.5 ; p1 red<8.5, green<15, yellow<16
const CYCLE := 16.0
const PHASE_A_GREEN_END := 6.5
const PHASE_A_YELLOW_END := 8.0
const PHASE_A_RED_END := 8.5
const PHASE_B_GREEN_END := 15.0
const PHASE_B_YELLOW_END := 16.0

# @AI:VAR placement: trim clearance + mast lateral cap
const TRIM_CLEARANCE := 1.2
const SIDEWALK_OFFSET_RATIO := 0.45
const SIDEWALK_OFFSET_MAX := 1.3
# @AI:VAR view culling: a whole light drops out by distance, well inside the 1500m road LOD radius
# @AI:WHY margin: range test uses the instance AABB centre, a near pole must not pop at the screen edge
const SIGNAL_VIEW_END := 900.0
const SIGNAL_VIEW_END_MARGIN := 64.0

# @AI:VAR pole/arm/housing dimensions
const POLE_HEIGHT := 3.85
const POLE_SIZE := Vector3(0.16, POLE_HEIGHT, 0.16)
const POLE_LIFT := 1.925
const ARM_LENGTH := 2.7
const ARM_SIZE := Vector3(ARM_LENGTH, 0.11, 0.11)
const ARM_LIFT := 3.62
const HOUSING_SIZE := Vector3(0.44, 1.04, 0.28)
const HOUSING_LATERAL := 2.55
const HOUSING_LIFT := 3.02

# @AI:VAR lamp dimensions and offsets
const LAMP_RADIUS := 0.11
const LAMP_HEIGHT := 0.05
const LAMP_SEGMENTS := 18
const LAMP_OFFSET_Z := -0.16
const LAMP_TOP_LIFT := 3.32
const LAMP_MID_LIFT := 3.02
const LAMP_LOW_LIFT := 2.72
const TOP_RADIUS := 0.14
const TOP_LIFT := 3.56

# @AI:VAR emission tuning: lit vs unlit vs repeater
const OFF_EMISSION := 0.0
const ON_EMISSION := 3.2
const TOP_EMISSION := 2.4
const LAMP_DARKEN_INIT := 0.75
const LAMP_DARKEN_OFF := 0.78

# @AI:VAR live units + clock + shared materials
var _units: Array[SignalUnit] = []
var _time := 0.0
var _metal: StandardMaterial3D
var _housing_mat: StandardMaterial3D


# @AI:BLOCK tags=signal.build,reuse,pose
# @AI:FN lazy init; called from rebuild so headless import never touches it
func _ensure_materials() -> void:
	if _metal != null:
		return
	_metal = StandardMaterial3D.new()
	_metal.albedo_color = Color(0.44, 0.46, 0.48)
	_metal.metallic = 0.45
	_metal.roughness = 0.4
	_housing_mat = StandardMaterial3D.new()
	_housing_mat.albedo_color = Color(0.11, 0.12, 0.13)
	_housing_mat.metallic = 0.2
	_housing_mat.roughness = 0.45


# @AI:SYNC paint/mesh_marks.gd:_build_traffic
# @AI:FN <=paint/mesh_marks.gd:_build_traffic only caller; full graph mut => specs each rebuild
# @AI:WHY reuse path: pose-only updates when keys+phases match, avoids alloc churn per edit
func rebuild(specs: Array[SignalSpec]) -> void:
	_ensure_materials()
	if _can_reuse(specs):
		for i in specs.size():
			_update_pose(_units[i], specs[i])
		return
	for child in get_children():
		remove_child(child)
		child.queue_free()
	_units.clear()
	for spec in specs:
		_build_signal(spec)


# @AI:FN <=rebuild ; same count and same identity per slot
func _can_reuse(specs: Array[SignalSpec]) -> bool:
	if specs.size() != _units.size():
		return false
	for i in specs.size():
		var unit := _units[i]
		var spec := specs[i]
		if spec.node_id != unit.node_id or spec.edge_id != unit.edge_id or spec.phase != unit.phase:
			return false
	return true


# @AI:FN <=_build_signal, _update_pose ; pure function of spec
# @AI:WHY trim clearance clears hull; lateral offset keeps mast on sidewalk, capped
func _signal_world_position(spec: SignalSpec) -> Vector3:
	var dir := spec.dir
	var lat := RoadGeometry.lateral(dir)
	var lateral := spec.half_width + minf(spec.sidewalk * SIDEWALK_OFFSET_RATIO, SIDEWALK_OFFSET_MAX)
	return spec.pos + dir * (spec.trim + TRIM_CLEARANCE) + lat * lateral


# @AI:FN <=_build_signal, _update_pose ; head faces back along the arm
func _signal_yaw(spec: SignalSpec) -> float:
	return atan2(spec.dir.x, spec.dir.z)


# @AI:FN <=rebuild when identity changed; builds pole/arm/housing/3 lamps/top repeater
func _build_signal(spec: SignalSpec) -> void:
	var root := Node3D.new()
	root.position = _signal_world_position(spec)
	root.rotation.y = _signal_yaw(spec)
	add_child(root)

	_make_box(root, POLE_SIZE, Vector3(0.0, POLE_LIFT, 0.0), _metal)
	_make_box(root, ARM_SIZE, Vector3(ARM_LENGTH * 0.5, ARM_LIFT, 0.0), _metal)
	_make_box(root, HOUSING_SIZE, Vector3(HOUSING_LATERAL, HOUSING_LIFT, 0.0), _housing_mat)

	# @AI:VAR lamps face -Z of root; order matches SignalUnit.State
	var lamps: Array[StandardMaterial3D] = []
	lamps.resize(SignalUnit.STATE_COUNT)
	lamps[SignalUnit.State.RED] = _make_lamp(root, Vector3(HOUSING_LATERAL, LAMP_TOP_LIFT, LAMP_OFFSET_Z), SignalUnit.State.RED)
	lamps[SignalUnit.State.YELLOW] = _make_lamp(root, Vector3(HOUSING_LATERAL, LAMP_MID_LIFT, LAMP_OFFSET_Z), SignalUnit.State.YELLOW)
	lamps[SignalUnit.State.GREEN] = _make_lamp(root, Vector3(HOUSING_LATERAL, LAMP_LOW_LIFT, LAMP_OFFSET_Z), SignalUnit.State.GREEN)

	# @AI:WHY top repeater = full-circle indicator visible from the top-down camera
	var top_material := StandardMaterial3D.new()
	top_material.albedo_color = Color(0.07, 0.075, 0.08)
	top_material.emission_enabled = true
	top_material.emission = SignalUnit.color_for(SignalUnit.State.GREEN)
	top_material.emission_energy_multiplier = OFF_EMISSION
	top_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	var top_lamp := MeshInstance3D.new()
	var top_mesh := CylinderMesh.new()
	top_mesh.top_radius = TOP_RADIUS
	top_mesh.bottom_radius = TOP_RADIUS
	top_mesh.height = LAMP_HEIGHT
	top_mesh.radial_segments = LAMP_SEGMENTS
	top_lamp.mesh = top_mesh
	top_lamp.material_override = top_material
	top_lamp.position = Vector3(HOUSING_LATERAL, TOP_LIFT, 0.0)
	top_lamp.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_apply_view_range(top_lamp)
	root.add_child(top_lamp)

	var unit := SignalUnit.new(spec.node_id, spec.edge_id, spec.phase)
	unit.root = root
	unit.lamps = lamps
	unit.top = top_material
	_units.append(unit)


# @AI:FN <=_build_signal ; axis-aligned box mesh helper
func _make_box(root: Node3D, size: Vector3, local_pos: Vector3, material: Material) -> MeshInstance3D:
	var box := MeshInstance3D.new()
	var mesh := BoxMesh.new()
	mesh.size = size
	box.mesh = mesh
	box.material_override = material
	box.position = local_pos
	box.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	_apply_view_range(box)
	root.add_child(box)
	return box


# @AI:FN <=_make_box, _make_lamp, _build_signal top repeater ; engine skips the part beyond range
# @AI:WHY per instance not per root: visibility range lives on GeometryInstance3D, a Node3D cannot hold it
func _apply_view_range(inst: GeometryInstance3D) -> void:
	inst.visibility_range_end = SIGNAL_VIEW_END
	inst.visibility_range_end_margin = SIGNAL_VIEW_END_MARGIN


# @AI:FN reuse path only; keeps existing nodes, moves with edited geometry
func _update_pose(unit: SignalUnit, spec: SignalSpec) -> void:
	unit.root.position = _signal_world_position(spec)
	unit.root.rotation.y = _signal_yaw(spec)


# @AI:FN <=_build_signal ; returns material so the unit can switch its state
func _make_lamp(root: Node3D, local_pos: Vector3, state: int) -> StandardMaterial3D:
	var color := SignalUnit.color_for(state)
	var mat := StandardMaterial3D.new()
	mat.albedo_color = color.darkened(LAMP_DARKEN_INIT)
	mat.emission_enabled = true
	mat.emission = color
	mat.emission_energy_multiplier = OFF_EMISSION
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	var lamp := MeshInstance3D.new()
	var mesh := CylinderMesh.new()
	mesh.top_radius = LAMP_RADIUS
	mesh.bottom_radius = LAMP_RADIUS
	mesh.height = LAMP_HEIGHT
	mesh.radial_segments = LAMP_SEGMENTS
	lamp.mesh = mesh
	lamp.material_override = mat
	lamp.rotation.x = PI * 0.5
	lamp.position = local_pos
	lamp.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_apply_view_range(lamp)
	root.add_child(lamp)
	return mat


# @AI:BLOCK tags=phase,animate,lamp.state
# @AI:FN phase timeline; phase 0 green<6.5, yellow<8, else red; phase 1 red<8.5, green<15, yellow<16
func _process(delta: float) -> void:
	if _units.is_empty():
		return
	_time = fmod(_time + delta, CYCLE)
	for unit in _units:
		var state := state_for(unit.phase, _time)
		if unit.state == state:
			continue
		unit.state = state
		_apply_state(unit, state)


# @AI:FN pure phase mapping; shared by _process and future tests
static func state_for(phase: int, t: float) -> int:
	if phase == PhaseGroup.A:
		if t < PHASE_A_GREEN_END:
			return SignalUnit.State.GREEN
		if t < PHASE_A_YELLOW_END:
			return SignalUnit.State.YELLOW
		return SignalUnit.State.RED
	if t < PHASE_A_RED_END:
		return SignalUnit.State.RED
	if t < PHASE_B_GREEN_END:
		return SignalUnit.State.GREEN
	if t < PHASE_B_YELLOW_END:
		return SignalUnit.State.YELLOW
	return SignalUnit.State.RED


# @AI:FN <=_process ; unlit lamps darkened, emission 0; top mirrors the active color
func _apply_state(unit: SignalUnit, state: int) -> void:
	for lamp_state in SignalUnit.STATE_COUNT:
		var mat := unit.lamps[lamp_state]
		var base := SignalUnit.color_for(lamp_state)
		var is_on := lamp_state == state
		mat.albedo_color = base if is_on else base.darkened(LAMP_DARKEN_OFF)
		mat.emission_energy_multiplier = ON_EMISSION if is_on else OFF_EMISSION
	var active := SignalUnit.color_for(state)
	unit.top.albedo_color = active
	unit.top.emission = active
	unit.top.emission_energy_multiplier = TOP_EMISSION
