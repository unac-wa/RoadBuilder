class_name CameraRig
extends Node3D

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=camera_rig|deps=project.input_map|callers=main.gd|risk=2
#@ai:tags=camera,orbit,input,zoom
# @AI:INVARIANT orbit space is XZ only; pitch clamped so eye never dips below target
# @AI:INVARIANT zoom clamps 10..260 ; pan clamps +-240 world units

# @AI:VAR pose defaults and clamps
const DEFAULT_DISTANCE := 65.0
const YAW_DEFAULT := 35.0
const PITCH_DEFAULT := -55.0
const PITCH_MIN := -85.0
const PITCH_MAX := -22.0
const ZOOM_MIN := 10.0
const ZOOM_MAX := 260.0
const PAN_LIMIT := 240.0
const ZOOM_IN_FACTOR := 0.88
const ZOOM_OUT_FACTOR := 1.14
const PAN_SPEED := 0.85
const ORBIT_YAW_SPEED := 0.006
const ORBIT_PITCH_SPEED := 0.004
const FOV := 50.0
const NEAR := 0.5
const FAR := 2000.0

# @AI:VAR pose state is public: main seeds target/distance before first frame
var target := Vector3.ZERO
var distance := DEFAULT_DISTANCE
var yaw := deg_to_rad(YAW_DEFAULT)
var pitch := deg_to_rad(PITCH_DEFAULT)

# @AI:VAR camera node + orbit hold flag
var _camera: Camera3D
var _orbiting := false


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


# @AI:FN keyboard pan; movement scaled by distance so screen speed stays constant
func _process(delta: float) -> void:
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
	# @AI:WHY rotate input basis by yaw so WASD stays screen-relative after orbit
	var flat := Basis(Vector3.UP, yaw)
	target += flat * axis.normalized() * distance * PAN_SPEED * delta
	target.x = clampf(target.x, -PAN_LIMIT, PAN_LIMIT)
	target.z = clampf(target.z, -PAN_LIMIT, PAN_LIMIT)
	_apply()


# @AI:HAZARD runs before main.gd:_unhandled_input only if not consumed; orbit claims first
# @AI:FN zoom is discrete wheel steps; orbit is press-hold drag
func _unhandled_input(event: InputEvent) -> void:
	if event.is_action_pressed("camera_zoom_in"):
		distance = clampf(distance * ZOOM_IN_FACTOR, ZOOM_MIN, ZOOM_MAX)
		_apply()
		return
	if event.is_action_pressed("camera_zoom_out"):
		distance = clampf(distance * ZOOM_OUT_FACTOR, ZOOM_MIN, ZOOM_MAX)
		_apply()
		return
	if event.is_action_pressed("camera_orbit"):
		_orbiting = true
		return
	if event.is_action_released("camera_orbit"):
		_orbiting = false
		return
	if event is InputEventMouseMotion and _orbiting:
		var motion := event as InputEventMouseMotion
		yaw -= motion.relative.x * ORBIT_YAW_SPEED
		var next_pitch := pitch - motion.relative.y * ORBIT_PITCH_SPEED
		pitch = clampf(next_pitch, deg_to_rad(PITCH_MIN), deg_to_rad(PITCH_MAX))
		_apply()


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


# @AI:FN derive eye from spherical pose; look_at uses UP so roll stays zero
func _apply() -> void:
	if _camera == null:
		return
	var horizontal := cos(pitch) * distance
	var height := -sin(pitch) * distance
	var offset := Vector3(sin(yaw) * horizontal, height, cos(yaw) * horizontal)
	_camera.global_position = target + offset
	_camera.look_at(target, Vector3.UP)
