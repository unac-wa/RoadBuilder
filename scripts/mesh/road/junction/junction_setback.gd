class_name JunctionSetback
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=junction_setback|deps=junction_config.gd,context/mesh_context.gd,road_graph.gd,junction_group.gd,road_geometry.gd,geometry2d_util.gd,curve_sample.gd,curve_frames.gd|callers=paint/mesh_node_paint.gd:collect_node_info|risk=4
#@ai:tags=junction,setback,retreat,boundary.hit,edge.line,apex.cover,face.separate,trim
# @AI:INVARIANT only raw_trim entries change: arms, corners and curves stay untouched
# @AI:INVARIANT no static state: two panels of one job never share a slot table
# @AI:INVARIANT every trim write stays under _room: ratio cap and the pair budget of its edge
# @AI:INVARIANT boundaries come from CurveSample: center + lat_out * (offset +- half_width)
# @AI:WHY spec 3.3/5.1/5.2: trim advances along arclength to the real left/right edge hit
# @AI:HAZARD boundary hit and face separate cover opposite cases: a miter corner vs a crossing pair
# @AI:HAZARD a pair that cannot separate leaves the panel loop self intersecting: hull fallback

# @AI:VAR iteration budget: one round moves at most one face per adjacent pair
const MAX_ROUNDS := 8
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
	var trim := 0.0
	var total := 0.0

	# @AI:VAR far end raw trim and absolute trim cap of this end: drives _room budget
	var other_end := 0.0
	var limit := 0.0
	var absorbed := false
	var through := false

	# @AI:VAR actual boundary polylines from the node end: s + left/right XZ points
	# @AI:INVARIANT bound_s[i] is planar arclength from the node end ; left = +lat_out side
	var curve: CurveSample = null
	var bound_s := PackedFloat32Array()
	var bound_left := PackedVector2Array()
	var bound_right := PackedVector2Array()

	# @AI:VAR metres retreated so far, plus the dir of the face that pushed this one
	var moved := 0.0
	var foe_dir := Vector3.ZERO


# @AI:BLOCK tags=setback.round,boundary.hit,apex.cover
# @AI:FN <=paint/mesh_node_paint.gd:collect_node_info pass 1.4
# @AI:WHY before the absorbed pass: a retreated face must not turn its own edge into a stub
# @AI:INVARIANT deterministic: index order decides ties, never a dictionary walk or randomness
# @AI:WHY edge line first: cover the real boundary hit, else separate the crossing faces
static func apply(graph: RoadGraph, node: NodeInfo, raw_trim: Dictionary[int, Vector2], curves: Dictionary[int, CurveSample]) -> int:
	if not JunctionConfig.setback_enabled or graph == null or node == null:
		return 0
	if not node.is_junction() or node.arms.size() < 3:
		return 0
	var slots := _slots_for(node, raw_trim, curves)
	if slots.size() < 3:
		return 0
	_mark_through(slots)
	var clearance := JunctionConfig.setback_clearance
	var count := slots.size()
	var rounds := 0
	while rounds < MAX_ROUNDS:
		rounds += 1
		var touched := 0
		for i in count:
			var j := (i + 1) % count
			var a := slots[i]
			var b := slots[j]
			if not _pair_ready(a) or not _pair_ready(b):
				continue
			# @AI:WHY edge hit first: left edge of a meets right edge of b at the real corner
			var hit := _corner_hit(a, b)
			if hit.x > MeshContext.CORNER_MIN_GAP and hit.y > MeshContext.CORNER_MIN_GAP:
				var target_a := hit.x + clearance
				var target_b := hit.y + clearance
				var need_a := maxf(target_a - a.trim, 0.0)
				var need_b := maxf(target_b - b.trim, 0.0)
				if need_a <= MeshContext.CORNER_MIN_GAP and need_b <= MeshContext.CORNER_MIN_GAP:
					# @AI:WHY raw faces: inflated tips re-trigger on the small gap left near the corner
					if not _faces_cross(a, b, 0.0):
						continue
				elif need_a <= _room(a) + MeshContext.CORNER_MIN_GAP and need_b <= _room(b) + MeshContext.CORNER_MIN_GAP:
					var covered := false
					if need_a > MeshContext.CORNER_MIN_GAP and _retreat_to(a, raw_trim, target_a) > MeshContext.CORNER_MIN_GAP:
						a.foe_dir = b.dir
						covered = true
					if need_b > MeshContext.CORNER_MIN_GAP and _retreat_to(b, raw_trim, target_b) > MeshContext.CORNER_MIN_GAP:
						b.foe_dir = a.dir
						covered = true
					if covered:
						touched += 1
					continue
			if not _faces_cross(a, b, clearance):
				continue
			if _separate(a, b, raw_trim):
				touched += 1
		if touched == 0:
			break
	var changed := 0
	for slot in slots:
		if slot.moved > MeshContext.CORNER_MIN_GAP:
			changed += 1
	var kind := _group_kind(graph, node.group)
	_log(node, graph, kind, slots)
	return changed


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


# @AI:FN <=_slots_for ; sample actual left/right edge polylines from the node end up to limit
# @AI:WHY offset and width follow the drawn road: center + lat_out * (offset +- half_width)
# @AI:INVARIANT at_a: lateral travel ; at_b: lateral and offset mirrored
static func _build_bounds(slot: ArmSlot) -> void:
	var curve := slot.curve
	if curve == null or slot.limit <= HIT_EPS:
		return
	var count := curve.points.size()
	if count < 2 or curve.cum.size() != count:
		return
	var lats := curve.lateral_table()
	if lats.size() != count:
		return
	var at_a := slot.at_a
	var i := 0 if at_a else count - 1
	var guard := 0
	while guard < count:
		guard += 1
		if i < 0 or i >= count:
			break
		var station := curve.cum[i]
		var s := station if at_a else curve.total - station
		if s > slot.limit + HIT_EPS:
			break
		_append_bound(slot, s, curve.points[i], lats[i], curve.offset_at(station))
		if at_a:
			i += 1
		else:
			i -= 1
	if not slot.bound_s.is_empty() and slot.bound_s[slot.bound_s.size() - 1] >= slot.limit - HIT_EPS:
		return
	var tip_station := slot.limit if at_a else curve.total - slot.limit
	var tip_dir := RoadCurveFrames.dir_at(curve, tip_station)
	var tip_lat := RoadGeometry.lateral(tip_dir)
	_append_bound(slot, slot.limit, RoadGeometry.point_at_station(curve, tip_station), tip_lat, curve.offset_at(tip_station))


# @AI:FN <=_build_bounds ; append one boundary vertex in the outward frame
static func _append_bound(slot: ArmSlot, s: float, center: Vector3, travel_lat: Vector3, off: float) -> void:
	var lat_out := travel_lat if slot.at_a else -travel_lat
	var side := off if slot.at_a else -off
	var lat2 := Vector2(lat_out.x, lat_out.z)
	var origin := Vector2(center.x, center.z)
	slot.bound_s.append(s)
	slot.bound_left.append(origin + lat2 * (side + slot.half))
	slot.bound_right.append(origin + lat2 * (side - slot.half))


# @AI:FN <=_face ; exact edge points at arclength s, empty when the curve is missing
static func _bounds_at(slot: ArmSlot, s: float) -> PackedVector2Array:
	var curve := slot.curve
	if curve == null or curve.points.size() < 2:
		return PackedVector2Array()
	var clamped := clampf(s, 0.0, curve.total)
	var station := clamped if slot.at_a else curve.total - clamped
	var dir := RoadCurveFrames.dir_at(curve, station)
	var lat := RoadGeometry.lateral(dir)
	var lat_out := lat if slot.at_a else -lat
	var off := curve.offset_at(station)
	var side := off if slot.at_a else -off
	var center := RoadGeometry.point_at_station(curve, station)
	var lat2 := Vector2(lat_out.x, lat_out.z)
	var origin := Vector2(center.x, center.z)
	return PackedVector2Array([origin + lat2 * (side + slot.half), origin + lat2 * (side - slot.half)])


# @AI:FN <=apply ; first crossing of a left edge with b right edge, arclengths from each node end
# @AI:WHY real polylines: projection, offset and unequal width differ from the ideal miter ray
# @AI:INVARIANT smallest s_a + s_b wins ; missing crossing returns (-1, -1)
static func _corner_hit(a: ArmSlot, b: ArmSlot) -> Vector2:
	var count_a := a.bound_s.size()
	var count_b := b.bound_s.size()
	if count_a < 2 or count_b < 2:
		return Vector2(-1.0, -1.0)
	var best := Vector2(-1.0, -1.0)
	for i in range(1, count_a):
		if best.x >= 0.0 and a.bound_s[i - 1] > best.x + best.y:
			break
		var a0 := a.bound_left[i - 1]
		var a1 := a.bound_left[i]
		for k in range(1, count_b):
			var hit := Geometry2DUtil.segment_intersection(a0, a1, b.bound_right[k - 1], b.bound_right[k], HIT_EPS)
			if hit.kind == Geometry2DUtil.SegmentHit.Kind.NONE:
				continue
			var s_a := lerpf(a.bound_s[i - 1], a.bound_s[i], hit.lambda)
			var s_b := lerpf(b.bound_s[k - 1], b.bound_s[k], hit.mu)
			if best.x < 0.0 or s_a + s_b < best.x + best.y:
				best = Vector2(s_a, s_b)
	return best


# @AI:FN <=apply ; the straight-through pair is the main road and retreats last
# @AI:WHY dot <= -0.9: neighbouring arms leaving in opposite directions form one road
static func _mark_through(slots: Array[ArmSlot]) -> void:
	var count := slots.size()
	for i in count:
		var j := (i + 1) % count
		if slots[i].dir.dot(slots[j].dir) <= -MeshContext.STRAIGHT_PAIR_DOT:
			slots[i].through = true
			slots[j].through = true


# @AI:FN <=apply ; true when the arm can take part in a face solve
static func _pair_ready(slot: ArmSlot) -> bool:
	if slot.absorbed or slot.total <= 0.0:
		return false
	if slot.trim < MeshContext.MIN_MID_SEGMENT:
		return false
	return slot.dir.length_squared() > 0.0


# @AI:FN <=apply, _separate ; end face segment of one arm at trim t, real edges when available
static func _face(slot: ArmSlot, t: float) -> PackedVector2Array:
	var bounds := _bounds_at(slot, t)
	if bounds.size() == 2:
		return bounds
	var origin := _slot_origin(slot)
	var dir := _slot_dir(slot)
	var lat := Vector2(-dir.y, dir.x)
	var centre := origin + dir * t
	return PackedVector2Array([centre + lat * slot.half, centre - lat * slot.half])


# @AI:FN <=_face ; XZ origin of a slot, straight fallback only
static func _slot_origin(slot: ArmSlot) -> Vector2:
	return Vector2(slot.origin.x, slot.origin.z)


# @AI:FN <=_face ; XZ unit dir of a slot, straight fallback only
static func _slot_dir(slot: ArmSlot) -> Vector2:
	return Vector2(slot.dir.x, slot.dir.z)


# @AI:FN <=apply, _separate, _first_separated ; true when two faces overlap after clearance inflation
# @AI:WHY inflate both ends: the faces then keep a clearance gap once the scan reports separation
static func _segments_cross(a0: Vector2, a1: Vector2, b0: Vector2, b1: Vector2, clearance: float) -> bool:
	var pad := maxf(clearance, 0.0) * 0.5
	var dir_a := Geometry2DUtil.safe_normalized(a1 - a0)
	var dir_b := Geometry2DUtil.safe_normalized(b1 - b0)
	var hit := Geometry2DUtil.segment_intersection(a0 - dir_a * pad, a1 + dir_a * pad, b0 - dir_b * pad, b1 + dir_b * pad)
	return hit.kind != Geometry2DUtil.SegmentHit.Kind.NONE


# @AI:FN <=apply, _separate ; current faces of a pair cross
static func _faces_cross(a: ArmSlot, b: ArmSlot, clearance: float) -> bool:
	var face_a := _face(a, a.trim)
	var face_b := _face(b, b.trim)
	return _segments_cross(face_a[0], face_a[1], face_b[0], face_b[1], clearance)


# @AI:FN <=_first_separated ; mover face at at_trim against a fixed face
static func _face_crosses_fixed(mover: ArmSlot, fixed_face: PackedVector2Array, at_trim: float, clearance: float) -> bool:
	var face := _face(mover, at_trim)
	return _segments_cross(face[0], face[1], fixed_face[0], fixed_face[1], clearance)


# @AI:FN <=_separate ; smallest trim >= mover.trim that separates mover from fixed
# @AI:WHY scan then bisect: crossing may vanish over an interval, not at a fixed offset
# @AI:INVARIANT result in [mover.trim, cap] ; cap returned when the budget cannot separate
static func _first_separated(mover: ArmSlot, fixed: ArmSlot, cap: float) -> float:
	var clearance := JunctionConfig.setback_clearance
	var fixed_face := _face(fixed, fixed.trim)
	var start := mover.trim
	if cap <= start + MeshContext.CORNER_MIN_GAP:
		return start
	if not _face_crosses_fixed(mover, fixed_face, start, clearance):
		return start
	var step := maxf(SCAN_STEP, (cap - start) / float(SCAN_STEPS))
	var lo := start
	var hi := cap
	var found := false
	var guard := 0
	while guard < SCAN_STEPS:
		guard += 1
		var candidate := minf(lo + step, cap)
		if not _face_crosses_fixed(mover, fixed_face, candidate, clearance):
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
		if _face_crosses_fixed(mover, fixed_face, mid, clearance):
			lo = mid
		else:
			hi = mid
	return hi


# @AI:FN <=apply ; retreat one arm of a crossing pair, then the other arm when it is not through
# @AI:WHY one arm per call: multi rounds settle pairs that share an arm
static func _separate(a: ArmSlot, b: ArmSlot, raw_trim: Dictionary[int, Vector2]) -> bool:
	var mover := a
	var fixed := b
	if a.through != b.through:
		mover = b if a.through else a
		fixed = a if a.through else b
	elif a.half < b.half:
		mover = a
		fixed = b
	elif b.half < a.half:
		mover = b
		fixed = a
	elif a.edge <= b.edge:
		mover = a
		fixed = b
	else:
		mover = b
		fixed = a
	var moved := false
	var cap := mover.trim + _room(mover)
	var target := _first_separated(mover, fixed, cap)
	if _retreat_to(mover, raw_trim, target) > MeshContext.CORNER_MIN_GAP:
		mover.foe_dir = fixed.dir
		moved = true
	if not _faces_cross(mover, fixed, JunctionConfig.setback_clearance):
		return moved
	# @AI:WHY leftover: a clipped mover still pushes the other arm when it is not through
	if fixed.through:
		return moved
	var fixed_cap := fixed.trim + _room(fixed)
	var fixed_target := _first_separated(fixed, mover, fixed_cap)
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


# @AI:FN <=apply ; one row per adjusted arm, written once after the rounds settle
static func _log(node: NodeInfo, graph: RoadGraph, kind: int, slots: Array[ArmSlot]) -> void:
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
