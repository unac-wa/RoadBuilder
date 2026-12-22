extends Node3D

const Plan := preload("res://scripts/mesh/road/bridge/bridge_plan.gd")
const WARM := Color("ffbf42")
const ALERT := Color("ff514d")
const MOVED := Color("5edceb")

var level := BuildHint.Level.NORMAL
var _ghost := StandardMaterial3D.new()


func _init() -> void:
	name = "BridgePreview"
	_ghost.transparency = BaseMaterial3D.TRANSPARENCY_ALPHA
	_ghost.albedo_color = Color(0.25, 0.8, 0.92, 0.32)
	_ghost.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED


func clear() -> void:
	level = BuildHint.Level.NORMAL
	for child in get_children():
		child.free()


func show_plans(plans: Array[Plan], graph: RoadGraph, editing := false) -> String:
	clear()
	var notes := PackedStringArray()
	var minimum := INF
	var position_min := Vector3.INF
	var invalid := 0
	for plan in plans:
		var is_new := not graph.edges.has(plan.edge_id)
		if is_new:
			add_child(plan.build_node(_ghost))
		if plan.min_clearance < minimum and (is_new or editing or not graph.edges.has(plan.clearance_edge)):
			minimum = plan.min_clearance
			position_min = plan.clearance_position
		for span in plan.unsupported_spans:
			if level != BuildHint.Level.ERROR:
				notes.append("无合法墩位 · %.1f–%.1f m 无法支撑" % [span.x, span.y])
			level = BuildHint.Level.ERROR
			var points := RoadGeometry.clip_curve(plan.curve, span.x, span.y)
			for i in range(1, points.size()):
				_line(points[i - 1], points[i], ALERT, 0.7)
		for station in plan.invalid_manual_stations:
			invalid += 1
			_pin(plan, station, ALERT)
		if not plan.invalid_manual_stations.is_empty():
			for station in plan.stations:
				_pin(plan, station, MOVED)
	if invalid > 0:
		notes.append("%d 个手动墩位失效 · 红色为原位，青色为重排墩位" % invalid)
		level = maxi(level, BuildHint.Level.WARNING)
	if minimum < graph.clearance_target - 0.001:
		notes.append("最小净空 %.2f m · 目标 %.2f m · 差 %.2f m" % [minimum, graph.clearance_target, graph.clearance_target - minimum])
		level = maxi(level, BuildHint.Level.WARNING)
		_line(position_min - Vector3.UP * minimum, position_min + Vector3.UP * Plan.DECK_DEPTH, WARM, 0.45)
		_dot(position_min, WARM)
	return " · ".join(notes)


func _pin(plan: Plan, station: float, tint: Color) -> void:
	var p := RoadGeometry.point_at_station(plan.curve, clampf(station, 0, plan.curve.total))
	_line(Vector3(p.x, 0, p.z), p, tint, 0.35)
	_dot(p, tint)


func _dot(point: Vector3, tint: Color) -> void:
	var mesh := SphereMesh.new()
	mesh.radius = 0.85
	mesh.height = 1.7
	_marker(mesh, point, tint)


func _line(a: Vector3, b: Vector3, tint: Color, width: float) -> void:
	if a.distance_to(b) < RoadGeometry.EPS:
		return
	var mesh := BoxMesh.new()
	mesh.size = Vector3(width, width, a.distance_to(b))
	var marker := _marker(mesh, (a + b) * 0.5, tint)
	var dir := (b - a).normalized()
	marker.basis = Basis.looking_at(dir, Vector3.RIGHT if absf(dir.y) > 0.99 else Vector3.UP)


func _marker(mesh: PrimitiveMesh, point: Vector3, tint: Color) -> MeshInstance3D:
	var instance := MeshInstance3D.new()
	var mat := StandardMaterial3D.new()
	mat.shading_mode = BaseMaterial3D.SHADING_MODE_UNSHADED
	mat.no_depth_test = true
	mat.albedo_color = tint
	instance.mesh = mesh
	instance.material_override = mat
	instance.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	instance.position = point
	add_child(instance)
	return instance
