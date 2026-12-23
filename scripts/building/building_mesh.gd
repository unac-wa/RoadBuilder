extends RefCounted

const PARAPET_HEIGHT := 0.45
const HIP_HEIGHT := 2.4
const RESIDENTIAL_PROFILES := ["garden", "tower", "chinese"]
const GLASS := Color("#4a6170")
const RAIL_GLASS := Color("#758e9c")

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
	var bounds := _rectangular_bounds(points)
	var profile := str(record.get("profile", ""))
	var roof := _roof_style(record, bounds)
	var warm := str(record.get("facade", "warm")) != "cool"
	var st := SurfaceTool.new()
	st.begin(Mesh.PRIMITIVE_TRIANGLES)
	if profile in RESIDENTIAL_PROFILES and bounds.has_area():
		var palette := ResidentialPalette.new(profile, warm)
		var units := clampi(int(record.get("units", 1)), 1, maxi(1, int(bounds.size.x / 5.0)))
		for edge in points.size():
			var face := WallFace.new(st, points[edge], points[(edge + 1) % points.size()], area > 0.0)
			var door_center := -1.0
			if edge == entrance_edge:
				door_center = (entrance - points[edge]).dot(face.direction)
			_residential_wall(face, edge, door_center, record, floors, floor_height, units, palette)
		if roof == "hip":
			_hip_roof(st, bounds, height, palette.roof, palette.trim)
		else:
			_roof_deck(st, points, triangles, height, palette.roof)
			if roof == "parapet":
				_parapet(st, bounds, height, palette)
		st.index()
	else:
		_legacy_walls(st, record, points, area, entrance, entrance_edge, floors, floor_height, roof, warm)
		var roof_color := Color("#666566") if warm else Color("#536470")
		if roof == "hip":
			_hip_roof(st, bounds, height, roof_color, roof_color.lightened(0.15))
		else:
			_roof_deck(st, points, triangles, height, roof_color)
	if _material == null:
		_material = StandardMaterial3D.new()
		_material.vertex_color_use_as_albedo = true
		_material.vertex_color_is_srgb = true
		_material.roughness = 0.85
	st.set_material(_material)
	st.commit(mesh)
	return mesh


static func roof_extension(record: Dictionary) -> float:
	var points: PackedVector2Array = record.get("footprint", PackedVector2Array())
	match _roof_style(record, _rectangular_bounds(points)):
		"hip": return HIP_HEIGHT
		"parapet": return PARAPET_HEIGHT
	return 0.0


static func _roof_style(record: Dictionary, bounds: Rect2) -> String:
	var roof := str(record.get("roof", "hip" if record.get("profile") == "chinese" else "flat"))
	if roof == "hip" and not bounds.has_area():
		return "flat"
	return roof


static func _rectangular_bounds(points: PackedVector2Array) -> Rect2:
	if points.size() != 4:
		return Rect2()
	var bounds := Rect2(points[0], Vector2.ZERO)
	for i in points.size():
		var side := points[(i + 1) % points.size()] - points[i]
		if is_zero_approx(side.x) == is_zero_approx(side.y):
			return Rect2()
		bounds = bounds.expand(points[i])
	return bounds if minf(bounds.size.x, bounds.size.y) >= 1.0 else Rect2()


static func _legacy_walls(st: SurfaceTool, record: Dictionary, points: PackedVector2Array, area: float,
		entrance: Vector2, entrance_edge: int, floors: int, floor_height: float, roof: String, warm: bool) -> void:
	var height := floors * floor_height
	var wall := Color("#c6ab90") if warm else Color("#94a8b6")
	var trim := wall.darkened(0.26)
	var glass := Color("#344e60")
	var door := Color("#624b39")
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
			WallFace.quad(st, _point(a, low), _point(b, low), _point(b, low + floor_height), _point(a, low + floor_height), normal, wall)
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
		if roof == "parapet":
			WallFace.quad(st, _point(a, height), _point(b, height), _point(b, height + PARAPET_HEIGHT), _point(a, height + PARAPET_HEIGHT), normal, trim)
			WallFace.quad(st, _point(a, height), _point(b, height), _point(b, height + PARAPET_HEIGHT), _point(a, height + PARAPET_HEIGHT), -normal, trim)


static func _roof_deck(st: SurfaceTool, points: PackedVector2Array, triangles: PackedInt32Array, height: float, color: Color) -> void:
	for i in range(0, triangles.size(), 3):
		WallFace.triangle(st, _point(points[triangles[i]], height), _point(points[triangles[i + 1]], height), _point(points[triangles[i + 2]], height), Vector3.UP, color)


static func _residential_wall(face: WallFace, edge: int, door_center: float, record: Dictionary,
		floors: int, story: float, units: int, palette: ResidentialPalette) -> void:
	# World +Z is south. Reversing the saved footprint does not change facade orientation.
	var long_side := absf(face.outward.y) > 0.5
	var south := face.outward.y > 0.5
	var module_width := face.length / units
	var base_floors := mini(2 if palette.tower else 1, floors - 1)
	var height := floors * story
	var portal_width := minf(3.35, face.length * 0.8)
	if door_center >= 0.0:
		door_center = clampf(door_center, portal_width * 0.5, face.length - portal_width * 0.5)
	var overrides: Dictionary = record.get("overrides", {})
	for floor_index in floors:
		var low := floor_index * story
		var wall_color := palette.wall
		if floor_index < base_floors or floors == 1:
			wall_color = palette.base
		elif floor_index == floors - 1:
			wall_color = palette.crown
		face.panel(Rect2(0, low, face.length, story), 0.0, wall_color)
		var ground_entry := door_center if floor_index == 0 else -1.0
		var solid: bool = overrides.get("%d:%d" % [edge, floor_index], "window") == "solid"
		if solid:
			continue
		if long_side:
			for unit in units:
				_residential_unit(face, unit * module_width, module_width, low, story, south, ground_entry, portal_width, palette)
		else:
			# Gable walls carry fewer openings than the living-room elevations.
			var middle := face.length * 0.5
			if not _at_portal(middle, 1.05, ground_entry, portal_width) and face.length >= 3.0:
				_window(face, _opening(middle, 1.60, low + story * 0.34, low + story * 0.79), 0.014, palette.frame)
	face.project(Rect2(0.02, 0, face.length - 0.04, minf(0.24, story * 0.12)), 0.0, 0.06, palette.base.darkened(0.18))
	if base_floors > 0:
		face.project(Rect2(0.02, base_floors * story - 0.22, face.length - 0.04, 0.22), 0.0, 0.18, palette.trim)
	if floors >= 3:
		face.panel(Rect2(0.02, height - story - 0.13, face.length - 0.04, 0.13), 0.022, palette.trim)
	face.project(Rect2(0.02, height - 0.20, face.length - 0.04, 0.20), 0.0, 0.28, palette.trim)
	if door_center >= 0.0:
		_portal(face, door_center, portal_width, story, palette)


static func _residential_unit(face: WallFace, left: float, width: float, low: float, story: float,
		south: bool, door_center: float, portal_width: float, palette: ResidentialPalette) -> void:
	var center := left + width * 0.5
	if not _at_portal(center, 0.36, door_center, portal_width):
		# The stair/core axis separates the two dwellings in each entrance bay.
		var core_width := minf(0.96 if palette.tower else 0.58, width * 0.09)
		face.panel(_opening(center, core_width, low, low + story), 0.012, palette.accent)
		if not south:
			_window(face, _opening(center, core_width * 0.65, low + story * 0.27, low + story * 0.79), 0.021, palette.frame)
	for side: float in [-1.0, 1.0]:
		var living := center + side * width * 0.145
		var room := center + side * width * 0.373
		var living_width := minf(3.8, width * 0.245)
		var room_width := minf(2.05, width * 0.175)
		if not _at_portal(living, living_width * 0.5, door_center, portal_width):
			if south and low > 0.0 and width >= 8.0:
				_balcony(face, living, living_width, low, story, palette)
			else:
				_window(face, _opening(living, minf(living_width, 2.55), low + story * 0.30, low + story * 0.82), 0.016, palette.frame)
		if not _at_portal(room, room_width * 0.5, door_center, portal_width):
			var glazing := _opening(room, room_width, low + story * 0.30, low + story * 0.82)
			if south and low > 0.0 and not palette.tower and width >= 8.0:
				# The projecting plaster head and sill wrap the bay glazing.
				var surround := glazing.grow(0.12)
				face.project(surround, 0.0, 0.48, palette.trim)
				_window(face, glazing, 0.488, palette.frame)
			else:
				_window(face, glazing, 0.016, palette.frame)


static func _window(face: WallFace, opening: Rect2, depth: float, frame: Color) -> void:
	var inset := minf(0.065, opening.size.x * 0.12)
	face.panel(opening, depth, frame)
	face.panel(opening.grow(-inset), depth + 0.006, GLASS)
	if opening.size.x > 1.1:
		face.panel(_opening(opening.get_center().x, 0.06, opening.position.y, opening.end.y), depth + 0.012, frame)


static func _balcony(face: WallFace, center: float, width: float, low: float, story: float, palette: ResidentialPalette) -> void:
	const DEPTH := 1.45
	var deck_top := low + story * 0.06
	var rail_top := deck_top + minf(1.20, story * 0.46)
	_window(face, _opening(center, width * 0.85, deck_top, low + story * 0.81), 0.016, palette.frame)
	face.project(_opening(center, width, low, deck_top), 0.0, DEPTH, palette.trim)
	var rail := _opening(center, width - 0.08, deck_top, rail_top)
	face.panel(rail, DEPTH - 0.06, RAIL_GLASS)
	face.panel(rail, DEPTH - 0.061, RAIL_GLASS, -face.normal)
	face.panel(_opening(center, rail.size.x, rail_top - 0.055, rail_top), DEPTH - 0.054, palette.frame)
	face.panel(_opening(center, 0.055, deck_top, rail_top), DEPTH - 0.053, palette.frame)
	var outer := face.direction_3d
	for edge in [rail.position.x, rail.end.x]:
		var sign := -1.0 if edge == rail.position.x else 1.0
		var a := face.point(edge, deck_top, 0.02)
		var b := face.point(edge, deck_top, DEPTH - 0.06)
		var c := face.point(edge, rail_top, DEPTH - 0.06)
		var d := face.point(edge, rail_top, 0.02)
		WallFace.quad(face.surface, a, b, c, d, outer * sign, RAIL_GLASS)
		WallFace.quad(face.surface, a, b, c, d, -outer * sign, RAIL_GLASS)


static func _portal(face: WallFace, center: float, width: float, story: float, palette: ResidentialPalette) -> void:
	var top := minf(story * 0.97, 3.08)
	var pier := width * 0.16
	var half := width * 0.5
	face.project(_opening(center, width, 0.0, top), 0.0, 0.10, palette.accent)
	for side: float in [-1.0, 1.0]:
		var pier_center := center + side * (half - pier * 0.5)
		face.project(_opening(pier_center, pier, 0.0, top - 0.15), 0.10, 0.33, palette.trim)
	_window(face, _opening(center, width - 2.65 * pier, 0.015, top - minf(0.31, top * 0.23)), 0.118, palette.frame)
	face.project(_opening(center, width, top - 0.15, top), 0.10, 1.00, palette.trim)


static func _at_portal(center: float, half_width: float, entrance: float, portal_width: float) -> bool:
	return entrance >= 0.0 and absf(center - entrance) < half_width + portal_width * 0.5 + 0.10


static func _opening(center: float, width: float, bottom: float, top: float) -> Rect2:
	return Rect2(center - width * 0.5, bottom, width, top - bottom)


static func _rectangle(bounds: Rect2) -> PackedVector2Array:
	return PackedVector2Array([bounds.position, Vector2(bounds.end.x, bounds.position.y),
		bounds.end, Vector2(bounds.position.x, bounds.end.y)])


static func _parapet(st: SurfaceTool, bounds: Rect2, height: float, palette: ResidentialPalette) -> void:
	var outer := _rectangle(bounds)
	var inner := _rectangle(bounds.grow(-0.16))
	var top := height + PARAPET_HEIGHT
	for i in 4:
		var next := (i + 1) % 4
		var direction := outer[i].direction_to(outer[next])
		var normal := Vector3(direction.y, 0, -direction.x)
		WallFace.quad(st, _point(outer[i], height), _point(outer[next], height), _point(outer[next], top), _point(outer[i], top), normal, palette.base)
		WallFace.quad(st, _point(inner[i], height), _point(inner[next], height), _point(inner[next], top), _point(inner[i], top), -normal, palette.base)
		WallFace.quad(st, _point(outer[i], top), _point(outer[next], top), _point(inner[next], top), _point(inner[i], top), Vector3.UP, palette.trim)


static func _hip_roof(st: SurfaceTool, bounds: Rect2, height: float, roof_color: Color, fascia: Color) -> void:
	var cornice := _rectangle(bounds)
	var eaves := _rectangle(bounds.grow(0.42))
	var ridge_inset := minf(bounds.size.y * 0.40, bounds.size.x * 0.27)
	var west := Vector2(bounds.position.x + ridge_inset, bounds.get_center().y)
	var east := Vector2(bounds.end.x - ridge_inset, bounds.get_center().y)
	var ridge := PackedVector2Array([west, east, east, west])
	for i in 4:
		var next := (i + 1) % 4
		var a := _point(eaves[i], height)
		var b := _point(eaves[next], height)
		var c := _point(ridge[next], height + HIP_HEIGHT)
		var d := _point(ridge[i], height + HIP_HEIGHT)
		var shoulder_a := a.lerp(d, 0.24)
		var shoulder_b := b.lerp(c, 0.24)
		# A shallower lower course gives the roof a pronounced eave without increasing the ridge height.
		shoulder_a.y = height + HIP_HEIGHT * 0.16
		shoulder_b.y = shoulder_a.y
		_roof_face(st, a, b, shoulder_b, shoulder_a, roof_color.darkened(0.14))
		_roof_face(st, shoulder_a, shoulder_b, c, d, roof_color if i % 2 == 0 else roof_color.darkened(0.08))
		var outward := eaves[i].direction_to(eaves[next])
		var underside := height - 0.12
		WallFace.quad(st, _point(eaves[i], underside), _point(eaves[next], underside), b, a, Vector3(outward.y, 0, -outward.x), fascia)
		WallFace.quad(st, _point(eaves[i], underside), _point(eaves[next], underside), _point(cornice[next], underside),
			_point(cornice[i], underside), Vector3.DOWN, fascia)


static func _roof_face(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, d: Vector3, color: Color) -> void:
	var normal := (c - a).cross(b - a).normalized()
	if normal.y < 0.0:
		normal = -normal
	WallFace.triangle(st, a, b, c, normal, color)
	if not c.is_equal_approx(d):
		WallFace.triangle(st, a, c, d, normal, color)


class ResidentialPalette:
	var wall: Color
	var base: Color
	var crown: Color
	var accent: Color
	var trim: Color
	var frame: Color
	var roof: Color
	var tower: bool

	func _init(profile: String, warm: bool) -> void:
		tower = profile == "tower"
		match profile:
			"chinese":
				wall = Color("#e7dfd1") if warm else Color("#dce1e3")
				base = Color("#77716b") if warm else Color("#6d777d")
				trim = Color("#b9a88f") if warm else Color("#a7aeb0")
				accent = Color("#8c6d54") if warm else Color("#697a83")
				frame = Color("#4b3830") if warm else Color("#333e45")
			"tower":
				wall = Color("#c7b5a2") if warm else Color("#bdc8ce")
				base = Color("#71665e") if warm else Color("#636d77")
				trim = Color("#a39587") if warm else Color("#8e9da6")
				accent = Color("#827269") if warm else Color("#748894")
				frame = Color("#423c38") if warm else Color("#303c46")
			_:
				wall = Color("#dbcab7") if warm else Color("#c4d0d5")
				base = Color("#93816f") if warm else Color("#75858d")
				trim = Color("#c4af96") if warm else Color("#9aadb4")
				accent = Color("#a58b72") if warm else Color("#7d919b")
				frame = Color("#504441") if warm else Color("#354650")
		crown = wall.lightened(0.23)
		roof = Color("#424349") if warm else Color("#47555e")


class WallFace:
	var surface: SurfaceTool
	var start: Vector2
	var direction: Vector2
	var direction_3d: Vector3
	var outward: Vector2
	var normal: Vector3
	var length: float

	func _init(st: SurfaceTool, a: Vector2, b: Vector2, positive_winding: bool) -> void:
		surface = st
		start = a
		length = a.distance_to(b)
		direction = (b - a) / length
		direction_3d = Vector3(direction.x, 0, direction.y)
		outward = Vector2(direction.y, -direction.x) if positive_winding else Vector2(-direction.y, direction.x)
		normal = Vector3(outward.x, 0, outward.y)

	func point(along: float, y: float, depth: float) -> Vector3:
		var base := start + direction * along + outward * depth
		return Vector3(base.x, y, base.y)

	func panel(rect: Rect2, depth: float, color: Color, facing := Vector3.ZERO) -> void:
		WallFace.quad(surface, point(rect.position.x, rect.position.y, depth), point(rect.end.x, rect.position.y, depth),
			point(rect.end.x, rect.end.y, depth), point(rect.position.x, rect.end.y, depth),
			normal if facing == Vector3.ZERO else facing, color)

	func project(rect: Rect2, near: float, far: float, color: Color) -> void:
		var a := point(rect.position.x, rect.position.y, near)
		var b := point(rect.end.x, rect.position.y, near)
		var c := point(rect.end.x, rect.end.y, near)
		var d := point(rect.position.x, rect.end.y, near)
		var delta := normal * (far - near)
		WallFace.quad(surface, a + delta, b + delta, c + delta, d + delta, normal, color)
		WallFace.quad(surface, a, b, b + delta, a + delta, Vector3.DOWN, color)
		WallFace.quad(surface, b, c, c + delta, b + delta, direction_3d, color)
		WallFace.quad(surface, c, d, d + delta, c + delta, Vector3.UP, color)
		WallFace.quad(surface, d, a, a + delta, d + delta, -direction_3d, color)


	static func quad(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, d: Vector3, normal: Vector3, color: Color) -> void:
		st.set_normal(normal)
		st.set_color(color)
		# Godot's front faces wind clockwise when viewed from outside.
		if (b - a).cross(c - a).dot(normal) > 0.0:
			st.add_vertex(a)
			st.add_vertex(c)
			st.add_vertex(b)
		else:
			st.add_vertex(a)
			st.add_vertex(b)
			st.add_vertex(c)
		if (c - a).cross(d - a).dot(normal) > 0.0:
			st.add_vertex(a)
			st.add_vertex(d)
			st.add_vertex(c)
		else:
			st.add_vertex(a)
			st.add_vertex(c)
			st.add_vertex(d)


	static func triangle(st: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, normal: Vector3, color: Color) -> void:
		st.set_normal(normal)
		st.set_color(color)
		if (b - a).cross(c - a).dot(normal) > 0.0:
			st.add_vertex(a)
			st.add_vertex(c)
			st.add_vertex(b)
		else:
			st.add_vertex(a)
			st.add_vertex(b)
			st.add_vertex(c)


static func _point(p: Vector2, y: float) -> Vector3:
	return Vector3(p.x, y, p.y)


static func _panel(st: SurfaceTool, start: Vector2, direction: Vector2, outward: Vector2, left: float, right: float, bottom: float, top: float, color: Color, offset := 0.012) -> void:
	var a := start + direction * left + outward * offset
	var b := start + direction * right + outward * offset
	WallFace.quad(st, _point(a, bottom), _point(b, bottom), _point(b, top), _point(a, top), Vector3(outward.x, 0, outward.y), color)
