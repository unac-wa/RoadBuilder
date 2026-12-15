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
