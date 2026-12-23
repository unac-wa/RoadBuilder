class_name CameraRig
extends Node3D

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=camera_rig|deps=project.input_map|callers=main.gd|risk=2
#@ai:tags=camera,scene.node,orbit,input,zoom,zoom.hud.gate,focus,tween,jump,home,pan.limit,map.extent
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
const ZOOM_STEP := 1.14
const PAN_SPEED := 0.85
# At the shallowest pitch the ground already moves about ten times faster at screen centre.
const MAX_PAN_PER_SCREEN := 10.0
const ORBIT_YAW_SPEED := 0.006
const ORBIT_PITCH_SPEED := 0.004
# @AI:WHY fov, near and far live on the Camera3D child in main.tscn: they are scene tuning, not logic

# @AI:VAR focus tween: exponential approach, arrival epsilon stops the per-frame writes
const FOCUS_LERP_SPEED := 6.0
const FOCUS_ARRIVE_EPS := 0.05

# @AI:VAR pose state is exported: main.tscn seeds target/distance, save load overrides them
@export var target := Vector3.ZERO
@export var distance := DEFAULT_DISTANCE
var yaw := deg_to_rad(YAW_DEFAULT)
var pitch := deg_to_rad(PITCH_DEFAULT)

@onready var _camera: Camera3D = $Camera3D
var _orbiting := false
var _pan_from := Vector2.INF
var _orbit_click_mask := 0

# @AI:VAR focus tween state: active while the orbit centre travels to the requested point
var _focus_active := false
var _focus_point := Vector3.ZERO
var _focus_distance := DEFAULT_DISTANCE


# @AI:FN scene node of main.tscn ; binds the authored Camera3D child and applies the seeded pose
func _ready() -> void:
	set_pose(target, distance, yaw, pitch)
	set_process_input(false)
	get_window().focus_exited.connect(_cancel_pointer_input)


# @AI:FN =>main_base.gd:_ground_point_at ; sole camera accessor; may return null pre-_ready
func get_camera() -> Camera3D:
	return _camera


# @AI:FN <=main.gd:_process, _unhandled_input ; true while the middle button drag owns the cursor
func is_orbiting() -> bool:
	return _orbiting


# @AI:FN keyboard pan; movement scaled by distance so screen speed stays constant
func _process(delta: float) -> void:
	if _pan_from.is_finite():
		return
	var axis := Input.get_vector(&"pan_left", &"pan_right", &"pan_forward", &"pan_back")
	if axis == Vector2.ZERO or _pan_keys_blocked():
		_advance_focus(delta)
		return
	# @AI:WHY manual pan wins: the user is steering, an unfinished tween would fight the input
	_cancel_focus()
	# @AI:WHY rotate input basis by yaw so WASD stays screen-relative after orbit
	var offset := Vector3(axis.x, 0.0, axis.y).rotated(Vector3.UP, yaw)
	var next_target := _clamp_target(target + offset * distance * PAN_SPEED * delta)
	if next_target != target:
		target = next_target
		_apply()


func _pan_keys_blocked() -> bool:
	var focused := get_viewport().gui_get_focus_owner()
	return (focused is LineEdit or focused is TextEdit
		or Input.is_key_pressed(KEY_CTRL) or Input.is_key_pressed(KEY_ALT)
		or Input.is_key_pressed(KEY_META))


# Start camera gestures only after the HUD has had a chance to consume the press.
func _unhandled_input(event: InputEvent) -> void:
	if not event is InputEventMouseButton or get_viewport().gui_get_hovered_control() != null:
		return
	var button := event as InputEventMouseButton
	var zoom_in := event.is_action_pressed(&"camera_zoom_in")
	if zoom_in or event.is_action_pressed(&"camera_zoom_out"):
		var steps := button.factor if button.factor > 0.0 else 1.0
		_zoom_at(button.position, pow(ZOOM_STEP, -steps if zoom_in else steps))
		get_viewport().set_input_as_handled()
	elif event.is_action_pressed(&"camera_orbit") and (button.button_mask & (MOUSE_BUTTON_MASK_LEFT | MOUSE_BUTTON_MASK_RIGHT)) == 0:
		_orbiting = true
		# Keep the selected gesture until release, even if Shift is released first.
		_pan_from = button.position if button.shift_pressed else Vector2.INF
		_cancel_focus()
		set_process_input(true)
		get_viewport().set_input_as_handled()


# Both middle-button gestures retain motion and release across HUD panels.
func _input(event: InputEvent) -> void:
	if _orbiting and event.is_action_released(&"camera_orbit"):
		_end_orbit()
		get_viewport().set_input_as_handled()
	elif _orbiting and event is InputEventMouseMotion:
		var motion := event as InputEventMouseMotion
		if (motion.button_mask & MOUSE_BUTTON_MASK_MIDDLE) == 0:
			_end_orbit()
			return
		if _pan_from.is_finite():
			_pan_to(motion.position)
		else:
			yaw -= motion.relative.x * ORBIT_YAW_SPEED
			var next_pitch := pitch - motion.relative.y * ORBIT_PITCH_SPEED
			pitch = clampf(next_pitch, deg_to_rad(PITCH_MIN), deg_to_rad(PITCH_MAX))
			_apply()
		get_viewport().set_input_as_handled()
	elif event is InputEventMouseButton:
		_filter_orbit_click(event)


# Consume the release of every click that started while the camera owned the cursor.
func _filter_orbit_click(button: InputEventMouseButton) -> void:
	if button.button_index != MOUSE_BUTTON_LEFT and button.button_index != MOUSE_BUTTON_RIGHT:
		return
	var mask := MOUSE_BUTTON_MASK_LEFT if button.button_index == MOUSE_BUTTON_LEFT else MOUSE_BUTTON_MASK_RIGHT
	if button.pressed and _orbiting:
		_orbit_click_mask |= mask
		get_viewport().set_input_as_handled()
	elif (_orbit_click_mask & mask) != 0:
		_orbit_click_mask &= ~mask
		set_process_input(_orbiting or _orbit_click_mask != 0)
		if not button.pressed:
			get_viewport().set_input_as_handled()


func _end_orbit() -> void:
	_orbiting = false
	_pan_from = Vector2.INF
	set_process_input(_orbit_click_mask != 0)


func _cancel_pointer_input() -> void:
	_orbit_click_mask = 0
	_end_orbit()


func _pan_to(screen_pos: Vector2) -> void:
	# Project both samples in the current pose so a map edge never traps the drag.
	var previous := GroundProbe.ground_point_at(_camera, _pan_from)
	var current := GroundProbe.ground_point_at(_camera, screen_pos)
	var travel := screen_pos.distance_to(_pan_from)
	_pan_from = screen_pos
	if not previous.is_hit() or not current.is_hit():
		return
	# Bound the projection near the horizon, where adjacent pixels can be kilometres apart.
	var limit := distance * MAX_PAN_PER_SCREEN * travel / get_viewport().get_visible_rect().size.y
	var offset := (previous.point - current.point).limit_length(limit)
	target = _clamp_target(target + offset)
	_apply()


# The HUD buttons operate on the current framing, not the ground beneath the panel.
func zoom_centered(closer: bool) -> void:
	set_pose(target, distance / ZOOM_STEP if closer else distance * ZOOM_STEP, yaw, pitch)


func set_view_angle(top_down: bool) -> void:
	set_pose(target, distance, yaw, deg_to_rad(PITCH_MIN if top_down else PITCH_DEFAULT))


func _zoom_at(screen_pos: Vector2, factor: float) -> void:
	_cancel_focus()
	var next_distance := clampf(distance * factor, ZOOM_MIN, ZOOM_MAX)
	if next_distance == distance:
		return
	var hit := GroundProbe.ground_point_at(_camera, screen_pos)
	if hit.is_hit() and absf(hit.point.x) <= PAN_LIMIT and absf(hit.point.z) <= PAN_LIMIT:
		# At a fixed angle the ground projection scales around the orbit target.
		target = _clamp_target(target + (hit.point - target) * (1.0 - next_distance / distance))
	distance = next_distance
	_apply()


# @AI:FN <=camera_pose.gd:apply_to ; restore a saved orbit pose, every field clamped
func set_pose(new_target: Vector3, new_distance: float, new_yaw: float, new_pitch: float) -> void:
	_cancel_focus()
	target = _clamp_target(new_target)
	distance = clampf(new_distance, ZOOM_MIN, ZOOM_MAX)
	yaw = new_yaw
	pitch = clampf(new_pitch, deg_to_rad(PITCH_MIN), deg_to_rad(PITCH_MAX))
	_apply()


# @AI:BLOCK tags=focus,tween,jump
# @AI:FN <=main_input.gd:_focus_selected, _focus_network ; smooth orbit centre + optional zoom
# @AI:WHY tween not snap: a teleporting camera loses the spatial context of the edit
func focus_on(point: Vector3, new_distance: float = -1.0) -> void:
	_focus_point = _clamp_target(point)
	_focus_distance = clampf(new_distance if new_distance > 0.0 else distance, ZOOM_MIN, ZOOM_MAX)
	_focus_active = true


# @AI:FN <=_process ; exponential approach, both centre and distance settle together
func _advance_focus(delta: float) -> void:
	if not _focus_active:
		return
	var t := 1.0 - exp(-delta * FOCUS_LERP_SPEED)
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


func _clamp_target(point: Vector3) -> Vector3:
	return Vector3(clampf(point.x, -PAN_LIMIT, PAN_LIMIT), 0.0, clampf(point.z, -PAN_LIMIT, PAN_LIMIT))


# @AI:FN derive eye from spherical pose; look_at uses UP so roll stays zero
func _apply() -> void:
	if _camera == null:
		return
	var horizontal := cos(pitch) * distance
	var height := -sin(pitch) * distance
	var offset := Vector3(sin(yaw) * horizontal, height, cos(yaw) * horizontal)
	_camera.global_position = target + offset
	_camera.look_at(target, Vector3.UP)
