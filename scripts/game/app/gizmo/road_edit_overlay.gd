extends Node3D

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=road_edit_overlay|deps=curve_sample.gd,road_edge.gd,road_graph.gd,road_geometry.gd|callers=main_base.gd:_road_overlay|risk=3
#@ai:tags=gizmo,handle,overlay,projection,hover,drag,button
# @AI:INVARIANT handle positions depend on camera pose, viewport size and anchors only
# Only outlines and handles live here. The graph, physics and cars see the last commit.
const TINT := Color("#ff891e")
const HANDLE_INK := Color("#211811")
const WIDTH_BUTTON_SIZE := Vector2(42, 32)
const HEIGHT_BUTTON_SIZE := Vector2(52, 34)
const CURVE_BUTTON_SIZE := Vector2(50, 40)
const CURVE_HANDLE_LIFT := 0.85
const NODE_BUTTON_SIZE := Vector2(40, 38)
const NODE_HANDLE_LIFT := 2.05
const HANDLE_HIT_MARGIN := 2.0
const PARAMETER_HANDLE_COUNT := 4
const FIELDS := [&"width", &"width", &"height_a", &"height_b", &"curve_a", &"curve_b", &"node_a", &"node_b"]
const TITLES := ["路宽", "路宽", "起点高度", "终点高度", "曲线控制柄 A", "曲线控制柄 B", "节点 A", "节点 B"]
var _handle_anchors := PackedVector3Array()
var _handle_positions := PackedVector2Array()
var _handle_canvas := Control.new()
var _handle_style := StyleBoxFlat.new()
var _handle_active_style := StyleBoxFlat.new()
var _width_locked := false
var _hovered := -1
var _outline := ImmediateMesh.new()
var _material := StandardMaterial3D.new()
var _guide := MeshInstance3D.new()
var _active := -1
var _origin := Vector2.ZERO
var _screen_axis := Vector2.ZERO
var _start := 0.0
var value := 0.0
var previewing := false
var _last_preview := 0
var _stride := 1

# @AI:VAR projection cache: skips the 8-handle pass while camera, viewport and anchors stay put
var _proj_dirty := true
var _proj_camera_id := 0
var _proj_xform := Transform3D()
var _proj_projection := Projection()
var _proj_view_size := Vector2.ZERO
var _proj_locked := false


func _ready() -> void:
	_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	_material.albedo_color = TINT
	_material.no_depth_test = true
	_guide.mesh = _outline
	_guide.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	add_child(_guide)
	_handle_anchors.resize(FIELDS.size())
	_handle_positions.resize(FIELDS.size())
	_handle_canvas.name = "RoadParameterHandles"
	_handle_canvas.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_handle_canvas.draw.connect(_draw_handles)
	_handle_canvas.hide()
	add_child(_handle_canvas)
	for style: StyleBoxFlat in [_handle_style, _handle_active_style]:
		style.set_corner_radius_all(7)
		style.set_border_width_all(1)
		style.border_color = TINT
		style.shadow_color = Color(0, 0, 0, 0.45)
		style.shadow_size = 3
		style.shadow_offset = Vector2(0, 2)
	_handle_style.bg_color = Color("#25211e")
	_handle_active_style.bg_color = Color("#ffac59")
	set_process(false)


func clear() -> void:
	_active = -1
	previewing = false
	_proj_dirty = true
	_outline.clear_surfaces()
	_handle_canvas.hide()
	set_process(false)


func sync(curve: CurveSample, edge: RoadEdge, locked := false) -> void:
	if dragging():
		return
	if edge == null or curve == null or curve.points.size() < 2:
		_handle_canvas.hide()
		set_process(false)
		return
	var middle := (curve.trim_a + curve.total - curve.trim_b) * 0.5
	var pos := RoadGeometry.point_at_station(curve, middle)
	var side := curve.lateral_table()[RoadGeometry.station_index(curve.cum, middle)]
	pos += side * curve.offset_at(middle) + Vector3.UP * 0.55
	_handle_anchors[0] = pos - side * edge.width * 0.5
	_handle_anchors[1] = pos + side * edge.width * 0.5
	_handle_anchors[2] = curve.points[0] + Vector3.UP * 2.5
	_handle_anchors[3] = curve.points[-1] + Vector3.UP * 2.5
	_handle_anchors[4] = curve.ctrl_a + Vector3.UP * (curve.points[0].y + CURVE_HANDLE_LIFT)
	_handle_anchors[5] = curve.ctrl_b + Vector3.UP * (curve.points[-1].y + CURVE_HANDLE_LIFT)
	_handle_anchors[6] = curve.p0 + Vector3.UP * (curve.points[0].y + NODE_HANDLE_LIFT)
	_handle_anchors[7] = curve.p3 + Vector3.UP * (curve.points[-1].y + NODE_HANDLE_LIFT)
	_width_locked = locked
	_proj_dirty = true
	_handle_canvas.show()
	set_process(true)
	_process(0.0)


func begin(camera: Camera3D, screen: Vector2, edge: RoadEdge, graph: RoadGraph) -> bool:
	if not _handle_canvas.visible or camera == null:
		return false
	_project_handles(camera)
	var index := _pick_parameter_handle(screen)
	if index < 0:
		return false
	_active = index
	_origin = screen
	var anchor := _handle_anchors[index]
	var axis := Vector3.UP
	if index < 2:
		axis = (anchor - _handle_anchors[1 - index]).normalized() * 0.5
		_start = edge.width
	else:
		_start = graph.get_node_height(edge.a if index == 2 else edge.b)
	_screen_axis = camera.unproject_position(anchor + axis) - _handle_positions[index]
	if _screen_axis.length() < 0.5:
		_screen_axis = Vector2(0.0, -5.0)
	value = _start
	_handle_canvas.queue_redraw()
	return true


func curve_handle_at(camera: Camera3D, screen: Vector2) -> int:
	if not _handle_canvas.visible or camera == null:
		return -1
	_project_handles(camera)
	var index := _pick_any_handle(screen)
	return index - PARAMETER_HANDLE_COUNT if index >= PARAMETER_HANDLE_COUNT else -1


func node_handle_at(camera: Camera3D, screen: Vector2) -> int:
	if not _handle_canvas.visible or camera == null:
		return -1
	_project_handles(camera)
	for index in [PARAMETER_HANDLE_COUNT + 2, PARAMETER_HANDLE_COUNT + 3]:
		if _handle_positions[index].is_finite() and _handle_rect(index).grow(HANDLE_HIT_MARGIN).has_point(screen):
			return index - PARAMETER_HANDLE_COUNT - 2
	return -1


func _process(_delta: float) -> void:
	_project_handles(get_viewport().get_camera_3d())
	var hover := -1
	if not dragging() and get_viewport().gui_get_hovered_control() == null:
		hover = _pick_any_handle(get_viewport().get_mouse_position())
	if hover != _hovered:
		_hovered = hover
		_handle_canvas.queue_redraw()


# @AI:FN <=_process, begin, curve_handle_at, node_handle_at ; project the 8 handles, cached by inputs
# @AI:WHY cached: an idle frame reprojected every handle and rebuilt the node button candidate grid
func _project_handles(camera: Camera3D) -> void:
	var camera_id := camera.get_instance_id() if camera != null else 0
	var xform := camera.global_transform if camera != null else Transform3D()
	var projection := camera.get_camera_projection() if camera != null else Projection()
	var view_size := get_viewport().get_visible_rect().size
	if not _proj_dirty and camera_id == _proj_camera_id and view_size == _proj_view_size and _width_locked == _proj_locked and xform == _proj_xform and projection == _proj_projection:
		return
	_proj_dirty = false
	_proj_camera_id = camera_id
	_proj_view_size = view_size
	_proj_locked = _width_locked
	_proj_xform = xform
	_proj_projection = projection
	for i in FIELDS.size():
		var position_2d := Vector2.INF
		var available := (i >= 2 or not _width_locked) and camera != null and not camera.is_position_behind(_handle_anchors[i])
		if available and i >= PARAMETER_HANDLE_COUNT + 2:
			var endpoint := i - PARAMETER_HANDLE_COUNT - 2
			var opposite := PARAMETER_HANDLE_COUNT + 2 + 1 - endpoint
			var a := camera.unproject_position(_handle_anchors[PARAMETER_HANDLE_COUNT + 2 + endpoint])
			var b := camera.unproject_position(_handle_anchors[opposite])
			var distance := a.distance_to(b)
			available = distance > NODE_BUTTON_SIZE.x + HEIGHT_BUTTON_SIZE.x + 24.0
			if available:
				var direction := (b - a).normalized()
				var normal := direction.orthogonal()
				var candidates: Array[Vector2] = []
				var endpoint_anchor := _handle_anchors[PARAMETER_HANDLE_COUNT + 2 + endpoint]
				var node_position := _handle_positions[PARAMETER_HANDLE_COUNT + 2 + endpoint]
				for inset in [24.0, 36.0, 48.0, 60.0, 72.0]:
					for lateral in [0.0, 22.0, -22.0, 42.0, -42.0]:
						candidates.append(a + direction * inset + normal * lateral)
				available = false
				for candidate in candidates:
					var displacement := candidate - node_position
					if not displacement.is_finite() or displacement.is_zero_approx():
						displacement = candidate - a
					displacement = displacement.normalized()
					var node_anchor := endpoint_anchor + Vector3(displacement.x, 0, displacement.y) * 1.25
					if camera.is_position_behind(node_anchor):
						continue
					var node_anchor_screen := camera.unproject_position(node_anchor)
					if node_anchor_screen.distance_to(candidate) < 56.0:
						continue
					var overlaps := false
					for other in range(2, i):
						if _handle_positions[other].is_finite() and Rect2(candidate - NODE_BUTTON_SIZE * 0.5, NODE_BUTTON_SIZE).intersects(_handle_rect(other).grow(4.0)):
							overlaps = true
							break
					if not overlaps:
						_handle_positions[i] = candidate
						available = true
						break
		if available and not (i >= PARAMETER_HANDLE_COUNT + 2):
			position_2d = camera.unproject_position(_handle_anchors[i])
		elif available:
			position_2d = _handle_positions[i]
		if not available:
			_handle_positions[i] = Vector2.INF
			_handle_canvas.queue_redraw()
		if position_2d != _handle_positions[i]:
			_handle_positions[i] = position_2d
			_handle_canvas.queue_redraw()


func _handle_rect(index: int) -> Rect2:
	var size := WIDTH_BUTTON_SIZE if index < 2 else HEIGHT_BUTTON_SIZE
	if index >= PARAMETER_HANDLE_COUNT:
		size = CURVE_BUTTON_SIZE
	if index >= PARAMETER_HANDLE_COUNT + 2:
		size = NODE_BUTTON_SIZE
	return Rect2(_handle_positions[index] - size * 0.5, size)


func _pick_parameter_handle(screen: Vector2) -> int:
	var picked := -1
	var nearest := INF
	for i in PARAMETER_HANDLE_COUNT:
		if not _handle_positions[i].is_finite() or not _handle_rect(i).grow(HANDLE_HIT_MARGIN).has_point(screen):
			continue
		var distance := screen.distance_squared_to(_handle_positions[i])
		if distance <= nearest:
			nearest = distance
			picked = i
	return picked


func _pick_any_handle(screen: Vector2) -> int:
	var picked := -1
	var nearest := INF
	for index in range(PARAMETER_HANDLE_COUNT, FIELDS.size()):
		if _handle_positions[index].is_finite() and _handle_rect(index).grow(HANDLE_HIT_MARGIN).has_point(screen):
			var distance := screen.distance_squared_to(_handle_positions[index])
			if distance < nearest:
				nearest = distance
				picked = index
	var parameter := _pick_parameter_handle(screen)
	if parameter >= 0 and screen.distance_squared_to(_handle_positions[parameter]) < nearest:
		return parameter
	return picked


func _draw_handles() -> void:
	var emphasized := _active if dragging() else _hovered
	for i in FIELDS.size():
		if i != emphasized and _handle_positions[i].is_finite():
			_draw_handle(i, false)
	if emphasized >= 0 and _handle_positions[emphasized].is_finite():
		_draw_handle(emphasized, true)
		if dragging():
			_draw_handle_value(emphasized)


func _draw_handle(index: int, highlighted: bool) -> void:
	var rect := _handle_rect(index)
	var ink := HANDLE_INK if highlighted else TINT
	_handle_canvas.draw_style_box(_handle_active_style if highlighted else _handle_style, rect)
	if index >= PARAMETER_HANDLE_COUNT:
		if index >= PARAMETER_HANDLE_COUNT + 2:
			_draw_node_handle(index - PARAMETER_HANDLE_COUNT - 2, rect, ink)
		else:
			_draw_curve_handle(index - PARAMETER_HANDLE_COUNT, rect, ink)
		return
	var elevation := index >= 2
	var axis := Vector2.DOWN if elevation else Vector2.RIGHT
	var center := rect.get_center() - (Vector2(8, 0) if elevation else Vector2.ZERO)
	_handle_canvas.draw_line(center - axis * 9, center + axis * 9, ink, 2.0, true)
	for direction: Vector2 in [-axis, axis]:
		var tip := center + direction * 9
		var base := tip - direction * 5
		var side := direction.orthogonal() * 4
		_handle_canvas.draw_polyline(PackedVector2Array([base + side, tip, base - side]), ink, 2.0, true)
	if elevation:
		var font := _handle_canvas.get_theme_default_font()
		var baseline := rect.get_center() + Vector2(3, (font.get_ascent(15) - font.get_descent(15)) * 0.5)
		_handle_canvas.draw_string(font, baseline, "A" if index == 2 else "B", HORIZONTAL_ALIGNMENT_LEFT, -1, 15, ink)


func _draw_curve_handle(index: int, rect: Rect2, ink: Color) -> void:
	var center := rect.get_center()
	var direction := 1.0 if index == 0 else -1.0
	var points := PackedVector2Array()
	for step in 13:
		var t := float(step) / 12.0
		var x := direction * lerpf(-13.0, 13.0, t)
		var y := lerpf(7.0, -7.0, t)
		y += sin(t * PI) * (5.0 if index == 0 else -5.0)
		points.append(center + Vector2(x, y))
	_handle_canvas.draw_polyline(points, ink, 2.2, true)
	for t in [0.0, 0.5, 1.0]:
		var position := points[roundi(t * 12.0)]
		var radius := 3.4 if is_equal_approx(t, 0.5) else 2.4
		_handle_canvas.draw_circle(position, radius, ink)
	var font := _handle_canvas.get_theme_default_font()
	_handle_canvas.draw_string(font, center + Vector2(-3.5, 18), "A" if index == 0 else "B",
		HORIZONTAL_ALIGNMENT_LEFT, -1, 10, ink)


func _draw_node_handle(index: int, rect: Rect2, ink: Color) -> void:
	var center := rect.get_center()
	var diamond := PackedVector2Array([
		center + Vector2(0, -12), center + Vector2(12, 0),
		center + Vector2(0, 12), center + Vector2(-12, 0)])
	diamond.append(diamond[0])
	_handle_canvas.draw_colored_polygon(PackedVector2Array([
		center + Vector2(0, -11), center + Vector2(11, 0),
		center + Vector2(0, 11), center + Vector2(-11, 0)]), Color("#382617"))
	_handle_canvas.draw_polyline(diamond, ink, 2.5, true)
	_handle_canvas.draw_line(center + Vector2(-4, 0), center + Vector2(4, 0), ink, 2.0, true)
	_handle_canvas.draw_line(center + Vector2(0, -4), center + Vector2(0, 4), ink, 2.0, true)
	var font := _handle_canvas.get_theme_default_font()
	_handle_canvas.draw_string(font, center + Vector2(15, 4), "A" if index == 0 else "B",
		HORIZONTAL_ALIGNMENT_LEFT, -1, 11, ink)


func _draw_handle_value(index: int) -> void:
	var font := _handle_canvas.get_theme_default_font()
	var caption := "%s  %.2f m" % [TITLES[index], value]
	var size := font.get_string_size(caption, HORIZONTAL_ALIGNMENT_LEFT, -1, 15) + Vector2(18, 10)
	var handle := _handle_rect(index)
	var bounds := get_viewport().get_visible_rect().size
	var origin := Vector2(clampf(handle.get_center().x - size.x * 0.5, 4.0, maxf(4.0, bounds.x - size.x - 4.0)),
		handle.position.y - size.y - 6.0)
	if origin.y < 4.0:
		origin.y = handle.end.y + 6.0
	_handle_canvas.draw_style_box(_handle_style, Rect2(origin, size))
	_handle_canvas.draw_string(font, origin + Vector2(9, font.get_ascent(15) + 5), caption, HORIZONTAL_ALIGNMENT_LEFT, -1, 15, Color.WHITE)


func dragging() -> bool:
	return _active >= 0


func changed_value() -> bool:
	return not is_equal_approx(value, _start)


func field() -> StringName:
	return FIELDS[_active]


func move(screen: Vector2) -> void:
	var delta := (screen - _origin).dot(_screen_axis) / _screen_axis.length_squared()
	value = _start + snappedf(delta, 0.25)
	if _active < 2:
		value = maxf(0.25, value)
	else:
		value = clampf(value, RoadGraph.HEIGHT_MIN, RoadGraph.HEIGHT_MAX)
	_handle_canvas.queue_redraw()


func preview(curve: CurveSample, edge: RoadEdge, key: StringName, index: int, next: float, locked: bool) -> void:
	if curve == null or curve.points.size() < 2:
		return
	var now := Time.get_ticks_usec()
	if previewing and now - _last_preview < 8000:
		return
	_last_preview = now
	previewing = true
	var group := edge.lane_group.copy()
	var width := edge.width
	match key:
		&"lane_width":
			if index >= 0 and index < group.lane_count():
				var lane := group.lanes[index]
				next = Lane.edit_width(lane.kind, next)
				if locked:
					width += next - lane.width
				lane.width = next
		&"width":
			width = next
		&"lane_offset":
			group.offset = next
	var offsets := PackedFloat32Array([-width * 0.5, width * 0.5])
	var cursor := group.offset - group.total_width() * 0.5
	offsets.append(cursor)
	for lane in group.lanes:
		cursor += lane.width
		offsets.append(cursor)
	if key == &"sidewalk_left":
		offsets.append(width * 0.5 + next)
	if key == &"sidewalk_right":
		offsets.append(-width * 0.5 - next)
	var from_height := next if key == &"height_a" else curve.points[0].y
	var to_height := next if key == &"height_b" else curve.points[-1].y
	var sides := curve.lateral_table()
	_outline.clear_surfaces()
	for offset in offsets:
		_outline.surface_begin(Mesh.PRIMITIVE_LINE_STRIP, _material)
		var i := 0
		while true:
			var station := curve.cum[i]
			var pos := curve.points[i] + sides[i] * (curve.offset_at(station) + offset)
			if key == &"height_a" or key == &"height_b":
				pos.y = lerpf(from_height, to_height, smoothstep(0.0, curve.total, station))
			_outline.surface_add_vertex(pos + Vector3.UP * 0.12)
			if i == curve.points.size() - 1:
				break
			i = mini(i + _stride, curve.points.size() - 1)
		_outline.surface_end()
	var elapsed := Time.get_ticks_usec() - now
	if elapsed > 1600:
		_stride = mini(_stride * 2, 16)
	elif elapsed < 450:
		_stride = maxi(_stride / 2, 1)


func show_batch(ids: PackedInt32Array, builder: RoadMeshBuilder) -> void:
	_outline.clear_surfaces()
	if ids.size() < 2:
		return
	for id in ids:
		var curve := builder.get_edge_curve(id)
		if curve == null or curve.points.size() < 2:
			continue
		_outline.surface_begin(Mesh.PRIMITIVE_LINE_STRIP, _material)
		for point in curve.points:
			_outline.surface_add_vertex(point + Vector3.UP * 0.2)
		_outline.surface_end()


func _start_shape() -> void:
	previewing = true
	_outline.clear_surfaces()


func preview_curve(curve: CurveSample, target: Vector3, at_a: bool) -> void:
	var start := curve.p0 + Vector3.UP * curve.points[0].y
	var end := curve.p3 + Vector3.UP * curve.points[-1].y
	var a := target if at_a else curve.ctrl_a + Vector3.UP * curve.points[0].y
	var b := curve.ctrl_b + Vector3.UP * curve.points[-1].y if at_a else target
	_start_shape()
	var index := PARAMETER_HANDLE_COUNT if at_a else PARAMETER_HANDLE_COUNT + 1
	_handle_anchors[index] = target + Vector3.UP * (CURVE_HANDLE_LIFT + (curve.points[0].y if at_a else curve.points[-1].y))
	_proj_dirty = true
	_hovered = index if _active < 0 else _active
	_project_handles(get_viewport().get_camera_3d())
	_handle_canvas.queue_redraw()
	_outline.surface_begin(Mesh.PRIMITIVE_LINE_STRIP, _material)
	_outline.surface_add_vertex(a)
	for i in 33:
		_outline.surface_add_vertex(start.bezier_interpolate(a, b, end, i / 32.0))
	_outline.surface_add_vertex(b)
	_outline.surface_end()


func preview_arm(center: Vector3, side: Vector3, width: float, slide: float) -> void:
	_start_shape()
	_outline.surface_begin(Mesh.PRIMITIVE_LINES, _material)
	_outline.surface_add_vertex(center - side * width * 0.5)
	_outline.surface_add_vertex(center + side * width * 0.5)
	_outline.surface_end()


func preview_node(_graph: RoadGraph, _member: int, _target: Vector3, _whole: bool) -> void:
	_start_shape()
