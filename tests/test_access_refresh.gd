extends SceneTree

const Roads = preload("res://scripts/building/building_roads.gd")
const Access = preload("res://scripts/building/building_access.gd")


func _initialize() -> void:
	var lines := []
	for x in [0, 150, 200, 250]:
		var line := PackedVector2Array()
		for i in 301:
			line.append(Vector2(x, i))
		lines.append(line)
	var roads := Roads.with_networks({}, lines, 2.0, [1, 2, 3, 4])
	var block := {"id": 1, "sidewalk_edges": [1], "settings": {"path_width": 2.0},
		"boundary": PackedVector2Array([Vector2(-5, -5), Vector2(5, -5), Vector2(5, 305), Vector2(-5, 305)])}
	var row := {"id": 1, "block_id": 1, "entrance": Vector2(1, 50), "footprint": PackedVector2Array()}
	var start := Time.get_ticks_usec()
	var result := Access.solve({"blocks": {1: block}, "buildings": {1: row}}, roads)
	var ms := (Time.get_ticks_usec() - start) / 1000.0
	print("Access refresh: ", ms, " ms, connected=", result.connected, " links=", result.links.size())
	quit(0 if ms < 200 and result.connected.has(1) and result.links.is_empty() else 1)
