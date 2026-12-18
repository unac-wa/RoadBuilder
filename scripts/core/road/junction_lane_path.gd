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

	# 场景中在水平面上拖动，高度沿端面切向回算，坡道上的控制点也能原样回读。
	func local_control(world: Vector3) -> Vector2:
		var forward := pose.basis.x
		forward.y = 0.0
		var offset := world - pose.origin
		return Vector2(offset.dot(forward) / maxf(forward.length_squared(), RoadGeometry.EPS), -offset.dot(pose.basis.z))

	func world_control(local: Vector2) -> Vector3:
		return pose.origin + pose.basis.x * local.x - pose.basis.z * local.y


class Wait extends RefCounted:
	var source: End
	var target: End
	var manual := false
	var kind: int
	var stop: float
	var requested_length: float
	var c1: Vector3
	var c2: Vector3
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

	func controls_from_world(first: Vector3, second: Vector3) -> PackedVector2Array:
		return PackedVector2Array([source.local_control(first), target.local_control(second)])

	# 预览和提交使用相同的弧长、曲线及回折检查，不修改正在服务车流的路径。
	func preview(controls: PackedVector2Array, length: float = -1.0) -> Wait:
		var result := Wait.new()
		result.source = source
		result.target = target
		result.manual = manual
		result.kind = kind
		result.requested_length = requested_length if length < 0.0 else JunctionDesign.clamp_wait_length(length)
		return result if result._sample(controls) else null

	func _sample(controls: PackedVector2Array) -> bool:
		var start := source.pose.origin
		var end := target.pose.origin
		var chord := start.distance_to(end)
		if not is_finite(chord) or chord < MIN_DEPTH * 2.0:
			return false
		if controls.is_empty():
			# 沿用未配置待行区时的过街曲线。
			c1 = start + source.pose.basis.x * (chord * HANDLE_RATIO)
			c2 = end - target.pose.basis.x * (chord * HANDLE_RATIO)
		else:
			if controls.size() != 2 or not controls[0].is_finite() or not controls[1].is_finite():
				return false
			if controls[0].x <= RoadGeometry.EPS or controls[1].x >= -RoadGeometry.EPS:
				return false
			if controls[0].length() > chord or controls[1].length() > chord:
				return false
			c1 = source.world_control(controls[0])
			c2 = target.world_control(controls[1])
		var polygon_length := start.distance_to(c1) + c1.distance_to(c2) + c2.distance_to(end)
		var steps := clampi(ceili(polygon_length / SAMPLE_STEP), 12, 512)
		for i in steps + 1:
			var u := float(i) / steps
			var point := start.bezier_interpolate(c1, c2, end, u)
			var tangent := start.bezier_derivative(c1, c2, end, u)
			# 手调路径在过街方向上必须持续向前，拒绝折返、闭环和尖点。
			if not controls.is_empty() and tangent.dot(end - start) <= 0.0:
				return false
			if i > 0:
				var segment := point - points[-1]
				if segment.dot(tangent) <= 0.0 or segment.length() < RoadGeometry.EPS:
					return false
				total += segment.length()
			points.append(point)
			cum.append(total)
			headings.append(tangent.normalized())
		stop = minf(requested_length, total * MAX_WAIT_SHARE)
		return _clip_stop()

	# 过急的斜交转弯可能使内侧等距线反向。检查两条边线在中心线方向上的投影，
	# 将停车线收至第一个回折点之前，剩余空间连最短待行区都放不下时禁用。
	func _clip_stop() -> bool:
		var prev := RoadGeometry.lateral(headings[0]).normalized()
		for i in range(1, points.size()):
			if cum[i - 1] >= stop:
				break
			var next := RoadGeometry.lateral(headings[i]).normalized()
			var segment := points[i] - points[i - 1]
			if absf((next - prev).dot(segment)) * source.width * 0.5 >= segment.length_squared():
				stop = cum[i - 1]
				return stop >= MIN_DEPTH
			prev = next
		return true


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
	path.source = source
	path.kind = int(row.x)
	path.requested_length = row.y
	path.target = _target(path, source, exits, design)
	if path.target == null or not path._sample(design.controls_for(source.edge, source.slot)):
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
