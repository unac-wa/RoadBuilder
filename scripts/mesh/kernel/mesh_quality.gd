class_name MeshQuality
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=mesh_validator|deps=road_polygon.gd|callers=road_mesh_builder.gd,tests/test_mesh_kernel.gd|risk=3
#@ai:tags=mesh,quality,degenerate,flipped,non.manifold,watertight,weld,report,validate
# @AI:INVARIANT every entry point is static and read only: no buffer is modified
# @AI:INVARIANT topology uses welded position keys, not the append only vertex order
# @AI:WHY per part validation: the junction asphalt overlaps the arm by design, a merged mesh is never manifold
# @AI:CONSTRAINT run in debug or on export only: one Dictionary walk per triangle is too heavy per frame

# @AI:VAR weld cell size, metres: two vertices closer than this count as one topology node
const WELD_TOL := 0.001
# @AI:VAR degenerate area floor, square metres: below this the triangle renders as nothing
const AREA_EPS := 1e-8
# @AI:VAR normal agreement floor: a face normal along the stored normal is a flip
const FLIP_DOT := 0.001
# @AI:INVARIANT SurfaceBuilder writes winding so the face normal OPPOSES the stored normal
# @AI:WHY Godot front faces are clockwise: a surface facing `normal` stores the reversed cross product
const FLIP_OPPOSES := true
# @AI:VAR edge multiplicity: 2 is a closed seam, 1 is a legitimate border, above 2 is non manifold
const MANIFOLD_MAX := 2
# @AI:VAR defect trace: first positions of each defect class, enough to locate the part by eye
const TRACE_LIMIT := 8


# @AI:VAR one validation result: counts, area spread and a printable line
class Report extends RefCounted:
	var triangles := 0
	var vertices := 0
	var layer := ""
	var handle := 0
	var degenerate := 0
	var flipped := 0
	var duplicate := 0
	var non_manifold := 0
	var open_edges := 0
	var inconsistent := 0
	var invalid := 0
	var min_area := INF
	var max_area := 0.0
	var min_edge := INF
	var max_edge := 0.0
	# @AI:VAR first defect positions in world space, capped at TRACE_LIMIT
	var traces := PackedVector3Array()

	# @AI:FN <=analyze ; record one defect position, capped
	func note(point: Vector3) -> void:
		if traces.size() < TRACE_LIMIT:
			traces.append(point)

	# @AI:FN <=road_mesh_builder, tests ; true when no defect was found
	func is_clean() -> bool:
		return degenerate == 0 and flipped == 0 and duplicate == 0 and non_manifold == 0 and inconsistent == 0 and invalid == 0

	# @AI:FN <=debug log, test output ; one line, ASCII, stable key order
	func summary() -> String:
		return "tri=%d vert=%d degenerate=%d flipped=%d duplicate=%d nonmanifold=%d open=%d inconsistent=%d invalid=%d area=[%.6f,%.3f] edge=[%.4f,%.3f]" % [
			triangles, vertices, degenerate, flipped, duplicate, non_manifold, open_edges,
			inconsistent, invalid, min_area if is_finite(min_area) else 0.0,
			max_area, min_edge if is_finite(min_edge) else 0.0, max_edge,
		]


# @AI:FN <=road_mesh_builder._finish_rebuild debug hook ; full report of one part
# @AI:WHY requested normals: the builder flips winding to match them, so a mismatch is a real defect
static func analyze(verts: PackedVector3Array, normals: PackedVector3Array, tol := WELD_TOL) -> Report:
	var report := Report.new()
	report.vertices = verts.size()
	if verts.size() % 3 != 0 or normals.size() != verts.size():
		report.invalid += 1
		return report
	var weld := tol
	var ids := {}
	var node_pos := {}
	var edges := {}
	var faces := {}
	var tri_count := verts.size() / 3
	for tri in tri_count:
		var base := tri * 3
		var a := verts[base]
		var b := verts[base + 1]
		var c := verts[base + 2]
		if not _is_finite(a) or not _is_finite(b) or not _is_finite(c):
			report.invalid += 1
			report.note(a)
			continue
		var cross := (b - a).cross(c - a)
		var area := cross.length() * 0.5
		if area <= AREA_EPS:
			report.degenerate += 1
			report.note(a)
			continue
		report.triangles += 1
		report.min_area = minf(report.min_area, area)
		report.max_area = maxf(report.max_area, area)
		report.min_edge = minf(report.min_edge, minf(a.distance_to(b), minf(b.distance_to(c), c.distance_to(a))))
		report.max_edge = maxf(report.max_edge, maxf(a.distance_to(b), maxf(b.distance_to(c), c.distance_to(a))))
		var stored := (normals[base] + normals[base + 1] + normals[base + 2]) / 3.0
		# @AI:WHY strict inequality: a mirrored normal has to be counted, a perpendicular wall is legal
		var agreement := cross.dot(stored)
		var threshold := FLIP_DOT * cross.length() * maxf(stored.length(), 0.0001)
		if (agreement > threshold) if FLIP_OPPOSES else (agreement < -threshold):
			report.flipped += 1
			report.note(a)
		var ia := _weld_id(ids, node_pos, a, weld)
		var ib := _weld_id(ids, node_pos, b, weld)
		var ic := _weld_id(ids, node_pos, c, weld)
		var face := Vector3i(mini(ia, mini(ib, ic)), _mid(ia, ib, ic), maxi(ia, maxi(ib, ic)))
		if faces.has(face):
			report.duplicate += 1
			report.note(a)
		else:
			faces[face] = true
		_count_edge(edges, ia, ib)
		_count_edge(edges, ib, ic)
		_count_edge(edges, ic, ia)
	for key: Vector2i in edges:
		var record: int = edges[key]
		var count := record & 0xFFFF
		var same_dir := (record >> 16) & 0xFFFF
		if count > MANIFOLD_MAX:
			report.non_manifold += 1
			report.note(node_pos.get(key.x, Vector3.ZERO))
		elif count == 1:
			report.open_edges += 1
		# @AI:WHY same_dir == 1 is the healthy pair: one triangle walks a->b, the other b->a
		elif same_dir != 1:
			report.inconsistent += 1
			report.note(node_pos.get(key.x, Vector3.ZERO))
			report.note(node_pos.get(key.y, Vector3.ZERO))
	return report


# @AI:FN <=analyze ; weld a position to a stable integer node id and remember its position
# @AI:WHY Vector3i key: rounding to the cell absorbs the float noise of two mirrored samples
static func _weld_id(ids: Dictionary, node_pos: Dictionary, point: Vector3, tol: float) -> int:
	var key := Vector3i(
		roundi(point.x / tol),
		roundi(point.y / tol),
		roundi(point.z / tol)
	)
	if ids.has(key):
		return ids[key]
	var id := ids.size()
	ids[key] = id
	node_pos[id] = point
	return id


# @AI:FN <=analyze ; count one undirected edge and its repeated direction
# @AI:SCHEMA record: low 16 bits = count ; high 16 bits = same direction count
static func _count_edge(edges: Dictionary, a: int, b: int) -> void:
	var key := Vector2i(mini(a, b), maxi(a, b))
	var record: int = edges.get(key, 0)
	var count := (record & 0xFFFF) + 1
	var same_dir := (record >> 16) & 0xFFFF
	if a > b:
		same_dir += 1
	edges[key] = (same_dir << 16) | count


# @AI:FN <=analyze ; middle value of three ids, the duplicate face key needs a sorted triple
static func _mid(a: int, b: int, c: int) -> int:
	return maxi(mini(a, b), mini(maxi(a, b), c))


# @AI:FN <=analyze ; reject a NaN or INF vertex before it poisons the bounds
static func _is_finite(point: Vector3) -> bool:
	return is_finite(point.x) and is_finite(point.y) and is_finite(point.z)
