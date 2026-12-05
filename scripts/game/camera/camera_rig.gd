class_name CameraRig
extends Node3D

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=camera_rig|deps=project.input_map|callers=main.gd|risk=2
#@ai:tags=camera,orbit,input,zoom,focus,tween,jump,home,pan.limit,far.plane,map.extent
# @AI:INVARIANT orbit space is XZ only; pitch clamped so eye never dips below target
# @AI:INVARIANT zoom clamps ZOOM_MIN..ZOOM_MAX ; pan clamps +-PAN_LIMIT, which is the ground half extent

# @AI:VAR pose defaults and clamps
const DEFAULT_DISTANCE := 65.0
const YAW_DEFAULT := 35.0
const PITCH_DEFAULT := -55.0
const PITCH_MIN := -85.0
const PITCH_MAX := -6.0
const ZOOM_MIN := 5.0
# @AI:WHY 1200 frames the whole 900 m ground plane edge to edge at the default pitch
const ZOOM_MAX := 1200.0
# @AI:WHY 450: the orbit centre must stay on the ground plane, otherwise the far side of the frame shows empty sky under the ground edge
# @AI:CONSTRAINT mirrors MainBase.GROUND_SIZE * 0.5 ; re-derive it whenever the ground plane is resized
const PAN_LIMIT := 450.0
const ZOOM_IN_FACTOR := 0.88
const ZOOM_OUT_FACTOR := 1.14
const PAN_SPEED := 0.85
const ORBIT_YAW_SPEED := 0.006
const ORBIT_PITCH_SPEED := 0.004
const FOV := 50.0
const NEAR := 0.5

# @AI:VAR far plane: must clear the orbit radius plus the LOD ring the camera is allowed to look at
# @AI:CONSTRAINT mirrors RoadMeshBuilder.LOD_VIEW_RADIUS and SidewalkPropBuilder.PROP_VIEW_RADIUS
const LOD_VIEW_RADIUS := 1500.0
const FAR_MARGIN := 400.0
const FAR := ZOOM_MAX + LOD_VIEW_RADIUS + FAR_MARGIN

# @AI:VAR focus tween: exponential approach, arrival epsilon stops the per-frame writes
const FOCUS_LERP_SPEED := 6.0
const FOCUS_ARRIVE_EPS := 0.05

# @AI:VAR pose state is public: main seeds target/distance before first frame
var target := Vector3.ZERO
var distance := DEFAULT_DISTANCE
var yaw := deg_to_rad(YAW_DEFAULT)
var pitch := deg_to_rad(PITCH_DEFAULT)

# @AI:VAR camera node + orbit hold flag
var _camera: Camera3D
var _orbiting := false

# @AI:VAR focus tween state: active while the orbit centre travels to the requested point
var _focus_active := false
var _focus_point := Vector3.ZERO
var _focus_distance := DEFAULT_DISTANCE


# @AI:FN =>main_base.gd:_setup_world via add_child ; builds child camera
func _ready() -> void:
	_camera = Camera3D.new()
	_camera.name = "Camera3D"
	_camera.fov = FOV
	_camera.near = NEAR
	_camera.far = FAR
	add_child(_camera)
	_camera.current = true
	_apply()


# @AI:FN =>main_base.gd:_ground_point_at ; sole camera accessor; may return null pre-_ready
func get_camera() -> Camera3D:
	return _camera


# @AI:FN <=main.gd:_process, _unhandled_input ; true while the middle button drag owns the cursor
func is_orbiting() -> bool:
	return _orbiting


# @AI:FN keyboard pan; movement scaled by distance so screen speed stays constant
func _process(delta: float) -> void:
	# @AI:WHY before the panic early-return: an active focus tween must advance every frame
	_advance_focus(delta)
	var axis := Vector3.ZERO
	if Input.is_action_pressed("pan_forward"):
		axis.z -= 1.0
	if Input.is_action_pressed("pan_back"):
		axis.z += 1.0
	if Input.is_action_pressed("pan_left"):
		axis.x -= 1.0
	if Input.is_action_pressed("pan_right"):
		axis.x += 1.0
	if axis == Vector3.ZERO:
		return
	# @AI:WHY manual pan wins: the user is steering, an unfinished tween would fight the input
	_cancel_focus()
	# @AI:WHY rotate input basis by yaw so WASD stays screen-relative after orbit
	var flat := Basis(Vector3.UP, yaw)
	target += flat * axis.normalized() * distance * PAN_SPEED * delta
	target.x = clampf(target.x, -PAN_LIMIT, PAN_LIMIT)
	target.z = clampf(target.z, -PAN_LIMIT, PAN_LIMIT)
	_apply()


# @AI:HAZARD runs before main_input.gd:_unhandled_input only if not consumed; orbit claims first
# @AI:FN zoom is discrete wheel steps; orbit is press-hold drag
func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("camera_zoom_in"):
		distance = clampf(distance * ZOOM_IN_FACTOR, ZOOM_MIN, ZOOM_MAX)
		# @AI:WHY cancel: a manual zoom is a deliberate override of the focus framing
		_cancel_focus()
		_apply()
		# @AI:WHY consume: main.gd must not reprocess the wheel event as a hover invalidation
		get_viewport().set_input_as_handled()
		return
	if event.is_action_pressed("camera_zoom_out"):
		distance = clampf(distance * ZOOM_OUT_FACTOR, ZOOM_MIN, ZOOM_MAX)
		_cancel_focus()
		_apply()
		get_viewport().set_input_as_handled()
		return
	if event.is_action_pressed("camera_orbit"):
		_orbiting = true
		get_viewport().set_input_as_handled()
		return
	if event.is_action_released("camera_orbit"):
		_orbiting = false
		get_viewport().set_input_as_handled()
		return
	if event is InputEventMouseMotion and _orbiting:
		var motion := event as InputEventMouseMotion
		yaw -= motion.relative.x * ORBIT_YAW_SPEED
		var next_pitch := pitch - motion.relative.y * ORBIT_PITCH_SPEED
		pitch = clampf(next_pitch, deg_to_rad(PITCH_MIN), deg_to_rad(PITCH_MAX))
		_apply()
		# @AI:WHY consume: a drag motion is owned by the orbit, the hover pick would be stale anyway
		get_viewport().set_input_as_handled()


# @AI:FN <=camera_pose.gd:apply_to ; restore a saved orbit pose, every field clamped
func set_pose(new_target: Vector3, new_distance: float, new_yaw: float, new_pitch: float) -> void:
	target = Vector3(
		clampf(new_target.x, -PAN_LIMIT, PAN_LIMIT),
		0.0,
		clampf(new_target.z, -PAN_LIMIT, PAN_LIMIT))
	distance = clampf(new_distance, ZOOM_MIN, ZOOM_MAX)
	yaw = new_yaw
	pitch = clampf(new_pitch, deg_to_rad(PITCH_MIN), deg_to_rad(PITCH_MAX))
	_apply()


# @AI:BLOCK tags=focus,tween,jump
# @AI:FN <=main_input.gd:_focus_selected, _focus_network ; smooth orbit centre + optional zoom
# @AI:WHY tween not snap: a teleporting camera loses the spatial context of the edit
func focus_on(point: Vector3, new_distance: float = -1.0) -> void:
	_focus_point = Vector3(clampf(point.x, -PAN_LIMIT, PAN_LIMIT), 0.0, clampf(point.z, -PAN_LIMIT, PAN_LIMIT))
	_focus_distance = clampf(new_distance if new_distance > 0.0 else distance, ZOOM_MIN, ZOOM_MAX)
	_focus_active = true


# @AI:FN <=_process ; exponential approach, both centre and distance settle together
func _advance_focus(delta: float) -> void:
	if not _focus_active:
		return
	var t := clampf(delta * FOCUS_LERP_SPEED, 0.0, 1.0)
	target = target.lerp(_focus_point, t)
	distance = lerpf(distance, _focus_distance, t)
	# @AI:WHY epsilon snap: an asymptote would keep _apply running forever
	if target.distance_to(_focus_point) < FOCUS_ARRIVE_EPS and absf(distance - _focus_distance) < FOCUS_ARRIVE_EPS:
		target = _focus_point
		distance = _focus_distance
		_focus_active = false
	_apply()


# @AI:FN <=_process pan branch ; manual pan wins over an unfinished focus tween
func _cancel_focus() -> void:
	_focus_active = false


# @AI:FN derive eye from spherical pose; look_at uses UP so roll stays zero
func _apply() -> void:
	if _camera == null:
		return
	var horizontal := cos(pitch) * distance
	var height := -sin(pitch) * distance
	var offset := Vector3(sin(yaw) * horizontal, height, cos(yaw) * horizontal)
	_camera.global_position = target + offset
	_camera.look_at(target, Vector3.UP)
