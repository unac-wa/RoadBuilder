extends RefCounted

const Layout = preload("res://scripts/building/building_layout.gd")
const Wall = preload("res://scripts/building/building_mesh.gd").WallFace
const CAP := Color("#474747")
const BRONZE := Color("#856949")
const PANEL_MESH_LIMIT := 512
static var _material: StandardMaterial3D
static var _panel_meshes := {}


# Walls follow the inside of the parcel. Leave breaks at roads, walks and gates.
static func build(block: Dictionary, obstacles: Array, entries: Array) -> Node3D:
	var site := Layout.Shape.new(block.boundary)
	var blockers: Array[Layout.Shape] = []
	for polygon: PackedVector2Array in obstacles:
		blockers.append(Layout.Shape.new(polygon))
	var court: bool = block.settings.profile == "chinese"
	var stone := Color("#e1dacc") if court else Color("#afaba3")
	var gate_surface := SurfaceTool.new()
	gate_surface.begin(Mesh.PRIMITIVE_TRIANGLES)
	var node := Node3D.new()
	node.name = "Frontage"
	var count := 0
	var posts: Array[Dictionary] = []
	var fixed_obstacles := blockers.duplicate()
	for link: Dictionary in entries:
		var path: PackedVector3Array = link.path
		var from := Vector2(path[0].x, path[0].z)
		var to := Vector2(path[1].x, path[1].z)
		if from.distance_to(to) < 5.0:
			continue
		var direction := from.direction_to(to)
		var along := -direction.orthogonal()
		var center := from + direction * 3.6
		var envelope := _strip(center, along, 6.3, 1.65)
		if not Layout._within(envelope, site, 0.1):
			continue
		var other: Array[Layout.Shape] = []
		for blocker in blockers:
			if blocker.polygon != link.corridor:
				other.append(blocker)
		if not Layout._avoids(envelope, other, 0.05):
			continue
		_gate(Wall.new(gate_surface, center - along * 6.0, center + along * 6.0, true), stone, court)
		for side: float in [-1.0, 1.0]:
			posts.append({"point": center + along * side * 3.5, "out": along * side})
		obstacles.append(envelope.polygon)
		blockers.append(envelope)
		count += 1
	node.set_meta("gates", count)
	var points: PackedVector2Array = block.boundary
	var winding := Layout.Geometry.polygon_signed_area(points) > 0.0
	var panels := 0
	var ends := {}
	var batches := {}
	for edge in points.size():
		var start := points[edge]
		var end := points[(edge + 1) % points.size()]
		var along := start.direction_to(end)
		var inward := along.orthogonal() * (-1.0 if winding else 1.0)
		var run := start.distance_to(end) - 2.0
		if run < 2.0:
			continue
		var spans := clampi(roundi(run / 4.5), 1, 160)
		var length := run / spans
		var basis := Basis(Vector3.UP, -along.angle())
		var batch_key := "%s|%s|%s" % [str(length), str(winding), str(court)]
		for i in spans:
			var a := start + along * (1.0 + i * length) + inward
			var b := a + along * length
			var envelope := _strip(a.lerp(b, 0.5), along, length * 0.5, 0.33)
			if not Layout._within(envelope, site, 0.1) or not Layout._avoids(envelope, blockers, 0.15):
				continue
			for point: Vector2 in [a, b]:
				var key := point.snapped(Vector2.ONE * 0.01)
				if ends.has(key):
					ends.erase(key)
				else:
					ends[key] = point
			if not batches.has(batch_key):
				batches[batch_key] = {"length": length, "winding": winding, "court": court, "stone": stone,
					"transforms": []}
			batches[batch_key].transforms.append(Transform3D(basis, Vector3(a.x, 0.0, a.y)))
			panels += 1
	var gate_drawn := count > 0
	for post in posts:
		var start: Vector2 = post.point
		var finish := Vector2.INF
		var distance := 8.0
		for point: Vector2 in ends.values():
			var span := start.distance_to(point)
			if span < distance and span > 0.1 and start.direction_to(point).dot(post.out) > 0.35:
				finish = point
				distance = span
		if not finish.is_finite():
			continue
		var wing := _strip(start.lerp(finish, 0.5), start.direction_to(finish), distance * 0.5, 0.32)
		if Layout._within(wing, site, 0.05) and Layout._avoids(wing, fixed_obstacles, 0.05):
			var face := Wall.new(gate_surface, start, finish, true)
			_box(face, Rect2(0, 0, distance, 2.25), 0.22, stone)
			_box(face, Rect2(0, 2.25, distance, 0.14), 0.29, CAP)
			obstacles.append(wing.polygon)
			gate_drawn = true
	if gate_drawn:
		gate_surface.set_material(_get_material())
		var gates_node := MeshInstance3D.new()
		gates_node.name = "Gates"
		gates_node.mesh = gate_surface.commit()
		node.add_child(gates_node)
	for batch: Dictionary in batches.values():
		var transforms: Array = batch.transforms
		var mesh := _panel_mesh(batch.length, batch.stone, batch.winding, batch.court)
		var multimesh := MultiMesh.new()
		multimesh.transform_format = MultiMesh.TRANSFORM_3D
		multimesh.mesh = mesh
		multimesh.instance_count = transforms.size()
		for index in transforms.size():
			multimesh.set_instance_transform(index, transforms[index])
		var instance := MultiMeshInstance3D.new()
		instance.name = "Panels"
		instance.multimesh = multimesh
		instance.material_override = _get_material()
		node.add_child(instance)
	return node


static func _panel_mesh(length: float, stone: Color, winding: bool, court: bool) -> ArrayMesh:
	var key := "%s|%s|%s" % [str(length), str(winding), str(court)]
	if _panel_meshes.has(key):
		return _panel_meshes[key]
	var surface := SurfaceTool.new()
	surface.begin(Mesh.PRIMITIVE_TRIANGLES)
	var wall := Wall.new(surface, Vector2.ZERO, Vector2(length, 0.0), winding)
	_box(wall, Rect2(0, 0, length, 0.48), 0.18, stone)
	_box(wall, Rect2(0, 0.48, 0.36, 1.5), 0.24, stone)
	_box(wall, Rect2(-0.04, 1.98, 0.44, 0.12), 0.29, CAP)
	_box(wall, Rect2(0.36, 1.68, length - 0.36, 0.09), 0.06, CAP)
	for j in 10:
		var x := 0.36 + (length - 0.36) * (j + 0.5) / 10.0
		_box(wall, Rect2(x - 0.035, 0.48, 0.07, 1.2), 0.035, CAP)
	surface.set_material(_get_material())
	var mesh := surface.commit()
	_panel_meshes[key] = mesh
	if _panel_meshes.size() > PANEL_MESH_LIMIT:
		_panel_meshes.erase(_panel_meshes.keys()[0])
	return mesh


static func _get_material() -> StandardMaterial3D:
	if _material == null:
		_material = StandardMaterial3D.new()
		_material.vertex_color_use_as_albedo = true
		_material.vertex_color_is_srgb = true
	return _material


static func _strip(center: Vector2, along: Vector2, half_length: float, half_depth: float) -> Layout.Shape:
	var side := along * half_length
	var depth := along.orthogonal() * half_depth
	return Layout.Shape.new(PackedVector2Array([center - side - depth, center + side - depth,
		center + side + depth, center - side + depth]))


static func _gate(wall: Wall, stone: Color, court: bool) -> void:
	# A four metre clear opening, aligned with the actual pedestrian link.
	for x: float in [2.5, 8.0]:
		_box(wall, Rect2(x, 0, 1.5, 4.25), 0.75, stone)
		_box(wall, Rect2(x - 0.12, 0, 1.74, 0.55), 0.86, CAP)
		for i in 5:
			_box(wall, Rect2(x + 0.3 + i * 0.2, 0.55, 0.085, 3.7), 0.8, BRONZE)
	_box(wall, Rect2(1.25, 4.25, 9.5, 0.6), 1.1, BRONZE)
	_box(wall, Rect2(0, 4.85, 12.0, 0.26), 1.55, CAP)
	if court:
		_box(wall, Rect2(0.7, 5.11, 10.6, 0.38), 1.16, CAP)
		_box(wall, Rect2(1.3, 5.49, 9.4, 0.33), 0.65, CAP)


static func _box(face: Wall, rect: Rect2, depth: float, color: Color) -> void:
	face.project(rect, -depth, depth, color)
	face.panel(rect, -depth, color, -face.normal)
