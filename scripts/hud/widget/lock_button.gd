class_name LockButton
extends Button

# @AI:SPEC res://.trae/rules/AI_COMMENT_SPEC.md
#@ai:role=lock_icon_button|deps=none|callers=hud.gd|risk=1
#@ai:tags=lock,toggle,icon,draw,chain,width.lock
# @AI:WHY no icon asset: the chain is drawn with primitives so it always matches the theme
# @AI:INVARIANT pressed = two links interlocked, released = links split apart

# @AI:VAR colours injected by the HUD so the icon follows the palette
var color := Color(0.56, 0.56, 0.58)
var accent := Color(0.945, 0.49, 0.125)

# @AI:VAR button_size: callers set it before add_child, compact rows use 22
var button_size := Vector2(30.0, 30.0)

# @AI:VAR chain link geometry: two tilted ellipse rings
const LINK_RADIUS := 3.6
const LINK_WIDTH := 1.6
const LINK_STRETCH := Vector2(1.3, 0.85)
const LINK_TILT := 0.55
const LINK_SPREAD_LOCKED := 3.2
const LINK_SPREAD_OPEN := 6.2



# @AI:FN engine enter tree ; toggle setup + repaint wiring
func _ready() -> void:
	custom_minimum_size = button_size
	toggle_mode = true
	focus_mode = Control.FOCUS_NONE
	mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	theme_type_variation = &"GhostButton"
	# @AI:WHY empty styles: only the drawn lock may change, never the button background or border
	for state in [&"normal", &"hover", &"pressed", &"hover_pressed", &"disabled", &"focus"]:
		add_theme_stylebox_override(state, StyleBoxEmpty.new())
	toggled.connect(_on_toggled)
	resized.connect(queue_redraw)


# @AI:FN <=toggled ; redraw interlocked vs split links
func _on_toggled(_pressed: bool) -> void:
	queue_redraw()


# @AI:FN engine draw ; two tilted chain links, overlapping when locked
# @AI:WHY overlapping rings: the interlock reads as "connected" without any extra glyph
func _draw() -> void:
	var tint := accent if button_pressed else color
	var center := size * 0.5
	var spread := LINK_SPREAD_LOCKED if button_pressed else LINK_SPREAD_OPEN
	for side in [-1.0, 1.0]:
		draw_set_transform(center + Vector2(spread * side, side), LINK_TILT * side, LINK_STRETCH)
		draw_arc(Vector2.ZERO, LINK_RADIUS, 0.0, TAU, 24, tint, LINK_WIDTH, true)
	draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
