extends RefCounted

static var _material: StandardMaterial3D

# Overrides use "edge:floor" keys, both zero-based, with "solid" or "window" values.
# Edge indices refer to the original footprint order. Invalid entries remain in the record.
static func invalid_overrides(record: Dictionary) -> PackedStringArray:
	var invalid := PackedStringArray()
	var points: PackedVector2Array = record.get("footprint", PackedVector2Array())
	var floors: int = maxi(1, int(record.get("floors", 1)))
	var overrides: Dictionary = record.get("overrides", {})
	for key in overrides:
		var parts := str(key).split(":")
		if parts.size() != 2 or not parts[0].is_valid_int() or not parts[1].is_valid_int():
			invalid.append(str(key))
			continue
		var edge := int(parts[0])
		var floor_index := int(parts[1])
		if edge < 0 or edge >= points.size() or floor_index < 0 or floor_index >= floors or overrides[key] not in ["solid", "window"]:
			invalid.append(str(key))
	return invalid


static func build(record: Dictionary) -> ArrayMesh:
	var mesh := ArrayMesh.new()
	var points: PackedVector2Array = record.get("footprint", PackedVector2Array())
	if points.size() < 3:
		return mesh
	var triangles := Geometry2D.triangulate_polygon(points)
	if triangles.is_empty():
		return mesh
	var floors: int = maxi(1, int(record.get("floors", 1)))
	var floor_height: float = maxf(1.0, float(record.get("floor_height", 3.0)))
	var height := floors * floor_height
	var area := 0.0
	for i in points.size():
		area += points[i].cross(points[(i + 1) % points.size()])
	var entrance: Vector2 = record.get("entrance", points[0])
	var entrance_edge := -1
	var best_distance := INF
	for i in points.size():
		var closest := Geometry2D.get_closest_point_to_segment(entrance, points[i], points[(i + 1) % points.size()])
		var distance := closest.distance_squared_to(entrance)
		if distance < best_distance:
			best_distance = distance
			entrance_edge = i
	var warm := str(record.get("facade", "warm")) != "cool"
	var wall := Color("#c6ab90") if warm else Color("#94a8b6")
	var trim := wall.darkened(0.26)
	var glass := Color("#344e60")
	var door := Color("#624b39")
	var roof_color := Color("#666566") if warm else Color("#536470")
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	var overrides: Dictionary = record.get("overrides", {})
	for edge in points.size():
		var a := points[edge]
		var b := points[(edge + 1) % points.size()]
		var length := a.distance_to(b)
		if length < 0.001:
			continue
		var direction := (b - a) / length
		var outward := Vector2(direction.y, -direction.x) if area > 0.0 else Vector2(-direction.y, direction.x)
		var normal := Vector3(outward.x, 0, outward.y)
		for floor_index in floors:
			var low := floor_index * floor_height
			_quad(st, _point(a, low), _point(b, low), _point(b, low + floor_height), _point(a, low + floor_height), normal, wall)
			# Thin horizontal bands visually separate stories.
			_panel(st, a, direction, outward, 0.0, length, low + floor_height - 0.12, low + floor_height, trim)
			if floor_index == 0:
				_panel(st, a, direction, outward, 0.0, length, 0.0, 0.22, trim)
			var mode: String = str(overrides.get("%d:%d" % [edge, floor_index], "window"))
			if mode != "solid" and length >= 2.0:
				var count := maxi(1, int(floor(length / 2.5)))
				for n in count:
					var center := length * (n + 0.5) / count
					var entrance_pos := clampf((entrance - a).dot(direction), 0.0, length)
					if floor_index == 0 and edge == entrance_edge and absf(center - entrance_pos) < 1.1:
						continue
					var half_width := minf(0.55, length / count * 0.3)
					var sill := low + floor_height * 0.32
					var lintel := low + floor_height * 0.78
					_panel(st, a, direction, outward, center - half_width, center + half_width, sill, lintel, glass)
					_panel(st, a, direction, outward, center - half_width - 0.08, center + half_width + 0.08, sill - 0.09, sill, trim)
					_panel(st, a, direction, outward, center - 0.03, center + 0.03, sill, lintel, trim, 0.032)
			if floor_index == 0 and edge == entrance_edge and length >= 1.0:
				var center := clampf((entrance - a).dot(direction), 0.45, length - 0.45)
				_panel(st, a, direction, outward, center - 0.4, center + 0.4, 0.0, minf(2.2, floor_height * 0.85), door, 0.04)
		if str(record.get("roof", "flat")) == "parapet":
			_quad(st, _point(a, height), _point(b, height), _point(b, height + 0.45), _point(a, height + 0.45), normal, trim)
			_quad(st, _point(a, height), _point(b, height), _point(b, height + 0.45), _point(a, height + 0.45), -normal, trim)
	for i in range(0, triangles.size(), 3):
		_triangle(st, _point(points[triangles[i]], height), _point(points[triangles[i + 1]], height), _point(points[triangles[i + 2]], height), Vector3.UP, roof_color)
	if _material == null:
		_material = StandardMaterial3D.new()
		_material.vertex_color_use_as_albedo = true
		_material.vertex_color_is_srgb = true
		_material.roughness = 0.85
	st.set_material(_material)
	st.commit(mesh)
	return mesh


static func _point(p: Vector2, y: float) -> Vector3:
	return Vector3(p.x, y, p.y)


static func _panel(st: SurfaceTool, start: Vector2, direction: Vector2, outward: Vector2, left: float, right: float, bottom: float, top: float, color: Color, offset := 0.012) -> void:
	var a := start + direction * left + outward * offset
	var b := start + direction * right + outward * offset
	_quad(st, _point(a, bottom), _point(b, bottom), _point(b, top), _point(a, top), Vector3(outward.x, 0, outward.y), color)


static func _quad(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, d: Vector3, normal: Vector3, color: Color) -> void:
	_triangle(st, a, b, c, normal, color)
	_triangle(st, a, c, d, normal, color)


static func _triangle(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, normal: Vector3, color: Color) -> void:
	# Godot's front faces wind clockwise when viewed from outside.
	if (b - a).cross(c - a).dot(normal) > 0.0:
		var temp := b
		b = c
		c = temp
	for vertex in [a, b, c]:
		st.set_normal(normal)
		st.set_color(color)
		st.add_vertex(vertex)
