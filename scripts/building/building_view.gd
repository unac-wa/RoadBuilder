extends Node3D

const Components = preload("res://scripts/building/building_mesh.gd")
const ACCENT := Color("#6adfd7")
const SELECTED := Color("#ffe196")
const OFFLINE := Color("#ff8754")
const PAVING := Color("#b8b5aa")
const PATH_Y := 0.025

var _instances := {}
var _paths := MeshInstance3D.new()
var _guides := MeshInstance3D.new()
var _draft := MeshInstance3D.new()
var _guide_material := StandardMaterial3D.new()


func _ready() -> void:
	_guide_material.vertex_color_use_as_albedo = true
	_guide_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	for layer: MeshInstance3D in [_paths, _guides, _draft]:
		layer.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(layer)
	_paths.material_override = StandardMaterial3D.new()
	_paths.material_override.albedo_color = PAVING
	_guides.material_override = _guide_material
	_draft.material_override = _guide_material


func sync(data: Dictionary, access: Dictionary, paths_changed := true) -> void:
	for id in _instances.keys():
		if not data.buildings.has(id):
			_instances[id].node.queue_free()
			_instances.erase(id)
	for row: Dictionary in data.buildings.values():
		if not _instances.has(row.id):
			var node := MeshInstance3D.new()
			node.name = "Building%d" % row.id
			add_child(node)
			_instances[row.id] = {"node": node, "record": {}}
		var item: Dictionary = _instances[row.id]
		if item.record != row:
			item.node.mesh = Components.build(row)
			item.record = row
	if not paths_changed:
		return
	var st := _surface()
	for walk: Dictionary in access.walks:
		_strip(st, walk.a, walk.b, PATH_Y, walk.width, PAVING)
	for link: Dictionary in access.links:
		var p: PackedVector2Array = link.corridor
		var y: float = link.path[-1].y
		_quad(st, _xyz(p[0], PATH_Y), _xyz(p[1], PATH_Y), _xyz(p[2], y), _xyz(p[3], y), PAVING)
	_paths.mesh = st.commit() if not access.walks.is_empty() or not access.links.is_empty() else null


func guides(data: Dictionary, access: Dictionary, selected: int, block_id: int, wall: int, preview_from := -1) -> void:
	var st := _surface()
	var drawn := false
	for block: Dictionary in data.blocks.values():
		var active: bool = block.id == block_id
		_outline(st, block.boundary, 0.11, 0.33 if active else 0.16, SELECTED if active else ACCENT)
		drawn = true
	for row: Dictionary in data.buildings.values():
		var roof: float = row.floors * row.floor_height + (0.5 if row.roof == "parapet" else 0.06)
		var points: PackedVector2Array = row.footprint
		if row.id == selected or (preview_from >= 0 and row.id >= preview_from):
			_outline(st, points, roof, 0.2, SELECTED if row.id == selected else ACCENT)
			drawn = true
		if row.id == selected:
			_strip(st, points[wall], points[(wall + 1) % points.size()], roof + 0.04, 0.55, OFFLINE)
		if not access.connected.has(row.id):
			var p: Vector2 = row.entrance
			_strip(st, p - Vector2(0.85, 0), p + Vector2(0.85, 0), roof + 0.08, 1.0, OFFLINE)
			drawn = true
	_guides.mesh = st.commit() if drawn else null


func draft(points: PackedVector2Array, cursor: Vector2, template: bool) -> void:
	if points.is_empty():
		_draft.mesh = null
		return
	var st := _surface()
	for i in points.size():
		var p := points[i]
		if i > 0:
			_strip(st, points[i - 1], p, 0.16, 0.23, ACCENT)
		_strip(st, p - Vector2(0.45, 0), p + Vector2(0.45, 0), 0.18, 0.9, SELECTED if i == 0 else ACCENT)
	if template:
		_strip(st, points[-1], points[0], 0.16, 0.23, ACCENT)
		var door := points[0].lerp(points[1], 0.5)
		_strip(st, door, door + points[3].direction_to(points[0]) * 2.0, 0.2, 1.4, SELECTED)
	elif cursor.is_finite():
		_strip(st, points[-1], cursor, 0.16, 0.18, SELECTED)
		if points.size() >= 2:
			_strip(st, cursor, points[0], 0.16, 0.1, ACCENT)
	_draft.mesh = st.commit()


func hide_guides() -> void:
	_guides.mesh = null
	_draft.mesh = null


# Test the ray against the extruded polygon, including visible upper floors.
func pick(origin: Vector3, direction: Vector3) -> int:
	var best := INF
	var id := -1
	for key in _instances:
		var item: Dictionary = _instances[key]
		if item.node.mesh.get_aabb().intersects_ray(origin, direction) == null:
			continue
		var row: Dictionary = item.record
		var points: PackedVector2Array = row.footprint
		var roof: float = row.floors * row.floor_height
		if direction.y < 0.0:
			var t := (roof - origin.y) / direction.y
			var hit := origin + t * direction
			if t >= 0.0 and t < best and Geometry2D.is_point_in_polygon(Vector2(hit.x, hit.z), points):
				best = t
				id = key
		for i in points.size():
			var a := _xyz(points[i], 0.0)
			var ab := _xyz(points[(i + 1) % points.size()], 0.0) - a
			var normal := ab.cross(Vector3.UP)
			var dot := normal.dot(direction)
			if is_zero_approx(dot):
				continue
			var t := normal.dot(a - origin) / dot
			if t < 0.0 or t >= best:
				continue
			var local := origin + direction * t - a
			var along := local.dot(ab)
			if local.y >= 0.0 and local.y <= roof and along >= 0.0 and along <= ab.length_squared():
				best = t
				id = key
	return id


static func _surface() -> SurfaceTool:
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	return st


static func _xyz(point: Vector2, height: float) -> Vector3:
	return Vector3(point.x, height, point.y)


static func _outline(st: SurfaceTool, points: PackedVector2Array, y: float, width: float, color: Color) -> void:
	for i in points.size():
		_strip(st, points[i], points[(i + 1) % points.size()], y, width, color)


static func _strip(st: SurfaceTool, a: Vector2, b: Vector2, y: float, width: float, color: Color) -> void:
	if a.is_equal_approx(b):
		return
	var side := a.direction_to(b).orthogonal() * width * 0.5
	_quad(st, _xyz(a - side, y), _xyz(a + side, y), _xyz(b + side, y), _xyz(b - side, y), color)


static func _quad(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, d: Vector3, color: Color) -> void:
	st.set_color(color)
	var normal := (c - a).cross(b - a).normalized()
	st.set_normal(normal if normal.y > 0.0 else -normal)
	if normal.y < 0.0:
		var swap := b
		b = d
		d = swap
	for vertex in [a, b, c, a, c, d]:
		st.add_vertex(vertex)
