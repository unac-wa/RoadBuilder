extends Node

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=kernel_selftest|deps=road_sampler.gd,road_fillet.gd,road_polygon.gd,mesh_quality.gd|callers=none|risk=2
#@ai:tags=test,kernel,sampler,fillet,polygon,quality,regression
# @AI:INVARIANT exits 0 only when every case passed
# @AI:WHY scene not --script: the kernel resolves class_name globals, a scene keeps parity with the other tests
# @AI:FN run: godot --headless --path <project> res://tests/test_mesh_kernel.tscn

const EPS := 0.0005

var _passed := 0
var _failed := 0


# @AI:FN engine entry ; run every case then exit with the failure count
func _ready() -> void:
	_test_required_step()
	_test_sample_endpoints()
	_test_sample_chord_error()
	_test_sample_arc()
	_test_corner_g2()
	_test_solve_arc()
	_test_polygon_normalize()
	_test_polygon_triangulate()
	_test_polygon_hull()
	_test_quality_quad()
	_test_quality_defects()
	print("kernel: %d passed, %d failed" % [_passed, _failed])
	print("kernel: ALL PASS" if _failed == 0 else "kernel: FAIL")
	get_tree().quit(0 if _failed == 0 else 1)


# @AI:FN <=_test_required_step ; circle chord formula and the straight fallback
func _test_required_step() -> void:
	var step := RoadSampler.required_step(10.0, 0.02)
	var expected := 2.0 * sqrt(0.02 * (20.0 - 0.02))
	_check("step/circle", absf(step - expected) < EPS, "got %.6f expected %.6f" % [step, expected])
	_check("step/straight", is_equal_approx(RoadSampler.required_step(INF, 0.02), RoadSampler.STEP_MAX), "straight must cap")
	_check("step/tight", RoadSampler.required_step(1.0, 0.002) >= RoadSampler.STEP_MIN, "tight radius must floor")


# @AI:FN <=_test_sample_endpoints ; both faces survive sampling exactly
func _test_sample_endpoints() -> void:
	var p0 := Vector3(0.0, 0.0, 0.0)
	var p3 := Vector3(30.0, 0.0, 0.0)
	var points := RoadSampler.sample_cubic(p0, Vector3(10.0, 0.0, 0.0), Vector3(20.0, 0.0, 0.0), p3, 0.02).points
	_check("sample/count", points.size() >= 8, "got %d" % points.size())
	_check("sample/head", points[0].distance_to(p0) < EPS, "head drifted")
	_check("sample/tail", points[points.size() - 1].distance_to(p3) < EPS, "tail drifted")
	var monotonic := true
	for i in range(1, points.size()):
		if points[i].x <= points[i - 1].x:
			monotonic = false
	_check("sample/monotonic", monotonic, "a straight span must advance")


# @AI:FN <=_test_sample_chord_error ; the polyline stays inside the requested sagitta
# @AI:WHY measure against the circle: a quarter arc has a known radius, so the error is checkable
func _test_sample_chord_error() -> void:
	var radius := 10.0
	var p0 := Vector3(radius, 0.0, 0.0)
	var p3 := Vector3(0.0, 0.0, radius)
	var k := 0.5522847498 * radius
	var points := RoadSampler.sample_cubic(p0, Vector3(radius, 0.0, k), Vector3(k, 0.0, radius), p3, 0.02).points
	var worst := 0.0
	for i in range(points.size() - 1):
		var mid := (points[i] + points[i + 1]) * 0.5
		worst = maxf(worst, absf(Vector2(mid.x, mid.z).length() - radius))
	_check("sample/sagitta", worst <= 0.05, "worst deviation %.4f" % worst)


# @AI:FN <=_test_sample_arc ; arc endpoints follow the signed sweep
func _test_sample_arc() -> void:
	var points := RoadSampler.sample_arc(Vector3.ZERO, Vector3.RIGHT, 10.0, PI * 0.5, 0.02)
	_check("arc/count", points.size() >= 3, "got %d" % points.size())
	_check("arc/head", points[0].distance_to(Vector3(10.0, 0.0, 0.0)) < EPS, "head mismatch")
	_check("arc/tail", points[points.size() - 1].distance_to(Vector3(0.0, 0.0, -10.0)) < EPS, "tail mismatch")


# @AI:FN <=_test_corner_g2 ; corner blend keeps both faces and leaves along the face direction
func _test_corner_g2() -> void:
	var q0 := Vector3(0.0, 0.0, 0.0)
	var apex := Vector3(10.0, 0.0, 0.0)
	var q2 := Vector3(10.0, 0.0, 10.0)
	var points := RoadFillet.sample_corner(q0, apex, q2, RoadFillet.STRENGTH_DEFAULT, 0.02)
	_check("corner/count", points.size() >= 4, "got %d" % points.size())
	_check("corner/head", points[0].distance_to(q0) < EPS, "head drifted")
	_check("corner/tail", points[points.size() - 1].distance_to(q2) < EPS, "tail drifted")
	var start_dir := (points[1] - points[0]).normalized()
	_check("corner/start", start_dir.dot(Vector3.RIGHT) > 0.95, "start must follow the face")
	var end_dir := (points[points.size() - 1] - points[points.size() - 2]).normalized()
	_check("corner/end", end_dir.dot(Vector3.BACK) > 0.95 or end_dir.dot(Vector3.FORWARD) > 0.95, "end must follow the face")
	var collapsed := RoadFillet.sample_corner(q0, apex, q2, 0.0, 0.02)
	_check("corner/degrade", collapsed.size() == 2, "zero strength is a straight bridge")


# @AI:FN <=_test_solve_arc ; 90 degree corner: tangent points, centre and sweep
func _test_solve_arc() -> void:
	var arc := RoadFillet.solve_arc(Vector3(0, 0, 0), Vector3(10, 0, 0), Vector3(10, 0, 10), 3.0)
	_check("fillet/ok", arc.ok, "a plain 90 corner must solve")
	_check("fillet/tangent0", arc.tangent0.distance_to(Vector3(7, 0, 0)) < EPS, "tangent0 %.3f,%.3f" % [arc.tangent0.x, arc.tangent0.z])
	_check("fillet/tangent1", arc.tangent1.distance_to(Vector3(10, 0, 3)) < EPS, "tangent1 %.3f,%.3f" % [arc.tangent1.x, arc.tangent1.z])
	_check("fillet/center", arc.center.distance_to(Vector3(7, 0, 3)) < EPS, "center %.3f,%.3f" % [arc.center.x, arc.center.z])
	_check("fillet/sweep", absf(arc.sweep + PI * 0.5) < EPS, "sweep %.4f" % arc.sweep)
	var points := RoadSampler.sample_arc(arc.center, arc.start_dir, arc.radius, arc.sweep, 0.02)
	_check("fillet/arc_head", points[0].distance_to(arc.tangent0) < EPS, "arc head off the tangent point")
	_check("fillet/arc_tail", points[points.size() - 1].distance_to(arc.tangent1) < EPS, "arc tail off the tangent point")


# @AI:FN <=_test_polygon_normalize ; duplicates and collinear middles are dropped, winding is CCW
func _test_polygon_normalize() -> void:
	var raw := PackedVector2Array([
		Vector2(0, 0), Vector2(1, 0), Vector2(2, 0), Vector2(2, 2), Vector2(0, 2), Vector2(0, 2),
	])
	var clean := RoadPolygon.normalize(raw)
	_check("polygon/size", clean.size() == 4, "got %d" % clean.size())
	_check("polygon/ccw", RoadPolygon.signed_area(clean) > 0.0, "must be CCW")
	var reversed := PackedVector2Array([Vector2(0, 0), Vector2(0, 2), Vector2(2, 2), Vector2(2, 0)])
	_check("polygon/orient", RoadPolygon.signed_area(RoadPolygon.normalize(reversed)) > 0.0, "reversed input must be flipped")


# @AI:FN <=_test_polygon_triangulate ; area preserved, self intersection rejected
func _test_polygon_triangulate() -> void:
	var square := PackedVector2Array([Vector2(0, 0), Vector2(2, 0), Vector2(2, 2), Vector2(0, 2)])
	var indices := RoadPolygon.triangulate(square)
	_check("triangulate/count", indices.size() == 6, "got %d indices" % indices.size())
	var area := 0.0
	for i in range(0, indices.size(), 3):
		var a := square[indices[i]]
		var b := square[indices[i + 1]]
		var c := square[indices[i + 2]]
		area += absf((b - a).x * (c - a).y - (b - a).y * (c - a).x) * 0.5
	_check("triangulate/area", absf(area - 4.0) < EPS, "area %.4f" % area)
	var bowtie := PackedVector2Array([Vector2(0, 0), Vector2(2, 2), Vector2(2, 0), Vector2(0, 2)])
	_check("triangulate/bowtie", RoadPolygon.triangulate(bowtie).is_empty(), "a crossed loop must be rejected")
	var concave := PackedVector2Array([
		Vector2(0, 0), Vector2(4, 0), Vector2(4, 4), Vector2(2, 1), Vector2(0, 4),
	])
	var concave_indices := RoadPolygon.triangulate(concave)
	_check("triangulate/concave", concave_indices.size() == 9, "got %d indices" % concave_indices.size())


# @AI:FN <=_test_polygon_hull ; inner points are dropped, corners are kept
func _test_polygon_hull() -> void:
	var points := PackedVector2Array([
		Vector2(0, 0), Vector2(2, 0), Vector2(2, 2), Vector2(0, 2), Vector2(1, 1),
	])
	var hull := RoadPolygon.convex_hull(points)
	_check("hull/size", hull.size() == 4, "got %d" % hull.size())
	_check("hull/area", absf(RoadPolygon.signed_area(hull) - 4.0) < EPS, "area mismatch")


# @AI:FN <=_test_quality_quad ; a clean strip reports no defect and four open border edges
func _test_quality_quad() -> void:
	var quad := _quad_mesh(Vector3.UP)
	var report := MeshQuality.analyze(quad["verts"], quad["normals"])
	_check("quality/clean", report.is_clean(), report.summary())
	_check("quality/triangles", report.triangles == 2, report.summary())
	_check("quality/open", report.open_edges == 4, report.summary())


# @AI:FN <=_test_quality_defects ; degenerate, flipped, duplicate and non manifold are each detected
func _test_quality_defects() -> void:
	var flat := PackedVector3Array([Vector3(0, 0, 0), Vector3(1, 0, 0), Vector3(2, 0, 0)])
	var flat_normals := PackedVector3Array([Vector3.UP, Vector3.UP, Vector3.UP])
	var degenerate := MeshQuality.analyze(flat, flat_normals)
	_check("quality/degenerate", degenerate.degenerate == 1, degenerate.summary())
	var down := _quad_mesh(Vector3.DOWN)
	var flipped := MeshQuality.analyze(down["verts"], down["normals"])
	_check("quality/flipped", flipped.flipped == 2, flipped.summary())
	var twice := _quad_mesh(Vector3.UP)
	var base: PackedVector3Array = twice["verts"]
	var base_normals: PackedVector3Array = twice["normals"]
	var doubled := base.duplicate()
	doubled.append_array(base)
	var doubled_normals := base_normals.duplicate()
	doubled_normals.append_array(base_normals)
	var duplicate := MeshQuality.analyze(doubled, doubled_normals)
	_check("quality/duplicate", duplicate.duplicate == 2, duplicate.summary())
	var shared := PackedVector3Array()
	var shared_normals := PackedVector3Array()
	var fan := [
		[Vector3(0, 0, 0), Vector3(1, 0, 0), Vector3(0, 0, 1)],
		[Vector3(0, 0, 0), Vector3(0, 0, 1), Vector3(1, 0, 0)],
		[Vector3(1, 0, 0), Vector3(0, 0, 0), Vector3(1, 0, -1)],
	]
	for triangle: Array in fan:
		for point: Vector3 in triangle:
			shared.append(point)
			shared_normals.append(Vector3.UP)
	var non_manifold := MeshQuality.analyze(shared, shared_normals)
	_check("quality/nonmanifold", non_manifold.non_manifold >= 1, non_manifold.summary())


# @AI:FN <=_test_quality_quad ; one 1 m quad, winding matches the SurfaceBuilder convention
# @AI:WHY reversed order: a surface facing `normal` stores the opposite cross product in Godot
# @AI:SCHEMA mesh: verts:PackedVector3Array ; normals:PackedVector3Array
func _quad_mesh(normal: Vector3) -> Dictionary:
	var a := Vector3(0, 0, 0)
	var b := Vector3(1, 0, 0)
	var c := Vector3(1, 0, 1)
	var d := Vector3(0, 0, 1)
	var verts := PackedVector3Array([a, b, c, a, c, d])
	var normals := PackedVector3Array([normal, normal, normal, normal, normal, normal])
	return {"verts": verts, "normals": normals}


# @AI:FN <=every case ; record one assertion
func _check(name: String, condition: bool, detail: String) -> void:
	if condition:
		_passed += 1
		return
	_failed += 1
	print("FAIL %s: %s" % [name, detail])
