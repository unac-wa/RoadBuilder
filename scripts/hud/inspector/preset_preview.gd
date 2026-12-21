class_name PresetPreview
extends Control

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=preset_preview|extends=Control|deps=road_preset.gd,lane.gd|callers=presets_panel.gd|risk=2
#@ai:tags=hud,preset,preview,thumbnail,draw,lane,arrow,marking
# @AI:INVARIANT lane row 0 is the rightmost lane: paint runs right to left like the mesh
# @AI:INVARIANT forward true draws an up arrow, forward false draws a down arrow
# @AI:HAZARD lane_group rows are untrusted: every field type-checked, fallback is 4 motor lanes
# @AI:SYNC presets_panel.gd:CardView
# @AI:WHY custom draw: a generated texture would rebuild on every card resize and theme scale

# @AI:VAR design metrics: 181x98 sample thumbnail scaled to the control rect
const DESIGN_WIDTH := 181.0
const DESIGN_HEIGHT := 98.0
const LANE_PX := 22.0
const SIDEWALK_PAD := 9.0
const DEFAULT_LANE_WIDTH := 3.5
const ARROW_HALF := 11.0
const ARROW_HEAD := 5.0
const ARROW_HEAD_Y := 4.5
const DASH_LENGTH := 9.0
const DASH_GAP := 7.0
const TREE_RADIUS := 7.0

# @AI:VAR palette: sample image colours
const COLOR_VERGE := Color("#405348")
const COLOR_SIDEWALK := Color("#8c9396")
const COLOR_ROAD := Color("#363d46")
const COLOR_BUS := Color("#874d41")
const COLOR_MEDIAN_GREEN := Color("#4b7350")
const COLOR_MEDIAN_RAIL := Color("#6b747c")
const COLOR_LINE := Color("#c9d0d8")
const COLOR_YELLOW := Color("#edc156")
const COLOR_TREE_DARK := Color("#22372f")
const COLOR_TREE := Color("#689569")
const COLOR_TREE_LIGHT := Color("#86ac68")

# @AI:VAR parsed lanes: rightmost first, one entry per lane row
var _lane_widths := PackedFloat32Array()
var _lane_kinds := PackedInt32Array()
var _lane_forward := PackedByteArray()

# @AI:VAR sidewalk flags: a zero sidewalk width skips the grey band on that side
var _has_left_sidewalk := true
var _has_right_sidewalk := true


# @AI:BLOCK tags=preview.parse,preset.row
# @AI:FN <=HudPresetsPanel.CardView ; decode one road preset into packed lane arrays
func set_preset(preset: RoadPreset) -> void:
	_parse_preset(preset)
	queue_redraw()


# @AI:FN <=set_preset ; defensive read of lane_group, missing rows fall back to 4 motor lanes
func _parse_preset(preset: RoadPreset) -> void:
	_lane_widths.clear()
	_lane_kinds.clear()
	_lane_forward.clear()
	_has_left_sidewalk = true
	_has_right_sidewalk = true
	if preset == null:
		_fill_default_lanes()
		return
	_has_left_sidewalk = preset.sidewalk_left > 0.0
	_has_right_sidewalk = preset.sidewalk_right > 0.0
	var group: Variant = preset.lane_group
	if not group is Dictionary:
		_fill_default_lanes()
		return
	var rows: Variant = (group as Dictionary).get("lanes", [])
	if not rows is Array:
		_fill_default_lanes()
		return
	for row in rows:
		if not row is Dictionary:
			continue
		var data := row as Dictionary
		var raw_width: Variant = data.get("width", DEFAULT_LANE_WIDTH)
		var lane_width := DEFAULT_LANE_WIDTH
		if raw_width is float or raw_width is int:
			lane_width = clampf(float(raw_width), 0.2, 20.0)
		var raw_kind: Variant = data.get("kind", Lane.Kind.MOTOR)
		var lane_kind := Lane.Kind.MOTOR
		if raw_kind is int or raw_kind is float:
			lane_kind = Lane.clamp_kind(int(raw_kind))
		var raw_forward: Variant = data.get("forward", true)
		var is_forward := bool(raw_forward) if raw_forward is bool else true
		_lane_widths.append(lane_width)
		_lane_kinds.append(lane_kind)
		_lane_forward.append(1 if is_forward else 0)
	if _lane_widths.is_empty():
		_fill_default_lanes()


# @AI:FN <=_parse_preset ; sample default: 4 motor lanes, right two up, left two down
func _fill_default_lanes() -> void:
	_lane_widths = PackedFloat32Array([DEFAULT_LANE_WIDTH, DEFAULT_LANE_WIDTH, DEFAULT_LANE_WIDTH, DEFAULT_LANE_WIDTH])
	_lane_kinds = PackedInt32Array([Lane.Kind.MOTOR, Lane.Kind.MOTOR, Lane.Kind.MOTOR, Lane.Kind.MOTOR])
	_lane_forward = PackedByteArray([1, 1, 0, 0])


# @AI:BLOCK tags=preview.draw,verge,sidewalk,marking,arrow
# @AI:FN engine draw ; paint verge, sidewalk, road, lane markings and arrows
func _draw() -> void:
	if _lane_widths.is_empty():
		return
	var width := maxf(size.x, 1.0)
	var height := maxf(size.y, 1.0)
	var scale_x := width / DESIGN_WIDTH
	var unit := minf(scale_x, height / DESIGN_HEIGHT)
	var total := 0.0
	for lane_width in _lane_widths:
		total += lane_width
	if total <= 0.001:
		return
	var pad := SIDEWALK_PAD * scale_x
	var left_pad := pad if _has_left_sidewalk else 0.0
	var right_pad := pad if _has_right_sidewalk else 0.0
	var px_per_m := LANE_PX * scale_x / DEFAULT_LANE_WIDTH
	var span := total * px_per_m
	var max_span := width * 0.86 - left_pad - right_pad
	if max_span > 0.0 and span > max_span:
		px_per_m = max_span / total
		span = total * px_per_m
	var road_left := (width - span) * 0.5
	var road_right := road_left + span
	draw_rect(Rect2(0.0, 0.0, width, height), COLOR_VERGE)
	if left_pad > 0.0 or right_pad > 0.0:
		draw_rect(Rect2(road_left - left_pad, 0.0, span + left_pad + right_pad, height), COLOR_SIDEWALK)
	_draw_trees(road_left - left_pad, width - road_right - right_pad, height, unit)
	draw_rect(Rect2(road_left, 0.0, span, height), COLOR_ROAD)
	var rects := _lane_rects(road_right, px_per_m, height)
	for i in rects.size():
		var fill := _lane_fill(_lane_kinds[i])
		if fill.a > 0.0:
			draw_rect(rects[i], fill)
	var solid_width := maxf(1.2, 1.4 * unit)
	draw_line(Vector2(road_left, 0.0), Vector2(road_left, height), COLOR_LINE, solid_width)
	draw_line(Vector2(road_right, 0.0), Vector2(road_right, height), COLOR_LINE, solid_width)
	_draw_lane_markings(rects, height, unit)
	_draw_arrows(rects, height, unit)


# @AI:FN <=_draw ; lane rects, index 0 sits on the right edge and index n-1 on the left
func _lane_rects(road_right: float, px_per_m: float, height: float) -> Array[Rect2]:
	var rects: Array[Rect2] = []
	rects.resize(_lane_widths.size())
	var cursor := road_right
	for i in _lane_widths.size():
		var lane_px := _lane_widths[i] * px_per_m
		rects[i] = Rect2(cursor - lane_px, 0.0, lane_px, height)
		cursor -= lane_px
	return rects


# @AI:FN <=_draw ; bus and median lane fills, transparent for plain motor lanes
func _lane_fill(kind: int) -> Color:
	match kind:
		Lane.Kind.BUS:
			return COLOR_BUS
		Lane.Kind.MEDIAN_GREEN:
			return COLOR_MEDIAN_GREEN
		Lane.Kind.MEDIAN_RAIL:
			return COLOR_MEDIAN_RAIL
	return Color(0.0, 0.0, 0.0, 0.0)


# @AI:FN <=_draw ; yellow median edges, double yellow for opposing lanes, white dash for same flow
func _draw_lane_markings(rects: Array[Rect2], height: float, unit: float) -> void:
	var solid_width := maxf(1.2, 1.4 * unit)
	for i in rects.size():
		if not Lane.is_median(_lane_kinds[i]):
			continue
		var median := rects[i]
		draw_line(Vector2(median.position.x, 0.0), Vector2(median.position.x, height), COLOR_YELLOW, solid_width)
		draw_line(Vector2(median.end.x, 0.0), Vector2(median.end.x, height), COLOR_YELLOW, solid_width)
	for i in range(rects.size() - 1):
		if Lane.is_median(_lane_kinds[i]) or Lane.is_median(_lane_kinds[i + 1]):
			continue
		var x := rects[i].position.x
		if _lane_forward[i] != _lane_forward[i + 1]:
			_draw_double_yellow(x, height, unit)
		else:
			_draw_white_dash(x, height, unit)


# @AI:FN <=_draw_lane_markings ; opposing flow boundary: two thin yellow lines
func _draw_double_yellow(x: float, height: float, unit: float) -> void:
	var offset := 1.6 * unit
	var stroke := maxf(1.0, 1.1 * unit)
	draw_line(Vector2(x - offset, 0.0), Vector2(x - offset, height), COLOR_YELLOW, stroke)
	draw_line(Vector2(x + offset, 0.0), Vector2(x + offset, height), COLOR_YELLOW, stroke)


# @AI:FN <=_draw_lane_markings ; same flow boundary: white dashed line
func _draw_white_dash(x: float, height: float, unit: float) -> void:
	var dash := DASH_LENGTH * unit
	var gap := DASH_GAP * unit
	var stroke := maxf(1.0, 1.2 * unit)
	var y := 0.0
	while y < height:
		var y_end := minf(y + dash, height)
		draw_line(Vector2(x, y), Vector2(x, y_end), COLOR_LINE, stroke)
		y += dash + gap


# @AI:FN <=_draw ; one direction arrow per travel lane, medians skipped
func _draw_arrows(rects: Array[Rect2], height: float, unit: float) -> void:
	var stroke := maxf(1.6, 2.2 * unit)
	for i in rects.size():
		if Lane.is_median(_lane_kinds[i]):
			continue
		var rect := rects[i]
		var center_x := rect.get_center().x
		var center_y := height * 0.5
		var reach := minf(ARROW_HALF * unit, height * 0.24)
		var head_x := minf(ARROW_HEAD * unit, rect.size.x * 0.28)
		var head_y := reach * 0.42
		var dir := -1.0 if _lane_forward[i] != 0 else 1.0
		var tip := Vector2(center_x, center_y + dir * reach)
		var tail := Vector2(center_x, center_y - dir * reach)
		draw_line(tail, tip, COLOR_LINE, stroke, true)
		draw_line(tip, Vector2(center_x - head_x, tip.y - dir * head_y), COLOR_LINE, stroke, true)
		draw_line(tip, Vector2(center_x + head_x, tip.y - dir * head_y), COLOR_LINE, stroke, true)


# @AI:FN <=_draw ; three sample trees per verge, skipped when the green margin is too narrow
func _draw_trees(left_green: float, right_green: float, height: float, unit: float) -> void:
	var ys := PackedFloat32Array([height * 0.12, height * 0.5, height * 0.88])
	_draw_tree_column(left_green * 0.5, left_green, ys, unit)
	_draw_tree_column(size.x - right_green * 0.5, right_green, ys, unit)


# @AI:FN <=_draw_trees ; shadow, crown and highlight circles of one tree column
func _draw_tree_column(center_x: float, margin: float, ys: PackedFloat32Array, unit: float) -> void:
	var radius := minf(TREE_RADIUS * unit, (margin - 4.0) * 0.5)
	if radius < 2.5:
		return
	for center_y in ys:
		draw_circle(Vector2(center_x + 2.0 * unit, center_y + 3.0 * unit), radius, COLOR_TREE_DARK)
		draw_circle(Vector2(center_x, center_y), radius, COLOR_TREE)
		draw_circle(Vector2(center_x - 2.0 * unit, center_y - 3.0 * unit), radius * 0.67, COLOR_TREE_LIGHT)
