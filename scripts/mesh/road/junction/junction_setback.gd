class_name JunctionSetback
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=junction_setback|deps=junction_config.gd,context/mesh_context.gd,road_graph.gd,junction_group.gd,road_geometry.gd,geometry2d_util.gd,curve_sample.gd,curve_frames.gd|callers=paint/mesh_node_paint.gd:collect_node_info|risk=4
#@ai:tags=junction,setback,retreat,boundary.hit,edge.line,sidewalk,face.separate,trim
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
	# @AI:INVARIANT sw arrays mirror the asphalt arrays when the sidewalk width is zero
	var curve: CurveSample = null
	var bound_s := PackedFloat32Array()
	var bound_left := PackedVector2Array()
	var bound_right := PackedVector2Array()
	var bound_left_sw := PackedVector2Array()
	var bound_right_sw := PackedVector2Array()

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
			if _solve_pair(a, b, raw_trim):
				touched += 1
		if touched == 0:
			break
	# @AI:WHY final verification: a residual pair may still have budget after the round cap
	var residual := _residual_pairs(slots)
	var verify := 0
	while residual.size() > 0 and verify < MAX_ROUNDS:
		verify += 1
		var moved := 0
		for i in residual:
			var a := slots[i]
			var b := slots[(i + 1) % count]
			if not _pair_ready(a) or not _pair_ready(b):
				continue
			if _solve_pair(a, b, raw_trim):
				moved += 1
		if moved == 0:
			break
		residual = _residual_pairs(slots)
	var changed := 0
	for slot in slots:
		if slot.moved > MeshContext.CORNER_MIN_GAP:
			changed += 1
	var kind := _group_kind(graph, node.group)
	_log(node, graph, kind, slots, residual)
	return changed


# @AI:FN <=apply ; corner targets first, then face and retained boundary separation
# @AI:INVARIANT every retreat stays under _room: partial pushes still help a capped pair
static func _solve_pair(a: ArmSlot, b: ArmSlot, raw_trim: Dictionary[int, Vector2]) -> bool:
	var clearance := JunctionConfig.setback_clearance
	var moved := false
	var target := _corner_target(a, b)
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
			if not _pair_crosses(a, b, a.trim, b.trim, 0.0):
				return moved
	if _separate(a, b, raw_trim):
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
	for step in count:
		var i := step if at_a else count - 1 - step
		var station := curve.cum[i]
		var s := station if at_a else curve.total - station
		_append_bound(slot, s, curve.points[i], lats[i], curve.offset_at(station))


# @AI:FN <=_build_bounds ; append one boundary vertex in the outward frame
# @AI:INVARIANT sidewalk outers sit beyond asphalt edges by sw_left / sw_right
static func _append_bound(slot: ArmSlot, s: float, center: Vector3, travel_lat: Vector3, off: float) -> void:
	var lat_out := travel_lat if slot.at_a else -travel_lat
	var side := off if slot.at_a else -off
	var lat2 := Vector2(lat_out.x, lat_out.z)
	var origin := Vector2(center.x, center.z)
	var left := side + slot.half
	var right := side - slot.half
	slot.bound_s.append(s)
	slot.bound_left.append(origin + lat2 * left)
	slot.bound_right.append(origin + lat2 * right)
	slot.bound_left_sw.append(origin + lat2 * (left + slot.sw_left))
	slot.bound_right_sw.append(origin + lat2 * (right - slot.sw_right))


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


# @AI:FN <=_corner_target, _bounds_cross ; crossing arclengths of two polylines from their node ends
# @AI:WHY real polylines: projection, offset, sidewalk and unequal width differ from the miter ray
# @AI:INVARIANT smallest s_a + s_b wins ; missing crossing returns (-1, -1)
static func _polyline_hit(a_pts: PackedVector2Array, a_s: PackedFloat32Array, b_pts: PackedVector2Array, b_s: PackedFloat32Array) -> Vector2:
	var count_a := a_s.size()
	var count_b := b_s.size()
	if count_a < 2 or count_b < 2 or a_pts.size() < count_a or b_pts.size() < count_b:
		return Vector2(-1.0, -1.0)
	var best := Vector2(-1.0, -1.0)
	for i in range(1, count_a):
		if best.x >= 0.0 and a_s[i - 1] > best.x + best.y:
			break
		var a0 := a_pts[i - 1]
		var a1 := a_pts[i]
		var a_min := Vector2(minf(a0.x, a1.x), minf(a0.y, a1.y))
		var a_max := Vector2(maxf(a0.x, a1.x), maxf(a0.y, a1.y))
		for k in range(1, count_b):
			var b0 := b_pts[k - 1]
			var b1 := b_pts[k]
			if b0.x < a_min.x and b1.x < a_min.x:
				continue
			if b0.x > a_max.x and b1.x > a_max.x:
				continue
			if b0.y < a_min.y and b1.y < a_min.y:
				continue
			if b0.y > a_max.y and b1.y > a_max.y:
				continue
			var hit := Geometry2DUtil.segment_intersection(a0, a1, b0, b1, HIT_EPS)
			if hit.kind == Geometry2DUtil.SegmentHit.Kind.NONE:
				continue
			var params := _hit_params(hit, a0, a1, b0, b1)
			var s_a := lerpf(a_s[i - 1], a_s[i], params.x)
			var s_b := lerpf(b_s[k - 1], b_s[k], params.y)
			if s_a <= MeshContext.CORNER_MIN_GAP and s_b <= MeshContext.CORNER_MIN_GAP:
				continue
			if best.x < 0.0 or s_a + s_b < best.x + best.y:
				best = Vector2(s_a, s_b)
	return best


# @AI:FN <=_solve_pair ; farthest crossing target of a left boundary against b right boundary
# @AI:WHY sidewalk pair: outer edges must not lap even when the asphalt edges already clear
# @AI:INVARIANT component max covers both asphalt and outer sidewalk demands ; (-1, -1) = none
static func _corner_target(a: ArmSlot, b: ArmSlot) -> Vector2:
	var best := _polyline_hit(a.bound_left, a.bound_s, b.bound_right, b.bound_s)
	if a.sw_left > HIT_EPS or b.sw_right > HIT_EPS:
		var outer := _polyline_hit(a.bound_left_sw, a.bound_s, b.bound_right_sw, b.bound_s)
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
static func _face(slot: ArmSlot, t: float) -> PackedVector2Array:
	var sw_left := slot.sw_left
	var sw_right := slot.sw_right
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
		return PackedVector2Array([origin + lat2 * (slot.half + sw_left), origin - lat2 * (slot.half + sw_right)])
	var origin2 := _slot_origin(slot)
	var dir2 := _slot_dir(slot)
	var flat_lat := Vector2(-dir2.y, dir2.x)
	var centre := origin2 + dir2 * t
	return PackedVector2Array([centre + flat_lat * (slot.half + sw_left), centre - flat_lat * (slot.half + sw_right)])


# @AI:FN <=_face ; XZ origin of a slot, straight fallback only
static func _slot_origin(slot: ArmSlot) -> Vector2:
	return Vector2(slot.origin.x, slot.origin.z)


# @AI:FN <=_face ; XZ unit dir of a slot, straight fallback only
static func _slot_dir(slot: ArmSlot) -> Vector2:
	return Vector2(slot.dir.x, slot.dir.z)


# @AI:FN <=_pair_crosses, _first_separated ; true when two faces overlap after clearance inflation
# @AI:WHY inflate both ends: the faces then keep a clearance gap once the scan reports separation
static func _segments_cross(a0: Vector2, a1: Vector2, b0: Vector2, b1: Vector2, clearance: float) -> bool:
	var pad := maxf(clearance, 0.0) * 0.5
	var dir_a := Geometry2DUtil.safe_normalized(a1 - a0)
	var dir_b := Geometry2DUtil.safe_normalized(b1 - b0)
	var hit := Geometry2DUtil.segment_intersection(a0 - dir_a * pad, a1 + dir_a * pad, b0 - dir_b * pad, b1 + dir_b * pad)
	return hit.kind != Geometry2DUtil.SegmentHit.Kind.NONE


# @AI:FN <=_pair_crosses ; crossing of two polylines at or past their arclength thresholds
# @AI:WHY thresholds: a crossing before trim - clearance sits inside the removed junction zone
static func _polylines_cross_after(a_pts: PackedVector2Array, a_s: PackedFloat32Array, min_s_a: float, b_pts: PackedVector2Array, b_s: PackedFloat32Array, min_s_b: float) -> bool:
	var count_a := a_s.size()
	var count_b := b_s.size()
	if count_a < 2 or count_b < 2 or a_pts.size() < count_a or b_pts.size() < count_b:
		return false
	var k_start := 1
	while k_start < count_b and b_s[k_start] < min_s_b - HIT_EPS:
		k_start += 1
	if k_start >= count_b:
		return false
	for i in range(1, count_a):
		if a_s[i] < min_s_a - HIT_EPS:
			continue
		var a0 := a_pts[i - 1]
		var a1 := a_pts[i]
		var a_min := Vector2(minf(a0.x, a1.x), minf(a0.y, a1.y))
		var a_max := Vector2(maxf(a0.x, a1.x), maxf(a0.y, a1.y))
		for k in range(k_start, count_b):
			var b0 := b_pts[k - 1]
			var b1 := b_pts[k]
			if b0.x < a_min.x and b1.x < a_min.x:
				continue
			if b0.x > a_max.x and b1.x > a_max.x:
				continue
			if b0.y < a_min.y and b1.y < a_min.y:
				continue
			if b0.y > a_max.y and b1.y > a_max.y:
				continue
			var hit := Geometry2DUtil.segment_intersection(a0, a1, b0, b1, HIT_EPS)
			if hit.kind == Geometry2DUtil.SegmentHit.Kind.NONE:
				continue
			var params := _hit_params(hit, a0, a1, b0, b1)
			var s_a := lerpf(a_s[i - 1], a_s[i], params.x)
			var s_b := lerpf(b_s[k - 1], b_s[k], params.y)
			# @AI:WHY shared node start: opposing arms touch there by construction, not a crossing
			if s_a <= HIT_EPS and s_b <= HIT_EPS:
				continue
			if s_a >= min_s_a - HIT_EPS and s_b >= min_s_b - HIT_EPS:
				return true
	return false


# @AI:FN <=_pair_crosses ; retained boundary crossing of a left side against b right side
# @AI:WHY both asphalt and outer sidewalk pairs: a lap survives if either pair still crosses
static func _bounds_cross(a: ArmSlot, b: ArmSlot, ta: float, tb: float, clearance: float) -> bool:
	var min_a := ta - maxf(clearance, 0.0)
	var min_b := tb - maxf(clearance, 0.0)
	if _polylines_cross_after(a.bound_left, a.bound_s, min_a, b.bound_right, b.bound_s, min_b):
		return true
	if a.sw_left > HIT_EPS or b.sw_right > HIT_EPS:
		return _polylines_cross_after(a.bound_left_sw, a.bound_s, min_a, b.bound_right_sw, b.bound_s, min_b)
	return false


# @AI:FN <=_solve_pair, _first_separated, _residual_pairs ; faces or retained boundaries still cross
# @AI:INVARIANT trims passed explicitly: scans probe candidates without writing raw_trim
static func _pair_crosses(a: ArmSlot, b: ArmSlot, ta: float, tb: float, clearance: float) -> bool:
	var face_a := _face(a, ta)
	var face_b := _face(b, tb)
	if _segments_cross(face_a[0], face_a[1], face_b[0], face_b[1], clearance):
		return true
	return _bounds_cross(a, b, ta, tb, clearance)


# @AI:FN <=_first_separated ; probe one candidate trim for the mover of an ordered pair
static func _pair_at_crosses(a: ArmSlot, b: ArmSlot, mover_is_a: bool, mover_trim: float, clearance: float) -> bool:
	if mover_is_a:
		return _pair_crosses(a, b, mover_trim, b.trim, clearance)
	return _pair_crosses(a, b, a.trim, mover_trim, clearance)


# @AI:FN <=_separate ; smallest trim >= mover.trim that separates mover from fixed
# @AI:WHY scan then bisect: crossing may vanish over an interval, not at a fixed offset
# @AI:INVARIANT result in [mover.trim, cap] ; cap returned when the budget cannot separate
static func _first_separated(a: ArmSlot, b: ArmSlot, mover_is_a: bool, cap: float) -> float:
	var clearance := JunctionConfig.setback_clearance
	var start := a.trim if mover_is_a else b.trim
	if cap <= start + MeshContext.CORNER_MIN_GAP:
		return start
	if not _pair_at_crosses(a, b, mover_is_a, start, clearance):
		return start
	var step := maxf(SCAN_STEP, (cap - start) / float(SCAN_STEPS))
	var lo := start
	var hi := cap
	var found := false
	var guard := 0
	while guard < SCAN_STEPS:
		guard += 1
		var candidate := minf(lo + step, cap)
		if not _pair_at_crosses(a, b, mover_is_a, candidate, clearance):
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
		if _pair_at_crosses(a, b, mover_is_a, mid, clearance):
			lo = mid
		else:
			hi = mid
	return hi


# @AI:FN <=_solve_pair ; retreat one arm of a crossing pair, then the other arm when it is not through
# @AI:WHY one arm per call: multi rounds settle pairs that share an arm
# @AI:INVARIANT priority: non-through first, then narrower half, then lower edge id
static func _separate(a: ArmSlot, b: ArmSlot, raw_trim: Dictionary[int, Vector2]) -> bool:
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
	var target := _first_separated(a, b, mover_is_a, cap)
	if _retreat_to(mover, raw_trim, target) > MeshContext.CORNER_MIN_GAP:
		mover.foe_dir = fixed.dir
		moved = true
	var clearance := JunctionConfig.setback_clearance
	if not _pair_crosses(a, b, a.trim, b.trim, clearance):
		return moved
	# @AI:WHY leftover: a clipped mover still pushes the other arm when it is not through
	if fixed.through:
		return moved
	var fixed_is_a := not mover_is_a
	var fixed_cap := fixed.trim + _room(fixed)
	var fixed_target := _first_separated(a, b, fixed_is_a, fixed_cap)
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
static func _residual_pairs(slots: Array[ArmSlot]) -> PackedInt32Array:
	var result := PackedInt32Array()
	var count := slots.size()
	for i in count:
		var j := (i + 1) % count
		var a := slots[i]
		var b := slots[j]
		if not _pair_ready(a) or not _pair_ready(b):
			continue
		if _pair_crosses(a, b, a.trim, b.trim, 0.0):
			result.append(i)
	return result


# @AI:FN <=apply ; one row per adjusted arm plus residual crossing rows after the rounds settle
static func _log(node: NodeInfo, graph: RoadGraph, kind: int, slots: Array[ArmSlot], residual: PackedInt32Array) -> void:
	if not JunctionConfig.debug_on():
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
