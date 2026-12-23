extends SceneTree

const BuildingMesh = preload("res://scripts/building/building_mesh.gd")

func _initialize() -> void:
	var footprint := PackedVector2Array([Vector2(0, 0), Vector2(8, 0), Vector2(8, 4), Vector2(4, 4), Vector2(4, 8), Vector2(0, 8)])
	for reverse in [false, true]:
		var polygon := footprint.duplicate()
		if reverse:
			polygon.reverse()
		var record := {"footprint": polygon, "entrance": Vector2(2, 0), "floors": 2, "floor_height": 3.0, "roof": "parapet"}
		var mesh: ArrayMesh = BuildingMesh.build(record)
		assert(mesh.get_surface_count() == 1)
		var arrays := mesh.surface_get_arrays(0)
		var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
		var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
		assert(vertices.size() > 0 and vertices.size() % 3 == 0)
		for i in range(0, vertices.size(), 3):
			var cross := (vertices[i + 1] - vertices[i]).cross(vertices[i + 2] - vertices[i])
			assert(cross.dot(normals[i]) < 0.0)
		assert(is_equal_approx(mesh.get_aabb().end.y, 6.45))
	var invalid: PackedStringArray = BuildingMesh.invalid_overrides({"footprint": footprint, "floors": 2, "overrides": {"0:1": "solid", "9:0": "window", "bad": "solid"}})
	assert(invalid.size() == 2)
	assert(BuildingMesh.build({"footprint": PackedVector2Array()}).get_surface_count() == 0)
	_test_residential_facades()
	print("building mesh: ALL PASS")
	quit()


func _test_residential_facades() -> void:
	var footprint := PackedVector2Array([Vector2(0, 0), Vector2(32, 0), Vector2(32, 12), Vector2(0, 12)])
	var record := {"footprint": footprint, "entrance": Vector2(8, 0), "floors": 6, "floor_height": 3.0, "units": 2}
	for profile in ["garden", "tower", "chinese"]:
		record.profile = profile
		for roof in ["flat", "parapet", "hip"]:
			record.roof = roof
			var mesh: ArrayMesh = BuildingMesh.build(record)
			assert(mesh.get_surface_count() == 1)
			var extension: float = {"flat": 0.0, "parapet": 0.45, "hip": 2.4}[roof]
			assert(is_equal_approx(BuildingMesh.roof_extension(record), extension))
			assert(is_equal_approx(mesh.get_aabb().end.y, 18.0 + extension))
			assert(is_equal_approx(mesh.get_aabb().end.z, 13.45))
			assert(is_equal_approx(mesh.get_aabb().position.z, -1.0))
			_assert_indexed_winding(mesh)
	record.erase("roof")
	assert(is_equal_approx(BuildingMesh.roof_extension(record), 2.4))
	assert(is_equal_approx(BuildingMesh.build(record).get_aabb().end.y, 20.4))
	var warm: Array = BuildingMesh.build(record).surface_get_arrays(0)
	record.facade = "cool"
	var cool: Array = BuildingMesh.build(record).surface_get_arrays(0)
	assert(warm[Mesh.ARRAY_COLOR] != cool[Mesh.ARRAY_COLOR])
	assert(warm[Mesh.ARRAY_VERTEX] == cool[Mesh.ARRAY_VERTEX])

	# Changing the entrance clears the old canopy and creates a new one on the selected wall.
	record.entrance = Vector2(0, 6)
	var moved: ArrayMesh = BuildingMesh.build(record)
	assert(is_equal_approx(moved.get_aabb().position.x, -1.0))
	assert(is_equal_approx(moved.get_aabb().position.z, -0.42))
	# Ground-level solid overrides retain the entrance, while solid south walls lose balconies.
	record.overrides = {"3:0": "solid"}
	for i in range(1, 6):
		record.overrides["2:%d" % i] = "solid"
	var solid: ArrayMesh = BuildingMesh.build(record)
	assert(is_equal_approx(solid.get_aabb().position.x, -1.0))
	assert(is_equal_approx(solid.get_aabb().end.z, 12.42))
	var reversed_footprint := footprint.duplicate()
	reversed_footprint.reverse()
	record.footprint = reversed_footprint
	record.overrides = {}
	var reversed_mesh: ArrayMesh = BuildingMesh.build(record)
	assert(moved.get_aabb().is_equal_approx(reversed_mesh.get_aabb()))
	_assert_indexed_winding(reversed_mesh)

	# Bound the use of repeated detail on a 26-storey, three-unit block.
	record.merge({"profile": "tower", "roof": "parapet", "units": 3, "floors": 26}, true)
	var high_rise: ArrayMesh = BuildingMesh.build(record)
	var index: PackedInt32Array = high_rise.surface_get_arrays(0)[Mesh.ARRAY_INDEX]
	assert(index.size() / 3.0 < 13000)


func _assert_indexed_winding(mesh: ArrayMesh) -> void:
	var arrays := mesh.surface_get_arrays(0)
	var indices: PackedInt32Array = arrays[Mesh.ARRAY_INDEX]
	var normals: PackedVector3Array = arrays[Mesh.ARRAY_NORMAL]
	var vertices: PackedVector3Array = arrays[Mesh.ARRAY_VERTEX]
	assert(indices.size() > 0 and indices.size() % 3 == 0)
	for i in range(0, indices.size(), 3):
		var a := indices[i]
		var cross := (vertices[indices[i + 1]] - vertices[a]).cross(vertices[indices[i + 2]] - vertices[a])
		assert(cross.dot(normals[a]) < 0.0)
