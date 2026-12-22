extends Node

var failures := 0


func _ready() -> void:
	var editor = load("res://scenes/main.tscn").instantiate()
	editor.spawn_demo_network = false
	editor.log_enabled = false
	add_child(editor)
	await get_tree().process_frame
	await get_tree().process_frame
	var graph: RoadGraph = editor.graph
	var template := RoadEdge.new()
	RoadPreset.sidewalk().write_to(template)
	var a := graph.add_node(Vector3.ZERO)
	var b := graph.add_node(Vector3(40, 0, 0))
	var walk := graph.add_edge_from_template(a, b, template)
	var road := graph.add_edge(graph.add_node(Vector3(0, 0, 40)), graph.add_node(Vector3(40, 0, 40)))
	editor._selected_edge = walk
	editor._update_info()
	var hud: RoadHUD = editor.hud
	var panel = hud._surface_page
	_check(panel._header_title.text == "人行道" and panel._width_title.text == "步行宽度", "sidewalk labels")
	_check(not panel._road_controls.visible and not panel._advanced_controls.visible and not panel._width_lock.visible, "road controls hidden")
	hud.set_lanes(LaneGroup.new(), -1)
	_check(not panel._road_controls.visible, "lane refresh keeps controls hidden")
	_check(not hud._tab_bar._buttons[RoadHUD.Tab.MARKINGS].visible, "sidewalk markings hidden")
	editor._selected_edge = road
	editor._update_info()
	_check(panel._road_controls.visible and panel._advanced_controls.visible and panel._width_lock.visible, "road controls restored")
	_check(hud._tab_bar._buttons[RoadHUD.Tab.MARKINGS].visible, "road markings restored")
	editor._selected_edge = -1
	editor._selected_node = a
	editor._update_info()
	_check(not hud._tab_bar._buttons[RoadHUD.Tab.SIGNAL].visible, "sidewalk node signals hidden")
	print("sidewalk HUD: %d failures" % failures)
	get_tree().quit(1 if failures else 0)


func _check(ok: bool, message: String) -> void:
	if not ok:
		failures += 1
		push_error(message)
