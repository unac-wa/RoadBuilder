class_name JunctionGeometryUtil
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=junction.geometry|deps=geometry2d_util.gd|callers=none|risk=5
#@ai:tags=junction,corner,cut,recede,ring,bezier,group,intersect,bbox
# @AI:INVARIANT plane=Vector2(x=world.x ,y=world.z) ; caller projects
# @AI:INVARIANT all members static ; no instance state
# @AI:INVARIANT boundaries passed in ; this file never offsets
# @AI:INVARIANT chapter 2..6 only ; ramp chapter 7 excluded
# @AI:INVARIANT caches own boxes , units and cumulative ; built once per group
# @AI:CONSTRAINT degenerate input -> empty / ZERO ; never NaN

enum Side { LEFT, RIGHT }
enum Relation { R1, R2, R3, R4, R5, R6 }
enum GroupType { NONE, CROSS, TEE, ELL, MERGE, CONTAIN }
enum RingEdgeKind { TRANSITION, FACE, ARC_SLICE }

# @AI:VAR eps: judging tolerance shared with Geometry2DUtil
const EPS := Geometry2DUtil.EPS

# @AI:VAR corner_dedup: corner merge distance ; must stay far below group rho
const CORNER_DEDUP := 1e-3


# @AI:SCHEMA RoadData: id:int ; center:Vector2[] ; left:Vector2[] ; right:Vector2[] ; half_left:float ; half_right:float
# @AI:INVARIANT center planar ; left/right offset polylines supplied by caller
class RoadData:
	var id := 0

	var center := PackedVector2Array()
	var left := PackedVector2Array()
	var right := PackedVector2Array()

	var half_left := 0.0
	var half_right := 0.0


# @AI:SCHEMA RoadEdge: index:int ; road:int ; side:Side ; pts:Vector2[]
# @AI:INVARIANT index = position inside the group edge array
class RoadEdge:
	var index := 0

	var road := 0
	var side := Side.LEFT

	var pts := PackedVector2Array()


# @AI:SCHEMA EdgeCache: edge:int ; road:int ; pts:Vector2[] ; units:Vector2[] ; boxes:Rect2[] ; cumulative:PackedFloat32Array
# @AI:INVARIANT boxes[i] = AABB of segment i ; units[i] = unit direction of segment i
class EdgeCache:
	var edge := -1
	var road := -1

	var pts := PackedVector2Array()
	var units := PackedVector2Array()

	var boxes: Array[Rect2] = []

	var cumulative := PackedFloat32Array()


# @AI:SCHEMA SegmentPair: segment_a:int ; segment_b:int ; lambda_a:float ; lambda_b:float ; point_a:Vector2 ; point_b:Vector2 ; distance:float
# @AI:INVARIANT distance INF -> no segment pair found
class SegmentPair:
	var segment_a := 0
	var segment_b := 0

	var lambda_a := 0.0
	var lambda_b := 0.0

	var point_a := Vector2.ZERO
	var point_b := Vector2.ZERO

	var distance := INF


# @AI:SCHEMA CornerCandidate: point:Vector2 ; is_anchor:bool
# @AI:INVARIANT is_anchor -> parallel pair ; never cut , ring end only
class CornerCandidate:
	var point := Vector2.ZERO

	var is_anchor := false


# @AI:SCHEMA RayHit: found:bool ; point:Vector2 ; distance:float ; edge:int ; segment:int ; edge_param:float
class RayHit:
	var found := false

	var point := Vector2.ZERO
	var distance := INF

	var edge := -1
	var segment := -1

	var edge_param := 0.0


# @AI:SCHEMA EdgeCut: deleted:Vector2[] ; keep_lo:Vector2[] ; keep_hi:Vector2[]
# @AI:INVARIANT keep_lo ends at tau_minus ; keep_hi starts at tau_plus
class EdgeCut:
	var deleted := PackedVector2Array()

	var keep_lo := PackedVector2Array()
	var keep_hi := PackedVector2Array()


# @AI:SCHEMA RecededEdge: keep_lo:Vector2[] ; keep_hi:Vector2[] ; tau_minus:float ; tau_plus:float ; d:float ; absorbed_lo:bool ; absorbed_hi:bool
# @AI:INVARIANT absorbed_lo -> keep_lo empty ; absorbed_hi -> keep_hi empty
class RecededEdge:
	var keep_lo := PackedVector2Array()
	var keep_hi := PackedVector2Array()

	var tau_minus := 0.0
	var tau_plus := 1.0

	var d := 0.0

	var absorbed_lo := false
	var absorbed_hi := false


# @AI:SCHEMA RingVertex: point:Vector2 ; road:int ; edge:int ; tau:float ; is_anchor:bool
class RingVertex:
	var point := Vector2.ZERO

	var road := 0
	var edge := 0

	var tau := 0.0

	var is_anchor := false


# @AI:SCHEMA CenterCut: keep_lo:Vector2[] ; keep_hi:Vector2[] ; deleted:Vector2[]
class CenterCut:
	var keep_lo := PackedVector2Array()
	var keep_hi := PackedVector2Array()

	var deleted := PackedVector2Array()


# @AI:BLOCK tags=intersect,hit,grouping

# @AI:WHY verdict on unit directions ; segment length must not change it
static func is_parallel(dir_a: Vector2, dir_b: Vector2, sigma_parallel: float) -> bool:
	var unit_a := Geometry2DUtil.safe_normalized(dir_a)
	var unit_b := Geometry2DUtil.safe_normalized(dir_b)

	if unit_a == Vector2.ZERO or unit_b == Vector2.ZERO:
		return true

	return absf(unit_a.cross(unit_b)) < sigma_parallel


# @AI:WHY box gap bounds segment distance ; skip pairs already farther than best
# @AI:INVARIANT empty input -> distance INF ; exits at EPS
static func nearest_segment_pair(a: PackedVector2Array, b: PackedVector2Array) -> SegmentPair:
	var pair := SegmentPair.new()

	if a.is_empty() or b.is_empty():
		return pair

	var cache_a := _build_cache(a)
	var cache_b := _build_cache(b)
	var count_a := maxi(cache_a.boxes.size(), 1)
	var count_b := maxi(cache_b.boxes.size(), 1)
	var has_boxes := not cache_a.boxes.is_empty() and not cache_b.boxes.is_empty()

	for i in range(count_a):
		var a0 := a[i]
		var a1 := a[mini(i + 1, a.size() - 1)]

		for j in range(count_b):
			if has_boxes and not _boxes_touch(cache_a.boxes[i], cache_b.boxes[j], pair.distance):
				continue

			var b0 := b[j]
			var b1 := b[mini(j + 1, b.size() - 1)]

			var params := Geometry2DUtil.segment_closest_params(a0, a1, b0, b1)
			var point_a := a0.lerp(a1, params.x)
			var point_b := b0.lerp(b1, params.y)
			var distance := point_a.distance_to(point_b)

			if distance >= pair.distance:
				continue

			pair.segment_a = i
			pair.segment_b = j
			pair.lambda_a = params.x
			pair.lambda_b = params.y
			pair.point_a = point_a
			pair.point_b = point_b
			pair.distance = distance

			if distance <= EPS:
				return pair

	return pair


# @AI:WHY R6 pair has no crossing ; midpoint of the witness pair joins the hit set
static func witness_midpoint(pair: SegmentPair) -> Vector2:
	return (pair.point_a + pair.point_b) * 0.5


# @AI:WHY bbox rejects non touching segments before the exact solve
# @AI:CONSTRAINT shallow crossing below sigma_parallel rejected ; collinear overlap kept
static func polyline_pair_hits(a: PackedVector2Array, b: PackedVector2Array, eps: float, sigma_parallel: float) -> PackedVector2Array:
	var hits := PackedVector2Array()

	if a.size() < 2 or b.size() < 2:
		return hits

	var cache_a := _build_cache(a)
	var cache_b := _build_cache(b)
	var buckets := {}

	for i in range(cache_a.boxes.size()):
		var a0 := cache_a.pts[i]
		var a1 := cache_a.pts[i + 1]
		var unit_a := cache_a.units[i]

		for j in range(cache_b.boxes.size()):
			if not _boxes_touch(cache_a.boxes[i], cache_b.boxes[j], eps):
				continue

			var b0 := cache_b.pts[j]
			var b1 := cache_b.pts[j + 1]
			var parallel := absf(unit_a.cross(cache_b.units[j])) < sigma_parallel

			var hit := Geometry2DUtil.segment_intersection(a0, a1, b0, b1, eps)

			if hit.kind == Geometry2DUtil.SegmentHit.Kind.POINT:
				if parallel:
					continue
				hits = _push_unique(buckets, hits, hit.point, eps)
				continue

			if hit.kind == Geometry2DUtil.SegmentHit.Kind.OVERLAP:
				hits = _push_unique(buckets, hits, hit.point, eps)
				hits = _push_unique(buckets, hits, hit.other, eps)
				continue

			if parallel:
				continue

			var params := Geometry2DUtil.segment_closest_params(a0, a1, b0, b1)
			var point_a := a0.lerp(a1, params.x)
			var point_b := b0.lerp(b1, params.y)

			if point_a.distance_to(point_b) > eps:
				continue

			hits = _push_unique(buckets, hits, point_a, eps)
			hits = _push_unique(buckets, hits, point_b, eps)

	return hits


# @AI:WHY sqrt(12*lambda1) restores arc length from principal deviation
# @AI:INVARIANT lambda2 = 0 -> ratio INF ; fewer than 2 points never line like
static func is_line_like_group(points: PackedVector2Array, kappa_max: float, length_min: float) -> bool:
	if points.size() < 2:
		return false

	var eigenvalues := Geometry2DUtil.pca_eigenvalues(points)
	var ratio := INF if eigenvalues.y <= EPS else eigenvalues.x / eigenvalues.y

	return ratio > kappa_max and sqrt(12.0 * eigenvalues.x) > length_min


# @AI:WHY line like group takes the witness midpoint ; mean drifts along the band
static func group_center(points: PackedVector2Array, is_line_like: bool, line_like_point: Vector2) -> Vector2:
	if is_line_like:
		return line_like_point

	return Geometry2DUtil.points_centroid(points)


# @AI:INVARIANT one param per hit ; cumulative table built once
static func hit_params(pts: PackedVector2Array, hits: PackedVector2Array) -> PackedFloat32Array:
	var params := PackedFloat32Array()
	params.resize(hits.size())

	var cumulative := Geometry2DUtil.polyline_cumulative_lengths(pts)

	for i in range(hits.size()):
		params[i] = Geometry2DUtil.polyline_locate_nearest_with(pts, cumulative, hits[i]).param

	return params


# @AI:INVARIANT empty input -> 0 ; height mean of the group hits
static func group_height(hit_heights: PackedFloat32Array) -> float:
	if hit_heights.is_empty():
		return 0.0

	var sum := 0.0
	for height in hit_heights:
		sum += height

	return sum / float(hit_heights.size())


# @AI:WHY TEE end never produces a hit ; its endpoint becomes the fallback group
static func end_group_point(pts: PackedVector2Array, at_tail: bool) -> Vector2:
	if pts.is_empty():
		return Vector2.ZERO

	return pts[pts.size() - 1] if at_tail else pts[0]


# @AI:BLOCK tags=corner,boundary,ray

# @AI:WHY R3 splits by end count ; relation alone cannot tell TEE from ELL
static func group_type_of(relation: Relation, end_count: int) -> GroupType:
	match relation:
		Relation.R2, Relation.R6:
			return GroupType.CROSS
		Relation.R3:
			return GroupType.ELL if end_count >= 2 else GroupType.TEE
		Relation.R4:
			return GroupType.CONTAIN
		Relation.R5:
			return GroupType.MERGE
		_:
			return GroupType.NONE


# @AI:WHY stop at the first segment inside eps ; full scan wastes the search
static func group_road_ids(hits: PackedVector2Array, roads: Array[RoadData], eps: float) -> PackedInt32Array:
	var ids := PackedInt32Array()

	for road in roads:
		for hit in hits:
			if not _is_within_polyline(hit, road.center, eps):
				continue
			ids.append(road.id)
			break

	return ids


# @AI:SCHEMA order:e[2m]=left ; e[2m+1]=right ; index = edge id
static func build_edge_set(roads: Array[RoadData]) -> Array[RoadEdge]:
	var edges: Array[RoadEdge] = []

	for road in roads:
		var left := RoadEdge.new()
		left.index = edges.size()
		left.road = road.id
		left.side = Side.LEFT
		left.pts = road.left
		edges.append(left)

		var right := RoadEdge.new()
		right.index = edges.size()
		right.road = road.id
		right.side = Side.RIGHT
		right.pts = road.right
		edges.append(right)

	return edges


# @AI:WHY one pass builds boxes , units and cumulative ; queries reuse them
static func build_edge_cache(edge: RoadEdge) -> EdgeCache:
	return _build_cache(edge.pts, edge.index, edge.road)


static func build_edge_caches(edges: Array[RoadEdge]) -> Array[EdgeCache]:
	var caches: Array[EdgeCache] = []

	for edge in edges:
		caches.append(build_edge_cache(edge))

	return caches


# @AI:INVARIANT corner param = normalized arc of the nearest point on the edge
static func edge_param(pts: PackedVector2Array, p: Vector2) -> float:
	return Geometry2DUtil.polyline_locate_nearest(pts, p).param


# @AI:WHY thin entry for raw arrays ; caches built once inside
static func edge_pair_candidates(edge_a: PackedVector2Array, edge_b: PackedVector2Array, eps: float, sigma_parallel: float) -> Array[CornerCandidate]:
	return edge_pair_candidates_windowed(_build_cache(edge_a), _build_cache(edge_b), eps, sigma_parallel, 0.0, 1.0)


# @AI:WHY parallel pair falls back to the perpendicular anchor ; crossing jitters
# @AI:CONSTRAINT window limits candidates on edge a only ; anchor = parallel branch
static func edge_pair_candidates_windowed(cache_a: EdgeCache, cache_b: EdgeCache, eps: float, sigma_parallel: float, tau_lo_a: float, tau_hi_a: float) -> Array[CornerCandidate]:
	var candidates: Array[CornerCandidate] = []

	var count_b := cache_b.boxes.size()
	if cache_a.boxes.is_empty() or count_b < 1:
		return candidates

	var range_a := _segment_range(cache_a, tau_lo_a, tau_hi_a)
	var kept := PackedVector2Array()
	var buckets := {}

	for i in range(range_a.x, range_a.y + 1):
		var a0 := cache_a.pts[i]
		var a1 := cache_a.pts[i + 1]
		var unit_a := cache_a.units[i]

		for j in range(count_b):
			if not _boxes_touch(cache_a.boxes[i], cache_b.boxes[j], eps):
				continue

			var b0 := cache_b.pts[j]
			var b1 := cache_b.pts[j + 1]
			var parallel := absf(unit_a.cross(cache_b.units[j])) < sigma_parallel

			if not parallel:
				var hit := Geometry2DUtil.segment_intersection(a0, a1, b0, b1, eps)

				if hit.kind == Geometry2DUtil.SegmentHit.Kind.POINT:
					kept = _push_candidate(candidates, buckets, kept, hit.point, false, CORNER_DEDUP)
					continue

				if hit.kind == Geometry2DUtil.SegmentHit.Kind.OVERLAP:
					kept = _push_candidate(candidates, buckets, kept, hit.point, true, CORNER_DEDUP)
					kept = _push_candidate(candidates, buckets, kept, hit.other, true, CORNER_DEDUP)
					continue

			var params := Geometry2DUtil.segment_closest_params(a0, a1, b0, b1)
			var point_a := a0.lerp(a1, params.x)
			var point_b := b0.lerp(b1, params.y)

			if point_a.distance_to(point_b) > eps:
				continue

			kept = _push_candidate(candidates, buckets, kept, point_a, parallel, CORNER_DEDUP)

	return candidates


# @AI:INVARIANT cross road pairs only ; same road pair skipped
# @AI:CONSTRAINT window arrays sized = edges -> per edge ; else full range
static func group_corners(edges: Array[RoadEdge], eps: float, sigma_parallel: float, delta_q: float, tau_lo := PackedFloat32Array(), tau_hi := PackedFloat32Array()) -> Array[CornerCandidate]:
	var candidates: Array[CornerCandidate] = []
	var caches := build_edge_caches(edges)
	var kept := PackedVector2Array()
	var buckets := {}

	var has_window := tau_lo.size() == edges.size() and tau_hi.size() == edges.size()

	for i in range(edges.size()):
		var lo := 0.0
		var hi := 1.0

		if has_window:
			lo = tau_lo[i]
			hi = tau_hi[i]

		for j in range(i + 1, edges.size()):
			if edges[i].road == edges[j].road:
				continue

			for candidate in edge_pair_candidates_windowed(caches[i], caches[j], eps, sigma_parallel, lo, hi):
				kept = _push_candidate(candidates, buckets, kept, candidate.point, candidate.is_anchor, delta_q)

	return candidates


# @AI:SCHEMA returns [origin ,dir] ; dir = unit direction pointing outward
static func end_ray(pts: PackedVector2Array, at_tail: bool) -> PackedVector2Array:
	var ray := PackedVector2Array()

	if pts.size() < 2:
		return ray

	if at_tail:
		ray.append(pts[pts.size() - 1])
		ray.append(Geometry2DUtil.safe_normalized(pts[pts.size() - 1] - pts[pts.size() - 2]))
		return ray

	ray.append(pts[0])
	ray.append(Geometry2DUtil.safe_normalized(pts[0] - pts[1]))
	return ray


# @AI:WHY nearest u wins ; later hits cross the whole main road
# @AI:CONSTRAINT parallel segments dropped ; own road skipped ; far boxes pruned
static func ray_first_hit(origin: Vector2, dir: Vector2, caches: Array[EdgeCache], own_road: int, sigma_parallel: float) -> RayHit:
	var result := RayHit.new()

	var unit := Geometry2DUtil.safe_normalized(dir)
	if unit == Vector2.ZERO:
		return result

	for cache in caches:
		if cache.road == own_road or cache.boxes.is_empty():
			continue

		for i in range(cache.boxes.size()):
			if result.found and _box_distance(origin, cache.boxes[i]) >= result.distance:
				continue
			if absf(unit.cross(cache.units[i])) < sigma_parallel:
				continue

			var hit := Geometry2DUtil.ray_segment_intersection(origin, unit, cache.pts[i], cache.pts[i + 1], EPS)
			if hit.x == INF:
				continue
			if result.found and hit.x >= result.distance:
				continue

			result.found = true
			result.distance = hit.x
			result.point = origin + unit * hit.x
			result.edge = cache.edge
			result.segment = i
			result.edge_param = Geometry2DUtil.polyline_locate_nearest_with(cache.pts, cache.cumulative, result.point).param

	return result


# @AI:BLOCK tags=cut,gap,anchor

# @AI:CONSTRAINT params must come from corners only ; anchors never enter
static func sorted_edge_params(params: PackedFloat32Array) -> PackedFloat32Array:
	var sorted := params.duplicate()
	sorted.sort()

	return sorted


# @AI:INVARIANT empty -> (0 ,1) ; sorted params required by caller
static func gap_params(params: PackedFloat32Array) -> Vector2:
	if params.is_empty():
		return Vector2(0.0, 1.0)

	return Vector2(params[0], params[params.size() - 1])


# @AI:INVARIANT keep_lo = [0 ,tau_minus] ; keep_hi = [tau_plus ,1] ; deleted inside
static func cut_edge(pts: PackedVector2Array, tau_minus: float, tau_plus: float) -> EdgeCut:
	var cut := EdgeCut.new()
	var cumulative := Geometry2DUtil.polyline_cumulative_lengths(pts)

	cut.keep_lo = Geometry2DUtil.polyline_slice_with(pts, cumulative, 0.0, tau_minus)
	cut.keep_hi = Geometry2DUtil.polyline_slice_with(pts, cumulative, tau_plus, 1.0)
	cut.deleted = Geometry2DUtil.polyline_slice_with(pts, cumulative, tau_minus, tau_plus)

	return cut


# @AI:WHY single corner on an end road cuts toward that road end only
static func cut_edge_single_side(pts: PackedVector2Array, tau: float, at_tail: bool) -> EdgeCut:
	var cut := EdgeCut.new()
	var cumulative := Geometry2DUtil.polyline_cumulative_lengths(pts)

	if at_tail:
		cut.keep_lo = Geometry2DUtil.polyline_slice_with(pts, cumulative, 0.0, tau)
		cut.deleted = Geometry2DUtil.polyline_slice_with(pts, cumulative, tau, 1.0)
		return cut

	cut.keep_hi = Geometry2DUtil.polyline_slice_with(pts, cumulative, tau, 1.0)
	cut.deleted = Geometry2DUtil.polyline_slice_with(pts, cumulative, 0.0, tau)
	return cut


# @AI:WHY mirror point lands off the opposite edge ; second projection snaps it back
# @AI:INVARIANT normal taken from the owning segment ; results lie on the edges
static func cross_section_anchor(center: PackedVector2Array, opposite: PackedVector2Array, corner: Vector2, side_sign: float, full_width: float) -> Vector2:
	if center.size() < 2 or opposite.size() < 2:
		return corner

	var center_cumulative := Geometry2DUtil.polyline_cumulative_lengths(center)
	var sample := Geometry2DUtil.polyline_locate_nearest_with(center, center_cumulative, corner)
	var segment := mini(sample.segment, center.size() - 2)

	var normal := Geometry2DUtil.left_normal(center[segment + 1] - center[segment])
	var mirrored := corner - normal * (side_sign * full_width)
	var opposite_cumulative := Geometry2DUtil.polyline_cumulative_lengths(opposite)

	return Geometry2DUtil.polyline_locate_nearest_with(opposite, opposite_cumulative, mirrored).point


# @AI:WHY left edge mirrors by +1 ; right edge mirrors by -1
static func anchor_from_corner(center: PackedVector2Array, opposite: PackedVector2Array, corner: Vector2, side: Side, road: RoadData) -> Vector2:
	var side_sign := 1.0 if side == Side.LEFT else -1.0

	return cross_section_anchor(center, opposite, corner, side_sign, road.half_left + road.half_right)


# @AI:BLOCK tags=recede,arc,curb

# @AI:WHY short edge must survive ; residual = smaller kept side
static func residual_length(edge_length: float, tau_minus: float, tau_plus: float) -> float:
	return minf(edge_length * tau_minus, edge_length * (1.0 - tau_plus))


# @AI:CONSTRAINT half width keeps the cut outside the adjacent lane
static func recede_distance(width: float, curb_radius: float, margin: float, eta: float, residual: float) -> float:
	return minf(width * 0.5 + curb_radius + margin, eta * residual)


# @AI:WHY d = r*tan(theta/2) inverted ; right angle gives r = d
static func fillet_radius(cut_length: float, delta_theta: float) -> float:
	var half_tan := tan(clampf(absf(delta_theta), 0.0, PI) * 0.5)

	if half_tan <= EPS:
		return INF

	return absf(cut_length) / half_tan


# @AI:INVARIANT tau clamped to [0,1] ; absorbed flags mirror an empty keep side
static func recede_edge(pts: PackedVector2Array, tau_minus: float, tau_plus: float, d: float) -> RecededEdge:
	var result := RecededEdge.new()
	result.d = d

	var cumulative := Geometry2DUtil.polyline_cumulative_lengths(pts)
	if cumulative.is_empty():
		result.absorbed_lo = true
		result.absorbed_hi = true
		return result

	var edge_length := cumulative[cumulative.size() - 1]
	if edge_length <= EPS:
		result.absorbed_lo = true
		result.absorbed_hi = true
		return result

	var shift := absf(d) / edge_length
	var start := tau_minus - shift
	var end := tau_plus + shift

	result.absorbed_lo = start < 0.0
	result.absorbed_hi = end > 1.0

	result.tau_minus = clampf(start, 0.0, 1.0)
	result.tau_plus = clampf(end, 0.0, 1.0)

	if not result.absorbed_lo:
		result.keep_lo = Geometry2DUtil.polyline_slice_with(pts, cumulative, 0.0, result.tau_minus)
	if not result.absorbed_hi:
		result.keep_hi = Geometry2DUtil.polyline_slice_with(pts, cumulative, result.tau_plus, 1.0)

	return result


# @AI:WHY anchor recedes with its mirrored corner ; same arc keeps the face straight
static func shift_anchor_along_edge(pts: PackedVector2Array, anchor: Vector2, arc: float) -> Vector2:
	if pts.size() < 2:
		return anchor

	var cumulative := Geometry2DUtil.polyline_cumulative_lengths(pts)
	var t := Geometry2DUtil.polyline_locate_nearest_with(pts, cumulative, anchor).param
	var target := Geometry2DUtil.polyline_arc_at_with(pts, cumulative, t) + arc
	var param := Geometry2DUtil.polyline_param_at_arc_with(pts, cumulative, target)

	return Geometry2DUtil.polyline_locate_with(pts, cumulative, param).point


# @AI:BLOCK tags=centerline,face,cut

# @AI:WHY multiple hits resolved by distance to the junction center
# @AI:CONSTRAINT parallel or collinear face falls back to the nearest projection
static func face_center_param(face_a: Vector2, face_b: Vector2, center: PackedVector2Array, reference: Vector2) -> float:
	if center.size() < 2:
		return 0.0

	var cumulative := Geometry2DUtil.polyline_cumulative_lengths(center)
	var hits := Geometry2DUtil.segment_polyline_intersections(center, face_a, face_b, EPS)

	if not hits.is_empty():
		var best := hits[0]
		for hit in hits:
			if hit.distance_squared_to(reference) >= best.distance_squared_to(reference):
				continue
			best = hit
		return Geometry2DUtil.polyline_locate_nearest_with(center, cumulative, best).param

	var face := PackedVector2Array()
	face.append(face_a)
	face.append(face_b)

	var pair := nearest_segment_pair(center, face)
	if pair.distance == INF:
		return 0.0

	return Geometry2DUtil.polyline_locate_nearest_with(center, cumulative, pair.point_a).param


# @AI:INVARIANT keep_lo = [0 ,t_low] ; keep_hi = [t_high ,1] ; deleted inside
static func cut_centerline(center: PackedVector2Array, t_in: float, t_out: float) -> CenterCut:
	var result := CenterCut.new()
	var cumulative := Geometry2DUtil.polyline_cumulative_lengths(center)

	var t_low := minf(t_in, t_out)
	var t_high := maxf(t_in, t_out)

	result.keep_lo = Geometry2DUtil.polyline_slice_with(center, cumulative, 0.0, t_low)
	result.keep_hi = Geometry2DUtil.polyline_slice_with(center, cumulative, t_high, 1.0)
	result.deleted = Geometry2DUtil.polyline_slice_with(center, cumulative, t_low, t_high)

	return result


# @AI:BLOCK tags=ring,polar,transition

# @AI:WHY polar order is the panel traversal order ; ties fall back to input order
# @AI:CONSTRAINT corners must precede anchors so equal angle keeps corner first
static func ring_order(points: PackedVector2Array, center: Vector2) -> PackedVector2Array:
	return Geometry2DUtil.polar_sorted_points(points, center)


# @AI:SCHEMA returns start index i of every cross road pair (i ,i+1) ; wrap included
static func cross_road_pairs(road_of_vertex: PackedInt32Array) -> PackedInt32Array:
	var pairs := PackedInt32Array()
	var count := road_of_vertex.size()

	if count < 2:
		return pairs

	for i in range(count):
		if road_of_vertex[i] == road_of_vertex[(i + 1) % count]:
			continue
		pairs.append(i)

	return pairs


# @AI:WHY both corner ends point into the junction ; plus side flips the tangent
static func corner_direction(pts: PackedVector2Array, tau: float, is_plus: bool) -> Vector2:
	var tangent := Geometry2DUtil.polyline_tangent_at(pts, tau)

	return -tangent if is_plus else tangent


# @AI:INVARIANT result in [0 ,PI] ; ZERO on degenerate control direction
static func turn_angle(u_prev: Vector2, u_next: Vector2) -> float:
	var prev := Geometry2DUtil.safe_normalized(u_prev)
	var next := Geometry2DUtil.safe_normalized(u_next)

	if prev == Vector2.ZERO or next == Vector2.ZERO:
		return 0.0

	return acos(clampf(prev.dot(-next), -1.0, 1.0))


# @AI:SCHEMA returns sample_count + 1 points ; zero turn -> straight chord
static func transition_curve(v0: Vector2, u0: Vector2, d0: float, v1: Vector2, u1: Vector2, d1: float, sample_count: int) -> PackedVector2Array:
	if turn_angle(u0, u1) <= EPS:
		var chord := PackedVector2Array()
		chord.append(v0)
		chord.append(v1)
		return chord

	var control := Geometry2DUtil.bezier_control_points(v0, u0, v1, u1, d0, d1)

	return Geometry2DUtil.cubic_bezier_polyline(control[0], control[1], control[2], control[3], sample_count)


# @AI:BLOCK tags=ring,panel,height

# @AI:INVARIANT cross road -> transition ; same road two edges -> face ; same edge -> arc
static func ring_segment_kind(a: RingVertex, b: RingVertex) -> RingEdgeKind:
	if a.road != b.road:
		return RingEdgeKind.TRANSITION

	if a.edge != b.edge:
		return RingEdgeKind.FACE

	return RingEdgeKind.ARC_SLICE


# @AI:INVARIANT tau along the edge monotone ; anchor pair never uses a straight chord
static func ring_arc_slice(edge: RoadEdge, tau_a: float, tau_b: float) -> PackedVector2Array:
	return Geometry2DUtil.polyline_slice(edge.pts, tau_a, tau_b)


# @AI:WHY negative area means clockwise ; reversed copy keeps caller data intact
static func orient_ring_ccw(points: PackedVector2Array) -> PackedVector2Array:
	if Geometry2DUtil.polygon_signed_area(points) >= 0.0:
		return points.duplicate()

	return Geometry2DUtil.polygon_reversed(points)


# @AI:WHY denominator guarded by delta ; zero length edge would divide by zero
static func panel_height(v: Vector2, v_a: Vector2, v_b: Vector2, y_a: float, y_b: float, delta: float) -> float:
	var span := maxf(v_a.distance_to(v_b), delta)

	if span <= EPS:
		return y_a

	return lerpf(y_a, y_b, clampf(v_a.distance_to(v) / span, 0.0, 1.0))


# @AI:BLOCK tags=helper,internal

# @AI:WHY one pass builds boxes , units and cumulative
static func _build_cache(pts: PackedVector2Array, edge := -1, road := -1) -> EdgeCache:
	var cache := EdgeCache.new()
	cache.edge = edge
	cache.road = road
	cache.pts = pts
	cache.cumulative = Geometry2DUtil.polyline_cumulative_lengths(pts)

	var count := maxi(pts.size() - 1, 0)
	cache.units.resize(count)
	cache.boxes.resize(count)

	for i in range(count):
		var a := pts[i]
		var b := pts[i + 1]
		cache.units[i] = Geometry2DUtil.safe_normalized(b - a)
		cache.boxes[i] = Rect2(a, Vector2.ZERO).expand(b)

	return cache


# @AI:INVARIANT clamps to [0 ,last] ; empty cache -> (0 ,-1)
static func _segment_range(cache: EdgeCache, tau_lo: float, tau_hi: float) -> Vector2i:
	var last := cache.boxes.size() - 1
	if last < 0:
		return Vector2i(0, -1)

	var start := 0
	var end := last

	if tau_lo > 0.0:
		start = mini(Geometry2DUtil.polyline_locate_with(cache.pts, cache.cumulative, tau_lo).segment, last)
	if tau_hi < 1.0:
		end = maxi(Geometry2DUtil.polyline_locate_with(cache.pts, cache.cumulative, tau_hi).segment, 0)

	return Vector2i(mini(start, end), maxi(start, end))


# @AI:WHY 4 compares replace a full intersection solve for distant pairs
static func _boxes_touch(a: Rect2, b: Rect2, pad: float) -> bool:
	if a.position.x - pad > b.end.x or b.position.x - pad > a.end.x:
		return false
	if a.position.y - pad > b.end.y or b.position.y - pad > a.end.y:
		return false

	return true


static func _box_distance(p: Vector2, box: Rect2) -> float:
	var dx := maxf(maxf(box.position.x - p.x, 0.0), p.x - box.end.x)
	var dy := maxf(maxf(box.position.y - p.y, 0.0), p.y - box.end.y)

	return sqrt(dx * dx + dy * dy)


static func _cell_of(p: Vector2, cell: float) -> Vector2i:
	return Vector2i(floori(p.x / cell), floori(p.y / cell))


# @AI:WHY 3x3 neighbour scan ; cell size equals the merge threshold
static func _hashed_contains(buckets: Dictionary, kept: PackedVector2Array, p: Vector2, delta: float) -> bool:
	var cell := maxf(delta, EPS)
	var base := _cell_of(p, cell)
	var limit := delta * delta

	for dx in range(-1, 2):
		for dy in range(-1, 2):
			var key := base + Vector2i(dx, dy)
			if not buckets.has(key):
				continue
			for index in buckets[key]:
				if kept[index].distance_squared_to(p) <= limit:
					return true

	return false


static func _hashed_insert(buckets: Dictionary, kept: PackedVector2Array, p: Vector2, delta: float) -> PackedVector2Array:
	kept.append(p)

	var key := _cell_of(p, maxf(delta, EPS))
	var indices := PackedInt32Array()

	if buckets.has(key):
		indices = buckets[key]

	indices.append(kept.size() - 1)
	buckets[key] = indices

	return kept


static func _push_unique(buckets: Dictionary, kept: PackedVector2Array, p: Vector2, delta: float) -> PackedVector2Array:
	if _hashed_contains(buckets, kept, p, delta):
		return kept

	return _hashed_insert(buckets, kept, p, delta)


static func _push_candidate(candidates: Array[CornerCandidate], buckets: Dictionary, kept: PackedVector2Array, p: Vector2, is_anchor: bool, delta: float) -> PackedVector2Array:
	if _hashed_contains(buckets, kept, p, delta):
		return kept

	kept = _hashed_insert(buckets, kept, p, delta)

	var candidate := CornerCandidate.new()
	candidate.point = p
	candidate.is_anchor = is_anchor
	candidates.append(candidate)

	return kept


# @AI:WHY stop at the first segment inside eps ; full scan wastes the search
static func _is_within_polyline(p: Vector2, pts: PackedVector2Array, eps: float) -> bool:
	if pts.size() == 1:
		return p.distance_squared_to(pts[0]) <= eps * eps

	for i in range(pts.size() - 1):
		if Geometry2DUtil.distance_point_segment(p, pts[i], pts[i + 1]) <= eps:
			return true

	return false
