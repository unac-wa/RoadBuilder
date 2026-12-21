class_name BuildPreview
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=build_preview_sampling|deps=build_mode.gd|callers=main_base.gd:_build_preview_points|risk=2
#@ai:tags=build,preview,ghost,bezier,arc,complex,transition
# @AI:INVARIANT same solvers as the commit: the ghost tail must match the landed curve


# One color per planned road edge, independent of the number of curve samples.
const SEGMENT_COLORS := [Color("46d9ed"), Color("ffa94e"), Color("a79aff"), Color("55e4a2")]


# @AI:FN <=main_base.gd:_build_preview_points ; ARC / COMPLEX staged picks, empty below two picks
static func curve_points(mode: int, staged: PackedVector3Array, to: Vector3) -> PackedVector3Array:
	if staged.size() < 2:
		return PackedVector3Array()
	var p0 := staged[0]
	if mode == BuildMode.Kind.ARC:
		var quadratic := BuildMode.quadratic_to_cubic(p0, staged[1], to)
		return BuildMode.sample_curve(p0, p0 + quadratic[0], to + quadratic[1], to)
	var ctrl_a := staged[1]
	var ctrl_b := staged[2] if staged.size() >= 3 else to
	return BuildMode.sample_curve(p0, ctrl_a, ctrl_b, to)


# @AI:FN <=main_base.gd:_build_preview_points ; G2 transition ghost from two resolved arm tangents
static func transition_points(from: Vector3, to: Vector3, head_dir: Vector3, head_kappa: float, tail_dir: Vector3, tail_kappa: float) -> PackedVector3Array:
	var plan := BuildMode.transition_g2(from, to, head_dir, tail_dir, head_kappa, tail_kappa)
	var offsets: PackedVector3Array = plan["offsets"]
	return BuildMode.sample_curve(from, from + offsets[0], to + offsets[1], to)


static func horizontal_length(points: PackedVector3Array) -> float:
	var total := 0.0
	for i in range(1, points.size()):
		total += RoadGeometry.flat_distance(points[i - 1], points[i])
	return maxf(total, RoadGeometry.EPS)


static func place_strip(strip: MeshInstance3D, start: Vector3, end: Vector3, width: float, lift: float) -> void:
	var delta := end - start
	strip.visible = RoadGeometry.flat_distance(start, end) > RoadGeometry.EPS
	if not strip.visible:
		return
	var side := Vector3.UP.cross(delta).normalized()
	var normal := delta.cross(side).normalized()
	strip.transform = Transform3D(Basis(side * width, normal, delta), (start + end) * 0.5 + Vector3.UP * lift)


# Extend the two edges to their shared angle bisector, in the horizontal plane.
# Limit the extension on tight bends so a short strip never turns inside out.
static func join_shift(before: Vector3, at: Vector3, after: Vector3, width: float) -> float:
	var incoming := PointUtil.point_to_xz(at - before)
	var outgoing := PointUtil.point_to_xz(after - at)
	var limit := 0.9 * minf(incoming.length(), outgoing.length())
	if limit <= RoadGeometry.EPS:
		return 0.0
	incoming = incoming.normalized()
	outgoing = outgoing.normalized()
	return clampf(width * incoming.cross(outgoing) / maxf(1.0 + incoming.dot(outgoing), 0.001), -limit, limit)


static func join_strip(strip: MeshInstance3D, start_shift: float, end_shift: float) -> void:
	if not strip.visible:
		return
	var forward := strip.basis.z
	forward.y = 0.0
	var local := strip.basis.inverse() * forward.normalized()
	strip.set_instance_shader_parameter(&"preview_join", Vector4(local.y * start_shift, local.z * start_shift,
		local.y * end_shift, local.z * end_shift))


# Sample long screen spans too, so the caption avoids the middle of a straight road.
static func project_centerline(camera: Camera3D, parts: Array[PackedVector3Array]) -> PackedVector2Array:
	var centerline := PackedVector2Array()
	for part in parts:
		for j in part.size():
			if camera.is_position_behind(part[j]):
				continue
			var screen := camera.unproject_position(part[j])
			if j > 0 and not camera.is_position_behind(part[j - 1]):
				var previous := centerline[-1]
				var steps := clampi(ceili(previous.distance_to(screen) / 60.0), 1, 32)
				for k in range(1, steps):
					centerline.append(previous.lerp(screen, float(k) / steps))
			centerline.append(screen)
	return centerline


static func segment_label(camera: Camera3D, points: PackedVector3Array, index: int, color: Color, width: float) -> Dictionary:
	var length := horizontal_length(points)
	var remaining := length * 0.5
	var center := points[0]
	var side := Vector3.ZERO
	for i in range(1, points.size()):
		var span := RoadGeometry.flat_distance(points[i - 1], points[i])
		if span > 0.0 and remaining <= span:
			side = Vector3.UP.cross(points[i] - points[i - 1]).normalized()
			center = points[i - 1].lerp(points[i], remaining / span)
			break
		remaining -= span
	if camera.is_position_behind(center) or camera.is_position_behind(points[0]) or camera.is_position_behind(points[-1]):
		return {}
	var screen := camera.unproject_position(center)
	var edge := center + side * width * 0.5
	var clearance := screen.distance_to(camera.unproject_position(edge)) if not camera.is_position_behind(edge) else 0.0
	return {
		"a": camera.unproject_position(points[0]), "b": camera.unproject_position(points[-1]),
		"center": screen, "clearance": clearance, "length": length, "index": index, "color": color,
	}


static func curve_caption(points: PackedVector3Array) -> String:
	var minimum := INF
	var turn := 0.0
	for i in range(1, points.size() - 1):
		var a := PointUtil.point_to_xz(points[i - 1])
		var b := PointUtil.point_to_xz(points[i])
		var c := PointUtil.point_to_xz(points[i + 1])
		if a.is_equal_approx(b) or b.is_equal_approx(c):
			continue
		minimum = minf(minimum, Geometry2DUtil.circumradius(a, b, c))
		turn += absf((b - a).angle_to(c - b))
	var radius := "∞" if is_inf(minimum) else "≈ %.1f m" % minimum
	return "最小平曲线半径 %s   累计转角 ≈ %.1f°" % [radius, rad_to_deg(turn)]
