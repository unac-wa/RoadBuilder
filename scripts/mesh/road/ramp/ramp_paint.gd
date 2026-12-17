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


# @AI:FN <=paint/mesh_node_paint.gd:_build_intersection_surface ; entry: asphalt strips, outer curb bands, markings, gore
static func build(ctx: MeshContext, plan: RampPlan, asphalt: SurfaceBuilder, sidewalk: SurfaceBuilder, white: SurfaceBuilder, yellow: SurfaceBuilder, orange: SurfaceBuilder, green: SurfaceBuilder, rail: SurfaceBuilder, sink: PaintSink) -> void:
	if ctx == null or plan == null or plan.surface == null:
		return
	var surface := plan.surface
	_paint_asphalt(surface, asphalt)
	_paint_sidewalks(plan, surface, sidewalk)
	_paint_markings(ctx, plan, surface, white, yellow, orange)
	_paint_gore_lines(plan, surface, white)
	# @AI:WHY green/rail/sink stay unused: ramp patch has no median strip and skips anchor collection


# @AI:FN <=build ; the validated asphalt mesh uses full-width road faces and shared gore edges
static func _paint_asphalt(surface: RampSurface, asphalt: SurfaceBuilder) -> void:
	var points := surface.asphalt_triangles
	for i in range(0, points.size(), 3):
		asphalt.add_tri(
			RoadGeometry.at_height(points[i], ROAD_Y), RoadGeometry.at_height(points[i + 1], ROAD_Y),
			RoadGeometry.at_height(points[i + 2], ROAD_Y), UP)


# @AI:FN <=build ; outer sidewalk bands on trunk outer and branch outer sides, lofts like transition curbs
static func _paint_sidewalks(p: RampPlan, surface: RampSurface, sidewalk: SurfaceBuilder) -> void:
	var n_t := p.trunk_lane_count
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
	# @AI:VAR trunk internal lane boundary columns j = 1 .. N_t - 1
	if double_edge != null:
		for j in range(1, n_t):
			var slot := n_t - j if p.trunk_slot_reversed else j
			var pts := _column_points(surface.trunk, j)
			_draw_boundary_column(ctx, double_edge, slot, pts, white, yellow, orange)
	# @AI:VAR branch internal lane boundary columns j = 1 .. N_b - 1
	if branch_edge != null:
		for j in range(1, n_b):
			var slot := n_b - j if p.branch_slot_reversed else j
			var pts := _column_points(surface.branch, j)
			_draw_boundary_column(ctx, branch_edge, slot, pts, white, yellow, orange)
	# @AI:VAR outer edge lines inset from asphalt edge to join the edge curb paint
	var trunk_outer := _inset_column(surface.trunk, 0, 1, EDGE_LINE_INSET)
	MeshRibbon.draw_solid_polyline(white, trunk_outer, LINE_WIDTH)
	var branch_outer := _inset_column(surface.branch, n_b, n_b - 1, EDGE_LINE_INSET)
	MeshRibbon.draw_solid_polyline(white, branch_outer, LINE_WIDTH)
	# @AI:VAR gore boundary lines: main gore side R_u -> G, branch gore side L_b -> G
	var main_gore := _segment_column(surface.trunk, n_t, 0, surface.gore_row)
	MeshRibbon.draw_solid_polyline(white, main_gore, LINE_WIDTH)
	var branch_gore := _segment_column(surface.branch, 0, 0, surface.gore_row)
	MeshRibbon.draw_solid_polyline(white, branch_gore, LINE_WIDTH)
	# @AI:VAR seam lane boundary G -> S_d shared by both strips after the gore tip
	var seam := _segment_column(surface.trunk, n_t, surface.gore_row, surface.rows)
	MeshRibbon.draw_solid_polyline(white, seam, LINE_WIDTH)


# @AI:FN <=_paint_markings ; copy an auto/override boundary spec onto a strip column
static func _draw_boundary_column(ctx: MeshContext, edge: RoadEdge, slot: int, pts: PackedVector3Array, white: SurfaceBuilder, yellow: SurfaceBuilder, orange: SurfaceBuilder) -> void:
	if slot <= 0 or slot >= edge.lane_group.lanes.size() or pts.size() < 2:
		return
	var auto := ctx.auto_boundary(edge, slot)
	var color := ctx.slot_color(edge, slot, auto.y)
	var rows := MeshMarkingRules.form_rows(edge.get_marking_form(slot), 0.0, LINE_WIDTH, auto.x, color, edge.get_marking_pattern(slot), auto.z)
	for row in rows:
		var builder := _builder_for(row.color, white, yellow, orange)
		var row_pts := MeshRibbon.offset_polyline(pts, row.offset)
		if row_pts.size() < 2:
			continue
		if row.dash_len > 0.0:
			MeshRibbon.draw_dashed_polyline(builder, row_pts, row.width, row.dash_len, row.dash_period)
		else:
			MeshRibbon.draw_solid_polyline(builder, row_pts, row.width)


# @AI:FN <=_draw_boundary_column ; colour id to layer builder, AUTO defaults to white
static func _builder_for(color: int, white: SurfaceBuilder, yellow: SurfaceBuilder, orange: SurfaceBuilder) -> SurfaceBuilder:
	if color == RoadEdge.MarkingColor.YELLOW:
		return yellow
	if color == RoadEdge.MarkingColor.ORANGE:
		return orange
	return white


# @AI:FN <=_paint_markings ; gore guide stripes clipped to the wedge when wide enough
static func _paint_gore_lines(p: RampPlan, surface: RampSurface, white: SurfaceBuilder) -> void:
	if surface.gore_row < 1 or surface.gore_width_max < p.gore_min_width:
		return
	if surface.gore_polygon.size() < 3:
		return
	var pitch := maxf(p.gore_line_pitch, 0.2)
	var width := clampf(p.gore_line_width, 0.05, 0.6)
	var n_t := p.trunk_lane_count
	var a_pts := PackedVector3Array()
	var b_pts := PackedVector3Array()
	for i in range(surface.gore_row + 1):
		a_pts.append(surface.trunk[i][n_t])
		b_pts.append(surface.branch[i][0])
	if a_pts.size() < 2:
		return
	var origin := (a_pts[0] + b_pts[0]) * 0.5
	origin.y = 0.0
	var tip := p.gore_tip
	tip.y = 0.0
	var axis := RoadGeometry.flat_normalized(tip - origin)
	if axis.length() < RoadGeometry.EPS:
		return
	var length_axis := _flat_dist(tip, origin)
	if length_axis < pitch * 0.75:
		return
	var u := pitch * 0.5
	while u < length_axis - pitch * 0.2:
		var slant := minf(pitch * 0.6, length_axis - u)
		var pa := _point_at_axis(a_pts, origin, axis, u)
		var pb := _point_at_axis(b_pts, origin, axis, u + slant)
		if RampPlan._finite3(pa) and RampPlan._finite3(pb):
			var dir := pb - pa
			dir.y = 0.0
			var run := dir.length()
			if run > width * 1.5:
				var unit := dir / run
				var start := pa + unit * (width * 0.5)
				var end := pb - unit * (width * 0.5)
				var mid := (pa + pb) * 0.5
				if Geometry2D.is_point_in_polygon(Vector2(mid.x, mid.z), surface.gore_polygon):
					MeshRibbon.marking_quad(white, start, end, width)
		u += pitch


# @AI:FN <=_paint_gore_lines ; boundary point at a given axis projection, linear between rows
static func _point_at_axis(pts: PackedVector3Array, origin: Vector3, axis: Vector3, target: float) -> Vector3:
	var prev := pts[0]
	var prev_u := _axis_coord(prev, origin, axis)
	for i in range(1, pts.size()):
		var cur := pts[i]
		var cur_u := _axis_coord(cur, origin, axis)
		if (prev_u <= target and target <= cur_u) or (cur_u <= target and target <= prev_u):
			var denom := cur_u - prev_u
			var t := 0.0 if absf(denom) < RoadGeometry.EPS else clampf((target - prev_u) / denom, 0.0, 1.0)
			return prev.lerp(cur, t)
		prev = cur
		prev_u = cur_u
	return Vector3.INF


# @AI:FN <=_point_at_axis ; flat projection of a point on the gore axis
static func _axis_coord(p: Vector3, origin: Vector3, axis: Vector3) -> float:
	var d := Vector3(p.x - origin.x, 0.0, p.z - origin.z)
	return d.dot(axis)


# @AI:FN <=_paint_markings ; extract one column of the row grid
static func _column_points(rows_grid: Array[PackedVector3Array], col: int) -> PackedVector3Array:
	var pts := PackedVector3Array()
	for row in rows_grid:
		pts.append(row[col])
	return pts


# @AI:FN <=_paint_markings ; extract rows first_row .. last_row of one column
static func _segment_column(rows_grid: Array[PackedVector3Array], col: int, first_row: int, last_row: int) -> PackedVector3Array:
	var pts := PackedVector3Array()
	for i in range(first_row, last_row + 1):
		pts.append(rows_grid[i][col])
	return pts


# @AI:FN <=_paint_markings ; shift a boundary column toward the strip interior by inset
static func _inset_column(rows_grid: Array[PackedVector3Array], col: int, toward_col: int, inset: float) -> PackedVector3Array:
	var pts := PackedVector3Array()
	for row in rows_grid:
		var p := row[col]
		var toward := _flat_dir(row[toward_col] - p)
		pts.append(p + toward * inset)
	return pts


# @AI:FN <=_loft_outer_sidewalk ; flat XZ distance
static func _flat_dist(a: Vector3, b: Vector3) -> float:
	return Vector2(a.x - b.x, a.z - b.z).length()


# @AI:FN <=_loft_outer_sidewalk ; flat unit direction in XZ
static func _flat_dir(v: Vector3) -> Vector3:
	var flat := Vector3(v.x, 0.0, v.z)
	var length := flat.length()
	if length < RoadGeometry.EPS:
		return Vector3.ZERO
	return flat / length
