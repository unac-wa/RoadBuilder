class_name MeshUtil
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=mesh_util|deps=curve_util.gd,point_util.gd|callers=mesh/road/context/mesh_context.gd|risk=2
#@ai:tags=mesh,surface,quad,ribbon,polygon,triangulate,uv,merge
# @AI:INVARIANT every entry point is static: the class is never instantiated
# @AI:INVARIANT quad primitives live in SurfaceBuilder; this file only owns ribbon/polygon/merge
# @AI:INVARIANT fill_between_edges keeps both edges in the same vertex order
# @AI:INVARIANT SPARE marks an entry point no project file calls yet

const ASPHALT_UV_SIZE := 10.0


# @AI:BLOCK tags=mesh,quad,ribbon
## append one clockwise textured quad (two triangles) to surf_tool
static func _add_quad(
	surf_tool: SurfaceTool,
	top_l: Vector3, top_r: Vector3,
	btm_r: Vector3, btm_l: Vector3,
	uv_tl: Vector2, uv_tr: Vector2,
	uv_br: Vector2, uv_bl: Vector2
) -> void:
	surf_tool.set_uv(uv_tl)
	surf_tool.add_vertex(top_l)
	surf_tool.set_uv(uv_tr)
	surf_tool.add_vertex(top_r)
	surf_tool.set_uv(uv_bl)
	surf_tool.add_vertex(btm_l)
	surf_tool.set_uv(uv_tr)
	surf_tool.add_vertex(top_r)
	surf_tool.set_uv(uv_br)
	surf_tool.add_vertex(btm_r)
	surf_tool.set_uv(uv_bl)
	surf_tool.add_vertex(btm_l)


## append one counter-clockwise textured quad (flipped winding)
static func _add_quad_flipped(
	surf_tool: SurfaceTool,
	top_l: Vector3, top_r: Vector3,
	btm_r: Vector3, btm_l: Vector3,
	uv_tl: Vector2, uv_tr: Vector2,
	uv_br: Vector2, uv_bl: Vector2
) -> void:
	surf_tool.set_uv(uv_tl)
	surf_tool.add_vertex(top_l)
	surf_tool.set_uv(uv_bl)
	surf_tool.add_vertex(btm_l)
	surf_tool.set_uv(uv_tr)
	surf_tool.add_vertex(top_r)
	surf_tool.set_uv(uv_tr)
	surf_tool.add_vertex(top_r)
	surf_tool.set_uv(uv_bl)
	surf_tool.add_vertex(btm_l)
	surf_tool.set_uv(uv_br)
	surf_tool.add_vertex(btm_r)


# @AI:SPARE
## ribbon between two equal-length edges; returns the SurfaceTool, appends when one is passed
## @AI:WHY uv_via_worldcoord: planar ribbons tile by world position, capped ribbons by arclength
static func fill_between_edges(
	ledge             : PackedVector3Array,
	redge             : PackedVector3Array,
	uv_tile_size      := ASPHALT_UV_SIZE,
	via_worldcoord    := true,
	uniform_width     := 0.0,
	flip              := false,
	generate_normal   := true,
	surf_tool         : SurfaceTool = null
) -> SurfaceTool:
	assert(ledge.size() == redge.size(), "both edges need the same sample count")
	assert(not is_equal_approx(uv_tile_size, 0.0), "uv_tile_size must be non-zero")
	var point_count := ledge.size()
	if surf_tool == null:
		surf_tool = SurfaceTool.new()
		surf_tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	if point_count == 0:
		return surf_tool
	var t := 1.0 / uv_tile_size
	if via_worldcoord:
		var span := ledge[0] - redge[0]
		var is_wall := absf(span.y) > absf(span.x) and absf(span.y) > absf(span.z)
		for i: int in range(point_count - 1):
			# @AI:WHY wall ribbons project on xy, flat ribbons on xz
			var uv_tl := (
				Vector2(ledge[i].x * t, ledge[i].y * t)
				if is_wall else
				Vector2(ledge[i].x * t, ledge[i].z * t)
			)
			var uv_tr := (
				Vector2(redge[i].x * t, redge[i].y * t)
				if is_wall else
				Vector2(redge[i].x * t, redge[i].z * t)
			)
			var uv_br := (
				Vector2(redge[i + 1].x * t, redge[i + 1].y * t)
				if is_wall else
				Vector2(redge[i + 1].x * t, redge[i + 1].z * t)
			)
			var uv_bl := (
				Vector2(ledge[i + 1].x * t, ledge[i + 1].y * t)
				if is_wall else
				Vector2(ledge[i + 1].x * t, ledge[i + 1].z * t)
			)
			if flip:
				_add_quad_flipped(
					surf_tool, ledge[i], redge[i], redge[i + 1], ledge[i + 1],
					uv_tl, uv_tr, uv_br, uv_bl
				)
			else:
				_add_quad(
					surf_tool, ledge[i], redge[i], redge[i + 1], ledge[i + 1],
					uv_tl, uv_tr, uv_br, uv_bl
				)
	else:
		var uv_u := CurveUtil.calc_arc_length_uv(ledge, uv_tile_size)
		for i: int in range(point_count - 1):
			var v_left := 0.0
			var v_right_a := 0.0
			var v_right_b := 0.0
			if uniform_width > 0.0:
				v_right_a = uniform_width / uv_tile_size
				v_right_b = v_right_a
			else:
				v_right_a = ledge[i].distance_to(redge[i]) * t
				v_right_b = ledge[i + 1].distance_to(redge[i + 1]) * t
			if flip:
				_add_quad_flipped(
					surf_tool, ledge[i], redge[i], redge[i + 1], ledge[i + 1],
					Vector2(uv_u[i], v_left), Vector2(uv_u[i], v_right_a),
					Vector2(uv_u[i + 1], v_right_b), Vector2(uv_u[i + 1], v_left)
				)
			else:
				_add_quad(
					surf_tool, ledge[i], redge[i], redge[i + 1], ledge[i + 1],
					Vector2(uv_u[i], v_left), Vector2(uv_u[i], v_right_a),
					Vector2(uv_u[i + 1], v_right_b), Vector2(uv_u[i + 1], v_left)
				)
	if generate_normal:
		surf_tool.generate_normals()
	return surf_tool


# @AI:BLOCK tags=mesh,polygon,triangulate,merge
# @AI:SCHEMA triangulated: polygon:PackedVector2Array ; indices:PackedInt32Array ; hull:bool
# @AI:FN =>mesh/road/context/mesh_context.gd:_fill_loop
## triangulate a simple ring; self-intersecting input falls back to its convex hull
# @AI:WHY hull flag: the hull reorders vertices, so any per-vertex payload (elevation) is stale
static func triangulate(polygon: PackedVector2Array) -> Dictionary:
	var result := {"polygon": polygon, "indices": PackedInt32Array(), "hull": false}
	if polygon.size() < 3:
		return result
	var indices := Geometry2D.triangulate_polygon(polygon)
	if not indices.is_empty():
		result["indices"] = indices
		return result
	var hull := Geometry2D.convex_hull(polygon)
	if hull.size() < 3:
		return result
	indices = Geometry2D.triangulate_polygon(hull)
	if indices.is_empty():
		hull.reverse()
		indices = Geometry2D.triangulate_polygon(hull)
	result["polygon"] = hull
	result["indices"] = indices
	result["hull"] = true
	return result


# @AI:SPARE
## polygon -> ArrayMesh triangulated on xz, world-position UV; fan fallback on failure
static func fill_polygon(vertices: PackedVector3Array, uv_tile_size := ASPHALT_UV_SIZE) -> ArrayMesh:
	assert(vertices.size() >= 3, "polygon needs at least 3 vertices")
	assert(not is_equal_approx(uv_tile_size, 0.0), "uv_tile_size must be non-zero")
	var points_2d := PointUtil.to_xz(vertices)
	var point_count := vertices.size()
	var uvs := PackedVector2Array()
	uvs.resize(point_count)
	var t := 1.0 / uv_tile_size
	for i: int in range(point_count):
		uvs[i] = Vector2(points_2d[i].x * t, points_2d[i].y * t)
	var surf_tool := SurfaceTool.new()
	surf_tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	var indices := Geometry2D.triangulate_polygon(points_2d)
	if indices.is_empty():
		# @AI:WHY fan fallback: triangulate_polygon fails on self-intersecting input
		for i: int in range(1, point_count - 1):
			surf_tool.set_uv(uvs[0])
			surf_tool.add_vertex(vertices[0])
			surf_tool.set_uv(uvs[i])
			surf_tool.add_vertex(vertices[i])
			surf_tool.set_uv(uvs[i + 1])
			surf_tool.add_vertex(vertices[i + 1])
	else:
		for idx: int in indices:
			surf_tool.set_uv(uvs[idx])
			surf_tool.add_vertex(vertices[idx])
	surf_tool.generate_normals()
	return surf_tool.commit()


# @AI:SPARE
## append every surface of meshes into one ArrayMesh
static func merge_meshes(meshes: Array[ArrayMesh]) -> ArrayMesh:
	var merged := ArrayMesh.new()
	for mesh: ArrayMesh in meshes:
		for i: int in range(mesh.get_surface_count()):
			merged.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, mesh.surface_get_arrays(i))
	return merged
