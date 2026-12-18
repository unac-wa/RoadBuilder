class_name RoadPolygon
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=polygon_kernel|deps=geometry2d_util.gd|callers=junction/junction_hull.gd,road_mesh_builder.gd,mesh_quality.gd|risk=4
#@ai:tags=polygon,simple,collinear,winding,convex.hull,ear.clipping,triangulate,area
# @AI:INVARIANT every entry point is static and pure: no node, no graph, no mesh, no log
# @AI:INVARIANT planar XZ only: inputs are Vector2, y is carried by the caller
# @AI:WHY one canonical copy: the hull, the loop guard and the new triangulator must agree on epsilon
# @AI:HAZARD ear clipping needs a simple polygon: call normalize first, the result is otherwise empty

# @AI:VAR geometry epsilon: two points or two direction pairs closer than this count as one
const EPS := 1e-4
# @AI:VAR collinear drop: a middle point whose cross product stays under this is redundant
const COLLINEAR_EPS := 1e-6
# @AI:VAR ear clipping guard: a malformed loop must never spin
const EAR_LIMIT := 4096


# @AI:FN <=junction/junction_panel.gd:build_loop ; drop duplicates and collinear middles, orient CCW
# @AI:WHY winding first then drop: a reversed loop drops the other middle point of a hairpin
# @AI:BOUNDARY returns an empty array when fewer than three distinct points survive
static func normalize(loop: PackedVector2Array, eps := EPS) -> PackedVector2Array:
	var deduped := Geometry2DUtil.dedupe_ring_2d(loop, eps)
	if deduped.size() < 3:
		return PackedVector2Array()
	if signed_area(deduped) < 0.0:
		deduped.reverse()
	var result := PackedVector2Array()
	var count := deduped.size()
	for i in count:
		var previous := deduped[(i - 1 + count) % count]
		var current := deduped[i]
		var next := deduped[(i + 1) % count]
		var left := current - previous
		var right := next - current
		if left.length_squared() < eps * eps or right.length_squared() < eps * eps:
			continue
		if absf(left.x * right.y - left.y * right.x) <= COLLINEAR_EPS * maxf(left.length(), 1.0):
			continue
		result.append(current)
	if result.size() < 3:
		return PackedVector2Array()
	return result


# @AI:FN <=normalize, junction_hull.is_simple ; +area == CCW
static func signed_area(loop: PackedVector2Array) -> float:
	var count := loop.size()
	if count < 3:
		return 0.0
	var area := 0.0
	for i in count:
		var a := loop[i]
		var b := loop[(i + 1) % count]
		area += a.x * b.y - b.x * a.y
	return area * 0.5


# @AI:FN <=junction_hull.is_simple, normalize ; false when two non adjacent edges cross
# @AI:WHY crossings are the fold signature of a reversed fillet: the panel would self shade
static func is_simple(loop: PackedVector2Array) -> bool:
	var count := loop.size()
	if count < 3:
		return false
	for i in count:
		var a0 := loop[i]
		var a1 := loop[(i + 1) % count]
		if a0.distance_squared_to(a1) <= EPS * EPS:
			return false
		for j in range(i + 1, count):
			# @AI:WHY shared vertex: adjacent edges always touch, only far pairs may cross
			if j == (i + 1) % count or (j + 1) % count == i:
				continue
			if segments_cross(a0, a1, loop[j], loop[(j + 1) % count]):
				return false
	return true


# @AI:FN <=junction_hull.convex_hull ; monotone chain, CCW, collinear points dropped
# @AI:INVARIANT the result is the outer bound of every input point: a convex hull, never a star
static func convex_hull(points: PackedVector2Array) -> PackedVector2Array:
	if points.size() < 3:
		return points.duplicate()
	# @AI:WHY Array: PackedVector2Array has no sort_custom, the hull walk needs sorted input
	var sorted: Array[Vector2] = []
	sorted.assign(points)
	sorted.sort_custom(_point_less)
	var lower := PackedVector2Array()
	for point in sorted:
		while lower.size() >= 2 and _cross(lower[lower.size() - 2], lower[lower.size() - 1], point) <= EPS:
			lower.remove_at(lower.size() - 1)
		lower.append(point)
	var upper := PackedVector2Array()
	for index in range(sorted.size() - 1, -1, -1):
		var point := sorted[index]
		while upper.size() >= 2 and _cross(upper[upper.size() - 2], upper[upper.size() - 1], point) <= EPS:
			upper.remove_at(upper.size() - 1)
		upper.append(point)
	lower.remove_at(lower.size() - 1)
	upper.remove_at(upper.size() - 1)
	lower.append_array(upper)
	return lower


# @AI:FN <=road_mesh_base._fill_loop ; simple ring to triangle indices, builtin first then ear clipping
# @AI:WHY builtin first: Geometry2D is C++ and already validates simplicity, the ear walk is the fallback
# @AI:HAZARD a non simple loop returns an empty array: the caller must decide the hull fallback
static func triangulate(loop: PackedVector2Array) -> PackedInt32Array:
	if loop.size() < 3:
		return PackedInt32Array()
	if absf(signed_area(loop)) < EPS * EPS:
		return PackedInt32Array()
	var indices := Geometry2D.triangulate_polygon(loop)
	if not indices.is_empty():
		return indices
	return _ear_clip(loop)


# @AI:FN <=triangulate ; robust fallback: ear clipping over a verified simple loop
# @AI:INVARIANT output indices address the input array, winding is normalized by SurfaceBuilder
static func _ear_clip(loop: PackedVector2Array) -> PackedInt32Array:
	var result := PackedInt32Array()
	var count := loop.size()
	if not is_simple(loop):
		return result
	var ccw := signed_area(loop) > 0.0
	var live := PackedInt32Array()
	live.resize(count)
	for i in count:
		live[i] = i
	var guard := 0
	while live.size() > 3 and guard < EAR_LIMIT:
		guard += 1
		var ear := _find_ear(loop, live, ccw)
		if ear == -1:
			# @AI:WHY degenerate ear: a near collinear triple is clipped on the spot, FIST does the same
			var flat := _find_flat(loop, live)
			if flat == -1:
				result.clear()
				return result
			live.remove_at(flat)
			continue
		var prev := live[(ear - 1 + live.size()) % live.size()]
		var next := live[(ear + 1) % live.size()]
		result.append(prev)
		result.append(live[ear])
		result.append(next)
		live.remove_at(ear)
	if live.size() != 3:
		result.clear()
		return result
	result.append(live[0])
	result.append(live[1])
	result.append(live[2])
	return result


# @AI:FN <=triangulate ; first convex vertex whose triangle holds no other live vertex
static func _find_ear(loop: PackedVector2Array, live: PackedInt32Array, ccw: bool) -> int:
	var count := live.size()
	for slot in count:
		var prev := loop[live[(slot - 1 + count) % count]]
		var current := loop[live[slot]]
		var next := loop[live[(slot + 1) % count]]
		var cross := _cross(prev, current, next)
		var convex := (cross > EPS) if ccw else (cross < -EPS)
		if not convex:
			continue
		if _holds_point(loop, live, slot, prev, current, next):
			continue
		return slot
	return -1


# @AI:FN <=triangulate ; slot of the flattest vertex, dropped to break a collinear deadlock
static func _find_flat(loop: PackedVector2Array, live: PackedInt32Array) -> int:
	var count := live.size()
	var best := -1
	var best_cross := INF
	for slot in count:
		var prev := loop[live[(slot - 1 + count) % count]]
		var current := loop[live[slot]]
		var next := loop[live[(slot + 1) % count]]
		var magnitude := absf(_cross(prev, current, next))
		if magnitude < best_cross:
			best_cross = magnitude
			best = slot
	return best


# @AI:FN <=_find_ear ; true when any other live vertex sits inside the candidate triangle
static func _holds_point(loop: PackedVector2Array, live: PackedInt32Array, slot: int, a: Vector2, b: Vector2, c: Vector2) -> bool:
	var count := live.size()
	for other in count:
		if other == slot or other == (slot - 1 + count) % count or other == (slot + 1) % count:
			continue
		if _point_in_triangle(loop[live[other]], a, b, c):
			return true
	return false


# @AI:FN <=_holds_point ; inclusive barycentric test, a vertex on an edge blocks the ear
static func _point_in_triangle(p: Vector2, a: Vector2, b: Vector2, c: Vector2) -> bool:
	var d1 := _cross(a, b, p)
	var d2 := _cross(b, c, p)
	var d3 := _cross(c, a, p)
	var has_neg := d1 < -EPS or d2 < -EPS or d3 < -EPS
	var has_pos := d1 > EPS or d2 > EPS or d3 > EPS
	return not (has_neg and has_pos)


# @AI:FN <=road_mesh_builder._sample_edge ; true when a sampled centreline crosses itself
# @AI:WHY a manual handle can loop: the swept ribbon would overlap and weld into a non manifold surface
# @AI:BOUNDARY adjacent segments share a vertex by design, only pairs two apart are tested
static func polyline_self_intersects(points: PackedVector3Array) -> bool:
	var count := points.size()
	if count < 4:
		return false
	for i in range(count - 1):
		var a0 := PointUtil.point_to_xz(points[i])
		var a1 := PointUtil.point_to_xz(points[i + 1])
		for j in range(i + 2, count - 1):
			if a0.distance_squared_to(PointUtil.point_to_xz(points[j + 1])) <= EPS * EPS:
				continue
			var b0 := PointUtil.point_to_xz(points[j])
			var b1 := PointUtil.point_to_xz(points[j + 1])
			if segments_cross(a0, a1, b0, b1):
				return true
	return false


# @AI:FN <=is_simple ; proper crossing only: a touching or collinear pair stays simple
static func segments_cross(a0: Vector2, a1: Vector2, b0: Vector2, b1: Vector2) -> bool:
	var hit := Geometry2DUtil.segment_intersection(a0, a1, b0, b1, EPS)
	if hit.kind != Geometry2DUtil.SegmentHit.Kind.POINT:
		return false
	return hit.lambda > 0.0 and hit.lambda < 1.0 and hit.mu > 0.0 and hit.mu < 1.0


# @AI:FN <=convex_hull ; 2D cross product of o->a and o->b
static func _cross(o: Vector2, a: Vector2, b: Vector2) -> float:
	return (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)


# @AI:FN <=convex_hull ; lexicographic order: x first, then y
static func _point_less(a: Vector2, b: Vector2) -> bool:
	if is_equal_approx(a.x, b.x):
		return a.y < b.y
	return a.x < b.x
