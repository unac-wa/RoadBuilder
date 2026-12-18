class_name TrafficLightSystem
extends Node3D

const SIGNAL_VIEW_END := 900.0
const SIGNAL_VIEW_END_MARGIN := 64.0
const POLE_WIDTH := 0.16
const ARM_HEIGHT := 5.55
const POLE_HEIGHT := 5.72
const CROSSWALK_POLE_HEIGHT := 2.45
const VEHICLE_HEAD_HEIGHT := 4.98
const PEDESTRIAN_HEAD_HEIGHT := 1.98


class Approach:
	var spec: SignalSpec
	var root: Node3D
	var vehicle_rig: Node3D
	var right_pole: MeshInstance3D
	var left_pole: MeshInstance3D
	var arm: MeshInstance3D
	var lanes: Array[SignalUnit] = []
	var pedestrians: Array[SignalUnit] = []


var _approaches: Dictionary[Vector2i, Approach] = {}
var _state_provider: Callable
var _box_mesh: BoxMesh
var _lamp_mesh: CylinderMesh
var _metal: StandardMaterial3D
var _housing: StandardMaterial3D
var _lit: Array[StandardMaterial3D] = []
var _dark: Array[StandardMaterial3D] = []
var _off: StandardMaterial3D


func set_signal_state_provider(provider: Callable) -> void:
	_state_provider = provider
	refresh_states()


func rebuild(specs: Array[SignalSpec]) -> void:
	if not specs.is_empty():
		_ensure_resources()
	var next: Dictionary[Vector2i, Approach] = {}
	for spec in specs:
		var key := Vector2i(spec.node_id, spec.edge_id)
		var approach: Approach = _approaches.get(key)
		_approaches.erase(key)
		if approach != null and not approach.spec.same_layout(spec):
			_remove_approach(approach)
			approach = null
		if approach == null:
			approach = _build_approach(spec)
		_place_approach(approach, spec)
		next[key] = approach
	for key in _approaches:
		_remove_approach(_approaches[key])
	_approaches = next
	refresh_states()


func _ensure_resources() -> void:
	if _box_mesh != null:
		return
	_box_mesh = BoxMesh.new()
	_box_mesh.size = Vector3.ONE
	_lamp_mesh = CylinderMesh.new()
	_lamp_mesh.top_radius = 0.5
	_lamp_mesh.bottom_radius = 0.5
	_lamp_mesh.height = 1.0
	_lamp_mesh.radial_segments = 16
	_metal = StandardMaterial3D.new()
	_metal.albedo_color = Color(0.44, 0.46, 0.48)
	_metal.metallic = 0.45
	_metal.roughness = 0.4
	_housing = StandardMaterial3D.new()
	_housing.albedo_color = Color(0.11, 0.12, 0.13)
	_housing.metallic = 0.2
	_housing.roughness = 0.45
	_off = _lamp_material(SignalUnit.color_for(SignalUnit.State.OFF), false)
	for state in SignalUnit.STATE_COUNT:
		var color := SignalUnit.color_for(state)
		_lit.append(_lamp_material(color, true))
		_dark.append(_lamp_material(color.darkened(0.86), false))


func _lamp_material(color: Color, glowing: bool) -> StandardMaterial3D:
	var material := StandardMaterial3D.new()
	material.albedo_color = color
	material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	material.emission_enabled = glowing
	material.emission = color
	material.emission_energy_multiplier = 2.4 if glowing else 0.0
	return material


func _build_approach(spec: SignalSpec) -> Approach:
	var approach := Approach.new()
	var root := Node3D.new()
	root.name = "Approach_%d_%d" % [spec.node_id, spec.edge_id]
	add_child(root)
	approach.root = root
	if not spec.lane_slots.is_empty():
		var rig := Node3D.new()
		rig.name = "VehicleSignals"
		root.add_child(rig)
		approach.vehicle_rig = rig
		_make_box(rig, Vector3(POLE_WIDTH, POLE_HEIGHT, POLE_WIDTH), Vector3(0.0, POLE_HEIGHT * 0.5, 0.0), _metal)
		approach.arm = _make_box(rig, Vector3(1.0, 0.12, 0.12), Vector3(0.0, ARM_HEIGHT, 0.0), _metal)
		for i in spec.lane_slots.size():
			var bike := spec.lane_kinds[i] == Lane.Kind.BIKE
			approach.lanes.append(_build_head(rig, "Lane_%d" % spec.lane_slots[i], bike, false))
	if spec.has_crosswalk:
		approach.right_pole = _make_box(root, Vector3(POLE_WIDTH, CROSSWALK_POLE_HEIGHT, POLE_WIDTH), Vector3(0.0, CROSSWALK_POLE_HEIGHT * 0.5, 0.0), _metal)
		approach.left_pole = _make_box(root, Vector3(POLE_WIDTH, CROSSWALK_POLE_HEIGHT, POLE_WIDTH), Vector3(0.0, CROSSWALK_POLE_HEIGHT * 0.5, 0.0), _metal)
		approach.pedestrians.append(_build_head(root, "CrosswalkRight", false, true))
		approach.pedestrians.append(_build_head(root, "CrosswalkLeft", false, true))
	return approach


func _build_head(parent: Node3D, head_name: String, bike: bool, pedestrian: bool) -> SignalUnit:
	var unit := SignalUnit.new()
	var head := Node3D.new()
	head.name = head_name
	parent.add_child(head)
	unit.root = head
	var housing_size := Vector3(0.42, 1.02, 0.24)
	if bike:
		housing_size = Vector3(0.73, 0.32, 0.22)
	elif pedestrian:
		housing_size = Vector3(0.38, 0.68, 0.22)
	_make_box(head, housing_size, Vector3.ZERO, _housing)
	unit.lamps.resize(SignalUnit.STATE_COUNT)
	var front := housing_size.z * 0.5
	var lens_size := 0.17 if bike else 0.23
	var red := Vector3(0.0, 0.27, front)
	var yellow := Vector3(0.0, 0.0, front)
	var green := Vector3(0.0, -0.27, front)
	if bike:
		red = Vector3(-0.22, 0.0, front)
		green = Vector3(0.22, 0.0, front)
	elif pedestrian:
		red.y = 0.16
		green.y = -0.16
	unit.lamps[SignalUnit.State.RED] = _make_lens(head, red, lens_size, SignalUnit.State.RED, pedestrian)
	unit.lamps[SignalUnit.State.GREEN] = _make_lens(head, green, lens_size, SignalUnit.State.GREEN, pedestrian)
	if not pedestrian:
		unit.lamps[SignalUnit.State.YELLOW] = _make_lens(head, yellow, lens_size, SignalUnit.State.YELLOW, false)
		var entry_state := SignalUnit.State.ENTER_WAIT_AREA
		var entry_y := -0.12 if bike else -0.455
		unit.lamps[entry_state] = _make_box(head, Vector3(0.29, 0.055, 0.025), Vector3(0.0, entry_y, front), _dark[entry_state], false)
	unit.top = _make_part(head, _lamp_mesh, Vector3(0.25, 0.035, 0.25), Vector3(0.0, housing_size.y * 0.5 + 0.016, 0.0), _off, false)
	return unit


func _place_approach(approach: Approach, spec: SignalSpec) -> void:
	approach.spec = spec
	approach.root.position = spec.pos
	# Local +Z faces approaching drivers and +X is to their right.
	approach.root.rotation.y = atan2(spec.dir.x, spec.dir.z)
	if approach.vehicle_rig != null:
		approach.vehicle_rig.position = approach.root.transform.affine_inverse() * spec.vehicle_pole_pos
		# Keep each head aligned with the approaching lane as the mast shifts to the curb.
		var arm_min := 0.0
		var arm_max := 0.0
		for i in approach.lanes.size():
			var x := spec.lane_offsets[i] - approach.vehicle_rig.position.x
			var lane := approach.lanes[i]
			var y := ARM_HEIGHT - 0.19 if spec.lane_kinds[i] == Lane.Kind.BIKE else VEHICLE_HEAD_HEIGHT
			lane.root.position = Vector3(x, y, 0.0)
			arm_min = minf(arm_min, x - 0.2)
			arm_max = maxf(arm_max, x + 0.2)
		approach.arm.position.x = (arm_min + arm_max) * 0.5
		approach.arm.scale.x = arm_max - arm_min
	if spec.has_crosswalk:
		approach.right_pole.position.x = spec.right_pole
		approach.left_pole.position.x = spec.left_pole
		var right := approach.pedestrians[0].root
		right.position = Vector3(spec.right_pole - 0.18, PEDESTRIAN_HEAD_HEIGHT, 0.0)
		right.rotation.y = -PI * 0.5
		var left := approach.pedestrians[1].root
		left.position = Vector3(spec.left_pole + 0.18, PEDESTRIAN_HEAD_HEIGHT, 0.0)
		left.rotation.y = PI * 0.5


func _remove_approach(approach: Approach) -> void:
	remove_child(approach.root)
	approach.root.queue_free()


func _make_lens(root: Node3D, pos: Vector3, size: float, color: int, square: bool) -> MeshInstance3D:
	if square:
		return _make_box(root, Vector3(size, size, 0.032), pos, _dark[color], false)
	var lens := _make_part(root, _lamp_mesh, Vector3(size, 0.04, size), pos, _dark[color], false)
	lens.rotation.x = PI * 0.5
	return lens


func _make_box(root: Node3D, size: Vector3, pos: Vector3, material: Material, shadow := true) -> MeshInstance3D:
	return _make_part(root, _box_mesh, size, pos, material, shadow)


func _make_part(root: Node3D, mesh: Mesh, size: Vector3, pos: Vector3, material: Material, shadow: bool) -> MeshInstance3D:
	var instance := MeshInstance3D.new()
	instance.mesh = mesh
	instance.scale = size
	instance.position = pos
	instance.material_override = material
	if not shadow:
		instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	instance.visibility_range_end = SIGNAL_VIEW_END
	instance.visibility_range_end_margin = SIGNAL_VIEW_END_MARGIN
	root.add_child(instance)
	return instance


func refresh_states() -> void:
	var has_provider := _state_provider.is_valid()
	for key in _approaches:
		var approach := _approaches[key]
		var spec := approach.spec
		for i in approach.lanes.size():
			var state := int(_state_provider.call(spec.node_id, spec.edge_id, spec.lane_slots[i])) if has_provider else SignalUnit.State.OFF
			_apply_state(approach.lanes[i], state)
		if spec.has_crosswalk:
			var state := int(_state_provider.call(spec.node_id, spec.edge_id, -1)) if has_provider else SignalUnit.State.OFF
			for unit in approach.pedestrians:
				_apply_state(unit, state)


func _apply_state(unit: SignalUnit, state: int) -> void:
	if unit.state == state:
		return
	unit.state = state
	for color in SignalUnit.STATE_COUNT:
		var lamp := unit.lamps[color]
		if lamp == null:
			continue
		if color == SignalUnit.State.RED and state == SignalUnit.State.YELLOW and unit.lamps[state] == null:
			lamp.material_override = _lit[state]
			continue
		var lit := color == state or (state == SignalUnit.State.ENTER_WAIT_AREA and color == SignalUnit.State.RED)
		lamp.material_override = _lit[color] if lit else _dark[color]
	unit.top.material_override = _lit[state] if state >= 0 and state < SignalUnit.STATE_COUNT else _off
