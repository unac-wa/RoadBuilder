class_name BuildPreview
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=build_preview_sampling|deps=build_mode.gd|callers=main_base.gd:_build_preview_points|risk=2
#@ai:tags=build,preview,ghost,bezier,arc,complex,transition
# @AI:INVARIANT same solvers as the commit: the ghost tail must match the landed curve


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
