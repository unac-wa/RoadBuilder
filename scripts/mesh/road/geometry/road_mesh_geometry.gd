class_name RoadMeshGeometry

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=road_mesh_geometry|deps=mesh_chunk_math.gd,arm_info.gd|callers=road_mesh_node_info.gd|risk=3
#@ai:tags=grade,elevation,hermite,tangent,sort,arm
# @AI:INVARIANT stateless: planar samples and scalar profiles arrive as parameters
# @AI:CONSTRAINT _handle_length stays in road_mesh_node_info.gd: it reads _seam_band_nodes + snap


# @AI:FN <=road_mesh_node_info.gd:_sample_edge ; copy with y written on every sample so at_height lifts inherit the grade
# @AI:INVARIANT cum keeps the planar arc length: trims, clips and markings never shift
# @AI:WHY cubic Hermite: a ramp eases out of the node instead of kinking at the seam
# @AI:WHY returns a copy: the planar polyline stays cached and unmodified
static func apply_elevation(planar: PackedVector3Array, cum: PackedFloat32Array, span: float, h_a: float, h_b: float, m_a: float, m_b: float) -> PackedVector3Array:
	var points := planar
	for i in points.size():
		var t := clampf(cum[i] / span, 0.0, 1.0)
		var point := points[i]
		point.y = MeshChunkMath.hermite_scalar(h_a, h_b, m_a, m_b, t)
		points[i] = point
	return points


# @AI:FN <=apply_elevation, road_mesh_node_info.gd:_sample_edge ; monotone limit: a tangent may not overshoot the end heights
# @AI:WHY without it a level edge next to a ramp inherits the through grade and dives below ground
static func limit_tangent(m: float, h_a: float, h_b: float) -> float:
	var delta := h_b - h_a
	if is_zero_approx(delta):
		return 0.0
	if delta > 0.0:
		return clampf(m, 0.0, 3.0 * delta)
	return clampf(m, 3.0 * delta, 0.0)


# @AI:FN <=road_mesh_node_info.gd:_collect_node_info ; arms ordered CCW by outward angle
static func arm_angle_less(a: ArmInfo, b: ArmInfo) -> bool:
	return a.angle < b.angle
