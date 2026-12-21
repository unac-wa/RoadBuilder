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
	print("building mesh: ALL PASS")
	quit()
