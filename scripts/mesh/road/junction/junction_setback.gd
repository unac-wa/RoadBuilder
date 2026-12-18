class_name JunctionSetback
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=junction_setback|deps=junction_config.gd,context/mesh_context.gd,road_graph.gd,junction_group.gd,road_geometry.gd,geometry2d_util.gd,curve_sample.gd,curve_frames.gd|callers=paint/mesh_node_paint.gd:collect_node_info|risk=4
#@ai:tags=junction,setback,retreat,boundary.hit,sidewalk,face.separate,trim,grid
# @AI:INVARIANT only raw_trim entries change: arms, corners and curves stay untouched
# @AI:INVARIANT no static state: two panels of one job never share a slot table
# @AI:INVARIANT every trim write stays under _room: ratio cap and the pair budget of its edge
# @AI:INVARIANT boundaries come from CurveSample: center + lat_out * (offset +- half_width - sidewalk)
# @AI:INVARIANT faces span outer sidewalk edges: identical to end_corners + sidewalk_start
# @AI:WHY spec 3.3/5.1/5.2: trim advances along arclength to the real left/right edge hit
# @AI:WHY sidewalk outer edges cross further out than asphalt: trim must cover both to avoid lap
# @AI:HAZARD boundary hit and face separate cover opposite cases: a miter corner vs a crossing pair
# @AI:HAZARD a pair that cannot separate leaves the panel loop self intersecting: hull fallback

# @AI:VAR iteration budget: base rounds and rounds per arm; trim only grows so stalls converge
const MAX_ROUNDS := 16
const ROUNDS_PER_ARM := 8
# @AI:VAR face scan: coarse step, loop guard and bisection depth of one retreat boundary search
const SCAN_STEP := 0.25
const SCAN_STEPS := 256
const BISECT_STEPS := 12
const HIT_EPS := 0.0001
# @AI:VAR below this segment count the pair query scans AABBs directly: grid build would not pay off
const GRID_MIN_SEGMENTS := 12
# @AI:VAR grid dimension cap: cell size grows with the polyline extent so cells stay bounded
const GRID_MAX_DIM := 96


# @AI:SCHEMA SegmentIndex: pts:Vector2[] ; s:float[] ; min_x/max_x/min_y/max_y:float[] per segment ; grid_*: flat CSR grid
# @AI:INVARIANT index is built once per arm slot in one apply ; never shared across panels or threads
# @AI:WHY AABB table plus lazy uniform grid: pair tests only visit segments near the query segment
class SegmentIndex extends RefCounted:
	var pts := PackedVector2Array()
	var s := PackedFloat32Array()
	var seg_count := 0

	# @AI:VAR per segment AABB: j covers pts[j] .. pts[j + 1] ; box_* is the whole polyline AABB
	var min_x := PackedFloat32Array()
	var max_x := PackedFloat32Array()
	var min_y := PackedFloat32Array()
	var max_y := PackedFloat32Array()
	var box_min_x := 0.0
	var box_max_x := 0.0
	var box_min_y := 0.0
	var box_max_y := 0.0

	# @AI:VAR lazy uniform grid over the whole polyline: flat CSR cells of segment ids
	var grid_ready := false
	var grid_cell := 1.0
	var grid_ox := 0.0
	var grid_oy := 0.0
	var grid_w := 1
	var grid_h := 1
	var grid_start := PackedInt32Array()
	var grid_items := PackedInt32Array()


# @AI:VAR one arm face: plane point = origin + dir * trim for the straight fallback
# @AI:WHY local copy: raw_trim carries numbers only, the solver also needs the arm frame
class ArmSlot extends RefCounted:
	var index := -1
	var edge := -1
	var at_a := true
	var origin := Vector3.ZERO
	var dir := Vector3.ZERO
	var half := 0.0
	# @AI:VAR face widths in arm frame: sidewalk_left sits on +lat_out, right on -lat_out
	var sw_left := 0.0
	var sw_right := 0.0
	var trim := 0.0
	var total := 0.0

	# @AI:VAR far end raw trim and absolute trim cap of this end: drives _room budget
	var other_end := 0.0
	var limit := 0.0
	var absorbed := false
	var through := false

	# @AI:VAR actual boundary polylines from the node end: s + asphalt and sidewalk outer XZ points
	# @AI:INVARIANT bound_s[i] is planar arclength from the node end ; left = +lat_out side
	# @AI:INVARIANT sw polyline aliases the asphalt one when its width is exactly zero
	var curve: CurveSample = null
	var bound_s := PackedFloat32Array()
	var bound_left := PackedVector2Array()
	var bound_right := PackedVector2Array()
	var bound_left_sw := PackedVector2Array()
	var bound_right_sw := PackedVector2Array()

	# @AI:VAR prebuilt AABB and grid caches: one per boundary polyline, owned by this apply only
	var idx_left: SegmentIndex = null
	var idx_right: SegmentIndex = null
	var idx_left_sw: SegmentIndex = null
	var idx_right_sw: SegmentIndex = null

	# @AI:VAR last face cache: key is the exact trim argument; face = Vector4(left.xy, right.xy)
	var face_valid := false
	var face_trim := 0.0
	var face := Vector4.ZERO

	# @AI:VAR metres retreated so far, plus the dir of the face that pushed this one
	var moved := 0.0
	var foe_dir := Vector3.ZERO


# @AI:BLOCK tags=setback.round,boundary.hit,sidewalk,residual
# @AI:FN <=paint/mesh_node_paint.gd:collect_node_info pass 1.4
# @AI:WHY before the absorbed pass: a retreated face must not turn its own edge into a stub
# @AI:INVARIANT deterministic: index order decides ties, never a dictionary walk or randomness
# @AI:WHY edge line first: cover the real boundary hit, else separate the crossing faces
# @AI:WHY rounds scale with arm count: sequential updates push shared arms along a chain
static func apply(graph: RoadGraph, node: NodeInfo, raw_trim: Dictionary[int, Vector2], curves: Dictionary[int, CurveSample]) -> int:
	if not JunctionConfig.setback_enabled or graph == null or node == null:
		return 0
	if not node.is_junction() or node.arms.size() < 3:
		return 0
	var slots := _slots_for(node, raw_trim, curves)
	if slots.size() < 3:
		return 0
	_mark_through(slots)
	var count := slots.size()
	# @AI:VAR per apply scratch hit: reused by every segment probe, no per call SegmentHit object
	var hit := Geometry2DUtil.SegmentHit.new()
	# @AI:VAR corner targets per adjacent pair: bounds only, independent of trim and rounds
	# @AI:WHY once per apply: the old solve recomputed both polyline hits on every round
	var targets := PackedVector2Array()
	targets.resize(count)
	for i in count:
		targets[i] = _corner_target(slots[i], slots[(i + 1) % count], hit)
	var round_limit := maxi(MAX_ROUNDS, count * ROUNDS_PER_ARM)
	var rounds := 0
	while rounds < round_limit:
		rounds += 1
		var touched := 0
		for i in count:
			var j := (i + 1) % count
			var a := slots[i]
			var b := slots[j]
			if not _pair_ready(a) or not _pair_ready(b):
				continue
			if _solve_pair(a, b, raw_trim, targets[i], hit):
				touched += 1
		if touched == 0:
			break
	# @AI:WHY final verification: a residual pair may still have budget after the round cap
	var residual := _residual_pairs(slots, hit)
	var verify := 0
	while residual.size() > 0 and verify < MAX_ROUNDS:
		verify += 1
		var moved := 0
		for i in residual:
			var a := slots[i]
			var b := slots[(i + 1) % count]
			if not _pair_ready(a) or not _pair_ready(b):
				continue
			if _solve_pair(a, b, raw_trim, targets[i], hit):
				moved += 1
		if moved == 0:
			break
		residual = _residual_pairs(slots, hit)
	var absorbed := _absorb_short_residuals(node, slots, residual)
	if absorbed > 0:
		residual = _residual_pairs(slots, hit)
	var changed := 0
	for slot in slots:
		if slot.moved > MeshContext.CORNER_MIN_GAP:
			changed += 1
	var kind := _group_kind(graph, node.group)
	_log(node, graph, kind, slots, residual)
	return changed


# @AI:FN <=apply ; when a residual boundary cannot retreat, bridge only a short non-through connector
# @AI:WHY no remaining road budget: another trim step would consume the minimum visible mid-segment
static func _absorb_short_residuals(node: NodeInfo, slots: Array[ArmSlot], residual: PackedInt32Array) -> int:
	var changed := 0
	for pair_index in residual:
		var a := slots[pair_index]
		var b := slots[(pair_index + 1) % slots.size()]
		var candidate: ArmSlot = null
		var pair_slots: Array[ArmSlot] = [a, b]
		for slot: ArmSlot in pair_slots:
			if slot.through or slot.absorbed:
				continue
			var remaining: float = float(slot.total) - float(slot.trim) - float(slot.other_end)
			if remaining > JunctionConfig.short_stub_length:
				continue
			if candidate == null or remaining < float(candidate.total) - float(candidate.trim) - float(candidate.other_end):
				candidate = slot
		if candidate == null or candidate.index < 0 or candidate.index >= node.arms.size():
			continue
		candidate.absorbed = true
		node.arms[candidate.index].absorbed = true
		changed += 1
	return changed


# @AI:FN <=apply ; corner targets first, then face and retained boundary separation
# @AI:INVARIANT every retreat stays under _room: partial pushes still help a capped pair
static func _solve_pair(a: ArmSlot, b: ArmSlot, raw_trim: Dictionary[int, Vector2], target: Vector2, hit: Geometry2DUtil.SegmentHit) -> bool:
	var clearance := JunctionConfig.setback_clearance
	var moved := false
	# @AI:WHY both at node: two opposing arms share one boundary start, not a miter corner
	if target.x >= 0.0 and target.y >= 0.0 and (target.x > MeshContext.CORNER_MIN_GAP or target.y > MeshContext.CORNER_MIN_GAP):
		var target_a := target.x + clearance
		var target_b := target.y + clearance
		# @AI:WHY both fit: a corner past room falls to _separate priority: through last, narrower first
		var fits := target_a - a.trim <= _room(a) + MeshContext.CORNER_MIN_GAP
		fits = fits and target_b - b.trim <= _room(b) + MeshContext.CORNER_MIN_GAP
		if fits:
			if target_a > a.trim + MeshContext.CORNER_MIN_GAP and _retreat_to(a, raw_trim, target_a) > MeshContext.CORNER_MIN_GAP:
				a.foe_dir = b.dir
				moved = true
			if target_b > b.trim + MeshContext.CORNER_MIN_GAP and _retreat_to(b, raw_trim, target_b) > MeshContext.CORNER_MIN_GAP:
				b.foe_dir = a.dir
				moved = true
			# @AI:WHY zero margin: targets already carry clearance, equality at hit is not retained
			if not _pair_crosses(a, b, a.trim, b.trim, 0.0, hit):
				return moved
	if _separate(a, b, raw_trim, hit):
		moved = true
	return moved


# @AI:BLOCK tags=slot.frame,boundary.polyline,edge.hit
# @AI:FN <=apply ; one slot per sorted arm, missing curve keeps a zero total placeholder
static func _slots_for(node: NodeInfo, raw_trim: Dictionary[int, Vector2], curves: Dictionary[int, CurveSample]) -> Array[ArmSlot]:
	var slots: Array[ArmSlot] = []
	var index := 0
	for arm in node.arms:
		var slot := ArmSlot.new()
		slot.index = index
		slot.edge = arm.edge_id
		slot.at_a = arm.at_a
		slot.half = arm.half_width
		# @AI:WHY clamped: a negative or tiny sidewalk width never widens nor divides the solve
		slot.sw_left = maxf(arm.sidewalk_left, 0.0)
		slot.sw_right = maxf(arm.sidewalk_right, 0.0)
		slot.absorbed = arm.absorbed
		slot.dir = RoadGeometry.flat_normalized(arm.dir)
		# @AI:WHY panel arms leave their own member node, a plain node is its own origin
		slot.origin = arm.origin if node.junction else node.pos
		var pair: Vector2 = raw_trim.get(arm.edge_id, Vector2.ZERO)
		slot.trim = pair.x if arm.at_a else pair.y
		slot.other_end = pair.y if arm.at_a else pair.x
		var curve: CurveSample = curves.get(arm.edge_id)
		if curve != null:
			slot.curve = curve
			slot.total = curve.total
			slot.limit = _slot_limit(slot)
			_build_bounds(slot)
		slots.append(slot)
		index += 1
	return slots


# @AI:FN <=_slots_for, _room ; absolute trim cap of one end: ratio cap and pair budget
# @AI:INVARIANT the other end keeps its raw trim: the mid segment never drops below the minimum
static func _slot_limit(slot: ArmSlot) -> float:
	var cap := minf(slot.total * JunctionConfig.max_trim_ratio, slot.total - MeshContext.MIN_MID_SEGMENT - slot.other_end)
	return clampf(cap, 0.0, slot.total)


# @AI:FN <=_slots_for ; sample actual asphalt and sidewalk outer polylines over the whole curve
# @AI:WHY whole curve: the real corner hit may lie past slot.limit, _room caps the retreat
# @AI:WHY offset and width follow the drawn road: center + lat_out * (offset +- half_width - sw)
# @AI:INVARIANT at_a: lateral travel ; at_b: lateral and offset mirrored
# @AI:INVARIANT zero width aliases the asphalt arrays and index ; same points, no duplicate build
static func _build_bounds(slot: ArmSlot) -> void:
	var curve := slot.curve
	if curve == null:
		return
	var count := curve.points.size()
	if count < 2 or curve.cum.size() != count:
		return
	var lats := curve.lateral_table()
	if lats.size() != count:
		return
	var at_a := slot.at_a
	var points := curve.points
	var cum := curve.cum
	var total := curve.total
	var half := slot.half
	var sw_left := slot.sw_left
	var sw_right := slot.sw_right
	var has_offset := curve.offset_a != 0.0 or curve.offset_b != 0.0
	# @AI:WHY pre-sized packed arrays: direct index assignment avoids append growth on whole curves
	var s_table := PackedFloat32Array()
	s_table.resize(count)
	var left_pts := PackedVector2Array()
	left_pts.resize(count)
	var right_pts := PackedVector2Array()
	right_pts.resize(count)
	var own_left_sw := sw_left > 0.0
	var own_right_sw := sw_right > 0.0
	var left_sw_pts := left_pts
	var right_sw_pts := right_pts
	if own_left_sw:
		left_sw_pts = PackedVector2Array()
		left_sw_pts.resize(count)
	if own_right_sw:
		right_sw_pts = PackedVector2Array()
		right_sw_pts.resize(count)
	for step in count:
		var i := step if at_a else count - 1 - step
		var station := cum[i]
		var s := station if at_a else total - station
		# @AI:WHY zero-offset fast path: offset_at is exactly 0 when both face offsets are 0
		var off := curve.offset_at(station) if has_offset else 0.0
		var travel_lat := lats[i]
		var lat_out := travel_lat if at_a else -travel_lat
		var side := off if at_a else -off
		var lat2 := Vector2(lat_out.x, lat_out.z)
		var center := points[i]
		var origin := Vector2(center.x, center.z)
		var left := side + half
		var right := side - half
		s_table[step] = s
		left_pts[step] = origin + lat2 * left
		right_pts[step] = origin + lat2 * right
		if own_left_sw:
			left_sw_pts[step] = origin + lat2 * (left + sw_left)
		if own_right_sw:
			right_sw_pts[step] = origin + lat2 * (right - sw_right)
	slot.bound_s = s_table
	slot.bound_left = left_pts
	slot.bound_right = right_pts
	slot.bound_left_sw = left_sw_pts
	slot.bound_right_sw = right_sw_pts
	slot.idx_left = _index_for(left_pts, s_table)
	slot.idx_right = _index_for(right_pts, s_table)
	slot.idx_left_sw = slot.idx_left if not own_left_sw else _index_for(left_sw_pts, s_table)
	slot.idx_right_sw = slot.idx_right if not own_right_sw else _index_for(right_sw_pts, s_table)


# @AI:FN <=_build_bounds ; per segment AABB table for one boundary polyline
# @AI:INVARIANT whole polyline box is the union of its segment AABBs
# @AI:INVARIANT every AABB carries HIT_EPS slack: indexed pairs keep the full scan hit set
# @AI:WHY slack: segment_intersection_into accepts near misses up to eps ; raw AABBs would prune them
static func _index_for(pts: PackedVector2Array, s: PackedFloat32Array) -> SegmentIndex:
	var count := s.size()
	if count < 2 or pts.size() < count:
		return null
	var index := SegmentIndex.new()
	index.pts = pts
	index.s = s
	var segs := count - 1
	index.seg_count = segs
	index.min_x.resize(segs)
	index.max_x.resize(segs)
	index.min_y.resize(segs)
	index.max_y.resize(segs)
	var bx0 := INF
	var bx1 := -INF
	var by0 := INF
	var by1 := -INF
	for j in segs:
		var p0 := pts[j]
		var p1 := pts[j + 1]
		var lo_x := minf(p0.x, p1.x) - HIT_EPS
		var hi_x := maxf(p0.x, p1.x) + HIT_EPS
		var lo_y := minf(p0.y, p1.y) - HIT_EPS
		var hi_y := maxf(p0.y, p1.y) + HIT_EPS
		index.min_x[j] = lo_x
		index.max_x[j] = hi_x
		index.min_y[j] = lo_y
		index.max_y[j] = hi_y
		bx0 = minf(bx0, lo_x)
		bx1 = maxf(bx1, hi_x)
		by0 = minf(by0, lo_y)
		by1 = maxf(by1, hi_y)
	index.box_min_x = bx0
	index.box_max_x = bx1
	index.box_min_y = by0
	index.box_max_y = by1
	return index


# @AI:FN <=_query_candidates ; build the flat CSR grid once per index on its first query
# @AI:WHY lazy: only a B side polyline is queried by segment
# @AI:INVARIANT cell side >= extent / GRID_MAX_DIM keeps the cell count bounded
static func _ensure_grid(index: SegmentIndex) -> void:
	if index.grid_ready:
		return
	index.grid_ready = true
	var segs := index.seg_count
	if segs < GRID_MIN_SEGMENTS:
		return
	var span_x := index.box_max_x - index.box_min_x
	var span_y := index.box_max_y - index.box_min_y
	var extent := maxf(span_x, span_y)
	if extent <= 0.0:
		return
	var cell := maxf(1.0, extent / float(GRID_MAX_DIM))
	var w := maxi(int(ceil(span_x / cell)) + 1, 1)
	var h := maxi(int(ceil(span_y / cell)) + 1, 1)
	index.grid_cell = cell
	index.grid_ox = index.box_min_x
	index.grid_oy = index.box_min_y
	index.grid_w = w
	index.grid_h = h
	var cells := w * h
	# @AI:VAR per cell counts shifted by one: slot c + 1 holds cell c count
	var counts := PackedInt32Array()
	counts.resize(cells + 1)
	counts.fill(0)
	for j in segs:
		var cx0 := clampi(int(floor((index.min_x[j] - index.grid_ox) / cell)), 0, w - 1)
		var cx1 := clampi(int(floor((index.max_x[j] - index.grid_ox) / cell)), 0, w - 1)
		var cy0 := clampi(int(floor((index.min_y[j] - index.grid_oy) / cell)), 0, h - 1)
		var cy1 := clampi(int(floor((index.max_y[j] - index.grid_oy) / cell)), 0, h - 1)
		for cy in range(cy0, cy1 + 1):
			var row := cy * w
			for cx in range(cx0, cx1 + 1):
				counts[row + cx + 1] += 1
	var start := PackedInt32Array()
	start.resize(cells + 1)
	var running := 0
	for c in cells:
		start[c] = running
		running += counts[c + 1]
	start[cells] = running
	if running == 0:
		return
	index.grid_start = start
	index.grid_items.resize(running)
	var cursor := start.duplicate()
	for j in segs:
		var cx0 := clampi(int(floor((index.min_x[j] - index.grid_ox) / cell)), 0, w - 1)
		var cx1 := clampi(int(floor((index.max_x[j] - index.grid_ox) / cell)), 0, w - 1)
		var cy0 := clampi(int(floor((index.min_y[j] - index.grid_oy) / cell)), 0, h - 1)
		var cy1 := clampi(int(floor((index.max_y[j] - index.grid_oy) / cell)), 0, h - 1)
		for cy in range(cy0, cy1 + 1):
			var row := cy * w
			for cx in range(cx0, cx1 + 1):
				var ci := row + cx
				var slot := cursor[ci]
				index.grid_items[slot] = j
				cursor[ci] = slot + 1


# @AI:FN <=_polyline_hit, _polylines_cross_after ; candidate B segments overlapping one A segment AABB
# @AI:INVARIANT linear path emits ascending unique ids ; grid path emits ascending ids with repeats
# @AI:WHY sorted grid output restores the original k ascending tie order in _polyline_hit
static func _query_candidates(index: SegmentIndex, amin_x: float, amax_x: float, amin_y: float, amax_y: float, out: PackedInt32Array) -> void:
	out.clear()
	var segs := index.seg_count
	if segs <= 0:
		return
	if index.box_max_x < amin_x or index.box_min_x > amax_x or index.box_max_y < amin_y or index.box_min_y > amax_y:
		return
	if not index.grid_ready:
		_ensure_grid(index)
	var start := index.grid_start
	if start.size() == 0:
		for j in segs:
			if index.max_x[j] < amin_x or index.min_x[j] > amax_x:
				continue
			if index.max_y[j] < amin_y or index.min_y[j] > amax_y:
				continue
			out.append(j)
		return
	var cell := index.grid_cell
	var w := index.grid_w
	var h := index.grid_h
	var cx0 := clampi(int(floor((amin_x - index.grid_ox) / cell)), 0, w - 1)
	var cx1 := clampi(int(floor((amax_x - index.grid_ox) / cell)), 0, w - 1)
	var cy0 := clampi(int(floor((amin_y - index.grid_oy) / cell)), 0, h - 1)
	var cy1 := clampi(int(floor((amax_y - index.grid_oy) / cell)), 0, h - 1)
	var items := index.grid_items
	var min_x := index.min_x
	var max_x := index.max_x
	var min_y := index.min_y
	var max_y := index.max_y
	for cy in range(cy0, cy1 + 1):
		var row := cy * w
		for cx in range(cx0, cx1 + 1):
			var ci := row + cx
			var p := start[ci]
			var end := start[ci + 1]
			while p < end:
				var j := items[p]
				if max_x[j] >= amin_x and min_x[j] <= amax_x and max_y[j] >= amin_y and min_y[j] <= amax_y:
					out.append(j)
				p += 1
	if out.size() > 1:
		out.sort()


# @AI:FN <=_polylines_cross_after ; first index in [start, size) with values[i] >= value
# @AI:INVARIANT values is nondecreasing ; returns size when every value is below
static func _lower_bound(values: PackedFloat32Array, value: float, start: int) -> int:
	var lo := start
	var hi := values.size()
	while lo < hi:
		var mid := (lo + hi) >> 1
		if values[mid] < value:
			lo = mid + 1
		else:
			hi = mid
	return lo


# @AI:FN <=_face ; true when the slot carries a usable curve polyline
static func _has_curve(slot: ArmSlot) -> bool:
	return slot.curve != null and slot.curve.points.size() >= 2


# @AI:FN <=_polyline_hit, _polylines_cross_after ; far-end params clear a whole collinear overlap
static func _hit_params(hit: Geometry2DUtil.SegmentHit, a0: Vector2, a1: Vector2, b0: Vector2, b1: Vector2) -> Vector2:
	if hit.kind == Geometry2DUtil.SegmentHit.Kind.OVERLAP:
		var a_hi := Geometry2DUtil.closest_param_on_segment(hit.other, a0, a1)
		var b_p := Geometry2DUtil.closest_param_on_segment(hit.point, b0, b1)
		var b_o := Geometry2DUtil.closest_param_on_segment(hit.other, b0, b1)
		return Vector2(maxf(hit.lambda, a_hi), maxf(b_p, b_o))
	return Vector2(hit.lambda, hit.mu)


# @AI:BLOCK tags=boundary.hit,crossing,grid,aabb,face.cross
# @AI:FN <=_corner_target ; crossing arclengths of two indexed polylines from their node ends
# @AI:WHY real polylines: projection, offset, sidewalk and unequal width differ from the miter ray
# @AI:INVARIANT smallest s_a + s_b wins ; missing crossing returns (-1, -1)
# @AI:INVARIANT candidate j order stays ascending: same strict tie rule as a full scan
static func _polyline_hit(a_idx: SegmentIndex, b_idx: SegmentIndex, hit: Geometry2DUtil.SegmentHit) -> Vector2:
	if a_idx == null or b_idx == null:
		return Vector2(-1.0, -1.0)
	var count_a := a_idx.s.size()
	var count_b := b_idx.s.size()
	if count_a < 2 or count_b < 2:
		return Vector2(-1.0, -1.0)
	var a_pts := a_idx.pts
	var a_s := a_idx.s
	var b_pts := b_idx.pts
	var b_s := b_idx.s
	var best := Vector2(-1.0, -1.0)
	var cands := PackedInt32Array()
	for i in range(1, count_a):
		if best.x >= 0.0 and a_s[i - 1] > best.x + best.y:
			break
		var seg := i - 1
		_query_candidates(b_idx, a_idx.min_x[seg], a_idx.max_x[seg], a_idx.min_y[seg], a_idx.max_y[seg], cands)
		if cands.size() == 0:
			continue
		var a0 := a_pts[seg]
		var a1 := a_pts[i]
		var s_a_lo := a_s[seg]
		var prev_j := -1
		for c in cands.size():
			var j := cands[c]
			if j == prev_j:
				continue
			prev_j = j
			# @AI:WHY lower bound prune: s_a >= a_s[seg], s_b >= b_s[j] ; later j only grows
			if best.x >= 0.0 and s_a_lo + b_s[j] > best.x + best.y:
				break
			var k := j + 1
			var b0 := b_pts[j]
			var b1 := b_pts[k]
			if not Geometry2DUtil.segment_intersection_into(a0, a1, b0, b1, hit, HIT_EPS):
				continue
			var params := _hit_params(hit, a0, a1, b0, b1)
			var s_a := lerpf(s_a_lo, a_s[i], params.x)
			var s_b := lerpf(b_s[j], b_s[k], params.y)
			if s_a <= MeshContext.CORNER_MIN_GAP and s_b <= MeshContext.CORNER_MIN_GAP:
				continue
			if best.x < 0.0 or s_a + s_b < best.x + best.y:
				best = Vector2(s_a, s_b)
	return best


# @AI:FN <=apply ; farthest crossing target of a left boundary against b right boundary
# @AI:WHY sidewalk pair: outer edges must not lap even when the asphalt edges already clear
# @AI:INVARIANT component max covers both asphalt and outer sidewalk demands ; (-1, -1) = none
static func _corner_target(a: ArmSlot, b: ArmSlot, hit: Geometry2DUtil.SegmentHit) -> Vector2:
	var best := _polyline_hit(a.idx_left, b.idx_right, hit)
	if a.sw_left > HIT_EPS or b.sw_right > HIT_EPS:
		var outer := _polyline_hit(a.idx_left_sw, b.idx_right_sw, hit)
		best = _merge_target(best, outer)
	return best


# @AI:FN <=_corner_target ; componentwise maximum of two crossing targets
static func _merge_target(best: Vector2, hit: Vector2) -> Vector2:
	if hit.x < 0.0 and hit.y < 0.0:
		return best
	if best.x < 0.0 and best.y < 0.0:
		return hit
	return Vector2(maxf(best.x, hit.x), maxf(best.y, hit.y))


# @AI:FN <=apply ; the straight-through pair is the main road and retreats last
# @AI:WHY dot <= -0.9: neighbouring arms leaving in opposite directions form one road
static func _mark_through(slots: Array[ArmSlot]) -> void:
	var count := slots.size()
	for i in count:
		var j := (i + 1) % count
		if slots[i].dir.dot(slots[j].dir) <= -MeshContext.STRAIGHT_PAIR_DOT:
			slots[i].through = true
			slots[j].through = true


# @AI:FN <=apply, _residual_pairs ; true when the arm can take part in a pair solve
# @AI:WHY no trim floor: a tiny or zero curve trim still crosses its neighbour on the other arm
# @AI:WHY total gate: a missing curve has no length budget, so its pair cannot retreat
static func _pair_ready(slot: ArmSlot) -> bool:
	if slot.absorbed or slot.total <= 0.0:
		return false
	return slot.dir.length_squared() > 0.0


# @AI:FN <=_pair_crosses, _first_separated ; full end face segment at trim t, outer sidewalk edges
# @AI:INVARIANT matches end_corners + sidewalk_start: constant end offset, sw on both sides
# @AI:INVARIANT Vector4 packs Vector2(left.x, left.y, right.x, right.y) without array allocation
# @AI:WHY cached per exact trim: scan probes keep the fixed arm face and only move one arm
static func _face(slot: ArmSlot, t: float) -> Vector4:
	if slot.face_valid and slot.face_trim == t:
		return slot.face
	var sw_left := slot.sw_left
	var sw_right := slot.sw_right
	var left := Vector2.ZERO
	var right := Vector2.ZERO
	if _has_curve(slot):
		var curve := slot.curve
		var clamped := clampf(t, 0.0, curve.total)
		var station := clamped if slot.at_a else curve.total - clamped
		var dir := RoadCurveFrames.dir_at(curve, station)
		var lat := RoadGeometry.lateral(dir)
		var lat_out := lat if slot.at_a else -lat
		# @AI:WHY constant end offset: end_corners and sidewalk_start ignore the blend ramp
		var off := curve.offset_a if slot.at_a else curve.offset_b
		var center := RoadGeometry.point_at_station(curve, station) + lat * off
		var origin := Vector2(center.x, center.z)
		var lat2 := Vector2(lat_out.x, lat_out.z)
		left = origin + lat2 * (slot.half + sw_left)
		right = origin - lat2 * (slot.half + sw_right)
	else:
		var origin2 := _slot_origin(slot)
		var dir2 := _slot_dir(slot)
		var flat_lat := Vector2(-dir2.y, dir2.x)
		var centre := origin2 + dir2 * t
		left = centre + flat_lat * (slot.half + sw_left)
		right = centre - flat_lat * (slot.half + sw_right)
	var face := Vector4(left.x, left.y, right.x, right.y)
	slot.face = face
	slot.face_trim = t
	slot.face_valid = true
	return face


# @AI:FN <=_face ; XZ origin of a slot, straight fallback only
static func _slot_origin(slot: ArmSlot) -> Vector2:
	return Vector2(slot.origin.x, slot.origin.z)


# @AI:FN <=_face ; XZ unit dir of a slot, straight fallback only
static func _slot_dir(slot: ArmSlot) -> Vector2:
	return Vector2(slot.dir.x, slot.dir.z)


# @AI:FN <=_pair_crosses, _first_separated ; true when two faces overlap after clearance inflation
# @AI:WHY inflate both ends: the faces then keep a clearance gap once the scan reports separation
# @AI:WHY into variant: probe loop reuses one hit object, no per probe allocation
# @AI:INVARIANT face packs Vector2(left) in xy and Vector2(right) in zw
static func _segments_cross(face_a: Vector4, face_b: Vector4, clearance: float, hit: Geometry2DUtil.SegmentHit) -> bool:
	var pad := maxf(clearance, 0.0) * 0.5
	var a0 := Vector2(face_a.x, face_a.y)
	var a1 := Vector2(face_a.z, face_a.w)
	var b0 := Vector2(face_b.x, face_b.y)
	var b1 := Vector2(face_b.z, face_b.w)
	var dir_a := Geometry2DUtil.safe_normalized(a1 - a0)
	var dir_b := Geometry2DUtil.safe_normalized(b1 - b0)
	return Geometry2DUtil.segment_intersection_into(a0 - dir_a * pad, a1 + dir_a * pad, b0 - dir_b * pad, b1 + dir_b * pad, hit)


# @AI:FN <=_bounds_cross ; crossing of two indexed polylines at or past their arclength thresholds
# @AI:WHY thresholds: a crossing before trim - clearance sits inside the removed junction zone
# @AI:WHY lower_bound on sorted bound_s: skip pre-threshold segments in log n
static func _polylines_cross_after(a_idx: SegmentIndex, min_s_a: float, b_idx: SegmentIndex, min_s_b: float, hit: Geometry2DUtil.SegmentHit) -> bool:
	if a_idx == null or b_idx == null:
		return false
	var count_a := a_idx.s.size()
	var count_b := b_idx.s.size()
	if count_a < 2 or count_b < 2:
		return false
	var a_pts := a_idx.pts
	var a_s := a_idx.s
	var b_pts := b_idx.pts
	var b_s := b_idx.s
	var k_start := _lower_bound(b_s, min_s_b - HIT_EPS, 1)
	if k_start >= count_b:
		return false
	var start_i := _lower_bound(a_s, min_s_a - HIT_EPS, 1)
	if start_i >= count_a:
		return false
	var j_start := k_start - 1
	var cands := PackedInt32Array()
	for i in range(start_i, count_a):
		var seg := i - 1
		_query_candidates(b_idx, a_idx.min_x[seg], a_idx.max_x[seg], a_idx.min_y[seg], a_idx.max_y[seg], cands)
		if cands.size() == 0:
			continue
		var a0 := a_pts[seg]
		var a1 := a_pts[i]
		var prev_j := -1
		for c in cands.size():
			var j := cands[c]
			if j == prev_j:
				continue
			prev_j = j
			if j < j_start:
				continue
			var k := j + 1
			var b0 := b_pts[j]
			var b1 := b_pts[k]
			if not Geometry2DUtil.segment_intersection_into(a0, a1, b0, b1, hit, HIT_EPS):
				continue
			var params := _hit_params(hit, a0, a1, b0, b1)
			var s_a := lerpf(a_s[seg], a_s[i], params.x)
			var s_b := lerpf(b_s[j], b_s[k], params.y)
			# @AI:WHY shared node start: opposing arms touch there by construction, not a crossing
			if s_a <= HIT_EPS and s_b <= HIT_EPS:
				continue
			if s_a >= min_s_a - HIT_EPS and s_b >= min_s_b - HIT_EPS:
				return true
	return false


# @AI:FN <=_pair_crosses ; retained boundary crossing of a left side against b right side
# @AI:WHY both asphalt and outer sidewalk pairs: a lap survives if either pair still crosses
static func _bounds_cross(a: ArmSlot, b: ArmSlot, ta: float, tb: float, clearance: float, hit: Geometry2DUtil.SegmentHit) -> bool:
	var min_a := ta - maxf(clearance, 0.0)
	var min_b := tb - maxf(clearance, 0.0)
	if _polylines_cross_after(a.idx_left, min_a, b.idx_right, min_b, hit):
		return true
	if a.sw_left > HIT_EPS or b.sw_right > HIT_EPS:
		return _polylines_cross_after(a.idx_left_sw, min_a, b.idx_right_sw, min_b, hit)
	return false


# @AI:FN <=_solve_pair, _first_separated, _residual_pairs ; faces or retained boundaries still cross
# @AI:INVARIANT trims passed explicitly: scans probe candidates without writing raw_trim
static func _pair_crosses(a: ArmSlot, b: ArmSlot, ta: float, tb: float, clearance: float, hit: Geometry2DUtil.SegmentHit) -> bool:
	var face_a := _face(a, ta)
	var face_b := _face(b, tb)
	if _segments_cross(face_a, face_b, clearance, hit):
		return true
	return _bounds_cross(a, b, ta, tb, clearance, hit)


# @AI:FN <=_first_separated ; probe one candidate trim for the mover of an ordered pair
static func _pair_at_crosses(a: ArmSlot, b: ArmSlot, mover_is_a: bool, mover_trim: float, clearance: float, hit: Geometry2DUtil.SegmentHit) -> bool:
	if mover_is_a:
		return _pair_crosses(a, b, mover_trim, b.trim, clearance, hit)
	return _pair_crosses(a, b, a.trim, mover_trim, clearance, hit)


# @AI:FN <=_separate ; smallest trim >= mover.trim that separates mover from fixed
# @AI:WHY scan then bisect: crossing may vanish over an interval, not at a fixed offset
# @AI:INVARIANT result in [mover.trim, cap] ; cap returned when the budget cannot separate
static func _first_separated(a: ArmSlot, b: ArmSlot, mover_is_a: bool, cap: float, hit: Geometry2DUtil.SegmentHit) -> float:
	var clearance := JunctionConfig.setback_clearance
	var start := a.trim if mover_is_a else b.trim
	if cap <= start + MeshContext.CORNER_MIN_GAP:
		return start
	if not _pair_at_crosses(a, b, mover_is_a, start, clearance, hit):
		return start
	var step := maxf(SCAN_STEP, (cap - start) / float(SCAN_STEPS))
	var lo := start
	var hi := cap
	var found := false
	var guard := 0
	while guard < SCAN_STEPS:
		guard += 1
		var candidate := minf(lo + step, cap)
		if not _pair_at_crosses(a, b, mover_is_a, candidate, clearance, hit):
			hi = candidate
			found = true
			break
		lo = candidate
		if candidate >= cap - MeshContext.CORNER_MIN_GAP:
			break
	if not found:
		return cap
	for _i in BISECT_STEPS:
		var mid := (lo + hi) * 0.5
		if _pair_at_crosses(a, b, mover_is_a, mid, clearance, hit):
			lo = mid
		else:
			hi = mid
	return hi


# @AI:FN <=_solve_pair ; retreat one arm of a crossing pair, then the other arm when it is not through
# @AI:WHY one arm per call: multi rounds settle pairs that share an arm
# @AI:INVARIANT priority: non-through first, then narrower half, then lower edge id
static func _separate(a: ArmSlot, b: ArmSlot, raw_trim: Dictionary[int, Vector2], hit: Geometry2DUtil.SegmentHit) -> bool:
	var mover_is_a := true
	if a.through != b.through:
		mover_is_a = not a.through
	elif a.half < b.half:
		mover_is_a = true
	elif b.half < a.half:
		mover_is_a = false
	else:
		mover_is_a = a.edge <= b.edge
	var mover := a if mover_is_a else b
	var fixed := b if mover_is_a else a
	var moved := false
	var cap := mover.trim + _room(mover)
	var target := _first_separated(a, b, mover_is_a, cap, hit)
	if _retreat_to(mover, raw_trim, target) > MeshContext.CORNER_MIN_GAP:
		mover.foe_dir = fixed.dir
		moved = true
	var clearance := JunctionConfig.setback_clearance
	if not _pair_crosses(a, b, a.trim, b.trim, clearance, hit):
		return moved
	# @AI:WHY leftover: a clipped mover still pushes the other arm when it is not through
	if fixed.through:
		return moved
	var fixed_is_a := not mover_is_a
	var fixed_cap := fixed.trim + _room(fixed)
	var fixed_target := _first_separated(a, b, fixed_is_a, fixed_cap, hit)
	if _retreat_to(fixed, raw_trim, fixed_target) > MeshContext.CORNER_MIN_GAP:
		fixed.foe_dir = mover.dir
		moved = true
	return moved


# @AI:FN <=apply, _separate ; spare metres of one end: ratio cap and the pair budget of its edge
# @AI:INVARIANT the other end keeps its raw trim: the mid segment never drops below the minimum
static func _room(slot: ArmSlot) -> float:
	return maxf(slot.limit - slot.trim, 0.0)


# @AI:FN <=apply, _separate ; raise one face to target_trim, never past its budget
# @AI:INVARIANT returns the metres actually written: 0 when the step or room is below the gap
static func _retreat_to(slot: ArmSlot, raw_trim: Dictionary[int, Vector2], target_trim: float) -> float:
	var step := minf(target_trim - slot.trim, _room(slot))
	if step <= MeshContext.CORNER_MIN_GAP:
		return 0.0
	var pair: Vector2 = raw_trim.get(slot.edge, Vector2.ZERO)
	if slot.at_a:
		pair.x = slot.trim + step
	else:
		pair.y = slot.trim + step
	raw_trim[slot.edge] = pair
	slot.trim += step
	slot.moved += step
	return step


# @AI:FN <=apply ; group kind drives the diagnostics only, the solve is kind independent
static func _group_kind(graph: RoadGraph, rep: int) -> int:
	var group: JunctionGroup = graph.junction_group(graph.junction_of(rep))
	return group.kind if group != null else JunctionGroup.Kind.INTERSECTION


# @AI:FN <=apply ; adjacent pairs whose retained faces or boundaries still cross at trim
# @AI:WHY diagnostics only: proves budget exhaustion without a second solve or rescale
static func _residual_pairs(slots: Array[ArmSlot], hit: Geometry2DUtil.SegmentHit) -> PackedInt32Array:
	var result := PackedInt32Array()
	var count := slots.size()
	for i in count:
		var j := (i + 1) % count
		var a := slots[i]
		var b := slots[j]
		if not _pair_ready(a) or not _pair_ready(b):
			continue
		if _pair_crosses(a, b, a.trim, b.trim, 0.0, hit):
			result.append(i)
	return result


# @AI:FN <=apply ; one row per adjusted arm plus residual crossing rows after the rounds settle
static func _log(node: NodeInfo, graph: RoadGraph, kind: int, slots: Array[ArmSlot], residual: PackedInt32Array) -> void:
	if not JunctionConfig.is_debug_on():
		return
	var gid := graph.junction_of(node.group)
	var group: JunctionGroup = graph.junction_group(gid)
	var members := group.member_count() if group != null else node.arms.size()
	for slot in slots:
		if slot.moved <= MeshContext.CORNER_MIN_GAP:
			continue
		var angle := rad_to_deg(slot.dir.angle_to(slot.foe_dir))
		Log.debug("group=%d rep=%d members=%d arm=edge:%d angle=%.1f gap=%.2f reason=setback kind=%d" % [gid, node.group, members, slot.edge, angle, slot.moved, kind], "junction", "apply")
	for index in residual:
		var a := slots[index]
		var b := slots[(index + 1) % slots.size()]
		Log.debug("group=%d rep=%d members=%d arm=edge:%d next=edge:%d gap=%.2f reason=setback.residual kind=%d" % [gid, node.group, members, a.edge, b.edge, a.moved + b.moved, kind], "junction", "apply")
