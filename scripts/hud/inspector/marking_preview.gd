class_name MarkingPreview
extends Control

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=marking_preview|extends=Control|deps=hud_chrome_style.gd,marking_catalog.gd,road_edge.gd,lane.gd|callers=markings_panel.gd|risk=3
#@ai:tags=hud,marking,preview,draw,slot,form,hover,pick
# @AI:INVARIANT slot id == RoadEdge slot id; interior slot i sits between lane i-1 and lane i
# @AI:INVARIANT drawing only: pointer hover, click and double click leave through signals, the panel owns bus traffic
# @AI:WHY custom draw: real form/pattern/colour strokes per slot beat a static picture

signal slot_picked(slot: int)  # @AI:SIG emit=_on_gui_input ; connect=markings_panel.gd:_on_preview_picked
signal hover_changed(slot: int)  # @AI:SIG emit=_update_pointer,_drop_pointer_hover ; connect=markings_panel.gd:_on_preview_hover
signal form_cycle_requested(slot: int)  # @AI:SIG emit=_on_gui_input ; connect=markings_panel.gd:_on_preview_cycle_form

# @AI:VAR geometry: 1920x1080 design units, road strip between two sidewalk bands
const DEFAULT_LANES := 4
const SIDEWALK_RATIO := 0.065
const SIDEWALK_MIN := 16.0
const SIDEWALK_MAX := 24.0
const LANE_INSET := 6.0
const BG_RADIUS := 12
const HIT_RADIUS := 13.0
const BAND_PRIORITY_RADIUS := 6.0

# @AI:VAR stroke metrics: strand spacing, widths and dash scale in preview pixels
const STRAND_OFFSET := 3.0
const LINE_WIDTH_PX := 2.5
const SELECT_LINE_WIDTH_PX := 4.0
const DASH_PX_PER_M := 3.5
const MIN_DASH_PX := 3.0
const STOP_BAND_TOP := 30.0
const STOP_BAND_HEIGHT := 7.0
const CROSSWALK_BAND_HEIGHT := 16.0

# @AI:VAR palette: road surface, sidewalk, paint colours and the orange selection
const BG_COLOR := Color("#313841")
const SIDEWALK_COLOR := Color("#58616a")
const MEDIAN_FILL := Color("#454e58")
const ARROW_COLOR := Color("#c0c7d1")
const WHITE_PAINT := Color("#e9edf2")
const YELLOW_PAINT := Color("#f1c25e")
const ORANGE_PAINT := Color("#ff7a45")
const SELECT_COLOR := Color("#ff913a")
const SELECT_BAND := Color(1.0, 0.57, 0.23, 0.27)
const HOVER_BAND := Color(1.0, 0.57, 0.23, 0.14)
const DOT_INNER := Color("#f4f6f9")

# @AI:VAR cached chrome: rounded road surface and both sidewalk bands
static var _bg_style: StyleBoxFlat
static var _side_left_style: StyleBoxFlat
static var _side_right_style: StyleBoxFlat

# @AI:VAR mirrored edge data: lanes, marking dictionaries, paintable slots and lane count
var _lanes: Array[Lane] = []
var _forms: Dictionary = {}
var _patterns: Dictionary = {}
var _colors: Dictionary = {}
var _slots: PackedInt32Array = []
var _lane_count := 0

# @AI:VAR pointer state: selected edit slot, external highlight slot, last hovered pointer slot
var _selected_slot := 0
var _highlight_slot := 0
var _pointer_slot := 0


# @AI:WHY record: one drawable slot resolved to screen geometry and style values
class Stroke extends RefCounted:
	var slot := 0
	var form := 0
	var pattern := 0
	var color := 0
	var x := 0.0
	var rect := Rect2()
	var horizontal := false


# @AI:WHY inner glyph: form tile mini stroke shares the form/pattern/colour rules of the preview
class Glyph extends Control:
	const PX_PER_M := 5.0
	const MIN_DASH := 3.0
	const LINE_WIDTH := 3.0
	const STRAND_GAP := 4.0

	var _form := 0
	var _pattern := 0
	var _color := Color("#e9edf2")
	var _highlight := false

	func _ready() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	# @AI:FN <=markings_panel.gd:_sync_form_tiles ; form tile style input
	func set_glyph(form: int, pattern: int, color: Color, highlight: bool) -> void:
		_form = form
		_pattern = pattern
		_color = color
		_highlight = highlight
		queue_redraw()

	func _draw() -> void:
		var w := size.x
		var h := size.y
		if w <= 8.0 or h <= 8.0 or _form == RoadEdge.MarkingForm.NONE:
			return
		var color := HudChromeStyle.COLOR_ACCENT if _highlight else _color
		var x0 := 4.0
		var x1 := w - 4.0
		var cy := h * 0.5
		var pattern := _pattern
		if pattern == RoadEdge.MarkingPattern.AUTO:
			pattern = RoadEdge.MarkingPattern.SINGLE
		if pattern == RoadEdge.MarkingPattern.DOUBLE:
			_draw_strand(x0, x1, cy - STRAND_GAP, color, _form)
			_draw_strand(x0, x1, cy + STRAND_GAP, color, _form)
		elif pattern == RoadEdge.MarkingPattern.MIXED:
			_draw_strand(x0, x1, cy - STRAND_GAP, color, RoadEdge.MarkingForm.SOLID)
			var dash_form := _form
			if MarkingCatalog.dash_shape(_form).x <= 0.0:
				dash_form = RoadEdge.MarkingForm.DASH_4_6
			_draw_strand(x0, x1, cy + STRAND_GAP, color, dash_form)
		else:
			_draw_strand(x0, x1, cy, color, _form)

	# @AI:FN <=_draw ; one horizontal strand, AUTO splits into solid then dashed
	func _draw_strand(x0: float, x1: float, y: float, color: Color, form: int) -> void:
		if form == RoadEdge.MarkingForm.NONE:
			return
		if form == RoadEdge.MarkingForm.AUTO:
			var mid := (x0 + x1) * 0.5
			draw_line(Vector2(x0, y), Vector2(mid, y), color, LINE_WIDTH, true)
			_draw_dashed(x0, x1, y, color, MarkingCatalog.dash_shape(RoadEdge.MarkingForm.DASH_4_6), mid)
			return
		var shape := MarkingCatalog.dash_shape(form)
		if shape.x <= 0.0:
			draw_line(Vector2(x0, y), Vector2(x1, y), color, LINE_WIDTH, true)
			return
		_draw_dashed(x0, x1, y, color, shape, x0)

	# @AI:FN <=_draw_strand ; dash cycle in pixels from the metre shape
	func _draw_dashed(x0: float, x1: float, y: float, color: Color, shape: Vector2, start: float) -> void:
		var seg := maxf(shape.x * PX_PER_M, MIN_DASH)
		var gap := maxf(shape.y * PX_PER_M, MIN_DASH)
		var x := start
		while x < x1:
			var end := minf(x + seg, x1)
			draw_line(Vector2(x, y), Vector2(end, y), color, LINE_WIDTH, true)
			x += seg + gap


# @AI:FN <=scene ready ; pointer tracking hooks
func _ready() -> void:
	mouse_filter = Control.MOUSE_FILTER_STOP
	mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	mouse_exited.connect(_on_mouse_exited)
	resized.connect(queue_redraw)


# @AI:FN <=markings_panel.gd:_sync_ui ; adopt the mirrored edge state and repaint
func set_state(lanes: Array[Lane], forms: Dictionary, patterns: Dictionary, colors: Dictionary, slots: PackedInt32Array, lane_count: int) -> void:
	_lanes.clear()
	for lane in lanes:
		_lanes.append(lane)
	_forms = forms
	_patterns = patterns
	_colors = colors
	_slots = slots
	_lane_count = lane_count
	queue_redraw()


# @AI:FN <=markings_panel.gd:_on_preview_picked, highlight_row ; selected slot marker without emitting
func set_selected(slot: int) -> void:
	if _selected_slot == slot:
		return
	_selected_slot = slot
	queue_redraw()


# @AI:FN <=markings_panel.gd:_on_preview_hover, highlight_row ; hover highlight without emitting
func set_highlight(slot: int) -> void:
	if _highlight_slot == slot:
		return
	_highlight_slot = slot
	queue_redraw()


# @AI:FN <=markings_panel.gd:_sync_ui ; resolve AUTO like the mesh: x=form y=colour z=pattern
# @AI:WHY single source: MarkingCatalog.auto_boundary is the mesh rule, preview and params never drift
func resolved_spec(slot: int) -> Vector3i:
	var form := clampi(int(_forms.get(slot, RoadEdge.MarkingForm.AUTO)), 0, RoadEdge.MARKING_FORM_COUNT - 1)
	var pattern := clampi(int(_patterns.get(slot, RoadEdge.MarkingPattern.AUTO)), 0, RoadEdge.MARKING_PATTERN_COUNT - 1)
	var color := clampi(int(_colors.get(slot, RoadEdge.MarkingColor.AUTO)), 0, RoadEdge.MARKING_COLOR_COUNT - 1)
	var spec := _auto_spec(slot)
	var resolved_form := spec.x if form == RoadEdge.MarkingForm.AUTO else form
	var resolved_color := spec.y if color == RoadEdge.MarkingColor.AUTO else color
	var resolved_pattern := spec.z if pattern == RoadEdge.MarkingPattern.AUTO else pattern
	if resolved_pattern == RoadEdge.MarkingPattern.AUTO:
		resolved_pattern = RoadEdge.MarkingPattern.SINGLE
	return Vector3i(resolved_form, resolved_color, resolved_pattern)


# @AI:FN <=resolved_spec ; mirrors old marking_page.gd:auto_marking_spec
# @AI:INVARIANT interior slots are the right-lane index 1..n-1, negatives are group/curb/stop/crosswalk
func _auto_spec(slot: int) -> Vector3i:
	var lanes := _display_lanes()
	if slot >= 1 and slot < lanes.size():
		return MarkingCatalog.auto_boundary(lanes, slot)
	if slot == RoadEdge.SLOT_CROSSWALK_A or slot == RoadEdge.SLOT_CROSSWALK_B:
		return Vector3i(RoadEdge.MarkingForm.AUTO, RoadEdge.MarkingColor.WHITE, RoadEdge.MarkingPattern.SINGLE)
	return Vector3i(RoadEdge.MarkingForm.SOLID, RoadEdge.MarkingColor.WHITE, RoadEdge.MarkingPattern.SINGLE)


# @AI:FN <=_auto_spec, _lane_edges, _draw_lanes ; real lanes when aligned, otherwise equal fallback lanes
func _display_lanes() -> Array[Lane]:
	if not _lanes.is_empty() and (_lane_count <= 0 or _lanes.size() == _lane_count):
		return _lanes
	var count := _lane_count if _lane_count > 0 else DEFAULT_LANES
	var result: Array[Lane] = []
	for i in count:
		result.append(Lane.new(Lane.DEFAULT_WIDTH, Lane.Kind.MOTOR, i >= count / 2))
	return result


# @AI:FN <=markings_panel.gd:_sync_form_tiles ; paint colour per MarkingColor id
static func paint_color(color_id: int) -> Color:
	match color_id:
		RoadEdge.MarkingColor.YELLOW:
			return YELLOW_PAINT
		RoadEdge.MarkingColor.ORANGE:
			return ORANGE_PAINT
	return WHITE_PAINT


# @AI:BLOCK tags=preview.layout,preview.draw,lane.geometry
# @AI:FN <=_build_layout, _draw_lanes ; lane edge x positions inside the road strip
func _lane_edges(w: float, side: float) -> PackedFloat32Array:
	var lane_left := side + LANE_INSET
	var lane_right := w - side - LANE_INSET
	var edges := PackedFloat32Array()
	if lane_right <= lane_left:
		return edges
	var lanes := _display_lanes()
	var total := 0.0
	for lane in lanes:
		total += maxf(lane.width, 0.05)
	if total <= 0.0:
		return edges
	edges.resize(lanes.size() + 1)
	edges[0] = lane_left
	for i in lanes.size():
		edges[i + 1] = edges[i] + maxf(lanes[i].width, 0.05) / total * (lane_right - lane_left)
	return edges


# @AI:FN <=_draw, _slot_at ; one drawable stroke per paintable slot
# @AI:INVARIANT stroke order matches _slots(): boundaries, group edges, curb lines, stop line, crosswalks
func _build_layout() -> Array[Stroke]:
	var strokes: Array[Stroke] = []
	var w := size.x
	var h := size.y
	if w <= 0.0 or h <= 0.0:
		return strokes
	var side := _sidewalk_width(w)
	var road_left := side
	var road_right := w - side
	var edges := _lane_edges(w, side)
	if edges.size() >= 2:
		for i in range(1, edges.size() - 1):
			if _slots.has(i):
				strokes.append(_line_stroke(i, edges[i]))
		if _slots.has(RoadEdge.SLOT_LANE_LEFT):
			strokes.append(_line_stroke(RoadEdge.SLOT_LANE_LEFT, edges[0]))
		if _slots.has(RoadEdge.SLOT_LANE_RIGHT):
			strokes.append(_line_stroke(RoadEdge.SLOT_LANE_RIGHT, edges[edges.size() - 1]))
		if _slots.has(RoadEdge.SLOT_STOP_LINE):
			var span := edges[edges.size() - 1] - edges[0]
			strokes.append(_band_stroke(RoadEdge.SLOT_STOP_LINE, Rect2(edges[0], h - STOP_BAND_TOP, span, STOP_BAND_HEIGHT)))
	if _slots.has(RoadEdge.SLOT_CURB_LEFT):
		strokes.append(_line_stroke(RoadEdge.SLOT_CURB_LEFT, road_left + 1.5))
	if _slots.has(RoadEdge.SLOT_CURB_RIGHT):
		strokes.append(_line_stroke(RoadEdge.SLOT_CURB_RIGHT, road_right - 1.5))
	if _slots.has(RoadEdge.SLOT_CROSSWALK_A):
		strokes.append(_band_stroke(RoadEdge.SLOT_CROSSWALK_A, Rect2(road_left, 0.0, road_right - road_left, CROSSWALK_BAND_HEIGHT)))
	if _slots.has(RoadEdge.SLOT_CROSSWALK_B):
		strokes.append(_band_stroke(RoadEdge.SLOT_CROSSWALK_B, Rect2(road_left, h - CROSSWALK_BAND_HEIGHT, road_right - road_left, CROSSWALK_BAND_HEIGHT)))
	return strokes


# @AI:FN <=_build_layout ; vertical line stroke with resolved form, colour and pattern
func _line_stroke(slot: int, x: float) -> Stroke:
	var spec := resolved_spec(slot)
	var stroke := Stroke.new()
	stroke.slot = slot
	stroke.form = spec.x
	stroke.color = spec.y
	stroke.pattern = spec.z
	stroke.x = x
	return stroke


# @AI:FN <=_build_layout ; horizontal band stroke: stop line or crosswalk
func _band_stroke(slot: int, rect: Rect2) -> Stroke:
	var spec := resolved_spec(slot)
	var stroke := Stroke.new()
	stroke.slot = slot
	stroke.form = spec.x
	stroke.color = spec.y
	stroke.pattern = spec.z
	stroke.rect = rect
	stroke.horizontal = true
	return stroke


# @AI:FN <=_build_layout, _draw ; sidewalk band width clamped to the sample ratio
func _sidewalk_width(w: float) -> float:
	return clampf(w * SIDEWALK_RATIO, SIDEWALK_MIN, SIDEWALK_MAX)


# @AI:FN <=_draw ; median fill and travel direction arrows
func _draw_lanes(w: float, h: float, side: float) -> void:
	var edges := _lane_edges(w, side)
	if edges.size() < 2:
		return
	var lanes := _display_lanes()
	for i in lanes.size():
		var x0 := edges[i]
		var x1 := edges[i + 1]
		if Lane.is_median(lanes[i].kind):
			draw_rect(Rect2(x0, 0.0, x1 - x0, h), MEDIAN_FILL, true)
			continue
		if x1 - x0 < 22.0:
			continue
		_draw_arrow((x0 + x1) * 0.5, h * 0.5, lanes[i].forward)


# @AI:FN <=_draw_lanes ; up arrow for forward lanes, down arrow for backward lanes
func _draw_arrow(cx: float, cy: float, forward: bool) -> void:
	var dir := -1.0 if forward else 1.0
	var tip := cy + dir * 11.0
	var tail := cy - dir * 11.0
	draw_line(Vector2(cx, tail), Vector2(cx, tip), ARROW_COLOR, 3.0, true)
	draw_line(Vector2(cx, tip), Vector2(cx - 8.0, tip - dir * 9.0), ARROW_COLOR, 3.0, true)
	draw_line(Vector2(cx, tip), Vector2(cx + 8.0, tip - dir * 9.0), ARROW_COLOR, 3.0, true)


# @AI:FN <=resize, set_state, set_selected, set_highlight ; full preview repaint
func _draw() -> void:
	var w := size.x
	var h := size.y
	if w <= 0.0 or h <= 0.0:
		return
	var side := _sidewalk_width(w)
	draw_style_box(_bg_box(), Rect2(0.0, 0.0, w, h))
	draw_style_box(_side_box(true), Rect2(0.0, 0.0, side, h))
	draw_style_box(_side_box(false), Rect2(w - side, 0.0, side, h))
	_draw_lanes(w, h, side)
	var strokes := _build_layout()
	# @AI:WHY bands first: highlight sits under every paint stroke so lines stay readable
	for stroke in strokes:
		if stroke.slot == _selected_slot:
			_draw_band_highlight(stroke, SELECT_BAND, 20.0, 7.0)
		elif stroke.slot == _highlight_slot:
			_draw_band_highlight(stroke, HOVER_BAND, 14.0, 5.0)
	for stroke in strokes:
		if stroke.slot != _selected_slot:
			_draw_stroke(stroke, false)
	for stroke in strokes:
		if stroke.slot == _selected_slot:
			_draw_stroke(stroke, true)


# @AI:FN <=_draw ; selected / hovered translucent band behind one stroke
func _draw_band_highlight(stroke: Stroke, color: Color, line_width: float, pad: float) -> void:
	if stroke.horizontal:
		draw_rect(stroke.rect.grow(pad), color, true)
	else:
		draw_rect(Rect2(stroke.x - line_width * 0.5, 0.0, line_width, size.y), color, true)


# @AI:FN <=_draw ; one slot stroke, selected paints orange with a centre dot
func _draw_stroke(stroke: Stroke, selected: bool) -> void:
	var color := SELECT_COLOR if selected else paint_color(stroke.color)
	var width := SELECT_LINE_WIDTH_PX if selected else LINE_WIDTH_PX
	if stroke.horizontal:
		_draw_band(stroke, color)
	else:
		_draw_vertical(stroke.x, stroke.form, stroke.pattern, color, width)
	if selected:
		_draw_dot(_stroke_center(stroke))


# @AI:FN <=_draw_stroke ; one vertical slot: single, double or mixed strands
func _draw_vertical(x: float, form: int, pattern: int, color: Color, width: float) -> void:
	if form == RoadEdge.MarkingForm.NONE:
		return
	var h := size.y
	var resolved_pattern := pattern
	if resolved_pattern == RoadEdge.MarkingPattern.AUTO:
		resolved_pattern = RoadEdge.MarkingPattern.SINGLE
	match resolved_pattern:
		RoadEdge.MarkingPattern.DOUBLE:
			_draw_strand(x - STRAND_OFFSET, form, color, width, 0.0, h)
			_draw_strand(x + STRAND_OFFSET, form, color, width, 0.0, h)
		RoadEdge.MarkingPattern.MIXED:
			# @AI:WHY mesh parity: MIXED paints the left strand solid and the right strand dashed
			_draw_strand(x - STRAND_OFFSET, RoadEdge.MarkingForm.SOLID, color, width, 0.0, h)
			var dash_form := form
			if MarkingCatalog.dash_shape(form).x <= 0.0:
				dash_form = RoadEdge.MarkingForm.DASH_4_6
			_draw_strand(x + STRAND_OFFSET, dash_form, color, width, 0.0, h)
		_:
			_draw_strand(x, form, color, width, 0.0, h)


# @AI:FN <=_draw_vertical ; one vertical strand, solid or dashed per MarkingCatalog.dash_shape
func _draw_strand(x: float, form: int, color: Color, width: float, y0: float, y1: float) -> void:
	var shape := MarkingCatalog.dash_shape(form)
	if form == RoadEdge.MarkingForm.SOLID or shape.x <= 0.0:
		draw_line(Vector2(x, y0), Vector2(x, y1), color, width, true)
		return
	var seg := maxf(shape.x * DASH_PX_PER_M, MIN_DASH_PX)
	var gap := maxf(shape.y * DASH_PX_PER_M, MIN_DASH_PX)
	var y := y0
	while y < y1:
		var end := minf(y + seg, y1)
		draw_line(Vector2(x, y), Vector2(x, end), color, width, true)
		y += seg + gap


# @AI:FN <=_draw_stroke ; horizontal band: stop line bar or zebra stripes
func _draw_band(stroke: Stroke, color: Color) -> void:
	if stroke.form == RoadEdge.MarkingForm.NONE:
		return
	if stroke.slot == RoadEdge.SLOT_STOP_LINE:
		_draw_stop_line(stroke.rect, stroke.form, color)
		return
	_draw_zebra(stroke.rect, color)


# @AI:FN <=_draw_band ; stop line bar, dashed when the form carries a dash shape
func _draw_stop_line(rect: Rect2, form: int, color: Color) -> void:
	var shape := MarkingCatalog.dash_shape(form)
	if shape.x <= 0.0:
		draw_rect(rect, color, true)
		return
	var seg := maxf(shape.x * DASH_PX_PER_M, MIN_DASH_PX)
	var gap := maxf(shape.y * DASH_PX_PER_M, MIN_DASH_PX)
	var x := rect.position.x
	while x < rect.end.x:
		var end := minf(x + seg, rect.end.x)
		draw_rect(Rect2(x, rect.position.y, end - x, rect.size.y), color, true)
		x += seg + gap


# @AI:FN <=_draw_band ; crosswalk zebra stripes inside the band rect
func _draw_zebra(rect: Rect2, color: Color) -> void:
	var stripe := 4.0
	var step := 9.0
	var y := rect.position.y + 2.0
	var height := rect.size.y - 4.0
	var x := rect.position.x + 2.0
	while x + stripe <= rect.end.x - 1.0:
		draw_rect(Rect2(x, y, stripe, height), color, true)
		x += step


# @AI:FN <=_draw_stroke ; orange selection ring with a light core
func _draw_dot(center: Vector2) -> void:
	draw_circle(center, 9.0, SELECT_COLOR)
	draw_circle(center, 4.0, DOT_INNER)


# @AI:FN <=_draw_stroke ; dot anchor: mid height of a line, centre of a band
func _stroke_center(stroke: Stroke) -> Vector2:
	if stroke.horizontal:
		return stroke.rect.get_center()
	return Vector2(stroke.x, size.y * 0.5)


# @AI:FN <=_draw ; cached rounded road surface
static func _bg_box() -> StyleBoxFlat:
	if _bg_style == null:
		_bg_style = HudChromeStyle.flat_box(BG_COLOR, Color(0.0, 0.0, 0.0, 0.0), BG_RADIUS, 0)
	return _bg_style


# @AI:FN <=_draw ; cached sidewalk band, rounded on the outer side only
static func _side_box(left: bool) -> StyleBoxFlat:
	if _side_left_style == null:
		_side_left_style = HudChromeStyle.flat_box(SIDEWALK_COLOR, Color(0.0, 0.0, 0.0, 0.0), BG_RADIUS - 1, 0)
		_side_left_style.corner_radius_top_right = 0
		_side_left_style.corner_radius_bottom_right = 0
		_side_right_style = HudChromeStyle.flat_box(SIDEWALK_COLOR, Color(0.0, 0.0, 0.0, 0.0), BG_RADIUS - 1, 0)
		_side_right_style.corner_radius_top_left = 0
		_side_right_style.corner_radius_bottom_left = 0
	return _side_left_style if left else _side_right_style


# @AI:BLOCK tags=preview.pick,hover,pointer,cycle
# @AI:FN <=mouse motion, click ; pointer position -> slot hit test
func _slot_at(pos: Vector2) -> int:
	var best := 0
	var best_distance := HIT_RADIUS + 1.0
	var band_slot := 0
	for stroke in _build_layout():
		if stroke.horizontal:
			if band_slot == 0 and stroke.rect.grow(4.0).has_point(pos):
				band_slot = stroke.slot
			continue
		if pos.y < 0.0 or pos.y > size.y:
			continue
		var distance := absf(pos.x - stroke.x)
		if distance < best_distance:
			best_distance = distance
			best = stroke.slot
	# @AI:WHY vertical lines win inside the band: a precise line hit must not select the crossing band
	if best != 0 and best_distance <= BAND_PRIORITY_RADIUS:
		return best
	if band_slot != 0:
		return band_slot
	return best if best_distance <= HIT_RADIUS else 0


# @AI:FN <=pointer motion, click ; hover, left click selects a slot, double click asks the panel to cycle its form
func _gui_input(event: InputEvent) -> void:
	if event is InputEventMouseMotion:
		_update_pointer((event as InputEventMouseMotion).position)
	elif event is InputEventMouseButton:
		var button := event as InputEventMouseButton
		if button.button_index != MOUSE_BUTTON_LEFT or not button.pressed:
			return
		var slot := _slot_at(button.position)
		if slot == 0:
			return
		if button.double_click:
			# @AI:WHY no slot change: the first press of the double click already selected this slot
			form_cycle_requested.emit(slot)
			accept_event()
			return
		_pointer_slot = slot
		_selected_slot = slot
		queue_redraw()
		slot_picked.emit(slot)
		accept_event()


# @AI:FN <=_gui_input ; emit only when the pointer slot changes
func _update_pointer(pos: Vector2) -> void:
	var slot := _slot_at(pos)
	if slot == _pointer_slot:
		return
	_pointer_slot = slot
	hover_changed.emit(slot)


# @AI:FN <=mouse_exited ; deferred drop survives pointer hand-off between neighbouring lines
func _on_mouse_exited() -> void:
	call_deferred("_drop_pointer_hover")


# @AI:FN <=_on_mouse_exited ; clear hover only when the pointer really left the preview rect
func _drop_pointer_hover() -> void:
	if not is_inside_tree():
		return
	if get_global_rect().has_point(get_global_mouse_position()):
		return
	if _pointer_slot == 0:
		return
	_pointer_slot = 0
	hover_changed.emit(0)
