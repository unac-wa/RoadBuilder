class_name MeshRibbon

# @AI:SPEC res://docs/AI_COMMENT_SPEC.md
#@ai:role=mesh_ribbon|deps=curve_frames.gd,road_geometry.gd,surface_builder.gd,mesh_util.gd,point_util.gd,math_util.gd,curve_sample.gd|callers=road_mesh_base.gd,paint/road_mesh_crosswalk.gd,paint/road_mesh_transition_paint.gd,paint/road_mesh_custom_paint.gd,junction/road_mesh_junction.gd,junction/road_mesh_junction_design.gd|risk=4
#@ai:tags=mesh,ribbon,polyline,dash,solid,quad,loop,fillet
# @AI:INVARIANT stateless: every input arrives as a parameter, no instance state and no static var
# @AI:INVARIANT dash phase accumulates along one polyline: a segment join never restarts the cycle

# @AI:VAR paint height + ring tolerance + dash walk guard: road_mesh_base.gd aliases these
# @AI:SYNC road_mesh_base.gd:MARK_Y,MIN_CAP_LENGTH,DASH_LOOP_LIMIT
const MARK_Y := 0.06
const MIN_CAP_LENGTH := 0.02
const DASH_LOOP_LIMIT := 4096


# @AI:BLOCK tags=ribbon,line,offset
# @AI:FN <=road_mesh_base.gd:_draw_offset_line, _build_lane_tint, tests/test_lane_marking.gd:test_offset ; parallel copy at signed lateral offset
# @AI:WHY endpoint dirs injected: clipped first/last segments would under-rotate at curve ends
# @AI:VAR offsets: optional shifts precomputed for the same points + start_s; empty = compute here
static func offset_points(points: PackedVector3Array, offset: float, start_dir: Vector3, end_dir: Vector3, curve: CurveSample, start_s: float, offsets := PackedFloat64Array()) -> PackedVector3Array:
	var shift_table := offsets
	if shift_table.is_empty():
		shift_table = RoadCurveFrames.point_offsets(points, start_s, curve)
	var result: PackedVector3Array = []
	for i in points.size():
		var p := points[i]
		var dir: Vector3
		if i == 0:
			dir = start_dir if start_dir.length() > RoadGeometry.EPS else points[1] - points[0]
		elif i == points.size() - 1:
			dir = end_dir if end_dir.length() > RoadGeometry.EPS else points[i] - points[i - 1]
		else:
			dir = points[i + 1] - points[i - 1]
		if dir.length() < RoadGeometry.MIN_LENGTH:
			continue
		var shift := offset + shift_table[i]
		result.append(p + RoadGeometry.lateral(dir.normalized()) * shift)
	return result


# @AI:FN <=road_mesh_base.gd:_draw_offset_line, paint/road_mesh_crosswalk.gd:_draw_crosswalk_form, paint/road_mesh_transition_paint.gd:_draw_transition_mark ; solid path
static func draw_solid_polyline(builder: SurfaceBuilder, points: PackedVector3Array, width: float, y: float = MARK_Y) -> void:
	for i in range(points.size() - 1):
		marking_quad(builder, points[i], points[i + 1], width, y)


# @AI:FN <=paint/road_mesh_crosswalk.gd:_draw_crosswalk_form, paint/road_mesh_transition_paint.gd:_draw_transition_dashes, junction/road_mesh_junction_design.gd:_build_wait_areas ; dash length / period per MarkingForm
# @AI:WHY distance accumulates across the polyline: dash phase continues over joins
# @AI:WHY sagitta sampling gives unequal segment lengths, so the sum can land a hair off a dash boundary
# @AI:HAZARD break on a collapsed run/skip freezes distance: every dash after that point vanishes
# @AI:VAR phase_start = metres elapsed at points[0], so a seam can continue a road dash
static func draw_dashed_polyline(builder: SurfaceBuilder, points: PackedVector3Array, width: float, dash_len: float, dash_period: float, y: float = MARK_Y, phase_start := 0.0) -> void:
	# @AI:WHY degenerate dash spec (NaN / zero gap) would never advance: fall back to solid
	if not is_finite(dash_len) or not is_finite(dash_period) or dash_len <= 0.0 or dash_period <= dash_len:
		draw_solid_polyline(builder, points, width, y)
		return
	var distance := 0.0
	for i in range(points.size() - 1):
		var a := points[i]
		var b := points[i + 1]
		var seg_len := a.distance_to(b)
		if not is_finite(seg_len) or seg_len < RoadGeometry.MIN_LENGTH:
			continue
		var t := 0.0
		var guard := 0
		while t < seg_len - RoadGeometry.MIN_LENGTH and guard < DASH_LOOP_LIMIT:
			guard += 1
			var phase := fposmod(phase_start + distance, dash_period)
			# @AI:WHY snap a residue onto the phase boundary: a phase a hair under dash_len
			# made run collapse to ~0 and the break froze distance for the rest of the line
			if phase > dash_period - RoadGeometry.MIN_LENGTH:
				phase = 0.0
			elif phase < dash_len and phase > dash_len - RoadGeometry.MIN_LENGTH:
				phase = dash_len
			if phase < dash_len:
				var run := minf(dash_len - phase, seg_len - t)
				if run <= RoadGeometry.MIN_LENGTH:
					break
				var p0 := a.lerp(b, t / seg_len)
				var p1 := a.lerp(b, (t + run) / seg_len)
				marking_quad(builder, p0, p1, width, y)
				t += run
				distance += run
			else:
				var skip := minf(dash_period - phase, seg_len - t)
				if skip <= RoadGeometry.MIN_LENGTH:
					break
				t += skip
				distance += skip


# @AI:FN <=draw_solid/draw_dashed ; quad centred on the segment at y
static func marking_quad(builder: SurfaceBuilder, a: Vector3, b: Vector3, width: float, y: float = MARK_Y) -> void:
	var delta := b - a
	var run := delta.length()
	if run < RoadGeometry.EPS:
		return
	var lat := RoadGeometry.lateral(delta.normalized()) * (width * 0.5)
	var p0 := RoadGeometry.at_height(a, y)
	var p1 := RoadGeometry.at_height(b, y)
	# @AI:WHY band-local uv: the paint shader bevels the two long edges into a rounded film
	builder.add_band_quad(p0 - lat, p1 - lat, p1 + lat, p0 + lat, Vector3.UP,
		Vector2(0.0, 0.0), Vector2(0.0, run), Vector2(1.0, run), Vector2(1.0, 0.0))


# @AI:FN <=paint/road_mesh_custom_paint.gd:_build_custom_lines ; parallel copy at a signed lateral offset (double lines)
static func offset_polyline(points: PackedVector3Array, offset: float) -> PackedVector3Array:
	if is_zero_approx(offset):
		return points
	var result: PackedVector3Array = []
	for i in range(points.size()):
		var dir: Vector3
		if i == 0:
			dir = points[1] - points[0]
		elif i == points.size() - 1:
			dir = points[i] - points[i - 1]
		else:
			dir = points[i + 1] - points[i - 1]
		if dir.length() < RoadGeometry.MIN_LENGTH:
			continue
		result.append(points[i] + RoadGeometry.lateral(dir.normalized()) * offset)
	return result


# @AI:BLOCK tags=loop,ring,fillet,cap,seam
# @AI:FN <=junction/road_mesh_junction.gd:_build_intersection_surface ; CCW ring -> triangle soup at y
# @AI:HAZARD fallback: self-intersecting loop(large offsets) degrades to a convex hull
# @AI:VAR elevations: per-vertex absolute y, same length as ring; empty = flat at y
static func fill_loop(ring: PackedVector2Array, y: float, builder: SurfaceBuilder, elevations := PackedFloat32Array()) -> void:
	if ring.size() < 3:
		return
	var poly := ring.duplicate()
	var ys := elevations.duplicate() if elevations.size() == ring.size() else PackedFloat32Array()
	if RoadGeometry.signed_area(poly) < 0.0:
		poly.reverse()
		if not ys.is_empty():
			ys.reverse()
	var tri := MeshUtil.triangulate(poly)
	if bool(tri["hull"]):
		# @AI:WHY dropped: the hull reorders vertices, so the elevation track no longer matches
		ys = PackedFloat32Array()
	poly = tri["polygon"]
	var indices: PackedInt32Array = tri["indices"]
	if indices.is_empty():
		return
	for i in range(0, indices.size(), 3):
		var a := poly[indices[i]]
		var b := poly[indices[i + 1]]
		var c := poly[indices[i + 2]]
		var ya := ys[indices[i]] if not ys.is_empty() else y
		var yb := ys[indices[i + 1]] if not ys.is_empty() else y
		var yc := ys[indices[i + 2]] if not ys.is_empty() else y
		builder.add_tri(Vector3(a.x, ya, a.y), Vector3(b.x, yb, b.y), Vector3(c.x, yc, c.y), Vector3.UP)


# @AI:FN <=junction/road_mesh_junction.gd:_loft_curb_segment ; picks lateral sign so the normal faces away/toward the reference
static func wall_normal(p0: Vector3, p1: Vector3, center: Vector3, inward: bool) -> Vector3:
	var dir := p1 - p0
	dir.y = 0.0
	if dir.length() < RoadGeometry.MIN_LENGTH:
		return Vector3.UP
	var normal := RoadGeometry.lateral(dir.normalized())
	var mid := (p0 + p1) * 0.5
	var to_center := center - mid
	if inward:
		if normal.dot(to_center) < 0.0:
			normal = -normal
	elif normal.dot(to_center) > 0.0:
		normal = -normal
	return normal


# @AI:FN <=junction/road_mesh_junction.gd:_append_corner_arc, _corner_arc_length ; quadratic bezier sample
static func quadratic_point(p0: Vector3, p1: Vector3, p2: Vector3, t: float) -> Vector3:
	var u := 1.0 - t
	return p0 * (u * u) + p1 * (2.0 * u * t) + p2 * (t * t)


# @AI:FN <=junction/road_mesh_junction.gd:_append_corner_arc ; unit lateral pointing away from the node
static func arc_outward(p: Vector3, p0: Vector3, p1: Vector3, p2: Vector3, t: float, center: Vector3) -> Vector3:
	var u := 1.0 - t
	var delta := (p1 - p0) * (2.0 * u) + (p2 - p1) * (2.0 * t)
	if delta.length() < RoadGeometry.EPS:
		return Vector3.UP
	var normal := RoadGeometry.lateral(delta.normalized())
	if normal.dot(p - center) < 0.0:
		normal = -normal
	return normal


# @AI:FN <=junction/road_mesh_junction.gd:_build_junction_loop, _append_corner_arc ; append a loop vertex plus its track elevation
# @AI:INVARIANT near-duplicate neighbours are skipped, loop and elevations stay the same length
static func loop_append(loop: PackedVector2Array, elevations: PackedFloat32Array, p: Vector3) -> void:
	var q := PointUtil.point_to_xz(p)
	if loop.size() > 0 and loop[loop.size() - 1].distance_to(q) < MIN_CAP_LENGTH:
		return
	loop.append(q)
	elevations.append(p.y)


# @AI:FN <=junction/road_mesh_junction.gd:_build_junction_loop ; drop closing duplicate, force CCW, keep the track in step
static func close_ring(ring: PackedVector2Array, elevations: PackedFloat32Array) -> void:
	if ring.size() >= 2 and ring[0].distance_to(ring[ring.size() - 1]) < MIN_CAP_LENGTH:
		ring.remove_at(ring.size() - 1)
		if not elevations.is_empty():
			elevations.remove_at(elevations.size() - 1)
	if ring.size() >= 3 and RoadGeometry.signed_area(ring) < 0.0:
		ring.reverse()
		elevations.reverse()


# @AI:FN <=paint/road_mesh_transition_paint.gd:_draw_transition_dashes ; flat polyline length in metres
static func polyline_length(points: PackedVector3Array) -> float:
	var total := 0.0
	for i in range(points.size() - 1):
		total += points[i].distance_to(points[i + 1])
	return total


# @AI:FN <=paint/road_mesh_transition_paint.gd:_draw_transition_mark ; seam polyline, lateral offset given in metres
static func transition_band_points(left_points: PackedVector3Array, right_points: PackedVector3Array, f0: float, f1: float, offset: float) -> PackedVector3Array:
	var points: PackedVector3Array = []
	var count := mini(left_points.size(), right_points.size())
	if count < 2:
		return points
	for i in count:
		var f := lerpf(f0, f1, MathUtil.smoothstep01(float(i) / float(count - 1)))
		if not is_zero_approx(offset):
			# @AI:WHY f spans -1..1 across the band: metres -> fraction doubles the shift
			var band := maxf((right_points[i] - left_points[i]).length(), 0.001)
			f = clampf(f + offset * 2.0 / band, -1.0, 1.0)
		points.append(left_points[i].lerp(right_points[i], (1.0 - f) * 0.5))
	return points
