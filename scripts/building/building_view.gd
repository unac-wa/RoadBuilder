extends Node3D

const Components = preload("res://scripts/building/building_mesh.gd")
const Plan = preload("res://scripts/building/building_plan.gd")
const Garden = preload("res://scripts/building/community_garden.gd")
const Frontage = preload("res://scripts/building/community_frontage.gd")
const ACCENT := Color("#6adfd7")
const SELECTED := Color("#ffe196")
const OFFLINE := Color("#ff8754")
const PATH_Y := MeshContext.ROAD_Y

var _instances := {}
var _gardens := Node3D.new()
var _paths := MeshInstance3D.new()
var _guides := MeshInstance3D.new()
var _draft := MeshInstance3D.new()
var _guide_material := StandardMaterial3D.new()


func _ready() -> void:
	add_child(_gardens)
	_guide_material.vertex_color_use_as_albedo = true
	_guide_material.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	for layer: MeshInstance3D in [_paths, _guides, _draft]:
		layer.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		add_child(layer)
	_guides.material_override = _guide_material
	_draft.material_override = _guide_material


func sync(data: Dictionary, access: Dictionary, paths_changed := true, roads: Dictionary = {}, preview: Dictionary = {}) -> void:
	for id in _instances.keys():
		if not data.buildings.has(id):
			_instances[id].node.queue_free()
			_instances.erase(id)
	for row: Dictionary in data.buildings.values():
		if not _instances.has(row.id):
			var node := MeshInstance3D.new()
			node.name = "Building%d" % row.id
			add_child(node)
			_instances[row.id] = {"node": node, "signature": []}
		var item: Dictionary = _instances[row.id]
		var signature := _signature(row)
		if item.signature != signature:
			item.node.mesh = Components.build(row)
			item.triangles = null
			item.signature = signature
	if not paths_changed:
		return
	var preview_lines: Array = preview.get("lines", [])
	var preview_width: float = preview.get("width", Plan.DEFAULT_SETTINGS.path_width)
	_refresh_gardens(data, access, roads, preview_lines, preview_width)
	# Only access links and uncommitted preview walks are drawn here; committed
	# walkways are main-program sidewalk road edges.
	var surface := SurfaceBuilder.new(SurfaceBuilder.SIDEWALK_UV_SCALE)
	for line: PackedVector2Array in preview_lines:
		for index in range(1, line.size()):
			var start := line[index - 1]
			var end := line[index]
			if start.is_equal_approx(end):
				continue
			var side := start.direction_to(end).orthogonal() * preview_width * 0.5
			surface.add_quad(_xyz(start - side, PATH_Y), _xyz(start + side, PATH_Y),
				_xyz(end + side, PATH_Y), _xyz(end - side, PATH_Y), Vector3.UP)
	for link: Dictionary in access.links:
		var p: PackedVector2Array = link.corridor
		var vertices := PackedVector3Array([_xyz(p[0], PATH_Y), _xyz(p[1], PATH_Y)])
		vertices.append_array(link.rim)
		var indices := Geometry2D.triangulate_polygon(p)
		for i in range(0, indices.size(), 3):
			var a := vertices[indices[i]]
			var b := vertices[indices[i + 1]]
			var c := vertices[indices[i + 2]]
			var normal := (c - a).cross(b - a).normalized()
			surface.add_tri(a, b, c, normal if normal.y > 0.0 else -normal)
	_paths.mesh = surface.build(ProceduralTextures.sidewalk_material()) if not surface.is_empty() else null


static func _signature(row: Dictionary) -> Array:
	return [row.get("footprint"), row.get("entrance"), row.get("floors", 1), row.get("floor_height", 3.0),
		row.get("roof", ""), row.get("facade", "warm"), row.get("profile", ""), row.get("units", 1),
		row.get("overrides", {})]


func _refresh_gardens(data: Dictionary, access: Dictionary, roads: Dictionary, preview_lines: Array, preview_width: float) -> void:
	for garden in _gardens.get_children():
		garden.queue_free()
	var blocks: Array = data.blocks.values().filter(func(b: Dictionary) -> bool: return b.settings.has("profile"))
	if blocks.is_empty():
		return
	var obstacles: Array = []
	for row: Dictionary in data.buildings.values():
		obstacles.append(row.footprint)
	for link: Dictionary in access.links:
		obstacles.append(link.corridor)
	obstacles.append_array(roads.get("obstacles", []))
	var bounds := Plan._bounds_for(obstacles)
	for block: Dictionary in blocks:
		var box := Plan.Roads._bounds(block.boundary)
		var nearby: Array = []
		for i in bounds.size():
			if bounds[i].intersects(box, true):
				nearby.append(obstacles[i])
		var entries: Array = []
		for link: Dictionary in access.links:
			if link.get("kind", "entry") != "entry":
				continue
			if data.buildings[link.users[0]].block_id == block.id:
				entries.append(link)
		var paths: Array = Plan.Roads.block_paths(roads, block.get("sidewalk_edges", []), block.settings.path_width)
		if paths.is_empty() and not preview_lines.is_empty():
			paths = preview_lines
		var frontage := Frontage.build(block, nearby, entries)
		var garden := Garden.build(block, nearby, paths)
		garden.add_child(frontage)
		_gardens.add_child(garden)


func guides(data: Dictionary, access: Dictionary, selected: int, block_id: int, wall: int,
		preview_from := -1) -> void:
	var st := _surface()
	var drawn := false
	for block: Dictionary in data.blocks.values():
		var active: bool = block.id == block_id
		_outline(st, block.boundary, 0.11, 0.33 if active else 0.16, SELECTED if active else ACCENT)
		drawn = true
	for row: Dictionary in data.buildings.values():
		var roof: float = row.floors * row.floor_height + Components.roof_extension(row) + 0.06
		var points: PackedVector2Array = row.footprint
		if row.id == selected or (preview_from >= 0 and row.id >= preview_from):
			_outline(st, points, roof, 0.2, SELECTED if row.id == selected else ACCENT)
			drawn = true
		if row.id == selected:
			_strip(st, points[wall], points[(wall + 1) % points.size()], roof + 0.04, 0.55, OFFLINE)
		if row.id == selected or not access.connected.has(row.id):
			var p: Vector2 = row.entrance
			var marker := ACCENT if access.connected.has(row.id) else OFFLINE
			_strip(st, p - Vector2(0.85, 0), p + Vector2(0.85, 0), roof + 0.08, 1.0, marker)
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


# Generate the picking mesh lazily so untouched towers need no extra BVH.
func pick(origin: Vector3, direction: Vector3) -> int:
	var best := INF
	var id := -1
	for key in _instances:
		var item: Dictionary = _instances[key]
		if item.node.mesh.get_aabb().intersects_ray(origin, direction) == null:
			continue
		if item.triangles == null:
			item.triangles = item.node.mesh.generate_triangle_mesh()
		var hit: Dictionary = item.triangles.intersect_ray(origin, direction)
		if not hit.is_empty():
			var distance := origin.distance_squared_to(hit.position)
			if distance < best:
				best = distance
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
