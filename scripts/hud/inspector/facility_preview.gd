class_name FacilityPreview
extends Control

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=facility_preview|extends=Control|deps=hud_chrome_style.gd,facility_settings.gd,prop_side_settings.gd|callers=props_panel.gd|risk=2
#@ai:tags=hud,inspector,facility,preview,pick,side,lamp,tree
# @AI:INVARIANT click only picks the placement side: no drag, no direct write to mirrored fields
# @AI:INVARIANT every pixel derives from mirrored draft fields, _draw never reads a bus
# @AI:WHY custom draw: the roadside sketch is one cheap vector scene, no texture assets needed
# @AI:WHY preload const: resolves before the global class cache registers FacilitySettings
# @AI:BLOCK tags=facility.preview,draw,marker,pick

const FacilityModel := preload("res://scripts/game/app/model/facility_settings.gd")

# @AI:VAR UI intent: left press on top band picks LEFT, bottom band RIGHT, road band BOTH
signal side_picked(side: int)  # @AI:SIG emit=_gui_input ; connect=props_panel.gd:_build_preview_group

# @AI:VAR palette: dark green roadside, asphalt band and orange accent, mirrors the sample
const COLOR_BACKDROP := Color("#283632")
const COLOR_ROAD := Color("#3a424b")
const COLOR_CURB := Color("#747b80")
const COLOR_LINE_WHITE := Color("#e9edf2")
const COLOR_LINE_YELLOW := Color("#f1c25e")
const COLOR_ACCENT := Color("#ff943f")
const COLOR_ACCENT_GLOW := Color(1.0, 0.573, 0.239, 0.19)
const COLOR_LAMP_HEAD := Color("#ffda97")
const COLOR_POLE := Color("#c1c8d1")

# @AI:VAR roadside palette: tree canopy, guardrail, platform and round sign
const COLOR_TREE_SHADOW := Color(0.06, 0.11, 0.09, 0.35)
const COLOR_TREE_TRUNK := Color("#6b5a45")
const COLOR_TREE_CANOPY := Color("#5f9a5e")
const COLOR_TREE_LIGHT := Color("#86ac68")
const COLOR_TREE_CONIFER := Color("#3f7f5e")
const COLOR_TREE_CONIFER_LIGHT := Color("#5fa07a")
const COLOR_TREE_SHRUB := Color("#7fae63")
const COLOR_TREE_SHRUB_LIGHT := Color("#9fc47d")
const COLOR_GUARDRAIL := Color("#b9c2cb")
const COLOR_GUARDRAIL_POST := Color("#7e8994")
const COLOR_PLATFORM := Color("#8c98a3")
const COLOR_SIGN_RING := Color("#f4f6f9")

# @AI:VAR layout metrics in preview pixels
const PREVIEW_HEIGHT := 150.0
const CORNER_RADIUS := 11
const SPAN_M := 40.0
const MARKER_MARGIN := 34.0
const MAX_MARKERS := 12
const MARKER_MIN_STEP := 58.0
const CURB_THICKNESS := 6.0
const ROAD_TOP_RATIO := 0.25
const ROAD_BOTTOM_RATIO := 0.77
const DIMENSION_Y := 4.0
const DIMENSION_FONT_SIZE := 12
const LAMP_SCALE := 1.9
const LAMP_POLE_MIN := 8.0
const LAMP_POLE_MAX := 24.0
const SIGN_SCALE := 1.4
const SIGN_POLE_MIN := 8.0
const SIGN_POLE_MAX := 20.0

# @AI:VAR mirrored draft: facility kind, placement side, spacing, height and alignment
var kind := FacilityModel.Kind.LAMP
var side := FacilityModel.Side.BOTH
var align := FacilityModel.Align.ALIGNED
var spacing_m := 10.0
var pole_height_m := 9.0

# @AI:VAR tree mirror: enabled flag and per-side species, NONE hides that side row
var is_enabled := true
var left_species := PropSideSettings.Species.BROADLEAF
var right_species := PropSideSettings.Species.BROADLEAF


# @AI:FN <=scene build ; clickable sketch setup, redraw on resize
func _init() -> void:
	custom_minimum_size = Vector2(0.0, PREVIEW_HEIGHT)
	mouse_filter = Control.MOUSE_FILTER_STOP
	mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	tooltip_text = "点击左侧 / 右侧 / 中间切换布置位置"


# @AI:FN <=_init ; control enters the tree and listens to its own resize
func _ready() -> void:
	resized.connect(queue_redraw)


# @AI:FN <=scene input ; left press emits the placement side under the cursor
func _gui_input(event: InputEvent) -> void:
	if not (event is InputEventMouseButton):
		return
	var button := event as InputEventMouseButton
	if button.button_index != MOUSE_BUTTON_LEFT or not button.pressed:
		return
	side_picked.emit(_side_at(button.position.y))
	accept_event()


# @AI:FN <=_gui_input ; top band = LEFT sidewalk, road band = BOTH, bottom band = RIGHT sidewalk
func _side_at(y: float) -> int:
	if y < size.y * ROAD_TOP_RATIO:
		return FacilityModel.Side.LEFT
	if y > size.y * ROAD_BOTTOM_RATIO:
		return FacilityModel.Side.RIGHT
	return FacilityModel.Side.BOTH


# @AI:FN <=props_panel.gd:_refresh_preview ; mirror one non-tree facility draft
func show_facility(settings: FacilityModel) -> void:
	kind = settings.kind
	side = settings.side
	align = settings.align
	spacing_m = settings.spacing_m
	pole_height_m = settings.pole_height_m
	queue_redraw()


# @AI:FN <=props_panel.gd:_refresh_preview ; mirror the tree draft, side derived from species
func show_tree(tree_side: int, tree_spacing_m: float, enabled: bool, left: int, right: int, tree_align: int) -> void:
	kind = FacilityModel.Kind.TREE
	side = tree_side if tree_side >= 0 else FacilityModel.Side.BOTH
	align = tree_align
	spacing_m = tree_spacing_m
	is_enabled = enabled
	left_species = left
	right_species = right
	queue_redraw()


# @AI:FN <=queue_redraw ; background, road band, curbs, lane lines, markers then dimension line
func _draw() -> void:
	if size.x <= 0.0 or size.y <= 0.0:
		return
	_round_rect(Rect2(Vector2.ZERO, size), COLOR_BACKDROP, CORNER_RADIUS)
	var road_top := roundf(size.y * ROAD_TOP_RATIO)
	var road_bottom := roundf(size.y * ROAD_BOTTOM_RATIO)
	_draw_road(size.x, road_top, road_bottom)
	var top_active := side != FacilityModel.Side.RIGHT
	var bottom_active := side != FacilityModel.Side.LEFT
	if kind == FacilityModel.Kind.TREE:
		top_active = top_active and is_enabled and left_species != PropSideSettings.Species.NONE
		bottom_active = bottom_active and is_enabled and right_species != PropSideSettings.Species.NONE
	var step_px := _marker_step(size.x)
	var top_xs := _marker_positions(size.x, step_px, false)
	var bottom_xs := _marker_positions(size.x, step_px, align == FacilityModel.Align.STAGGERED)
	if top_active:
		_draw_row(top_xs, road_top, road_bottom, true)
	if bottom_active:
		_draw_row(bottom_xs, road_top, road_bottom, false)
	if top_active:
		_draw_dimension(top_xs)
	elif bottom_active:
		_draw_dimension(bottom_xs)


# @AI:FN <=_draw ; asphalt band, gray curbs, yellow centre line and white dashed lane lines
func _draw_road(width: float, road_top: float, road_bottom: float) -> void:
	draw_rect(Rect2(0.0, road_top, width, road_bottom - road_top), COLOR_ROAD, true)
	draw_rect(Rect2(0.0, road_top - CURB_THICKNESS, width, CURB_THICKNESS), COLOR_CURB, true)
	draw_rect(Rect2(0.0, road_bottom, width, CURB_THICKNESS), COLOR_CURB, true)
	var center_y := (road_top + road_bottom) * 0.5
	draw_line(Vector2(0.0, center_y), Vector2(width, center_y), COLOR_LINE_YELLOW, 2.0)
	var band := road_bottom - road_top
	var dash_top := road_top + band * 0.24
	var dash_bottom := road_bottom - band * 0.24
	draw_dashed_line(Vector2(0.0, dash_top), Vector2(width, dash_top), COLOR_LINE_WHITE, 1.6, 14.0, true, true)
	draw_dashed_line(Vector2(0.0, dash_bottom), Vector2(width, dash_bottom), COLOR_LINE_WHITE, 1.6, 14.0, true, true)


# @AI:FN <=_draw ; spacing in metres mapped onto the preview span, clamped to a readable step
func _marker_step(width: float) -> float:
	var usable := maxf(width - MARKER_MARGIN * 2.0, 1.0)
	var step_px := spacing_m * usable / SPAN_M
	return clampf(step_px, MARKER_MIN_STEP, usable)


# @AI:FN <=_draw ; evenly spaced marker columns, staggered shifts the lower row by half a step
func _marker_positions(width: float, step_px: float, staggered: bool) -> Array[float]:
	var result: Array[float] = []
	var left := MARKER_MARGIN
	var right := maxf(width - MARKER_MARGIN, left + 1.0)
	var x := left + (step_px * 0.5 if staggered else 0.0)
	while x <= right + 0.5 and result.size() < MAX_MARKERS:
		result.append(x)
		x += step_px
	if result.size() < 2 and staggered:
		return _marker_positions(width, step_px, false)
	if result.is_empty():
		result.append(left)
	if result.size() == 1:
		result.append(right)
	return result


# @AI:FN <=_draw ; one roadside row: guardrail spans the row, other kinds repeat per marker
func _draw_row(xs: Array[float], road_top: float, road_bottom: float, is_top: bool) -> void:
	if xs.is_empty():
		return
	if kind == FacilityModel.Kind.GUARDRAIL:
		_draw_guardrail(xs, road_top, road_bottom, is_top)
		return
	for x in xs:
		match kind:
			FacilityModel.Kind.LAMP:
				_draw_lamp(x, road_top, road_bottom, is_top)
			FacilityModel.Kind.TREE:
				_draw_tree(x, road_top, road_bottom, is_top, left_species if is_top else right_species)
			FacilityModel.Kind.BUS_STOP:
				_draw_bus_stop(x, road_top, road_bottom, is_top)
			FacilityModel.Kind.SIGN:
				_draw_sign(x, road_top, road_bottom, is_top)


# @AI:FN <=_draw_row ; street lamp: glow dot, pole scaled by height, warm lamp head at the curb
func _draw_lamp(x: float, road_top: float, road_bottom: float, is_top: bool) -> void:
	var curb_edge := road_top - CURB_THICKNESS if is_top else road_bottom + CURB_THICKNESS
	var dot_y := curb_edge - 14.0 if is_top else curb_edge + 14.0
	var pole_px := clampf(pole_height_m * LAMP_SCALE, LAMP_POLE_MIN, LAMP_POLE_MAX)
	var head_y := dot_y + pole_px if is_top else dot_y - pole_px
	draw_circle(Vector2(x, dot_y), 9.0, COLOR_ACCENT_GLOW)
	draw_circle(Vector2(x, dot_y), 4.0, COLOR_ACCENT)
	draw_line(Vector2(x, dot_y), Vector2(x, head_y), COLOR_ACCENT, 2.0)
	_round_rect(Rect2(x - 3.0, head_y - 5.0, 6.0, 10.0), COLOR_LAMP_HEAD, 3)


# @AI:FN <=_draw_row ; street tree: trunk plus green canopy circle, species tunes size and tint
func _draw_tree(x: float, road_top: float, road_bottom: float, is_top: bool, species: int) -> void:
	var curb_edge := road_top - CURB_THICKNESS if is_top else road_bottom + CURB_THICKNESS
	var canopy_y := curb_edge - 13.0 if is_top else curb_edge + 13.0
	var trunk_end := curb_edge - 1.0 if is_top else curb_edge + 1.0
	var radius := 9.5
	var canopy := COLOR_TREE_CANOPY
	var light := COLOR_TREE_LIGHT
	match species:
		PropSideSettings.Species.CONIFER:
			radius = 8.0
			canopy = COLOR_TREE_CONIFER
			light = COLOR_TREE_CONIFER_LIGHT
		PropSideSettings.Species.SHRUB:
			radius = 6.5
			canopy = COLOR_TREE_SHRUB
			light = COLOR_TREE_SHRUB_LIGHT
	draw_line(Vector2(x, canopy_y), Vector2(x, trunk_end), COLOR_TREE_TRUNK, 3.0)
	draw_circle(Vector2(x + 1.5, canopy_y + 1.5), radius + 1.0, COLOR_TREE_SHADOW)
	draw_circle(Vector2(x, canopy_y), radius, canopy)
	draw_circle(Vector2(x - radius * 0.22, canopy_y - radius * 0.22), radius * 0.55, light)


# @AI:FN <=_draw_row ; guardrail: continuous rail along the curb with a post per marker
func _draw_guardrail(xs: Array[float], road_top: float, road_bottom: float, is_top: bool) -> void:
	var rail_y := road_top - CURB_THICKNESS * 0.5 if is_top else road_bottom + CURB_THICKNESS * 0.5
	draw_line(Vector2(xs[0], rail_y), Vector2(xs[xs.size() - 1], rail_y), COLOR_GUARDRAIL, 3.0)
	for x in xs:
		draw_line(Vector2(x, rail_y - 3.0), Vector2(x, rail_y + 4.0), COLOR_GUARDRAIL_POST, 2.0)
		draw_circle(Vector2(x, rail_y - 5.0), 2.6, COLOR_ACCENT)


# @AI:FN <=_draw_row ; bus stop: rounded platform block with an orange stop marker
func _draw_bus_stop(x: float, road_top: float, road_bottom: float, is_top: bool) -> void:
	var curb_edge := road_top - CURB_THICKNESS if is_top else road_bottom + CURB_THICKNESS
	var platform_y := curb_edge - 10.0 if is_top else curb_edge + 10.0
	_round_rect(Rect2(x - 17.0, platform_y - 7.0, 34.0, 14.0), COLOR_PLATFORM, 4)
	draw_circle(Vector2(x, platform_y), 3.2, COLOR_ACCENT)


# @AI:FN <=_draw_row ; sign: pole scaled by height with a white ring and orange round plate
func _draw_sign(x: float, road_top: float, road_bottom: float, is_top: bool) -> void:
	var curb_edge := road_top - CURB_THICKNESS if is_top else road_bottom + CURB_THICKNESS
	var pole_px := clampf(pole_height_m * SIGN_SCALE, SIGN_POLE_MIN, SIGN_POLE_MAX)
	var plate_y := curb_edge - pole_px if is_top else curb_edge + pole_px
	var base_y := curb_edge - 1.0 if is_top else curb_edge + 1.0
	draw_line(Vector2(x, base_y), Vector2(x, plate_y), COLOR_POLE, 2.0)
	draw_circle(Vector2(x, plate_y), 7.0, COLOR_SIGN_RING)
	draw_circle(Vector2(x, plate_y), 4.6, COLOR_ACCENT)


# @AI:FN <=_draw ; spacing dimension line between two adjacent markers with a gap for the label
func _draw_dimension(xs: Array[float]) -> void:
	if xs.size() < 2:
		return
	var index := maxi(0, (xs.size() - 2) / 2)
	var x0 := xs[index]
	var x1 := xs[index + 1]
	var text := _format_spacing(spacing_m)
	var font := ThemeDB.fallback_font
	var text_width := 0.0
	if font != null:
		text_width = font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, DIMENSION_FONT_SIZE).x
	var mid_x := (x0 + x1) * 0.5
	var gap := text_width * 0.5 + 6.0
	var line_y := DIMENSION_Y + 5.0
	draw_line(Vector2(x0, DIMENSION_Y), Vector2(x0, DIMENSION_Y + 10.0), COLOR_ACCENT, 1.5)
	draw_line(Vector2(x1, DIMENSION_Y), Vector2(x1, DIMENSION_Y + 10.0), COLOR_ACCENT, 1.5)
	draw_line(Vector2(x0, line_y), Vector2(mid_x - gap, line_y), COLOR_ACCENT, 1.5)
	draw_line(Vector2(mid_x + gap, line_y), Vector2(x1, line_y), COLOR_ACCENT, 1.5)
	if font != null:
		draw_string(font, Vector2(mid_x - text_width * 0.5, DIMENSION_Y + 10.0), text, HORIZONTAL_ALIGNMENT_LEFT, -1, DIMENSION_FONT_SIZE, COLOR_ACCENT)


# @AI:FN <=_draw_dimension ; compact spacing label: 10 m, 6.5 m or 6.25 m
func _format_spacing(value: float) -> String:
	if is_equal_approx(value, roundf(value)):
		return "%d m" % int(roundf(value))
	if is_equal_approx(value * 10.0, roundf(value * 10.0)):
		return "%.1f m" % value
	return "%.2f m" % value


# @AI:FN <=_draw, _draw_lamp, _draw_bus_stop ; rounded fill used by the backdrop and small props
func _round_rect(rect: Rect2, color: Color, radius: int) -> void:
	var box := StyleBoxFlat.new()
	box.bg_color = color
	box.set_corner_radius_all(radius)
	draw_style_box(box, rect)
