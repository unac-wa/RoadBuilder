extends RefCounted

# 两端均使用裁剪后的车道端面。车流与网格分别从实时路网和冻结快照构造相同的轨迹。
const HANDLE_RATIO := 0.35
const SAMPLE_STEP := 0.4
const MIN_DEPTH := 1.5
const MAX_WAIT_SHARE := 0.65


class End extends RefCounted:
	var edge: int
	var slot: int
	var bike: bool
	var width: float
	var pose: Transform3D

	func _init(edge_id: int, lane_slot: int, lane: Lane, face: Transform3D) -> void:
		edge = edge_id
		slot = lane_slot
		bike = lane.kind == Lane.Kind.BIKE
		width = lane.width
		pose = face


class Wait extends RefCounted:
	var target: End
	var manual := false
	var kind: int
	var stop: float
	var bend: float
	var total := 0.0
	var points := PackedVector3Array()
	var cum := PackedFloat32Array()
	var headings := PackedVector3Array()

	func pose_at(station: float) -> Transform3D:
		var i := RoadGeometry.station_index(cum, station)
		var u := clampf((station - cum[i]) / (cum[i + 1] - cum[i]), 0.0, 1.0)
		var travel := headings[i].lerp(headings[i + 1], u).normalized()
		var right := RoadGeometry.lateral(travel).normalized()
		return Transform3D(Basis(travel, Vector3.UP, right), points[i].lerp(points[i + 1], u))


static func lane_centers(group: LaneGroup) -> PackedFloat32Array:
	var centers := PackedFloat32Array()
	var cursor := -group.total_width() * 0.5 + group.offset
	for lane in group.lanes:
		centers.append(cursor + lane.width * 0.5)
		cursor += lane.width
	return centers


static func face_pose(curve: CurveSample, at_a: bool, forward: bool, center: float) -> Transform3D:
	var station := curve.trim_a if at_a else curve.total - curve.trim_b
	var head := RoadGeometry.point_at_station(curve, station)
	var dir := curve.start_dir if at_a else curve.end_dir
	if curve.points.size() >= 2 and curve.cum.size() == curve.points.size():
		var i := RoadGeometry.station_index(curve.cum, station)
		dir = curve.points[i + 1] - curve.points[i]
	dir = Vector3.FORWARD if dir.is_zero_approx() else dir.normalized()
	var travel := -dir if forward else dir
	var origin := head + RoadGeometry.lateral(dir) * (center + curve.offset_at(station))
	return Transform3D(Basis(travel, Vector3.UP, travel.cross(Vector3.UP).normalized()), origin)


# 与车道导向箭头共用 45° / 135° 分界。手动画过多个出口时只在这些出口中匹配。
static func _kind(travel: Vector3, out: Vector3) -> int:
	var angle := travel.angle_to(out)
	if angle < PI * 0.25:
		return JunctionDesign.WaitKind.STRAIGHT
	if angle <= PI * 0.75 and travel.cross(out).y > 0.0:
		return JunctionDesign.WaitKind.LEFT
	return JunctionDesign.WaitKind.NONE


static func build(source: End, exits: Array[End], design: JunctionDesign) -> Wait:
	var row := design.wait_for(source.edge, source.slot)
	if row.x == JunctionDesign.WaitKind.NONE or not row.is_finite() or row.y < MIN_DEPTH or source.width <= 0.0:
		return null
	var path := Wait.new()
	path.kind = int(row.x)
	path.target = _target(path, source, exits, design)
	if path.target == null or not _sample(path, source.pose, row, source.width):
		return null
	return path


static func _target(path: Wait, source: End, exits: Array[End], design: JunctionDesign) -> End:
	var travel := source.pose.basis.x
	# 保持原车流的导向顺序，优先取第一条方向及车道种类都匹配的有效手动连线。
	for guide in design.guide_overrides:
		if guide.x != source.edge or guide.y != source.slot:
			continue
		for dest in exits:
			if guide.z != dest.edge or guide.w != dest.slot:
				continue
			path.manual = true
			if dest.bike == source.bike and _kind(travel, dest.pose.basis.x) == path.kind:
				return dest
	if path.manual:
		return null
	# 无手动导向时先看角度、再取最接近的车道编号。用道路编号打破平局，
	# 使冻结快照与模拟即使按不同顺序遍历路臂，也能选中同一条车道。
	var best: End
	var best_score := Vector3.INF
	for dest in exits:
		if dest.edge == source.edge or dest.bike != source.bike:
			continue
		if _kind(travel, dest.pose.basis.x) != path.kind:
			continue
		var angle := travel.angle_to(dest.pose.basis.x)
		if path.kind == JunctionDesign.WaitKind.LEFT:
			angle = absf(angle - PI * 0.5)
		var score := Vector3(angle, absi(source.slot - dest.slot), dest.edge)
		if score < best_score:
			best_score = score
			best = dest
	return best


# 零弯度沿用原过街贝塞尔线。横移在两端的值和一阶导数均为零，出口保留接顺距离。
static func _sample(path: Wait, start: Transform3D, row: Vector3, width: float) -> bool:
	var end := path.target.pose
	var chord := start.origin.distance_to(end.origin)
	if not is_finite(chord) or chord < MIN_DEPTH * 2.0:
		return false
	var handle := chord * HANDLE_RATIO
	var c1 := start.origin + start.basis.x * handle
	var c2 := end.origin - end.basis.x * handle
	var steps := clampi(ceili(chord / SAMPLE_STEP), 12, 512)
	var peak := minf(row.y / chord, MAX_WAIT_SHARE)
	var span := minf(peak, 1.0 - peak) * chord
	# smoothstep 最大二阶导为 6，短待行区限制偏移，防止内侧标线回折。
	var limit := span * span / (6.0 * width)
	path.bend = clampf(row.z, -limit, limit)
	for i in steps + 1:
		var u := float(i) / steps
		var point := start.origin.bezier_interpolate(c1, c2, end.origin, u)
		var tangent := start.origin.bezier_derivative(c1, c2, end.origin, u)
		var weight := smoothstep(0.0, peak, u) if u <= peak else 1.0 - smoothstep(peak, 1.0, u)
		point += Vector3.UP.cross(tangent).normalized() * (path.bend * weight)
		if i > 0:
			var segment := point - path.points[-1]
			if segment.dot(tangent) <= 0.0 or segment.length() < RoadGeometry.EPS:
				return false
			path.total += segment.length()
		path.points.append(point)
		path.cum.append(path.total)
	path.headings.append(start.basis.x)
	for i in range(1, steps):
		path.headings.append((path.points[i + 1] - path.points[i - 1]).normalized())
	path.headings.append(end.basis.x)
	path.stop = minf(row.y, path.total * MAX_WAIT_SHARE)
	# 过急的斜交转弯可能使内侧等距线反向。检查两条边线在中心线方向上的投影，
	# 将停车线收至第一个回折点之前，剩余空间连最短待行区都放不下时禁用。
	var prev := RoadGeometry.lateral(path.headings[0]).normalized()
	for i in range(1, steps + 1):
		if path.cum[i - 1] >= path.stop:
			break
		var next := RoadGeometry.lateral(path.headings[i]).normalized()
		var segment := path.points[i] - path.points[i - 1]
		if absf((next - prev).dot(segment)) * width * 0.5 >= segment.length_squared():
			path.stop = path.cum[i - 1]
			return path.stop >= MIN_DEPTH
		prev = next
	return true
