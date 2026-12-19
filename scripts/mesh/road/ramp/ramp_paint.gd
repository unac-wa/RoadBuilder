class_name RampPaint
extends RefCounted

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=ramp_paint|deps=ramp/ramp_plan.gd,ramp/ramp_surface.gd,data/node_info.gd,geometry/mesh_ribbon.gd,paint/mesh_marking_rules.gd,kernel/road_polygon.gd,layer/surface_builder.gd|callers=paint/mesh_node_paint.gd|risk=5
#@ai:tags=ramp,paint,asphalt,sidewalk,marking,gore,guide,worker
# @AI:INVARIANT worker-safe: reads ctx.snap_edge and pure helpers only, never graph state
# @AI:INVARIANT the asphalt consumes the same tessellation validated during COLLECT
# @AI:INVARIANT inner gore-facing sidewalks stay width 0 inside the patch

const ROAD_Y := MeshContext.ROAD_Y
const CURB_HEIGHT := MeshContext.CURB_HEIGHT
const MARK_Y := MeshContext.MARK_Y
const UP := MeshContext.UP
const LINE_WIDTH := MeshContext.LINE_WIDTH
const EDGE_LINE_INSET := MeshContext.EDGE_LINE_INSET
const MIN_CAP_LENGTH := MeshRibbon.MIN_CAP_LENGTH
# GB 5768.3—2025 图 94，单位为米。鼻端朝单断面先画实线，再间隔 3 m。
const RAMP_LINE_WIDTH := 0.45
const RAMP_SOLID_LENGTH := 2.0
const RAMP_DASH_LENGTH := 3.0
const GORE_EDGE_WIDTH := 0.20
const GORE_EDGE_INSET := (RAMP_LINE_WIDTH - GORE_EDGE_WIDTH) * 0.5


# @AI:FN <=paint/mesh_node_paint.gd:_build_intersection_surface ; entry: asphalt strips, outer curb bands, markings, gore
static func build(ctx: MeshContext, plan: RampPlan, asphalt: SurfaceBuilder, sidewalk: SurfaceBuilder, white: SurfaceBuilder, yellow: SurfaceBuilder, orange: SurfaceBuilder, green: SurfaceBuilder, rail: SurfaceBuilder, edge_paint: MeshEdgePaint) -> void:
	if ctx == null or plan == null or plan.surface == null:
		return
	var surface := plan.surface
	_paint_asphalt(surface, asphalt)
	_paint_sidewalks(plan, surface, sidewalk)
	_paint_markings(ctx, plan, surface, white, yellow, orange)
	_paint_gore_lines(plan, surface, white)
	_continue_medians(ctx, plan, edge_paint, green, rail)


# 只延续主路两端对应槽位的实体分隔带，分支收束区不可横穿护栏。
static func _continue_medians(ctx: MeshContext, plan: RampPlan, painter: MeshEdgePaint, green: SurfaceBuilder, rail: SurfaceBuilder) -> void:
	var start := ctx.snap_edge(plan.double_edge)
	var end := ctx.snap_edge(plan.single_edge)
	if start == null or end == null or painter == null:
		return
	var first := start.lane_group.lanes
	var last := end.lane_group.lanes
	for j in range(1, plan.trunk_lane_count - 1):
		var a := first.size() - j - 1 if plan.trunk_slot_reversed else j
		var b := last.size() - j - 1 if plan.single_branch_sign < 0.0 else j
		var kind := first[a].kind
		if not Lane.is_median(kind) or last[b].kind != kind:
			continue
		var left := _column_points(plan.surface.trunk, j)
		var right := _column_points(plan.surface.trunk, j + 1)
		painter.build_median_strip_points(left, right, kind, rail if kind == Lane.Kind.MEDIAN_RAIL else green, false)


# @AI:FN <=build ; the validated asphalt mesh uses full-width road faces and shared gore edges
static func _paint_asphalt(surface: RampSurface, asphalt: SurfaceBuilder) -> void:
	var points := surface.asphalt_triangles
	for i in range(0, points.size(), 3):
		asphalt.add_tri(
			RoadGeometry.at_height(points[i], ROAD_Y), RoadGeometry.at_height(points[i + 1], ROAD_Y),
			RoadGeometry.at_height(points[i + 2], ROAD_Y), UP)


# @AI:FN <=build ; outer sidewalk bands on trunk outer and branch outer sides, lofts like transition curbs
static func _paint_sidewalks(p: RampPlan, surface: RampSurface, sidewalk: SurfaceBuilder) -> void:
	var n_b := p.branch_lane_count
	# @AI:VAR trunk non-branch outer sidewalk endpoints: port corners plus lateral sidewalk offset
	if p.double_outer_sw > MIN_CAP_LENGTH or p.single_main_sw > MIN_CAP_LENGTH:
		var inner := PackedVector3Array()
		inner.resize(surface.rows + 1)
		for i in range(surface.rows + 1):
			inner[i] = surface.trunk[i][0]
		var start_corner := surface.trunk[0][0]
		var end_corner := surface.trunk[surface.rows][0]
		var start_outer := start_corner + p.port_double.lateral * (p.double_outer_sign * p.double_outer_sw)
		var end_outer := end_corner + p.port_single.lateral * (p.single_main_sign * p.single_main_sw)
		_loft_outer_sidewalk(inner, start_outer, end_outer, sidewalk)
	# @AI:VAR branch outer sidewalk endpoints: branch envelope corner to single branch-side outer corner
	if p.branch_outer_sw > MIN_CAP_LENGTH or p.single_branch_sw > MIN_CAP_LENGTH:
		var inner_b := PackedVector3Array()
		inner_b.resize(surface.rows + 1)
		for i in range(surface.rows + 1):
			inner_b[i] = surface.branch[i][n_b]
		var start_corner_b := surface.branch[0][n_b]
		var end_corner_b := surface.branch[surface.rows][n_b]
		var start_outer_b := start_corner_b + p.port_branch.lateral * (p.branch_outer_sign * p.branch_outer_sw)
		var end_outer_b := end_corner_b + p.port_single.lateral * (p.single_branch_sign * p.single_branch_sw)
		_loft_outer_sidewalk(inner_b, start_outer_b, end_outer_b, sidewalk)
	# @AI:WHY no bands on the branch-side main edge or main-side branch edge: gore-facing sidewalk width is 0


# @AI:FN <=_paint_sidewalks ; derive the curb from the same boundary drawn by the asphalt
static func _loft_outer_sidewalk(inner: PackedVector3Array, start_outer: Vector3, end_outer: Vector3, sidewalk: SurfaceBuilder) -> void:
	var last := inner.size() - 1
	var start_offset := start_outer - inner[0]
	var end_offset := end_outer - inner[last]
	var outer := PackedVector3Array()
	outer.resize(inner.size())
	outer[0] = start_outer
	outer[last] = end_outer
	for i in range(1, last):
		var u := float(i) / float(last)
		var lateral := RoadGeometry.lateral(RoadGeometry.flat_normalized(inner[i + 1] - inner[i - 1]))
		var outward := start_offset.lerp(end_offset, u)
		if lateral.dot(outward) < 0.0:
			lateral = -lateral
		outer[i] = inner[i] + lateral * lerpf(start_offset.length(), end_offset.length(), u)
	var outline := MeshRibbon.sidewalk_outline(inner, outer)
	var polygon := PackedVector2Array()
	for point in outline:
		polygon.append(PointUtil.point_to_xz(point))
	var indices := RoadPolygon.triangulate(polygon)
	for i in range(0, indices.size(), 3):
		sidewalk.add_tri(
			RoadGeometry.at_height(outline[indices[i]], CURB_HEIGHT),
			RoadGeometry.at_height(outline[indices[i + 1]], CURB_HEIGHT),
			RoadGeometry.at_height(outline[indices[i + 2]], CURB_HEIGHT), UP)
	var winding := signf(RoadPolygon.signed_area(polygon))
	for i in range(last):
		var inner_dir := RoadGeometry.flat_normalized(inner[i + 1] - inner[i])
		var outer_dir := RoadGeometry.flat_normalized(outer[i + 1] - outer[i])
		if not inner_dir.is_zero_approx():
			sidewalk.add_wall(inner[i], inner[i + 1], CURB_HEIGHT, RoadGeometry.lateral(inner_dir) * -winding)
		if not outer_dir.is_zero_approx():
			sidewalk.add_wall(outer[i], outer[i + 1], CURB_HEIGHT, RoadGeometry.lateral(outer_dir) * winding)


# @AI:FN <=build ; lane boundary grid lines, outer edge lines, gore boundary and seam lines
static func _paint_markings(ctx: MeshContext, p: RampPlan, surface: RampSurface, white: SurfaceBuilder, yellow: SurfaceBuilder, orange: SurfaceBuilder) -> void:
	var n_t := p.trunk_lane_count
	var n_b := p.branch_lane_count
	var double_edge: RoadEdge = ctx.snap_edge(p.double_edge)
	var branch_edge: RoadEdge = ctx.snap_edge(p.branch_edge)
	var single_edge := ctx.snap_edge(p.single_edge)
	var curb := EDGE_LINE_INSET + LINE_WIDTH
	var gore := GORE_EDGE_INSET + (GORE_EDGE_WIDTH + LINE_WIDTH) * 0.5
	if double_edge != null:
		var far_width := _shoulder_width(single_edge, p.port_single, p.single_main_sign)
		if _shoulder_width(double_edge, p.port_double, p.double_outer_sign) > 0.0:
			_paint_shoulder(ctx, double_edge, p.port_double, p.double_outer_sign, surface.trunk,
				0, 0, surface.rows, far_width if far_width > 0.0 else curb, white, yellow, orange)
		elif single_edge != null:
			_paint_shoulder(ctx, single_edge, p.port_single, p.single_main_sign, surface.trunk,
				0, surface.rows, 0, curb, white, yellow, orange)
		_paint_shoulder(ctx, double_edge, p.port_double, -p.double_outer_sign, surface.trunk,
			-1, 0, surface.gore_row, gore, white, yellow, orange)
		for j in range(1, n_t):
			var slot := n_t - j if p.trunk_slot_reversed else j
			var pts := _column_points(surface.trunk, j)
			_draw_boundary_column(ctx, double_edge, p.port_double, slot, pts, white, yellow, orange, p.port_single)
	if single_edge != null:
		# 接回单断面车道外沿。变速车道仍可通行的区段只画粗虚线。
		var last := surface.gore_row
		if p.single_branch_taper:
			last = surface.rows
			while last > surface.gore_row and RoadGeometry.flat_distance(surface.branch[last][0], surface.branch[last][-1]) < curb + RAMP_LINE_WIDTH * 0.5:
				last -= 1
		_paint_shoulder(ctx, single_edge, p.port_single, p.single_branch_sign,
			surface.trunk if p.single_branch_taper else surface.branch, -1, surface.rows, last,
			gore if p.single_branch_taper else curb, white, yellow, orange)
	if branch_edge != null:
		_paint_shoulder(ctx, branch_edge, p.port_branch, p.branch_outer_sign, surface.branch,
			-1, 0, surface.gore_row, curb, white, yellow, orange)
		_paint_shoulder(ctx, branch_edge, p.port_branch, -p.branch_outer_sign, surface.branch,
			0, 0, surface.gore_row, gore, white, yellow, orange)
		for j in range(1, n_b):
			var slot := n_b - j if p.branch_slot_reversed else j
			var pts := _branch_divider(surface, j)
			_draw_boundary_column(ctx, branch_edge, p.port_branch, slot, pts, white, yellow, orange)
	# @AI:VAR outer edge lines inset from asphalt edge to join the edge curb paint
	var trunk_outer := _inset_column(surface.trunk, 0, 1, EDGE_LINE_INSET)
	MeshRibbon.draw_solid_polyline(white, trunk_outer, LINE_WIDTH)
	var branch_outer := _inset_column(surface.branch, n_b, 0, EDGE_LINE_INSET)
	if p.single_branch_taper:
		# 分支末行的所有列已重合，沿单断面内缩才与下一段的路缘线对齐。
		branch_outer[-1] = p.seam_end + RoadGeometry.flat_normalized(surface.trunk[-1][0] - p.seam_end) * EDGE_LINE_INSET
	MeshRibbon.draw_solid_polyline(white, branch_outer, LINE_WIDTH)
	_paint_gore_edge(surface.trunk, n_t, 0, surface.gore_row, white)
	_paint_gore_edge(surface.branch, 0, n_b, surface.gore_row, white)
	var seam := _branch_divider(surface, 0)
	if p.single_branch_taper:
		# 两种连接的采样都从双断面走向单断面。借用首段虚线的末 2 m 作粗实线。
		MeshRibbon.draw_dashed_polyline(white, seam, RAMP_LINE_WIDTH, RAMP_DASH_LENGTH,
			RAMP_DASH_LENGTH * 2.0, MARK_Y, RAMP_DASH_LENGTH - RAMP_SOLID_LENGTH)
	else:
		# 保留为贯通车道时，采用单断面对应的车道分界线。
		if single_edge != null:
			var slot := n_t if p.single_branch_sign > 0.0 else single_edge.lane_group.lanes.size() - n_t
			seam.reverse()
			_draw_boundary_column(ctx, single_edge, p.port_single, slot, seam, white, yellow, orange)


static func _shoulder_width(edge: RoadEdge, port: RampPlan.Port, side: float) -> float:
	if edge == null or port == null:
		return 0.0
	var offset := edge.lane_group.offset + side * edge.lane_group.total_width() * 0.5
	if absf(offset) >= port.half_width - MeshContext.EDGE_LINE_MIN_CLEAR:
		return 0.0
	return port.half_width - side * offset


# 从指定路段端面出发，车道外沿线向另一端的路肩、路缘或导流边线平滑过渡。
static func _paint_shoulder(ctx: MeshContext, edge: RoadEdge, port: RampPlan.Port, side: float,
		grid: Array[PackedVector3Array], col: int, first: int, last: int, contact: float,
		white: SurfaceBuilder, yellow: SurfaceBuilder, orange: SurfaceBuilder) -> void:
	var width := _shoulder_width(edge, port, side)
	if width <= 0.0 or first == last:
		return
	var slot := RoadEdge.SLOT_LANE_LEFT if side > 0.0 else RoadEdge.SLOT_LANE_RIGHT
	var color := ctx.slot_color(edge, slot, RoadEdge.MarkingColor.WHITE)
	var rows := MeshMarkingRules.form_rows(edge.get_marking_form(slot), 0.0, LINE_WIDTH,
		RoadEdge.MarkingForm.SOLID, color, edge.get_marking_pattern(slot))
	var inside := -1 if col == 0 else 0
	var step := 1 if first < last else -1
	for row in rows:
		var points := PackedVector3Array()
		for i in range(first, last + step, step):
			var section := grid[i]
			var inward := RoadGeometry.flat_normalized(section[inside] - section[col])
			var t := smoothstep(0.0, 1.0, float(i - first) / float(last - first))
			points.append(section[col] + inward * lerpf(width - side * row.offset, contact, t))
		var builder := _builder_for(row.color, white, yellow, orange)
		if row.dash_len > 0.0:
			MeshRibbon.draw_dashed_polyline(builder, points, row.width, row.dash_len, row.dash_period)
		else:
			MeshRibbon.draw_solid_polyline(builder, points, row.width)


# 车道收束时在标线接触路缘线前终止，按净距插值，避免受采样行密度影响。
static func _branch_divider(surface: RampSurface, col: int) -> PackedVector3Array:
	var points := PackedVector3Array()
	var prev_gap := 0.0
	for i in range(surface.gore_row if col == 0 else 0, surface.rows + 1):
		var row := surface.branch[i]
		var gap := RoadGeometry.flat_distance(row[col], row[-1]) - EDGE_LINE_INSET - LINE_WIDTH * 0.5
		if col == 0:
			gap -= RAMP_LINE_WIDTH * 0.5
		else:
			var inner := RoadGeometry.flat_distance(row[col], row[0]) - RAMP_LINE_WIDTH * 0.5
			gap = minf(gap, inner) - MeshContext.BOUNDARY_HALF_WIDTH
		if gap < 0.0:
			if prev_gap > RoadGeometry.EPS:
				points.append(points[-1].lerp(row[col], prev_gap / (prev_gap - gap)))
			break
		points.append(row[col])
		prev_gap = gap
	return points


# 双断面处对齐路缘线，鼻端处两条边线的外沿与粗实线齐平。
static func _paint_gore_edge(grid: Array[PackedVector3Array], col: int, inside: int, last: int, white: SurfaceBuilder) -> void:
	var points := PackedVector3Array()
	var transition := clampf(RoadGeometry.flat_distance(grid[0][col], grid[last][col]), RoadGeometry.EPS, RAMP_SOLID_LENGTH)
	for i in range(last + 1):
		var edge := grid[i][col]
		var t := minf(RoadGeometry.flat_distance(grid[0][col], edge) / transition, 1.0)
		var inset := lerpf(EDGE_LINE_INSET, GORE_EDGE_INSET, t)
		points.append(edge + RoadGeometry.flat_normalized(grid[i][inside] - edge) * inset)
	MeshRibbon.draw_solid_polyline(white, points, GORE_EDGE_WIDTH)


# @AI:FN <=_paint_markings ; copy an auto/override boundary spec onto a strip column
static func _draw_boundary_column(ctx: MeshContext, edge: RoadEdge, port: RampPlan.Port, slot: int, pts: PackedVector3Array, white: SurfaceBuilder, yellow: SurfaceBuilder, orange: SurfaceBuilder, through: RampPlan.Port = null) -> void:
	if slot <= 0 or slot >= edge.lane_group.lanes.size() or pts.size() < 2:
		return
	var auto := ctx.auto_boundary(edge, slot)
	var color := ctx.slot_color(edge, slot, auto.y)
	var shift := MeshMarkingRules.median_line_shift(edge.lane_group.lanes, slot)
	var rows := MeshMarkingRules.form_rows(edge.get_marking_form(slot), shift, LINE_WIDTH, auto.x, color, edge.get_marking_pattern(slot), auto.z)
	# 沿道路自身的 A→B 方向处理双线偏移与虚线相位。匝道端面没有停止线预留。
	if port.at_a:
		pts.reverse()
	for row in rows:
		var builder := _builder_for(row.color, white, yellow, orange)
		var row_pts := MeshRibbon.offset_polyline(pts, row.offset)
		if row_pts.size() < 2:
			continue
		if not is_zero_approx(row.offset):
			var face := -1 if port.at_a else 0
			row_pts[face] = pts[face] + port.lateral * row.offset
			if through != null and through.at_a != port.at_a:
				var opposite := 0 if port.at_a else -1
				row_pts[opposite] = pts[opposite] + through.lateral * row.offset
		if row.dash_len > 0.0:
			_draw_lane_dashes(ctx, port, through, slot, row, row_pts, builder)
		else:
			MeshRibbon.draw_solid_polyline(builder, row_pts, row.width)


static func _draw_lane_dashes(ctx: MeshContext, port: RampPlan.Port, through: RampPlan.Port, slot: int, row: MarkingRow, points: PackedVector3Array, builder: SurfaceBuilder) -> void:
	var paired := through != null and through.at_a != port.at_a
	var source := through if paired and port.at_a else port
	var length := MeshRibbon.polyline_length(points)
	var phase := -length if source.at_a else _incoming_dash_phase(ctx, source, slot, row.offset)
	var period := row.dash_period
	if paired:
		# 主路另一端从 A 重新起笔。保留每段虚线的长度，只在补片内分摊两端余量。
		phase = fposmod(phase, period)
		if phase >= row.dash_len:
			phase -= period
		var cycles := roundi((length + phase) / period)
		if cycles >= 2:
			var fitted := (length + phase) / float(cycles)
			if fitted > row.dash_len - minf(phase, 0.0):
				period = fitted
	MeshRibbon.draw_dashed_polyline(builder, points, row.width, row.dash_len, period, MARK_Y, phase)


# 仅用本次重建冻结的曲线。远端普通交口的停止实线不计入虚线长度。
static func _incoming_dash_phase(ctx: MeshContext, port: RampPlan.Port, slot: int, shift: float) -> float:
	var edge := ctx.snap_edge(port.edge_id)
	var curve := ctx.snap_curve(port.edge_id)
	if edge == null or curve == null or slot >= port.lane_offsets.size() - 1:
		return 0.0
	var span := ctx.marking_span(curve, edge)
	var degree := 0 if ctx.is_ramp_node(curve.a) else ctx.snap_degree(curve.a)
	var solid := MeshMarkingRules.stop_solid_zone(degree, ctx.boundary_approach(edge, slot, false), edge.stop_solid, span.y - span.x)
	var offset := port.lane_offsets[slot] + shift
	return MeshRibbon.polyline_length(ctx.marking_points(offset, span.x + solid, span.y, curve))


# @AI:FN <=_draw_boundary_column ; colour id to layer builder, AUTO defaults to white
static func _builder_for(color: int, white: SurfaceBuilder, yellow: SurfaceBuilder, orange: SurfaceBuilder) -> SurfaceBuilder:
	if color == RoadEdge.MarkingColor.YELLOW:
		return yellow
	if color == RoadEdge.MarkingColor.ORANGE:
		return orange
	return white


# V 尖始终朝来车方向。逐个裁切实际导流区三角面，使相邻条带落在同一张坡面上。
static func _paint_gore_lines(p: RampPlan, surface: RampSurface, white: SurfaceBuilder) -> void:
	if surface.gore_triangles.is_empty() or surface.gore_width_max < p.gore_min_width:
		return
	var origin := (surface.trunk[0][-1] + surface.branch[0][0]) * 0.5
	var axis := RoadGeometry.flat_normalized(p.gore_tip - origin)
	var width := p.gore_line_width
	var pitch := maxf(p.gore_line_pitch, width + MIN_CAP_LENGTH)
	var length := RoadGeometry.flat_distance(p.gore_tip, origin)
	if axis.is_zero_approx() or length < pitch:
		return
	var flow := 1.0 if p.kind == JunctionGroup.Kind.MERGE else -1.0
	var triangles := surface.gore_triangles
	for sign_side in [-1.0, 1.0]:
		var lateral := RoadGeometry.lateral(axis) * float(sign_side)
		var normal := (axis - lateral * flow).normalized()
		# 法向距离为 45° 斜带间距，沿导流轴的间距为其 √2 倍。
		var end := length * normal.dot(axis)
		for i in range(0, triangles.size(), 3):
			var half := _clip_half_plane(triangles.slice(i, i + 3), origin, lateral, 0.0)
			if half.size() < 3:
				continue
			var low := INF
			var high := -INF
			for point in half:
				var distance := normal.dot(point - origin)
				low = minf(low, distance)
				high = maxf(high, distance)
			var first := maxi(0, ceili((low - width * 0.5) / pitch - 0.5))
			var last := floori((minf(high, end) + width * 0.5) / pitch - 0.5)
			for k in range(first, last + 1):
				var start := (float(k) + 0.5) * pitch - width * 0.5
				var piece := _clip_half_plane(half, origin, normal, start)
				piece = _clip_half_plane(piece, origin, -normal, -start - width)
				_emit_gore_band(white, piece, origin, normal, start, width)


static func _clip_half_plane(polygon: PackedVector3Array, origin: Vector3, normal: Vector3, limit: float) -> PackedVector3Array:
	var result := PackedVector3Array()
	if polygon.size() < 3:
		return result
	var prev := polygon[-1]
	var from := normal.dot(prev - origin) - limit
	for point in polygon:
		var to := normal.dot(point - origin) - limit
		if (from < 0.0) != (to < 0.0):
			result.append(prev.lerp(point, from / (from - to)))
		if to >= 0.0:
			result.append(point)
		prev = point
		from = to
	return result


static func _emit_gore_band(white: SurfaceBuilder, piece: PackedVector3Array, origin: Vector3, normal: Vector3, start: float, width: float) -> void:
	if piece.size() < 3:
		return
	var tangent := RoadGeometry.lateral(normal)
	var uvs := PackedVector2Array()
	for point in piece:
		var across := clampf((normal.dot(point - origin) - start) / width, 0.0, 1.0)
		uvs.append(Vector2(across, tangent.dot(point - origin)))
	var a := RoadGeometry.at_height(piece[0], MARK_Y)
	for i in range(1, piece.size() - 1):
		var b := RoadGeometry.at_height(piece[i], MARK_Y)
		var c := RoadGeometry.at_height(piece[i + 1], MARK_Y)
		if absf((b - a).cross(c - a).y) > RampSurface.MIN_TRIANGLE_AREA_XZ:
			white.add_band_tri(a, b, c, UP, uvs[0], uvs[i], uvs[i + 1])


# @AI:FN <=_paint_markings ; extract one column of the row grid
static func _column_points(rows_grid: Array[PackedVector3Array], col: int) -> PackedVector3Array:
	var pts := PackedVector3Array()
	for row in rows_grid:
		pts.append(row[col])
	return pts


# @AI:FN <=_paint_markings ; shift a boundary column toward the strip interior by inset
static func _inset_column(rows_grid: Array[PackedVector3Array], col: int, toward_col: int, inset: float) -> PackedVector3Array:
	var pts := PackedVector3Array()
	for row in rows_grid:
		var p := row[col]
		var toward := RoadGeometry.flat_normalized(row[toward_col] - p)
		pts.append(p + toward * inset)
	return pts
