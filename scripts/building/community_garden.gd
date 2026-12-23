extends RefCounted

const Layout = preload("res://scripts/building/building_layout.gd")
const Factory = preload("res://scripts/mesh/props/prop_mesh_factory.gd")
const MAX_PLANTS := 360
# Largest planting pocket has a 4 m radius. Bucket potential blockers once
# and keep the polygon test for exact clearance at the boundary.
const MAX_RADIUS := 4.0
const CELL := 8.0
static var _grass: ShaderMaterial


static func build(block: Dictionary, obstacles: Array, paths: Array = []) -> Node3D:
	var root := Node3D.new()
	root.name = "CommunityGarden"
	var boundary: PackedVector2Array = block.get("boundary", PackedVector2Array())
	if boundary.size() < 3:
		return root
	var settings: Dictionary = block.get("settings", {})
	var rng := RandomNumberGenerator.new()
	rng.seed = int(settings.get("seed", 1)) + 17123
	var profile: String = settings.get("profile", "garden")
	var lo := boundary[0]
	var hi := boundary[0]
	for p in boundary:
		lo = lo.min(p)
		hi = hi.max(p)
	var center := (lo + hi) * 0.5
	var trees: Array[Transform3D] = []
	var shrubs: Array[Transform3D] = []
	var lawns: Array[Transform3D] = []
	var flowers: Array[Transform3D] = []
	var occupied: Array[Vector3] = []
	var occupied_cells := {}
	var cells := {}
	var bounds: Array[Rect2] = []
	for polygon: PackedVector2Array in obstacles:
		if polygon.size() < 3:
			continue
		var box := Layout.Shape.new(polygon).bounds
		bounds.append(box)
		var entry := [polygon, box]
		var area := box.grow(MAX_RADIUS + 0.001)
		var first := Vector2i((area.position / CELL).floor())
		var last := Vector2i((area.end / CELL).floor())
		for cy in range(first.y, last.y + 1):
			for cx in range(first.x, last.x + 1):
				var key := Vector2i(cx, cy)
				if not cells.has(key):
					cells[key] = []
				cells[key].append(entry)
	_courts(root, block, bounds, paths)
	# Formal paired rows along the north-south central axis.
	var z := lo.y + 7.0
	var axis_rows := 0
	while z < hi.y - 4.0 and trees.size() < MAX_PLANTS and axis_rows < 500:
		for sign_side in [-1.0, 1.0]:
			var p := Vector2(center.x + sign_side * 5.0, z)
			_place_tree(p, boundary, cells, occupied, occupied_cells, trees, rng)
		z += 11.0
		axis_rows += 1
	# Tree rows follow the block's published sidewalk paths.
	var offset := maxf(float(settings.get("path_width", 2.0)) * 0.5 + 3.0, 4.0)
	for line: PackedVector2Array in paths:
		if trees.size() >= MAX_PLANTS:
			break
		if line.size() < 2:
			continue
		var last_tree := [Vector2.INF, Vector2.INF]
		for i in range(line.size() - 1):
			if trees.size() >= MAX_PLANTS:
				break
			var a: Vector2 = line[i]
			var b: Vector2 = line[i + 1]
			var length := a.distance_to(b)
			if length < 0.01:
				continue
			var normal := (b - a).normalized().orthogonal()
			var count := clampi(ceili(length / 12.0), 1, 80)
			for j in range(count):
				if trees.size() >= MAX_PLANTS:
					break
				for side_index in 2:
					if trees.size() >= MAX_PLANTS:
						break
					var side := -1.0 if side_index == 0 else 1.0
					var point := a.lerp(b, (j + 0.5) / maxf(count, 1)) + normal * side * offset
					# Occupied tree at last_tree blocks every candidate inside its own clearance.
					if last_tree[side_index] != Vector2.INF and point.distance_to(last_tree[side_index]) < 6.1:
						continue
					var before := trees.size()
					_place_tree(point, boundary, cells, occupied, occupied_cells, trees, rng)
					if trees.size() > before:
						last_tree[side_index] = point
	# Low planted strips follow paths where room remains between tree crowns.
	for line: PackedVector2Array in paths:
		if line.size() < 2:
			continue
		for i in range(line.size() - 1):
			var a: Vector2 = line[i]
			var b: Vector2 = line[i + 1]
			var length := a.distance_to(b)
			if length < 3.0:
				continue
			var direction := (b - a).normalized()
			for side in [-1.0, 1.0]:
				var p: Vector2 = a.lerp(b, 0.3) + direction.orthogonal() * side * (offset + 2.0)
				var half_length := minf(length * 0.2, 2.5)
				var radius := sqrt(half_length * half_length + 0.8 * 0.8)
				if not _clear(p, radius, boundary, cells, occupied, occupied_cells):
					continue
				_occupy(occupied, occupied_cells, p, radius)
				var basis := Basis(Vector3.UP, -direction.angle()) * Basis.from_scale(Vector3(half_length * 2.0, 0.025, 1.4))
				lawns.append(Transform3D(basis, Vector3(p.x, 0.015, p.y)))
				for k in range(3):
					var shrub_p: Vector2 = p + direction * (k - 1) * half_length * 0.65
					shrubs.append(Transform3D(Basis.from_scale(Vector3.ONE * 0.7), Vector3(shrub_p.x, 0.03, shrub_p.y)))
	# Repeated planted pockets give the open courts a legible rhythm from above.
	var step := 17.0 if profile == "tower" else 14.0
	var x := lo.x + step * 0.5
	var columns := 0
	while x < hi.x and columns < 80:
		z = lo.y + step * 0.5
		var rows := 0
		while z < hi.y and rows < 80 and occupied.size() < MAX_PLANTS:
			var p := Vector2(x + rng.randf_range(-2.0, 2.0), z + rng.randf_range(-2.0, 2.0))
			var radius := MAX_RADIUS if profile == "tower" else 3.5
			if _clear(p, radius, boundary, cells, occupied, occupied_cells):
				_occupy(occupied, occupied_cells, p, radius)
				lawns.append(Transform3D(Basis.from_scale(Vector3(radius * 1.65, 0.025, radius * 0.85)), Vector3(p.x, 0.015, p.y)))
				if rng.randf() < 0.22:
					flowers.append(Transform3D(Basis.from_scale(Vector3(radius * 0.75, 0.04, 0.55)), Vector3(p.x, 0.05, p.y)))
				else:
					for k in range(3):
						var shrub_p := p + Vector2((k - 1) * 1.0, rng.randf_range(-0.5, 0.5))
						var size := rng.randf_range(0.7, 1.1)
						shrubs.append(Transform3D(Basis.from_scale(Vector3.ONE * size), Vector3(shrub_p.x, 0.03, shrub_p.y)))
			z += step
			rows += 1
		x += step
		columns += 1
	# Existing street vegetation meshes share the foliage shader with road trees.
	_batch(root, "Trees", Factory.tree_mesh(1, 1), Color.WHITE, trees, Factory.tree_material(1, 1))
	var lawn := BoxMesh.new()
	_batch(root, "Lawns", lawn, Color("759c57"), lawns)
	var flower_mesh := BoxMesh.new()
	_batch(root, "Flowerbeds", flower_mesh, Color("ad7972") if profile == "chinese" else Color("c4a276"), flowers)
	_batch(root, "Shrubs", Factory.tree_mesh(3, 1), Color.WHITE, shrubs, Factory.tree_material(3, 1))
	return root


# Grow a planted court south from each horizontal promenade, stopping before
# the next row or path. Leave a border of bare ground along the paving.
static func _courts(root: Node3D, block: Dictionary, bounds: Array[Rect2], paths: Array) -> void:
	var site := Layout.Shape.new(block.boundary)
	var surface := SurfaceBuilder.new(8.0)
	var margin := float(block.settings.get("path_width", 2.5)) * 0.5 + 0.65
	for line: PackedVector2Array in paths:
		if line.size() < 2:
			continue
		var a := line[0]
		var b := line[-1]
		if not is_equal_approx(a.y, b.y) or absf(a.x - b.x) < 10.0:
			continue
		# Split only at crossing paths.
		var cuts: Array[float] = [minf(a.x, b.x), maxf(a.x, b.x)]
		var front := a.y + margin
		for box in bounds:
			if box.position.y <= front and box.end.y >= front:
				if box.position.x > cuts[0] and box.end.x < cuts[1]:
					cuts.append(box.get_center().x)
		cuts.sort()
		for i in range(1, cuts.size()):
			var left := cuts[i - 1] + margin
			var right := cuts[i] - margin
			if right - left < 6.0:
				continue
			var end := minf(front + 45.0, site.bounds.end.y - margin)
			for box in bounds:
				if box.end.x > left and box.position.x < right and box.end.y > front:
					end = minf(end, box.position.y - 0.8)
			if end - front < 4.0:
				continue
			var court := Layout.Shape.new(Layout._rectangle(Rect2(left, front, right - left, end - front)))
			if not Layout._within(court, site, 0.2):
				continue
			bounds.append(court.bounds)
			surface.add_quad(Vector3(left, 0.012, front), Vector3(right, 0.012, front),
				Vector3(right, 0.012, end), Vector3(left, 0.012, end), Vector3.UP)
	if surface.is_empty():
		return
	if _grass == null:
		_grass = ProceduralTextures.ground_material().duplicate()
		_grass.set_shader_parameter(&"tile_uv_scale", 1.0)
		_grass.set_shader_parameter(&"albedo_tint", Color(0.69, 0.96, 0.65))
		_grass.set_shader_parameter(&"albedo_gain", 0.82)
	var node := MeshInstance3D.new()
	node.name = "Courts"
	node.mesh = surface.build(_grass)
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(node)


static func _place_tree(p: Vector2, boundary: PackedVector2Array, cells: Dictionary, occupied: Array[Vector3], occupied_cells: Dictionary, trees: Array[Transform3D], rng: RandomNumberGenerator) -> void:
	if trees.size() >= MAX_PLANTS or not _clear(p, 2.8, boundary, cells, occupied, occupied_cells):
		return
	_occupy(occupied, occupied_cells, p, 2.8)
	var scale := rng.randf_range(0.68, 0.78)
	trees.append(Transform3D(Basis.from_scale(Vector3.ONE * scale), Vector3(p.x, 0.0, p.y)))


static func _occupy(occupied: Array[Vector3], occupied_cells: Dictionary, p: Vector2, radius: float) -> void:
	var item := Vector3(p.x, radius, p.y)
	occupied.append(item)
	var key := Vector2i((p / CELL).floor())
	if not occupied_cells.has(key):
		occupied_cells[key] = []
	occupied_cells[key].append(item)


static func _clear(p: Vector2, radius: float, boundary: PackedVector2Array, cells: Dictionary, occupied: Array[Vector3], occupied_cells: Dictionary) -> bool:
	var reach := radius + MAX_RADIUS + 0.5
	var lo := Vector2i(((p - Vector2(reach, reach)) / CELL).floor())
	var hi := Vector2i(((p + Vector2(reach, reach)) / CELL).floor())
	for cy in range(lo.y, hi.y + 1):
		for cx in range(lo.x, hi.x + 1):
			for item: Vector3 in occupied_cells.get(Vector2i(cx, cy), []):
				if p.distance_to(Vector2(item.x, item.z)) < radius + item.y + 0.5:
					return false
	if not Geometry2D.is_point_in_polygon(p, boundary) or _near_edges(p, radius, boundary):
		return false
	for entry in cells.get(Vector2i((p / CELL).floor()), []):
		var box: Rect2 = entry[1]
		if p.x < box.position.x - radius or p.x > box.end.x + radius:
			continue
		if p.y < box.position.y - radius or p.y > box.end.y + radius:
			continue
		var poly: PackedVector2Array = entry[0]
		if Geometry2D.is_point_in_polygon(p, poly) or _near_edges(p, radius, poly):
			return false
	return true


static func _near_edges(p: Vector2, radius: float, poly: PackedVector2Array) -> bool:
	for i in range(poly.size()):
		if p.distance_to(Geometry2D.get_closest_point_to_segment(p, poly[i], poly[(i + 1) % poly.size()])) <= radius:
			return true
	return false


static func _batch(root: Node3D, label: String, mesh: Mesh, color: Color, transforms: Array[Transform3D], override: Material = null) -> void:
	if transforms.is_empty():
		return
	if override == null:
		var material := StandardMaterial3D.new()
		material.albedo_color = color
		material.roughness = 1.0
		mesh.surface_set_material(0, material)
	var mm := MultiMesh.new()
	mm.transform_format = MultiMesh.TRANSFORM_3D
	mm.mesh = mesh
	mm.instance_count = transforms.size()
	for i in range(transforms.size()):
		mm.set_instance_transform(i, transforms[i])
	var node := MultiMeshInstance3D.new()
	node.name = label
	node.multimesh = mm
	node.material_override = override
	node.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_ON if override != null else GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	root.add_child(node)


