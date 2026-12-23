extends SceneTree
const Garden = preload("res://scripts/building/community_garden.gd")
func _initialize() -> void:
	var boundary := PackedVector2Array([Vector2(0, 0), Vector2(80, 0), Vector2(80, 80), Vector2(0, 80)])
	var obstacle := PackedVector2Array([Vector2(30, 20), Vector2(50, 20), Vector2(50, 60), Vector2(30, 60)])
	var block := {"boundary": boundary, "settings": {"seed": 4}, "networks": []}
	var garden := Garden.build(block, [obstacle])
	assert(garden.get_child_count() > 0)
	for node in garden.get_children():
		for i in range(node.multimesh.instance_count):
			var p: Vector3 = node.multimesh.get_instance_transform(i).origin
			assert(not Geometry2D.is_point_in_polygon(Vector2(p.x, p.z), obstacle))
	garden.free()
	print("community garden test passed")
	quit()
